package app.livecaster.media.audio

/** 音の決まり。混ぜるときも符号化も、この形にそろえてから行う。 */
internal object AudioSpec {
    const val SAMPLE_RATE = 48_000
    const val CHANNELS = 2

    /** AAC の1フレームと同じ長さ（約21ミリ秒）で区切る。 */
    const val BLOCK = 1_024
    const val BLOCK_NS = BLOCK * 1_000_000_000L / SAMPLE_RATE
}
