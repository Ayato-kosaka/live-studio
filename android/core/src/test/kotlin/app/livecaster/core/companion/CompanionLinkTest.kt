package app.livecaster.core.companion

import app.livecaster.core.Clock
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.testdata.TestData
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Test
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 本物のソケットで、配信中の端末とリモコンをつなぐ。 */
class CompanionLinkTest {
    private class TestClock : Clock {
        @Volatile
        var now = 1_000L

        override fun monotonicMs() = now

        override fun epochMs() = now
    }

    private class HostSide : CompanionHost.Listener {
        val commands = CopyOnWriteArrayList<CompanionCommand>()
        val gone = CopyOnWriteArrayList<Boolean>()

        @Volatile
        var remotes = emptyList<String>()

        override fun onCommand(command: CompanionCommand) {
            commands += command
        }

        override fun onRemotes(names: List<String>) {
            remotes = names
        }

        override fun onCodeGone(used: Boolean) {
            gone += used
        }
    }

    private class RemoteSide : CompanionClient.Listener {
        @Volatile
        var ticket: CompanionTicket? = null

        @Volatile
        var end: CompanionEnd? = null
        val statuses = CopyOnWriteArrayList<CompanionStatus>()

        override fun onTicket(ticket: CompanionTicket) {
            this.ticket = ticket
        }

        override fun onStatus(status: CompanionStatus) {
            statuses += status
        }

        override fun onEnd(end: CompanionEnd) {
            this.end = end
        }
    }

    private val clock = TestClock()
    private val hostSide = HostSide()
    private val open = mutableListOf<AutoCloseable>()

    @After
    fun 片づける() = open.forEach(AutoCloseable::close)

    private fun host(reaches: Boolean = true) = CompanionHost({ reaches }, clock, hostSide, ports = listOf(0)).also { open += it }

    private fun connect(port: Int, credential: CompanionCredential, name: String = "手元の端末"): Pair<CompanionClient, RemoteSide> {
        val side = RemoteSide()
        return CompanionClient("127.0.0.1", port, credential, name, side).also { open += it } to side
    }

    private fun code(host: CompanionHost) = CompanionCredential.Code(host.newCode().code)

    private fun until(what: String, condition: () -> Boolean) {
        val limit = System.nanoTime() + 15_000_000_000
        while (!condition()) {
            assertTrue(System.nanoTime() < limit, what)
            Thread.sleep(5)
        }
    }

    @Test
    fun 鍵の作り方は_見本と同じ値になる() {
        val data = LiveCasterJson.parseToJsonElement(TestData.text("companion/handshake.json")).jsonObject
        fun text(name: String) = data.getValue(name).jsonPrimitive.content
        val secret = CompanionCrypto.stretch(text("code"), text("salt").fromBase64(), text("iterations").toInt())
        assertEquals(text("secret"), secret.base64())
        val keys = CompanionKeys(secret, text("hostNonce").fromBase64(), text("remoteNonce").fromBase64())
        assertEquals(text("remoteProof"), keys.remoteProof.base64())
        assertEquals(text("hostProof"), keys.hostProof.base64())
        assertEquals(text("remoteKey"), keys.remoteKey.base64())
        assertEquals(text("hostKey"), keys.hostKey.base64())
        val sealing = CompanionCipher(keys.remoteKey)
        val opening = CompanionCipher(keys.remoteKey)
        for (message in data.getValue("fromRemote").jsonArray.map { it.jsonObject }) {
            val plain = message.getValue("plain").jsonPrimitive.content.encodeToByteArray()
            val sealed = message.getValue("sealed").jsonPrimitive.content
            assertEquals(sealed, sealing.seal(plain).base64())
            assertContentEquals(plain, opening.open(sealed.fromBase64()))
        }
    }

    @Test
    fun 合言葉でつなぐと_様子が届き_頼みが通る() {
        val host = host()
        host.publish(CompanionStatus(live = true, micMuted = false))
        val (client, side) = connect(host.port, code(host))
        until("様子が届かない") { side.statuses.isNotEmpty() }
        assertEquals(CompanionStatus(live = true), side.statuses.first())
        assertEquals(listOf("手元の端末"), hostSide.remotes)
        assertEquals(listOf(true), hostSide.gone.toList())

        val commands = listOf(CompanionCommand.MicMuted(true), CompanionCommand.Zoom(2f), CompanionCommand.EndLive)
        commands.forEach { assertTrue(client.send(it)) }
        until("頼みが届かない") { hostSide.commands.size == 3 }
        assertEquals<List<CompanionCommand>>(commands, hostSide.commands)

        host.publish(CompanionStatus(live = true, micMuted = true))
        until("変わった様子が届かない") { side.statuses.last().micMuted }
        client.close()
        until("切れたことが分からない") { hostSide.remotes.isEmpty() }
        assertNull(side.end)
    }

