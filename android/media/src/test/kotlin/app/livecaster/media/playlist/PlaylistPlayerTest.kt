package app.livecaster.media.playlist

import android.view.Surface
import app.livecaster.media.audio.PcmRing
import app.livecaster.media.gl.SourceShape
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** 順番・飛ばし・止め・続きからだけを見る。復号そのものは androidTest で見る。 */
@RunWith(RobolectricTestRunner::class)
class PlaylistPlayerTest {
    /** 名前の頭で種類を決める。動画と曲は [lengthMs] で終わる。 */
    private class FakeItems(private val lengthMs: Long = 30) : ItemPlayer {
        val played = CopyOnWriteArrayList<Pair<String, Long>>()

        override fun kindOf(file: File) = when (file.name.first()) {
            'v', 'x' -> MediaKind.VIDEO
            's' -> MediaKind.SOUND
            'i' -> MediaKind.STILL
            else -> null
        }

        override fun play(
            file: File, kind: MediaKind, fromMs: Long, surface: Surface?, ring: PcmRing, events: ItemPlayer.Events, stop: () -> Boolean,
        ): Long? {
            if (file.name.startsWith("x")) throw IOException("壊れている")
            played += file.name to fromMs
            if (kind == MediaKind.VIDEO) {
                events.onShape(SourceShape(16, 9, followsDevice = false))
                events.onShown()
            }
            var at = fromMs
            while (at < lengthMs) {
                if (stop()) return at
                Thread.sleep(5)
                at += 5
            }
            return null
        }
    }

    private val players = ArrayList<PlaylistPlayer>()

    private fun start(items: FakeItems, vararg ids: String, loop: Boolean = false, stillMs: Long = 20) =
        PlaylistPlayer({ if (it.startsWith("none")) null else File(it) }, ids.toList(), stillMs, loop, 1f, items).also {
            players += it
            it.start(null) {}
        }

    @After
    fun closeAll() = players.forEach { it.close {} }

    private fun until(what: String, condition: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (!condition()) {
            check(System.nanoTime() < end) { "$what にならない" }
            Thread.sleep(2)
        }
    }

    @Test
    fun 順に流し_読めないものは飛ばし_くり返さないなら最後に消える() {
        val items = FakeItems()
        val player = start(items, "v1", "x2", "none3", "?4", "i5", "s6")
        until("最後まで") { items.played.size == 2 && player.now == PlaylistPlayer.Now.Nothing }
        assertEquals(listOf("v1" to 0L, "s6" to 0L), items.played.toList())
    }

    @Test
    fun くり返すなら頭に戻る() {
        val items = FakeItems()
        start(items, "v1", "x2", "s3", loop = true)
        until("2周") { items.played.size >= 4 }
        assertEquals(listOf("v1", "s3", "v1", "s3"), items.played.take(4).map { it.first })
    }

    @Test
    fun 全部読めなければ空回りせずにやめる() {
        val player = start(FakeItems(), "x1", "none2", loop = true)
        val closed = CountDownLatch(1)
        until("終わり") { Thread.getAllStackTraces().keys.none { it.name == "playlist" } }
        player.close { closed.countDown() }
        assertTrue(closed.await(5, TimeUnit.SECONDS))
    }

    @Test
    fun 止めているあいだは最後の絵のまま_戻すと続きから流す() {
        val items = FakeItems(lengthMs = 60_000)
        val player = start(items, "v1")
        until("動画") { player.now == PlaylistPlayer.Now.Video }
        Thread.sleep(30)
        player.paused = true
        Thread.sleep(50)
        assertEquals(PlaylistPlayer.Now.Video, player.now)
        assertEquals(1, items.played.size)
        player.paused = false
        until("続き") { items.played.size == 2 }
        assertTrue(items.played[1].second > 0, "続きから: ${items.played}")
    }

    @Test
    fun 閉じるとスレッドが終わってから知らせる() {
        val player = start(FakeItems(lengthMs = 60_000), "i1", stillMs = 60_000)
        until("画像") { player.now is PlaylistPlayer.Now.Still }
        val closed = CountDownLatch(1)
        player.close { closed.countDown() }
        assertTrue(closed.await(5, TimeUnit.SECONDS))
        assertEquals(PlaylistPlayer.Now.Nothing, player.now)
    }
}
