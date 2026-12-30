package app.livecaster.media

import app.livecaster.media.face.Accessories
import app.livecaster.media.face.ColorFilters
import app.livecaster.media.face.MakeupLooks

/** 選べるもの1つ。[id] は保存に使い、[label] は画面に出す。[tint] は見分けるための色（0xRRGGBB）。 */
data class EffectChoice(val id: String, val label: String, val tint: Int? = null)

/** メイク・フィルター・飾りの一覧。中身と作り方は `docs/beauty.md`。 */
object EffectCatalog {
    val makeup: List<EffectChoice> = MakeupLooks.all.map { EffectChoice(it.id, it.label, it.lip) }

    /** 見本の色は、同じ灰みの桃色にそのフィルターを掛けたもの。 */
    val filters: List<EffectChoice> = ColorFilters.all.map { filter ->
        val c = filter.apply(0.72f, 0.56f, 0.50f).map { (it * 255).toInt().coerceIn(0, 255) }
        EffectChoice(filter.id, filter.label, (c[0] shl 16) or (c[1] shl 8) or c[2])
    }
    val accessories: List<EffectChoice> = Accessories.all.map { EffectChoice(it.id, it.label) }
}