    @Test
    fun 合言葉は1度だけ使え_2台目には新しいものが要る() {
        val host = host()
        val first = code(host)
        val (_, one) = connect(host.port, first)
        until("つながらない") { one.ticket != null }
        val (_, two) = connect(host.port, first)
        until("断られない") { two.end != null }
        assertEquals<CompanionEnd?>(CompanionEnd.Refused(CompanionRefusal.CODE), two.end)
        val (_, three) = connect(host.port, code(host), "2台目")
        until("2台目がつながらない") { three.ticket != null && hostSide.remotes.size == 2 }
        assertEquals(listOf("手元の端末", "2台目"), hostSide.remotes)
    }

    @Test
    fun 合言葉は時間がたつと無効になる() {
        val host = host()
        val credential = code(host)
        clock.now += CompanionHost.CODE_LIFE_MS
        val (_, side) = connect(host.port, credential)
        until("断られない") { side.end != null }
        assertEquals<CompanionEnd?>(CompanionEnd.Refused(CompanionRefusal.CODE), side.end)
        assertTrue(side.statuses.isEmpty())
    }

    @Test
    fun 間違いが続いたら_正しい合言葉も無効になる() {
        val host = host()
        val right = host.newCode().code
        repeat(CompanionHost.MAX_WRONG) {
            val (_, side) = connect(host.port, CompanionCredential.Code("AAAAAAAA"))
            until("断られない") { side.end != null }
        }
        assertEquals(listOf(false), hostSide.gone.toList())
        val (_, side) = connect(host.port, CompanionCredential.Code(right))
        until("断られない") { side.end != null }
        assertEquals<CompanionEnd?>(CompanionEnd.Refused(CompanionRefusal.CODE), side.end)
        assertTrue(hostSide.remotes.isEmpty() && side.statuses.isEmpty())
    }

    @Test
    fun 切れても札でつなぎ直せ_やめたら札も無効になる() {
        val host = host()
        host.publish(CompanionStatus(live = true, sentKbps = 1))
        val (client, side) = connect(host.port, code(host))
        until("つながらない") { side.ticket != null }
        client.close()
        until("切れない") { hostSide.remotes.isEmpty() }

        val (_, again) = connect(host.port, CompanionCredential.Ticket(assertNotNull(side.ticket)))
        until("つなぎ直せない") { again.statuses.isNotEmpty() }
        assertNull(again.ticket)

        host.disconnectAll()
        until("切られない") { again.end != null }
        assertEquals<CompanionEnd?>(CompanionEnd.Lost, again.end)
        val (_, late) = connect(host.port, CompanionCredential.Ticket(assertNotNull(side.ticket)))
        until("断られない") { late.end != null }
        assertEquals<CompanionEnd?>(CompanionEnd.Refused(CompanionRefusal.TICKET), late.end)
    }

    @Test
    fun 台数を超えたら断り_先につないだものは切らない() {
        val host = host()
        val sides = (1..CompanionHost.MAX_REMOTES).map { connect(host.port, code(host), "$it").second.also { side -> until("つながらない") { side.ticket != null } } }
        until("数が合わない") { hostSide.remotes.size == CompanionHost.MAX_REMOTES }
        val (_, extra) = connect(host.port, code(host))
        until("断られない") { extra.end != null }
        assertEquals<CompanionEnd?>(CompanionEnd.Refused(CompanionRefusal.FULL), extra.end)
        assertTrue(sides.all { it.end == null })
    }

    @Test
    fun 別の回線の相手と_でたらめを送る相手には_何も渡さない() {
        val far = host(reaches = false)
        far.newCode()
        Socket("127.0.0.1", far.port).use { socket ->
            socket.soTimeout = 5_000
            assertEquals(-1, socket.getInputStream().read())
        }
        val host = host()
        host.publish(CompanionStatus(live = true, scenes = listOf(CompanionStatus.Item("s", "秘密の場所"))))
        host.newCode()
        val heard = Socket("127.0.0.1", host.port).use { socket ->
            socket.soTimeout = 10_000
            socket.getOutputStream().write(ByteArray(400) { 0x55 })
            try {
                socket.getInputStream().readBytes()
            } catch (_: java.io.IOException) {
                ByteArray(0)
            }
        }
        assertFalse("秘密" in heard.decodeToString())
        // でたらめのあとも、正しい相手はつながる。
        val (_, side) = connect(host.port, code(host))
        until("つながらない") { side.statuses.isNotEmpty() }
    }

    @Test
    fun 名乗らずに居座る相手は_切る() {
        val host = host()
        Socket("127.0.0.1", host.port).use { socket ->
            socket.soTimeout = 10_000
            val started = System.nanoTime()
            // あいさつは届く。そのあと黙っていると切られる。
            assertTrue(socket.getInputStream().readBytes().isNotEmpty())
            assertTrue(System.nanoTime() - started < 9_000_000_000)
        }
    }

    @Test
    fun 合言葉を知らない端末が待ち受けていたら_つながない() {
        val server = ServerSocket(0).also { open += it }
        thread(isDaemon = true) {
            val wire = CompanionWire(server.accept())
            wire.writeJson(CompanionHello.serializer(), CompanionHello(COMPANION_VERSION, ByteArray(16).base64(), ByteArray(16).base64(), CompanionCrypto.ITERATIONS))
            wire.readJson(CompanionJoin.serializer())
            wire.writeJson(CompanionAnswer.serializer(), CompanionAnswer(ok = true, proof = ByteArray(32).base64()))
        }
        val (client, side) = connect(server.localPort, CompanionCredential.Code("ABCDEFGH"))
        until("終わらない") { side.end != null }
        assertEquals<CompanionEnd?>(CompanionEnd.Impostor, side.end)
        assertFalse(client.send(CompanionCommand.EndLive))
    }

