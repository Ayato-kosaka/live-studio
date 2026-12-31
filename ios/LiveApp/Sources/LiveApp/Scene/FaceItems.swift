import LiveCore
import LiveMediaCore

/// 顔と色の列の、まとまり。並びは、よく直す順。
public enum FaceGroup: String, CaseIterable, Sendable {
    case look = "組み合わせ"
    case whole = "顔全体"
    case contour = "輪郭"
    case eye = "目"
    case nose = "鼻"
    case mouth = "口"
    case skin = "肌"
    case makeup = "メイク"
    case accessory = "飾り"
    case color = "色"

    /// 1つを選ぶ組か（選ばないこともできる）。
    public var isChoice: Bool { [.look, .makeup, .accessory, .color].contains(self) }

    /// その組の選んだ物を外す。
    public func cleared(_ effects: EffectSettings) -> EffectSettings {
        switch self {
        case .look: EffectSettings()
        case .makeup: effects.choosing(makeup: nil)
        case .accessory: effects.choosing(accessory: nil)
        case .color: effects.choosing(filter: nil)
        default: effects
        }
    }
}

/// 列の1枚の目盛り。`initial` は、戻すを押したときの値。
public struct FaceDial: Sendable {
    public let range: ClosedRange<Float>
    public let initial: Float
    let get: @Sendable (EffectSettings) -> Float
    let set: @Sendable (EffectSettings, Float) -> EffectSettings

    /// 真ん中が 0 のもの。
    public var isBoth: Bool { range.lowerBound < 0 }

    public func value(_ effects: EffectSettings) -> Float { get(effects) }

    /// 0 の近くでは 0 に吸い付け、「切ったつもりで切れていない」を防ぐ。
    public func setting(_ value: Float, in effects: EffectSettings) -> EffectSettings { set(effects, abs(value) < 0.025 ? 0 : value) }

    /// 両側へ動く物は、右へ動かしたことが分かるように + を付ける。
    public func text(_ value: Float) -> String { isBoth ? signedText(value) : "\(Int((value * 100).rounded()))" }
}

/// 列の1枚。部位なら目盛りだけ、選ぶ物なら `choose` もある。
public struct FaceItem: Identifiable, Sendable {
    public let group: FaceGroup
    public let label: String
    /// 見本の絵の名前（`Resources/Art`）。
    public let picture: String
    public let dial: FaceDial?
    let choose: (@Sendable (EffectSettings) -> EffectSettings)?
    let marked: @Sendable (EffectSettings) -> Bool

    public var id: String { "\(group.rawValue)/\(label)" }
    public var isChoice: Bool { choose != nil }

    public func isOn(_ effects: EffectSettings) -> Bool { marked(effects) }

    public func choosing(_ effects: EffectSettings) -> EffectSettings { choose?(effects) ?? effects }

    /// いま目盛りを動かしてよいか。メイクの部位は、メイクを選んでから。
    public func isAdjustable(_ effects: EffectSettings) -> Bool {
        dial != nil && (!isChoice || isOn(effects)) && (group != .makeup || effects.makeup.look != nil)
    }

    fileprivate init(
        _ group: FaceGroup, _ label: String, _ picture: String, _ dial: FaceDial?,
        choose: (@Sendable (EffectSettings) -> EffectSettings)? = nil, isOn: @escaping @Sendable (EffectSettings) -> Bool
    ) {
        (self.group, self.label, self.picture, self.dial, self.choose) = (group, label, picture, dial, choose)
        marked = isOn
    }

    /// 部位の1枚。`base` は、動かしていないときの値。
    fileprivate init(_ part: EffectDial, _ place: Place, base: Float = 0) {
        self.init(
            place.group, place.label ?? part.label, place.picture,
            FaceDial(range: part.range, initial: base, get: { part.value($0) }, set: { part.changing($0, to: $1) }), isOn: { part.value($0) != base }
        )
    }

    fileprivate struct Place {
        let group: FaceGroup
        let picture: String
        var label: String?

        init(_ group: FaceGroup, _ picture: String, _ label: String? = nil) { (self.group, self.picture, self.label) = (group, picture, label) }
    }
}

/// 列に並べる全部。`own` は、手で直した顔。組み合わせを試したあとで、ここから戻れる。
///
/// 部位は `EffectDial` から作るので、つまみを足し引きすると、ここも変わる。`places` に書いていないつまみは、近い組の終わりに並ぶ。
public func faceItems(presets: [EffectPreset], own: EffectSettings?) -> [FaceItem] {
    var items = presets.map { preset in
        var base = preset.effects
        base.preset = preset.name
        let look = base
        return FaceItem(
            .look, preset.name, lookPicture(preset.name),
            FaceDial(range: 0...1, initial: lookAsMade, get: { look.strength(in: $0) }, set: { look.strengthened($1) }),
            choose: { _ in look }, isOn: { $0.preset == look.preset }
        )
    }
    if let own { items.append(FaceItem(.look, "手で直した顔", noPicture, nil, choose: { _ in own }, isOn: { $0 == own })) }

    let parts = EffectDial.shape.map { FaceItem($0, places[$0.label] ?? .init(.contour, noPicture)) }
        + EffectDial.skin.map { FaceItem($0, places[$0.label] ?? .init(.skin, noPicture)) }
    for group in FaceGroup.allCases {
        let inOrder = parts.filter { $0.group == group }.sorted { order($0) < order($1) }
        items += inOrder
    }

    items += EffectCatalog.makeup.map { look in
        FaceItem(
            .makeup, look.label, "face_m_\(look.id)", FaceDial(range: 0...1, initial: chosenAmount, get: { $0.makeup.amount }) {
                var next = $0
                next.makeup.amount = $1
                next.preset = nil
                return next
            },
            choose: {
                var next = $0.choosing(makeup: look.id)
                if $0.makeup.look == nil { next.makeup.amount = chosenAmount }
                return next
            }, isOn: { $0.makeup.look == look.id }
        )
    }
    // はじめの「全体」は、選んだメイクの目盛りと同じ物。
    items += EffectDial.makeup.dropFirst().map { part in
        let item = FaceItem(part, places[part.label] ?? .init(.makeup, noPicture), base: 1)
        return FaceItem(.makeup, item.label, item.picture, item.dial, isOn: { $0.makeup.look != nil && item.isOn($0) })
    }
    items += EffectCatalog.accessories.map { choice in
        FaceItem(.accessory, choice.label, "face_x_\(choice.id)", nil, choose: { $0.choosing(accessory: choice.id) }, isOn: { $0.accessory == choice.id })
    }
    items += EffectCatalog.filters.map { filter in
        let amount = EffectDial.filter[0]
        return FaceItem(
            .color, filter.label, "face_c_\(filter.id)",
            FaceDial(range: 0...1, initial: chosenAmount, get: { amount.value($0) }, set: { amount.changing($0, to: $1) }),
            choose: {
                let next = $0.choosing(filter: filter.id)
                return $0.filter == nil ? amount.changing(next, to: chosenAmount) : next
            }, isOn: { $0.filter?.id == filter.id }
        )
    }
    items += EffectDial.color.map { FaceItem($0, places[$0.label] ?? .init(.color, "face_c_none")) }
    return items
}

