/// 選べるもの1つ。`id` は保存に使い、`label` は画面に出す。`tint` は見分けるための色（0xRRGGBB）。
public struct EffectChoice: Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var tint: Int?
}

/// メイク・フィルター・飾りの一覧。中身と作り方は `docs/beauty.md`。
public enum EffectCatalog {
    public static let makeup = MakeupLooks.all.map { EffectChoice(id: $0.id, label: $0.label, tint: $0.lip) }

    /// 見本の色は、同じ灰みの桃色にそのフィルターを掛けたもの。
    public static let filters = ColorFilters.all.map { filter in
        let c = filter.apply(SIMD3(0.72, 0.56, 0.50)) * 255
        return EffectChoice(id: filter.id, label: filter.label, tint: Int(c.x) << 16 | Int(c.y) << 8 | Int(c.z))
    }

    public static let accessories = Accessories.all.map { EffectChoice(id: $0.id, label: $0.label) }
}
