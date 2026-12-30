package app.livecaster.fakeyt.load

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.testdata.TestData
import app.livecaster.fakeyt.ChatLoad
import app.livecaster.fakeyt.FakeOptions
import app.livecaster.fakeyt.LocalFakeYouTube
import java.io.File

/**
 * 負荷を出す側。測る側のメモリと CPU に混ざらないように、別のプロセスで動かす。
 *
 * 標準出力に「接続先・liveChatId・API キー」を1行で書き、標準入力で開始の時刻（壁時計のミリ秒）を受け取る。
 * コメントは、決めた投稿時刻が来てから出す。出す側が遅れても投稿時刻は動かさないので、遅れは測る側の数字に全部出る。
 */
object LoadServer {
    private const val SLICE_MS = 20L

    /** 本物の ID はもっと長い。重複を覚えるメモリを小さく見積もらないように、長さをそろえる。 */
    private const val ID_LENGTH = 80

    fun id(n: Long): String = "load-$n-".padEnd(ID_LENGTH, 'x')

    fun number(id: String): Int = id.substringAfter("load-").substringBefore('-').toInt()

    @JvmStatic
    fun main(args: Array<String>) {
        val load = TestData.strictJson.decodeFromString(ChatLoad.serializer(), File(args[0]).readText())
        val options = FakeOptions(streamSeconds = load.reopenEverySeconds, redeliverOnReopen = load.redeliverOnReopen)
        LocalFakeYouTube(options).use { fake ->
            fake.start()
            val chat = fake.addLiveBroadcast("loadtest000", "負荷試験")
            println("${fake.baseUrl} $chat ${fake.validApiKey}")
            generate(fake, chat, load, readln().toLong())
            println("done ${fake.unitsUsed}")
            // 測る側が読み終えて閉じるまで、答え続ける。
            readlnOrNull()
        }
    }

    private fun generate(fake: LocalFakeYouTube, chat: String, load: ChatLoad, startMs: Long) {
        for (second in load.seconds(startMs)) {
            var at = 0
            while (at < second.size) {
                val now = System.currentTimeMillis()
                var end = at
                while (end < second.size && second[end].publishedAtMs <= now) end++
                if (end > at) fake.post(chat, second.subList(at, end).map(::lengthenId))
                at = end
                if (at < second.size) Thread.sleep(SLICE_MS)
            }
        }
    }

    private fun lengthenId(event: ChatEvent): ChatEvent {
        val id = id(event.id.removePrefix("load-").toLong())
        return when (event) {
            is ChatEvent.Text -> event.copy(id = id)
            is ChatEvent.SuperChat -> event.copy(id = id)
            else -> error("負荷の形に無い種類")
        }
    }
}
