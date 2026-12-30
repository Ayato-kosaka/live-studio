package app.livecaster.media.overlay

import android.annotation.SuppressLint
import android.app.Presentation
import android.content.Context
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.hardware.display.VirtualDisplayConfig
import android.net.Uri
import android.net.http.SslError
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Display
import android.view.Surface
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.webkit.ConsoleMessage
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import app.livecaster.core.scene.Layer
import app.livecaster.media.engine.Backoff

/** ウィジェットのページ1つ。同じ場面の中で動かしただけ・場面を替えただけでは、読み込み直さない。 */
internal data class WidgetPage(val url: String, val width: Int, val height: Int) {
    constructor(layer: Layer.Widget) : this(layer.url, layer.pageWidth, layer.pageHeight)

    /** URL には投げ銭サービスの鍵が入っていることが多い。 */
    override fun toString() = "WidgetPage(${width}x$height, url=***)"
}

/**
 * ブラウザウィジェット1枚（F-07）。画面に出さない仮想の画面に WebView を開き、その絵を [surface] に受け取る。
 * WebView の絵をテクスチャで得る方法として公式に認められているのは、この形だけ。
 *
 * 知らないページを開くので、アプリの機能につながる橋渡しも、端末のファイル・位置・カメラも渡さない。
 * すべて画面のスレッドで動く。どの関数も待たずに返る。
 */
