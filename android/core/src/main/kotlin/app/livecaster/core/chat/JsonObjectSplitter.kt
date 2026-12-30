package app.livecaster.core.chat

import java.io.ByteArrayOutputStream

/**
 * 少しずつ届くバイト列から、いちばん外側の JSON オブジェクトを1つずつ切り出す。
 *
 * streamList の応答は、Google の REST の決まり（gRPC の連続の応答）では1つの配列 `[{…},{…}]` を少しずつ送る形だが、
 * 公式文書は配列かどうかを書いていない。配列でも、オブジェクトが続くだけでも、改行区切りでも読めるようにしておく。
 */
internal class JsonObjectSplitter(private val maxObjectBytes: Int = 16 * 1024 * 1024) {
    private val current = ByteArrayOutputStream()
    private var depth = 0
    private var inString = false
    private var escaped = false

    /** オブジェクトの途中か。ここで終わったら、応答が途中で切れている。 */
    val isMidObject: Boolean get() = depth > 0

    /** [chunk] で完成したオブジェクトを順に返す。JSON の並びとして読めなければ [MalformedStreamException]。 */
    fun feed(chunk: ByteArray): List<String> {
        val done = ArrayList<String>(1)
        var start = 0
        for (i in chunk.indices) {
            val c = chunk[i].toInt().toChar()
            if (depth == 0) {
                when (c) {
                    '{' -> {
                        depth = 1
                        start = i
                    }
                    '[', ']', ',', ' ', '\n', '\r', '\t' -> Unit
                    else -> throw MalformedStreamException()
                }
                continue
            }
            // UTF-8 の2バイト目以降は必ず負の値なので、下の記号と取り違えない。
            when {
                escaped -> escaped = false
                inString -> if (c == '\\') escaped = true else if (c == '"') inString = false
                c == '"' -> inString = true
                c == '{' -> depth++
                c == '}' -> if (--depth == 0) {
                    current.write(chunk, start, i + 1 - start)
                    done += current.toString(Charsets.UTF_8.name())
                    current.reset()
                }
            }
        }
        if (depth > 0) current.write(chunk, start, chunk.size - start)
        if (current.size() > maxObjectBytes) throw MalformedStreamException()
        return done
    }
}

internal class MalformedStreamException : Exception("JSON の並びではない")