private let noPicture = "face_none"

/// メイクと色の、選んだときの濃さ。はっきり分かり、作り物に見えない所。
private let chosenAmount: Float = 0.6

/// 組み合わせの強さで、作ったときのままの所。上げる余地を残す。
public let lookAsMade: Float = 0.65

/// つまみごとの、組・見本の絵・列での名前。並びもこの順。Android の `FaceItems.kt` と同じ。
private let placed: [(String, FaceItem.Place)] = [
    ("小顔", .init(.whole, "face_i_slim")), ("立体感", .init(.whole, "face_i_contour")), ("肌の明るさ", .init(.whole, "face_i_bright", "明るさ")),
    ("血色", .init(.whole, "face_i_tone")),
    ("えら", .init(.contour, "face_i_jaw")), ("頬骨", .init(.contour, "face_i_cheek", "ほお骨")), ("あご先", .init(.contour, "face_i_chin")),
    ("額", .init(.contour, "face_i_forehead")),
    ("目の大きさ", .init(.eye, "face_i_eyesize")), ("目の間隔", .init(.eye, "face_i_eyedist")), ("目尻", .init(.eye, "face_i_eyetilt")),
    ("くま", .init(.eye, "face_i_dark")), ("瞳", .init(.eye, "face_i_eyes", "瞳の光")),
    ("小鼻", .init(.nose, "face_i_wing")), ("鼻筋", .init(.nose, "face_i_bridge")),
    ("口角", .init(.mouth, "face_i_corner")), ("口の大きさ", .init(.mouth, "face_i_msize")), ("歯", .init(.mouth, "face_i_teeth", "歯の白さ")),
    ("なめらかさ", .init(.skin, "face_i_smooth", "なめらか")), ("つや", .init(.skin, "face_i_gloss")), ("ほうれい線", .init(.skin, "face_i_line")),
    ("唇", .init(.makeup, "face_i_msize")), ("チーク", .init(.makeup, "face_i_tone")), ("まゆ", .init(.makeup, "face_i_forehead")),
    ("まぶた", .init(.makeup, "face_i_eyetilt")), ("アイライン", .init(.makeup, "face_i_eyesize")),
    ("明るさ", .init(.color, "face_c_t_bright", "映像の明るさ")), ("くっきり", .init(.color, "face_c_t_contrast")),
    ("鮮やかさ", .init(.color, "face_c_t_vivid")), ("あたたかさ", .init(.color, "face_c_t_warm")),
]
private let places = Dictionary(uniqueKeysWithValues: placed)

private func order(_ item: FaceItem) -> Int { placed.firstIndex { $0.1.group == item.group && ($0.1.label ?? $0.0) == item.label } ?? placed.count }

/// 組み合わせは離れた所からも届くので、知らない名前には素顔の絵を使う。
private func lookPicture(_ name: String) -> String { EffectPresets.all.first { $0.label == name }.map { "face_p_\($0.id)" } ?? noPicture }

extension EffectSettings {
    /// 組み合わせを、強さ `strength`（0〜1）にした設定。形も色も同じ割合で動かし、似合い方を保つ。
    func strengthened(_ strength: Float) -> EffectSettings {
        // 作ったままより先は、上げすぎて崩れないように、ゆるく上げる。
        let by = strength <= lookAsMade ? strength / lookAsMade : 1 + (strength - lookAsMade) / (1 - lookAsMade) * 0.4
        guard by != 1 else { return self }
        // はみ出した値は、`Amount` が端に収める。
        var next = self
        next.smoothing *= by
        next.brightness *= by
        next.contrast *= by
        next.saturation *= by
        next.warmth *= by
        for path in FaceShape.dials { next.shape[keyPath: path] *= by }
        for path in SkinCare.dials { next.skin[keyPath: path] *= by }
        next.makeup.amount *= by
        next.filter?.amount *= by
        return next
    }

    /// `effects` が、この組み合わせのどの強さか。強さは保存していないので、同じになる所を探す。
    func strength(in effects: EffectSettings) -> Float {
        if effects == self { return lookAsMade }
        return (0...100).lazy.map { Float($0) / 100 }.first { strengthened($0) == effects } ?? lookAsMade
    }
}
