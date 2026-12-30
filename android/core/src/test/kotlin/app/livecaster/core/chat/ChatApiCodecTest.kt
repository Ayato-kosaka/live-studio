package app.livecaster.core.chat

import app.livecaster.core.testdata.ChatApiCase
import kotlinx.serialization.SerializationException
import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class ChatApiCodecTest {
    @Test
    fun 共有の見本どおりに読む() {
        for (case in ChatApiCase.all()) {
            val page = ChatApiCodec.decodePage(case.response.toString(), nowMs = 0)
            assertEquals(case.expect.events, page.events, case.name)
            assertEquals(case.expect.nextPageToken, page.nextPageToken, case.name)
            assertEquals(case.expect.pollingIntervalMs, page.pollingIntervalMs, case.name)
            assertEquals(case.expect.offlineAtMs, page.offlineAtMs, case.name)
        }
    }

    private fun item(id: String, snippet: String) = """{"id":"$id","snippet":{"publishedAt":"2026-12-30T10:00:00Z",$snippet}}"""

    @Test
    fun 形の変わった1件があっても_残りを捨てない() {
        val page = ChatApiCodec.decodePage(
            """{"nextPageToken":"n","items":[
                ${item("1", """"type":"textMessageEvent","textMessageDetails":{"messageText":"a"}""")},
                ${item("2", """"type":"superChatEvent","superChatDetails":{"amountMicros":{"x":1}}""")},
                ${item("3", """"type":"textMessageEvent","textMessageDetails":{"messageText":"b"}""")}]}""",
            nowMs = 0,
        )
        assertEquals(listOf("1", "3"), page.events.map { it.id })
        assertEquals("n", page.nextPageToken)
    }

    @Test
    fun 知らない種類は_文があればお知らせとして残す() {
        val page = ChatApiCodec.decodePage(
            """{"items":[${item("1", """"type":"somethingNewEvent","displayMessage":"新しい応援"""")},
                ${item("2", """"type":"somethingSilentEvent"""")}, ${item("3", """"type":"chatEndedEvent"""")}]}""",
            nowMs = 0,
        )
        assertEquals(listOf<ChatEvent>(ChatEvent.Notice("1", 1_798_624_800_000, "新しい応援")), page.events)
    }

    @Test
    fun 進行中の投票は_itemsに無いときだけ足す() {
        fun poll(id: String) = item(id, """"type":"pollEvent","pollDetails":{"metadata":{"questionText":"q","options":[]},"status":"active"}""")
        assertEquals(1, ChatApiCodec.decodePage("""{"items":[],"activePollItem":${poll("p")}}""", 0).events.size)
        assertEquals(1, ChatApiCodec.decodePage("""{"items":[${poll("p")}],"activePollItem":${poll("p")}}""", 0).events.size)
    }

    @Test
    fun 応答の形でなければ失敗する() {
        assertFailsWith<SerializationException> { ChatApiCodec.decodePage("[1]", 0) }
        assertFailsWith<SerializationException> { ChatApiCodec.decodePage("""{"items":[""", 0) }
    }

    @Test
    fun 連続の応答は_どこで切れて届いても同じオブジェクトに分かれる() {
        val objects = listOf("""{"a":"か\"}{[\\"}""", "{}", """{"b":{"c":[1,{"d":"😀"}]}}""")
        val random = Random(7)
        for (wire in listOf(objects.joinToString(",\r\n", "[", "]"), objects.joinToString("\n"), objects.joinToString(""))) {
            repeat(200) {
                val splitter = JsonObjectSplitter()
                val bytes = wire.toByteArray()
                val out = ArrayList<String>()
                var at = 0
                while (at < bytes.size) {
                    val n = random.nextInt(1, 6).coerceAtMost(bytes.size - at)
                    out += splitter.feed(bytes.copyOfRange(at, at + n))
                    at += n
                }
                assertEquals(objects, out)
                assertTrue(!splitter.isMidObject)
            }
        }
        assertFailsWith<MalformedStreamException> { JsonObjectSplitter().feed("<html>".toByteArray()) }
        assertFailsWith<MalformedStreamException> { JsonObjectSplitter(maxObjectBytes = 8).feed("""{"aaaaaaaaaaaa""".toByteArray()) }
    }
}
