package app.livecaster.stream.rtmp

import app.livecaster.stream.PublishFailure
import java.io.EOFException
import java.io.IOException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.security.cert.CertificateException
import javax.net.ssl.SSLException

/** 相手の言うことが RTMP の決まりに合わない。[what] はこちらで決めた短い語だけで、届いた中身を入れない。 */
internal open class ProtocolException(what: String) : IOException("RTMP の手順が合わない: $what")

/** 命令の中身だけが読めない。次のメッセージからはまた読める。 */
internal class AmfException(what: String) : ProtocolException(what)

/**
 * 接続の失敗。例外の文に載せるのは [failure] と [reason]（こちらで決めた語か、記号を除いた状態コード）だけ。
 * サーバーは説明の文に配信キーを入れて返すことがあるので、届いた文はどこにも残さない。
 */
internal class PublishException(
    val failure: PublishFailure,
    val reason: String,
    cause: Throwable? = null,
) : IOException("送信できない: $failure ($reason)", cause)

/** 起きた例外を、再接続の判断に使う3つに分ける。 */
internal fun Throwable.toPublishException(): PublishException {
    if (this is PublishException) return this
    val chain = generateSequence(this) { it.cause }.take(10).toList()
    val failure = when {
        chain.any { it is CertificateException } -> PublishFailure.TLS
        // 握手の途中で切れただけのものは SSLException に包まれて来るが、証明書のせいではない。
        chain.any { it is EOFException || it is SocketException || it is SocketTimeoutException } -> PublishFailure.NETWORK
        chain.any { it is SSLException } -> PublishFailure.TLS
        else -> PublishFailure.NETWORK
    }
    return PublishException(failure, this::class.java.simpleName, this)
}

/** 状態コード（例 `NetStream.Publish.BadName`）だけを残す。形が違うもの・配信キーを含むものは捨てる。 */
internal fun safeStatusCode(code: Any?, streamKey: String): String {
    val text = code as? String ?: return "no-code"
    val looksLikeCode = text.length <= 64 && text.all { it in 'a'..'z' || it in 'A'..'Z' || it == '.' }
    return if (looksLikeCode && streamKey !in text) text else "unreadable-code"
}
