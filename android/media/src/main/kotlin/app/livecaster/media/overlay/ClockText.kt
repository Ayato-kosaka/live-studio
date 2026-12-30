package app.livecaster.media.overlay

import android.icu.text.SimpleDateFormat
import android.icu.util.TimeZone
import android.util.Log
import app.livecaster.core.scene.Layer
import java.util.Date
import java.util.Locale

/** 時計の文字。書式の道具を使い回し、端末の時間帯と言葉が変わったら（旅先で飛行機を降りた）作り直す。 */
internal class ClockText {
    private data class Key(val pattern: String, val zone: String, val locale: Locale)

    private val formats = HashMap<Key, SimpleDateFormat?>()

    fun format(layer: Layer.Clock, epochMs: Long): String {
        val key = Key(layer.pattern, layer.timeZone ?: java.util.TimeZone.getDefault().id, Locale.getDefault())
        if (formats.size > MAX_FORMATS) formats.clear()
        val format = formats.getOrPut(key) {
            try {
                SimpleDateFormat(key.pattern, key.locale).apply {
                    timeZone = TimeZone.getTimeZone(key.zone)
                    // 使えない文字は、作るときではなく初めて使うときに例外になる。
                    format(Date(epochMs))
                }
            } catch (e: IllegalArgumentException) {
                Log.w("ClockText", "時計の書式が正しくない: ${key.pattern}", e)
                null
            }
        }
        return format?.format(Date(epochMs)).orEmpty()
    }

    private companion object {
        const val MAX_FORMATS = 20
    }
}