    @Test
    fun 計算の回数を減らして合言葉を当てようとする相手には_証明を見せない() {
        val server = ServerSocket(0).also { open += it }
        val leaked = CopyOnWriteArrayList<Int>()
        thread(isDaemon = true) {
            server.accept().use { socket ->
                CompanionWire(socket).writeJson(CompanionHello.serializer(), CompanionHello(COMPANION_VERSION, ByteArray(16).base64(), ByteArray(16).base64(), 1))
                leaked += try {
                    socket.getInputStream().read()
                } catch (_: java.io.IOException) {
                    -1
                }
            }
        }
        val (_, side) = connect(server.localPort, CompanionCredential.Code("ABCDEFGH"))
        until("終わらない") { side.end != null && leaked.isNotEmpty() }
        assertEquals<CompanionEnd?>(CompanionEnd.Lost, side.end)
        assertEquals(listOf(-1), leaked.toList())
    }

    @Test
    fun つなぎ続けるだけの相手がいても_ほかの端末はつながる() {
        // 同じ1台から何本つながれても、合言葉を確かめる前のものは決まった本数まで。
        val host = host()
        val idle = List(20) { Socket("127.0.0.1", host.port) }
        try {
            until("断らない") {
                idle.count { socket ->
                    socket.soTimeout = 50
                    try {
                        socket.getInputStream().read() == -1
                    } catch (_: java.net.SocketTimeoutException) {
                        false
                    } catch (_: java.io.IOException) {
                        true
                    }
                } >= 18
            }
        } finally {
            idle.forEach(Socket::close)
        }
        val (_, side) = connect(host.port, code(host))
        until("つながらない") { side.ticket != null }
    }

    @Test
    fun 電波が切れて戻った端末は_残った古いつながりと入れ替わる() {
        val host = host()
        val (_, first) = connect(host.port, code(host))
        until("つながらない") { first.ticket != null }
        repeat(CompanionHost.MAX_REMOTES - 1) { n ->
            val (_, side) = connect(host.port, code(host), "$n")
            until("つながらない") { side.ticket != null }
        }
        // 古い方は、まだ切れたと分かっていない。台数もいっぱい。
        val (_, back) = connect(host.port, CompanionCredential.Ticket(assertNotNull(first.ticket)))
        until("入れ替わらない") { first.end != null && hostSide.remotes.size == CompanionHost.MAX_REMOTES }
        assertNull(back.end)
    }

    @Test
    fun 大きすぎる様子は送らず_つながりは残る() {
        val host = host()
        val (_, side) = connect(host.port, code(host))
        until("つながらない") { side.ticket != null }
        host.publish(CompanionStatus(live = true, scenes = listOf(CompanionStatus.Item("s", "あ".repeat(40_000)))))
        host.publish(CompanionStatus(live = true, sentKbps = 7))
        until("届かない") { side.statuses.any { it.sentKbps == 7 } }
        assertNull(side.end)
    }

    @Test
    fun 届かない相手は_切れたと伝える() {
        val port = ServerSocket(0).use { it.localPort }
        val (_, side) = connect(port, CompanionCredential.Code("ABCDEFGH"))
        until("終わらない") { side.end != null }
        assertEquals<CompanionEnd?>(CompanionEnd.Lost, side.end)
    }

    @Test
    fun 書き換えられた頼みは_通さない() {
        val sealed = CompanionCipher(ByteArray(32)).seal("x".encodeToByteArray())
        sealed[0] = (sealed[0].toInt() xor 1).toByte()
        assertNotNull(runCatching { CompanionCipher(ByteArray(32)).open(sealed) }.exceptionOrNull())
        // 同じものを2度送っても、2度目は番号が違うので通らない。
        val good = CompanionCipher(ByteArray(32)).seal("x".encodeToByteArray())
        val opening = CompanionCipher(ByteArray(32))
        opening.open(good)
        assertNotNull(runCatching { opening.open(good) }.exceptionOrNull())
    }

    @Test
    fun 打ち込まれた合言葉とアドレスを読む() {
        assertEquals("K7PMX4RT", CompanionClient.normalizeCode(" k7pm-x4rt "))
        assertNull(CompanionClient.normalizeCode("K7PMX4R"))
        assertNull(CompanionClient.normalizeCode("K7PMX4R0"))
        assertEquals("192.168.1.20" to 47_800, CompanionClient.parseAddress(" 192.168.1.20"))
        assertEquals("192.168.1.20" to 47_801, CompanionClient.parseAddress("192.168.1.20:47801"))
        for (wrong in listOf("", "example.com", "192.168.1.256", "192.168.1.20:0", "192.168.1.20:99999", "1.2.3")) assertNull(CompanionClient.parseAddress(wrong), wrong)
    }
}
