package app.livecaster.stream.rtmp

/** 使い回す書き込み先。1コマごとに配列を作り直さないために使う。数は大きい桁から書く。 */
internal class ByteSink(initialCapacity: Int = 256) {
    var array = ByteArray(initialCapacity)
        private set
    var size = 0
        private set

    fun clear() {
        size = 0
    }

    fun u8(value: Int): ByteSink {
        ensure(1)
        array[size++] = value.toByte()
        return this
    }

    fun u16(value: Int): ByteSink = u8(value ushr 8).u8(value)

    fun u24(value: Int): ByteSink = u8(value ushr 16).u8(value ushr 8).u8(value)

    fun u32(value: Long): ByteSink = u16((value ushr 16).toInt()).u16(value.toInt())

    fun u32LittleEndian(value: Long): ByteSink =
        u8(value.toInt()).u8((value ushr 8).toInt()).u8((value ushr 16).toInt()).u8((value ushr 24).toInt())

    fun f64(value: Double): ByteSink {
        val bits = value.toRawBits()
        return u32(bits ushr 32).u32(bits and 0xFFFF_FFFFL)
    }

    fun bytes(source: ByteArray, from: Int = 0, to: Int = source.size): ByteSink {
        ensure(to - from)
        source.copyInto(array, size, from, to)
        size += to - from
        return this
    }

    fun toByteArray(): ByteArray = array.copyOf(size)

    private fun ensure(more: Int) {
        if (size + more > array.size) array = array.copyOf(maxOf(array.size * 2, size + more))
    }
}
