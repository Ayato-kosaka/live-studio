package app.livecaster.input

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.ModelDownloadListener
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import androidx.annotation.RequiresApi
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * OS の端末内の音声認識。Android 13 から。それより前は、こちらの音を渡せず、認識の側がマイクを開いて配信の音を奪うので使わない。
 */
class AndroidSpeech(private val context: Context) : SpeechRecognition {
    private val main = Handler(Looper.getMainLooper())

    override suspend fun support(): SpeechSupport {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return SpeechSupport.NONE
        return withContext(Dispatchers.Main.immediate) {
            if (SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) ask() else SpeechSupport.NONE
        }
    }

    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private suspend fun ask(): SpeechSupport {
        val recognizer = create() ?: return SpeechSupport.NONE
        try {
            val answer = CompletableDeferred<SpeechSupport>()
            val asked = attempt { recognizer.checkRecognitionSupport(intent(), context.mainExecutor, SupportAnswer(answer)) }
            if (!asked) return SpeechSupport.NONE
            return withTimeoutOrNull(SUPPORT_TIMEOUT_MS) { answer.await() } ?: SpeechSupport.NONE
        } finally {
            recognizer.destroy()
        }
    }

    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private class SupportAnswer(private val answer: CompletableDeferred<SpeechSupport>) : RecognitionSupportCallback {
        override fun onSupportResult(support: RecognitionSupport) {
            answer.complete(
                when {
                    support.installedOnDeviceLanguages.any(::isJapanese) -> SpeechSupport.READY
                    support.pendingOnDeviceLanguages.any(::isJapanese) -> SpeechSupport.DOWNLOADING
                    support.supportedOnDeviceLanguages.any(::isJapanese) -> SpeechSupport.DOWNLOADABLE
                    else -> SpeechSupport.NONE
                },
            )
        }

        override fun onError(error: Int) {
            Log.w(TAG, "認識を使えるか分からない: $error")
            answer.complete(SpeechSupport.NONE)
        }
    }

    override fun download() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        main.post {
            val recognizer = create() ?: return@post
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val asked = attempt { recognizer.triggerModelDownload(intent(), context.mainExecutor, DownloadEnd(recognizer)) }
                if (!asked) recognizer.destroy()
            } else {
                attempt { recognizer.triggerModelDownload(intent()) }
                recognizer.destroy()
            }
        }
    }

    /** 終わりの知らせを受けるまで、頼んだ相手を手放さない。 */
    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private class DownloadEnd(private val recognizer: SpeechRecognizer) : ModelDownloadListener {
        override fun onProgress(completedPercent: Int) = Unit

        override fun onSuccess() = recognizer.destroy()

        override fun onScheduled() = recognizer.destroy()

        override fun onError(error: Int) {
            Log.w(TAG, "日本語のデータを入れられない: $error")
            recognizer.destroy()
        }
    }

    override fun start(audio: ParcelFileDescriptor, listener: SpeechRecognition.Listener): AutoCloseable {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            listener.onEnd()
            return AutoCloseable { }
        }
        val session = Session(listener)
        main.post { session.begin(audio) }
        return session
    }

    /** 主スレッドだけで動く。 */
    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private inner class Session(private val listener: SpeechRecognition.Listener) : RecognitionListener, AutoCloseable {
        private var recognizer: SpeechRecognizer? = null
        private var closed = false

        fun begin(audio: ParcelFileDescriptor) {
            if (closed) return
            val created = create()
            if (created == null) {
                end()
                return
            }
            recognizer = created
            created.setRecognitionListener(this)
            val request = intent()
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, audio)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, SAMPLE_RATE)
                // 音を閉じるまで、区切りごとに結果を出しながら続ける。
                .putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE)
            if (!attempt { created.startListening(request) }) end()
        }

        private fun end() {
            if (closed) return
            release()
            listener.onEnd()
        }

        private fun release() {
            closed = true
            recognizer?.destroy()
            recognizer = null
        }

        override fun close() {
            main.post { if (!closed) release() }
        }

        private fun Bundle.words() = getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()

        override fun onPartialResults(partialResults: Bundle) = listener.onPartial(partialResults.words())

        override fun onSegmentResults(segmentResults: Bundle) = listener.onFinal(segmentResults.words())

        override fun onEndOfSegmentedSession() = end()

        override fun onResults(results: Bundle) {
            listener.onFinal(results.words())
            end()
        }

        override fun onError(error: Int) {
            // 黙っていただけのときも、ここに来る。始め直すのは呼んだ側。
            Log.i(TAG, "認識が終わった: $error")
            end()
        }

        override fun onReadyForSpeech(params: Bundle?) = Unit

        override fun onBeginningOfSpeech() = Unit

        override fun onRmsChanged(rmsdB: Float) = Unit

        override fun onBufferReceived(buffer: ByteArray?) = Unit

        override fun onEndOfSpeech() = Unit

        override fun onEvent(eventType: Int, params: Bundle?) = Unit
    }

    /** 端末の中だけで動くもの。無ければ null。 */
    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private fun create(): SpeechRecognizer? {
        var created: SpeechRecognizer? = null
        attempt { created = SpeechRecognizer.createOnDeviceSpeechRecognizer(context) }
        return created
    }

    private fun intent() = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "ja-JP")
        .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
        .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)

    private companion object {
        const val TAG = "AndroidSpeech"
        const val SAMPLE_RATE = 16_000
        const val SUPPORT_TIMEOUT_MS = 5_000L

        fun isJapanese(tag: String) = tag == "ja" || tag.startsWith("ja-")

        /** 認識のアプリが壊れていると例外が来る。主スレッドで投げたままにすると、アプリごと落ちて配信が切れる。 */
        inline fun attempt(ask: () -> Unit): Boolean = try {
            ask()
            true
        } catch (e: RuntimeException) {
            Log.w(TAG, "認識に頼めない: ${e.javaClass.simpleName}")
            false
        }
    }
}
