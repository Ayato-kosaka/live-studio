package app.livecaster.core.youtube

import java.io.ByteArrayOutputStream
import java.io.IOException

enum class HttpMethod { GET, POST, PUT, DELETE }

class HttpRequest(
    val method: HttpMethod,
    val url: String,
    val headers: Map<String, String> = emptyMap(),
    /** [HttpMethod.POST]・[HttpMethod.PUT] の本文。null なら空の本文を送る。 */
    val body: String? = null,
    /** 文字でない本文（絵など）。あれば [body] の代わりに送る。 */
    val bytes: ByteArray? = null,
    val contentType: String = "application/json; charset=utf-8",
    /** 応答の次の1片が届くまで待つ上限。 */
    val readTimeoutMs: Long = 15_000,
    /** 接続から読み終わりまでの上限。 */
    val totalTimeoutMs: Long = 30_000,
) {
    /** 認可・本文・問い合わせの中身は出さない。 */
    override fun toString(): String = "$method ${url.substringBefore('?')}"
}

interface HttpResponse {
    val status: Int

    fun header(name: String): String?

    /** 届いた分だけを返す。溜まるのを待たない。終わりなら null。途中で切れたら [IOException]。 */
    suspend fun read(): ByteArray?
}

/**
 * HTTP の口。YouTube と Google への通信は、全部ここを通る。試験や、別の部品に替えるときに差し替える。
 *
 * 実装が守ること:
 * - 失敗は [IOException] で投げる。4xx・5xx は失敗ではなく、[HttpResponse.status] で渡す
 * - 呼んだコルーチンが取り消されたら、待っている最中でも接続を閉じて速やかに戻る
 * - 本文のある要求を、黙って送り直さない（配信枠やコメントが二重にできるため）
 * - リダイレクトを追わない（API は使わない。追うと、公衆 Wi-Fi のログイン画面を応答と取り違える）
 * - URL・見出し・本文をログに書かない
 */
interface HttpTransport {
    /** [handle] は呼んだ側と同じコルーチンの文脈で動く。戻った時点で接続は片づいている。 */
    suspend fun <T> execute(request: HttpRequest, handle: suspend (HttpResponse) -> T): T
}

/** 応答を最後まで読んで文字にする。[maxBytes] を超えたら、読むのをやめて [IOException]。 */
suspend fun HttpResponse.bodyText(maxBytes: Int = 16 * 1024 * 1024): String {
    val out = ByteArrayOutputStream()
    while (true) {
        val chunk = read() ?: break
        if (out.size() + chunk.size > maxBytes) throw IOException("応答が大きすぎる")
        out.write(chunk)
    }
    return out.toString(Charsets.UTF_8.name())
}
