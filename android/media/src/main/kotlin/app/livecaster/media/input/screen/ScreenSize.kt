package app.livecaster.media.input.screen

/** 取り込む大きさ。縦横比を保って、短い辺を [shortSide] 以下に縮める。広げはしない。符号化しやすいように偶数にそろえる。 */
internal fun captureSize(width: Int, height: Int, shortSide: Int): Pair<Int, Int> {
    val short = minOf(width, height).coerceAtLeast(1)
    val scale = minOf(1f, shortSide.toFloat() / short)
    fun even(value: Int) = (Math.round(value * scale) / 2 * 2).coerceAtLeast(2)
    return even(width) to even(height)
}
