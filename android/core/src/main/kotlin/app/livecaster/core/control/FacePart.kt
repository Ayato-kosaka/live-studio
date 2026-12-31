package app.livecaster.core.control

/** 顔の補正の組。熱いときは、上から順に消す（仕様4章）。映像も、画面の知らせも、この同じ判定を使う。 */
enum class FacePart { ACCESSORY, MAKEUP, SKIN, SHAPE }

fun QualityState.allows(part: FacePart): Boolean {
    val kept = when {
        thermalLevel == ThermalLevel.CRITICAL -> 0
        beauty == BeautyCap.OFF -> 1
        beauty == BeautyCap.LIGHT -> 2
        else -> FacePart.entries.size
    }
    return part.ordinal >= FacePart.entries.size - kept
}

/** この段で、熱のために許しているコマ数。 */
val ThermalLevel.maxFps: Int get() = ThermalStep.firstOf(this).fps
