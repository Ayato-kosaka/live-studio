package app.livecaster.media.overlay

import android.graphics.Bitmap
import android.graphics.Color
import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.TextStyle
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowLog
import java.util.Locale
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class OverlayTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val author = ChatAuthor("UC1", "たび好き")
    private val canvas = DesignCanvas(landscape = false)
    private val frame = Frame(0.1f, 0.1f, 0.8f, 0.2f)
    private val painter = ArtworkPainter({ name -> folder.root.resolve(name).takeIf { it.exists() } }, canvas.shortSide)

    private fun superChat(tier: Int, id: String = "s$tier") =
        ChatEvent.SuperChat(id, 0, author, ChatAmount(1_000_000_000, "JPY", "¥1,000"), tier, "おめでとう")

    private fun plan(layer: Layer, content: OverlayContent = OverlayContent()) =
        OverlayPlanner.artwork(layer, content, { "12:34" }, canvas)

    @Test
    fun 動かす_回す_濃さを変えるだけなら絵を作り直さない() {
        val layer = Layer.Text("t", frame, text = "こんにちは")
        val moved = layer.copy(frame = frame.copy(x = 0.3f, y = 0.5f, rotationDeg = 20f), opacity = 0.4f)
        assertEquals(plan(layer), plan(moved))
        assertTrue(plan(layer) != plan(layer.copy(text = "さようなら")))
        assertTrue(plan(layer) != plan(layer.copy(frame = frame.copy(width = 0.5f))))
    }

    @Test
    fun 字幕は話しているあいだだけ出す() {
        val layer = Layer.Captions("c", frame)
        assertNull(plan(layer))
        assertEquals("こんにちは", (plan(layer, OverlayContent(caption = "こんにちは")) as Artwork.Text).lines.body)
    }

    @Test
    fun 固定も通知も無いあいだと空の文字は描かない() {
        assertNull(plan(Layer.PinnedComment("p", frame)))
        assertNull(plan(Layer.Alert("a", frame)))
        assertNull(plan(Layer.Text("t", frame, text = "  ")))
        assertNull(plan(Layer.Text("t", frame, text = "a", visible = false)))
    }

    @Test
    fun 投げ銭の通知は段とメンバーの設定に従う() {
        val layer = Layer.Alert("a", frame, minTier = 3, showMembers = false)
        assertFalse(OverlayPlanner.shows(layer, superChat(2)))
        assertTrue(OverlayPlanner.shows(layer, superChat(3)))
        assertFalse(OverlayPlanner.shows(layer, ChatEvent.NewMember("m", 0, author)))
        val all = Layer.Alert("a", frame)
        assertTrue(OverlayPlanner.shows(all, ChatEvent.MembershipGift("g", 0, author, count = 5)))
        assertFalse(OverlayPlanner.shows(all, ChatEvent.MembershipGiftReceived("r", 0, author, giftEventId = "g")))
        assertEquals("a", OverlayPlanner.alertLayer(Scene("s", "s", layers = listOf(all)), superChat(1))?.id)
        assertNull(OverlayPlanner.alertLayer(Scene("s", "s", layers = listOf(layer)), superChat(1)))
    }

    @Test
    fun 名前を出さない設定なら固定したコメントのどこにも名前が出ない() {
        val events = listOf(
            ChatEvent.Text("t", 0, author, "やっほー"),
            superChat(1),
            ChatEvent.SuperSticker("ss", 0, author, ChatAmount(1, "JPY", "¥1"), 1, "id", "ねこ"),
            ChatEvent.MemberMilestone("mm", 0, author, months = 6, text = "これからも"),
        )
        for (event in events) {
            val hidden = ChatWords.pinned(event, showAuthor = false)
            assertFalse("${hidden.heading}${hidden.body}".contains(author.displayName), "$event")
            assertTrue("${ChatWords.pinned(event, showAuthor = true)}".contains(author.displayName))
        }
    }

    @Test
    fun 通知は新しいものだけ鳴らし決めた長さで消える() {
        val timeline = AlertTimeline()
        assertTrue(timeline.update(superChat(1), 1_000))
        assertFalse(timeline.update(superChat(1), 1_500))
        assertTrue(assertNotNull(timeline.look(8_000, 1_050)).opacity < 1f)
        assertEquals(AlertTimeline.Look(1f, 1f), timeline.look(8_000, 4_000))
        assertTrue(assertNotNull(timeline.look(8_000, 8_900)).opacity < 0.5f)
        assertNull(timeline.look(8_000, 9_000))
        assertTrue(timeline.update(superChat(2), 9_100))
        assertFalse(timeline.update(null, 9_200))
        assertNull(timeline.look(8_000, 9_300))
    }

    @Test
    fun 時計は決めた時間帯で出し書式が壊れていても落ちない() {
        Locale.setDefault(Locale.JAPAN)
        val clock = ClockText()
        val at = 1_798_632_000_000 // 2026-12-30T12:00:00Z
        assertEquals("14:00", clock.format(Layer.Clock("c", frame, timeZone = "Europe/Sofia"), at))
        assertEquals("21:00:00", clock.format(Layer.Clock("c", frame, pattern = "HH:mm:ss", timeZone = "Asia/Tokyo"), at))
        assertEquals("12月30日(水)", clock.format(Layer.Clock("c", frame, pattern = "M月d日(E)", timeZone = "Asia/Tokyo"), at))
        ShadowLog.clear()
        repeat(100) { assertEquals("", clock.format(Layer.Clock("c", frame, pattern = "nn"), at + it)) }
        assertEquals(1, ShadowLog.getLogsForTag("ClockText").size, "使えない書式を、コマごとに試し直している")
    }

    private fun Bitmap.count(predicate: (Int) -> Boolean): Int {
        val pixels = IntArray(width * height)
        getPixels(pixels, 0, width, 0, 0, width, height)
        return pixels.count(predicate)
    }

    private fun paint(text: String, style: TextStyle, heading: String? = null, width: Int = 864, height: Int = 384) =
        painter.paint(Artwork.Text(Paragraphs(heading, text), style, width, height))

    @Test
    fun 文字は字のある広さだけの絵になり寄せた側に置かれる() {
        val left = assertNotNull(paint("あ", TextStyle()))
        assertTrue(left.bitmap.width < 200, "${left.bitmap.width}")
        assertEquals(0f, assertNotNull(left.content).x)
        assertTrue(left.bitmap.count { it == Color.WHITE } > 100, "字が描かれていない")
        val right = assertNotNull(assertNotNull(paint("あ", TextStyle(align = TextStyle.Align.RIGHT))).content)
        assertEquals(1f, right.x + right.width, 0.001f)
        val center = assertNotNull(assertNotNull(paint("あ", TextStyle(align = TextStyle.Align.CENTER))).content)
        assertEquals(0.5f, center.x + center.width / 2, 0.001f)
        // 上下はいつも真ん中。
        assertEquals(0.5f, center.y + center.height / 2, 0.001f)
    }

    @Test
    fun 中央と右に寄せた字も切り詰めた絵から欠けない() {
        fun ink(align: TextStyle.Align) =
            assertNotNull(paint("こんにちは", TextStyle(align = align, outlineColor = null))).bitmap.count { it != 0 }
        val expected = ink(TextStyle.Align.LEFT)
        for (align in TextStyle.Align.entries) {
            assertTrue(kotlin.math.abs(ink(align) - expected) < expected / 20, "$align: ${ink(align)} と $expected")
        }
    }

    @Test
    fun 長いコメントは枠に収めて省く() {
        val painted = assertNotNull(paint("とても長いコメント。".repeat(200), TextStyle(backgroundColor = "#99000000"), "名前"))
        assertTrue(painted.bitmap.width <= 864 && painted.bitmap.height <= 384)
    }

    @Test
    fun 枠に入らない大きさを選んでも消えず_入る大きさで描く() {
        val sizes = listOf(0.2f, 0.5f, 1f).map { size ->
            val painted = assertNotNull(paint("大きい字", TextStyle(size = size, backgroundColor = "#FFFF00FF"), height = 108), "$size")
            assertTrue(painted.bitmap.width <= 864 && painted.bitmap.height <= 108)
            painted.bitmap.height
        }
        assertEquals(1, sizes.distinct().size, "大きくしても、入る中でいちばん大きいまま: $sizes")
        assertTrue(sizes.first() > 90, "枠をほぼ使う: $sizes")
        // 名前だけが残って本文が消えることもない。
        val one = assertNotNull(paint("本文", TextStyle(size = 0.2f, outlineColor = null), "名前", height = 268))
        val nameOnly = assertNotNull(paint("", TextStyle(size = 0.2f, outlineColor = null), "名前", height = 268))
        assertTrue(one.bitmap.count { it == Color.WHITE } != nameOnly.bitmap.count { it == Color.WHITE })
        assertNull(paint("とても低い枠", TextStyle(), height = 4))
    }

    @Test
    fun 画像は大きすぎれば縮め無ければ描かない() {
        val file = folder.root.resolve("big.png")
        Bitmap.createBitmap(3_000, 1_000, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.RED) }
            .let { b -> file.outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 100, it) } }
        val painted = assertNotNull(painter.paint(Artwork.Image("big.png")))
        assertEquals(1_920 to 640, painted.bitmap.width to painted.bitmap.height)
        assertNull(painter.paint(Artwork.Image("none.png")))
        file.writeText("画像ではない")
        assertNull(painter.paint(Artwork.Image("big.png")))
    }

    @Test
    fun ウィジェットのURLは文字にしても出ない() {
        val layer = Layer.Widget("w", frame, url = "https://example.com/alert?key=himitsu")
        assertFalse(WidgetPage(layer).toString().contains("himitsu"))
    }
}
