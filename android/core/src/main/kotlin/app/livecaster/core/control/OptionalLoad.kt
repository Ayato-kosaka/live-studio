package app.livecaster.core.control

/**
 * 無くても配信が続く処理と、熱がどの段に上がったら止めるか（仕様4章）。
 *
 * 止めるのは処理だけで、置いた場所や設定は消さない。段が [stopsAt] より下がったら、自分で元に戻す。
 * 外部カメラ・画面の配信は、それが配信の中身そのものなので、ここには入れない（コマ数と解像度で落とす）。
 */
enum class OptionalLoad(val stopsAt: ThermalLevel) {
    /** GIF・文字の動き・感情の効果。止めているあいだは、動かない1枚を出す（効果は出さない）。 */
    MOTION(ThermalLevel.HOT),
    CAPTIONS(ThermalLevel.HOT),

    /** コメントに付いてくる絵（ギフト）を取りに行くこと。止めているあいだは、名前と印だけを出す。 */
    COMMENT_IMAGES(ThermalLevel.HOT),

    /** 小窓のもう1台のカメラ。止めているあいだは、最後のコマを写真として出す。 */
    SECOND_CAMERA(ThermalLevel.HOT),

    /** 動画の再生。止めているあいだは、最後の1枚を出す。 */
    PLAYLIST(ThermalLevel.CRITICAL),
    NOISE_REDUCTION(ThermalLevel.CRITICAL),
}

fun ThermalLevel.allows(load: OptionalLoad): Boolean = this < load.stopsAt