internal class WebWidget(
    private val context: Context,
    private val page: WidgetPage,
    private val surface: Surface,
    /** 試験で、通信せずに決まったページを返すための口。 */
    private val intercept: ((WebResourceRequest) -> WebResourceResponse?)? = null,
) : AutoCloseable {
    private val main = Handler(Looper.getMainLooper())
    private val backoff = Backoff(firstMs = 5_000, maxMs = 60_000)
    private var display: VirtualDisplay? = null
    private var window: Presentation? = null
    private var web: WebView? = null
    private var fps = 0
    private var closed = false
    private val reload = Runnable { web?.loadUrl(page.url) }

    /** 直前の読み込みに失敗した。代わりに出す空のページは、読み込めたうちに数えない。 */
    private var failed = false

    fun open(maxFps: Int) {
        main.post {
            // 開いてすぐ場面を替えると、受け皿の方が先に片づく。
            if (closed || !surface.isValid) return@post
            fps = maxFps
            display = try {
                createDisplay(maxFps)
            } catch (e: RuntimeException) {
                Log.w(TAG, "ウィジェットの画面を作れない", e)
                return@post
            }
            openPage()
        }
    }

    private fun createDisplay(maxFps: Int): VirtualDisplay? {
        val manager = context.getSystemService(DisplayManager::class.java)
        val flags = DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY or DisplayManager.VIRTUAL_DISPLAY_FLAG_PRESENTATION
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            // ページが毎秒60回動いても、仮想の画面の側で間引く。受け取ってから捨てるより熱が少ない。
            val config = VirtualDisplayConfig.Builder(NAME, page.width, page.height, DENSITY)
                .setSurface(surface)
                .setFlags(flags)
                .setRequestedRefreshRate(maxOf(1, maxFps).toFloat())
                .build()
            manager.createVirtualDisplay(config)
        } else {
            manager.createVirtualDisplay(NAME, page.width, page.height, DENSITY, surface, flags)
        }
    }

    private fun openPage() {
        val target = display?.display ?: return
        try {
            window = PageWindow(context, target).apply { show() }
        } catch (e: WindowManager.InvalidDisplayException) {
            // 仮想の画面が先に消えた。
            Log.w(TAG, "ウィジェットを開けない", e)
            return
        } catch (e: RuntimeException) {
            // 長い配信の途中で、ストアが WebView を更新している・外されている。戻るまで待つ。配信を道連れにしない。
            Log.w(TAG, "WebView を使えない", e)
            closePage()
            reopenLater()
            return
        }
        // 止めているあいだに開き直したら、止めたままにする。
        if (fps == 0) web?.onPause()
        reload.run()
    }

    private inner class PageWindow(context: Context, display: Display) : Presentation(context, display) {
        // 知らないページの橋渡しは付けない。スクリプトは、投げ銭の通知のページが必ず使う。
        @SuppressLint("SetJavaScriptEnabled")
        override fun onCreate(savedInstanceState: Bundle?) {
            super.onCreate(savedInstanceState)
            requestWindowFeature(Window.FEATURE_NO_TITLE)
            window?.apply {
                setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
                clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
                addFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED)
                setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            }
            val view = WebView(this.context).apply {
                setBackgroundColor(Color.TRANSPARENT)
                // WebView には、仮想の画面ではなく端末の画面の細かさで拡大する版がある。そのままだとページが数倍に
                // 拡大されて端が切れるので、ページの1画素を絵の1画素に固定する。
                setInitialScale(100)
                isVerticalScrollBarEnabled = false
                isHorizontalScrollBarEnabled = false
                webViewClient = Client()
                webChromeClient = Chrome
                settings.apply {
                    javaScriptEnabled = true
                    domStorageEnabled = true
                    mediaPlaybackRequiresUserGesture = false
                    allowFileAccess = false
                    allowContentAccess = false
                    setGeolocationEnabled(false)
                    mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                }
            }
            setContentView(view)
            web = view
        }
    }

    /** 0 なら、最後の絵のまま止める。通信は続くので、戻したときに途切れない。 */
    fun setMaxFps(maxFps: Int) {
        main.post {
            if (closed || fps == maxFps) return@post
            val wasPaused = fps == 0
            fps = maxFps
            if (maxFps == 0) {
                web?.onPause()
                // 描き先を外すと、OS もこの画面の合成をやめる。
                display?.surface = null
            } else if (wasPaused) {
                if (surface.isValid) display?.surface = surface
                web?.onResume()
            }
        }
    }

    override fun close() {
        main.post {
            if (closed) return@post
            closed = true
            closePage()
            display?.release()
            display = null
        }
    }

    private fun closePage() {
        main.removeCallbacks(reload)
        web?.apply {
            stopLoading()
            (parent as? ViewGroup)?.removeView(this)
            destroy()
        }
        web = null
        window?.dismiss()
        window = null
    }

    private fun reopenLater() {
        main.postDelayed({ if (!closed && web == null) openPage() }, backoff.next())
    }

    private fun retryLater() {
        main.removeCallbacks(reload)
        main.postDelayed(reload, backoff.next())
    }

    private inner class Client : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
            intercept?.invoke(request)

        /** https の外へは行かせない。アプリを起動するリンクも開かない。 */
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
            request.url.scheme != "https"

        override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) {
            if (url != BLANK) failed = false
        }

        override fun onPageFinished(view: WebView, url: String) {
            if (!failed) backoff.reset()
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (!request.isForMainFrame) return
            failed = true
            Log.w(TAG, "ウィジェットを読み込めない: ${error.errorCode}")
            // 移動中は回線がよく切れる。白い失敗の画面を配信に出したままにしない。
            view.loadUrl(BLANK)
            retryLater()
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
            if (!request.isForMainFrame) return
            failed = true
            Log.w(TAG, "ウィジェットの相手が断った: ${response.statusCode}")
            retryLater()
        }

        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
            handler.cancel()
            // 店の Wi-Fi のログイン画面などで、証明書だけが合わないことがある。直ったら戻す。
            if (Uri.parse(error.url).host == Uri.parse(page.url).host && !failed) {
                failed = true
                retryLater()
            }
        }

        /** 重いページで描画の側が落ちても、アプリ（配信）を道連れにしない。 */
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            Log.w(TAG, "ウィジェットが落ちた（メモリ不足など: ${!detail.didCrash()}）")
            if (view !== web) return true
            closePage()
            if (!closed) reopenLater()
            return true
        }
    }

    /** ページの記録には鍵入りの URL が出ることがあるので、端末のログに流さない。許可の求めは既定のまま全部断る。 */
    private object Chrome : WebChromeClient() {
        override fun onConsoleMessage(message: ConsoleMessage): Boolean = true

        // 確かめる窓は、押す人がいないので開かせない。開くと配信に映り、ページもそこで止まったままになる。
        override fun onJsAlert(view: WebView, url: String, message: String, result: JsResult) = refuse(result)

        override fun onJsConfirm(view: WebView, url: String, message: String, result: JsResult) = refuse(result)

        override fun onJsBeforeUnload(view: WebView, url: String, message: String, result: JsResult): Boolean {
            result.confirm()
            return true
        }

        override fun onJsPrompt(view: WebView, url: String, message: String, defaultValue: String?, result: JsPromptResult) = refuse(result)

        private fun refuse(result: JsResult): Boolean {
            result.cancel()
            return true
        }
    }

    private companion object {
        const val TAG = "WebWidget"
        const val NAME = "widget"
        const val BLANK = "about:blank"

        /** ページの1画素を、絵の1画素にする。 */
        const val DENSITY = 160
    }
}
