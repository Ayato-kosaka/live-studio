package app.livecaster.stream.rtmp

/** RTMP の命令とメタデータの書き方（AMF0）。使う型だけを扱う。 */
internal class AmfWriter(private val out: ByteSink) {
    /** Number・Boolean・String・Map・List・null を書く。 */
    fun value(value: Any?): AmfWriter {
        when (value) {
            null -> out.u8(NULL)
            is Number -> out.u8(NUMBER).f64(value.toDouble())
            is Boolean -> out.u8(BOOLEAN).u8(if (value) 1 else 0)
            is String -> string(value)
            is List<*> -> {
                out.u8(STRICT_ARRAY).u32(value.size.toLong())
                value.forEach(::value)
            }
            is Map<*, *> -> {
                out.u8(OBJECT)
                properties(value)
            }
            else -> throw IllegalArgumentException("AMF0 に無い型")
        }
        return this
    }

    /** 映像と音のメタデータだけは、受け手が連想配列を期待する。 */
    fun ecmaArray(value: Map<String, Any?>): AmfWriter {
        out.u8(ECMA_ARRAY).u32(value.size.toLong())
        properties(value)
        return this
    }

    private fun properties(value: Map<*, *>) {
        for ((key, item) in value) {
            val name = (key as String).encodeToByteArray()
            out.u16(name.size).bytes(name)
            value(item)
        }
        out.u16(0).u8(OBJECT_END)
    }

    private fun string(value: String) {
        val bytes = value.encodeToByteArray()
        if (bytes.size > 0xFFFF) out.u8(LONG_STRING).u32(bytes.size.toLong()) else out.u8(STRING).u16(bytes.size)
        out.bytes(bytes)
    }
}

/** 相手から届いた AMF0 を読む。届いたものは信用せず、長さと深さを確かめる。壊れていれば [AmfException]。 */
internal class AmfReader(private val data: ByteArray, private var at: Int = 0) {
    fun hasMore(): Boolean = at < data.size

    fun value(depth: Int = 0): Any? {
        if (depth > MAX_DEPTH) throw AmfException("amf-depth")
        return when (u8()) {
            NUMBER -> Double.fromBits((u32() shl 32) or u32())
            BOOLEAN -> u8() != 0
            STRING -> text(u16())
            LONG_STRING, XML -> text(length(u32()))
            OBJECT -> properties(depth)
            ECMA_ARRAY -> {
                u32()
                properties(depth)
            }
            STRICT_ARRAY -> List(length(u32())) { value(depth + 1) }
            DATE -> Double.fromBits((u32() shl 32) or u32()).also { u16() }
            NULL, UNDEFINED, UNSUPPORTED -> null
            else -> throw AmfException("amf-type")
        }
    }

    private fun properties(depth: Int): Map<String, Any?> {
        val result = LinkedHashMap<String, Any?>()
        while (true) {
            val name = text(u16())
            if (name.isEmpty() && at < data.size && data[at].toInt() == OBJECT_END) {
                at++
                return result
            }
            result[name] = value(depth + 1)
        }
    }

    private fun text(length: Int): String {
        need(length)
        return data.decodeToString(at, at + length).also { at += length }
    }

    /** 1つの値は少なくとも1バイト使うので、残りより多い数は嘘。大きな配列を作らされないように先に断る。 */
    private fun length(value: Long): Int {
        if (value > data.size - at) throw AmfException("amf-length")
        return value.toInt()
    }

    private fun u8(): Int {
        need(1)
        return data[at++].toInt() and 0xFF
    }

    private fun u16(): Int = (u8() shl 8) or u8()

    private fun u32(): Long = (u16().toLong() shl 16) or u16().toLong()

    private fun need(count: Int) {
        if (data.size - at < count) throw AmfException("amf-truncated")
    }

    private companion object {
        const val MAX_DEPTH = 16
    }
}

private const val NUMBER = 0x00
private const val BOOLEAN = 0x01
private const val STRING = 0x02
private const val OBJECT = 0x03
private const val NULL = 0x05
private const val UNDEFINED = 0x06
private const val ECMA_ARRAY = 0x08
private const val OBJECT_END = 0x09
private const val STRICT_ARRAY = 0x0A
private const val DATE = 0x0B
private const val LONG_STRING = 0x0C
private const val UNSUPPORTED = 0x0D
private const val XML = 0x0F
