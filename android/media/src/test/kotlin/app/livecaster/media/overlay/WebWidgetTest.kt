package app.livecaster.media.overlay

import android.app.Application
import android.graphics.SurfaceTexture
import android.net.Uri
import android.os.Looper
import android.view.Surface
import android.view.View
import android.view.ViewGroup
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ApplicationProvider
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowDialog
import org.robolectric.shadows.ShadowLooper
import java.time.Duration
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/** ページの読み込みの結果だけを、WebView の代わりに知らせて確かめる。絵が出ることは端末の試験で見る。 */
@RunWith(RobolectricTestRunner::class)
class WebWidgetTest {
    private val context = ApplicationProvider.getApplicationContext<Application>()
    private val surface = Surface(SurfaceTexture(0))
    private val widget = WebWidget(context, WidgetPage(URL, 400, 300), surface)
    private val looper: ShadowLooper = shadowOf(Looper.getMainLooper())

    private fun opened(): WebView {
        widget.open(maxFps = 5)
        looper.idle()
        return assertNotNull(assertNotNull(ShadowDialog.getLatestDialog()).window).decorView.find()
    }

    private fun View.find(): WebView = assertNotNull(search(this))

    private fun search(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { search(view.getChildAt(it)) }
        else -> null
    }

    @Test
    fun つながらないあいだは_開き直す間を延ばす() {
        val web = opened()
        val client = assertNotNull(shadowOf(web).webViewClient)
        val waits = List(4) {
            client.onPageStarted(web, URL, null)
            // 失敗を隠す空のページも、始まりと終わりの知らせが来る。
            client.onReceivedHttpError(web, MainFrame, WebResourceResponse("text/html", "utf-8", 502, "Bad Gateway", emptyMap(), null))
            web.loadUrl("about:blank")
            client.onPageStarted(web, "about:blank", null)
            client.onPageFinished(web, "about:blank")
            var seconds = 0
            while (shadowOf(web).lastLoadedUrl != URL && seconds < 200) {
                looper.idleFor(Duration.ofSeconds(1))
                seconds++
            }
            seconds
        }
        assertEquals(waits.sorted(), waits)
        assertEquals(true, waits.last() >= 20, "$waits")
    }

    @Test
    fun 受け皿が先に片づいていたら_開かない() {
        surface.release()
        widget.open(maxFps = 5)
        looper.idle()
        assertNull(ShadowDialog.getLatestDialog())
    }

    private object MainFrame : WebResourceRequest {
        override fun getUrl(): Uri = Uri.parse(URL)

        override fun isForMainFrame() = true

        override fun isRedirect() = false

        override fun hasGesture() = false

        override fun getMethod() = "GET"

        override fun getRequestHeaders() = emptyMap<String, String>()
    }

    private companion object {
        const val URL = "https://example.com/widget"
    }
}
