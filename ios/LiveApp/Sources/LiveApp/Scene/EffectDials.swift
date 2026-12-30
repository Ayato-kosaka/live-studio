import LiveCore

/// 補正のつまみ1つ（F-05）。
public struct EffectDial: Identifiable, Sendable {
    public let label: String
    public let range: ClosedRange<Float>
    private let get: @Sendable (EffectSettings) -> Float
    private let set: @Sendable (inout EffectSettings, Float) -> Void

    public var id: String { label }

    /// 選んだつまみを動かす。手で変えたら、組み合わせの名前は外す。
    public func changing(_ effects: EffectSettings, to value: Float) -> EffectSettings {
        var next = effects
        set(&next, value)
        next.preset = nil
        return next
    }

    public func value(_ effects: EffectSettings) -> Float { get(effects) }

    private init(_ label: String, _ range: ClosedRange<Float>, _ path: WritableKeyPath<EffectSettings, Float> & Sendable) {
        (self.label, self.range) = (label, range)
        get = { $0[keyPath: path] }
        set = { $0[keyPath: path] = $1 }
    }

    private init(filter label: String) {
        (self.label, range) = (label, 0...1)
        get = { $0.filter?.amount ?? 0 }
        set = { $0.filter?.amount = $1 }
    }

    private static func one(_ label: String, _ path: WritableKeyPath<EffectSettings, Float> & Sendable) -> EffectDial { .init(label, 0...1, path) }
    /// 真ん中が 0 のもの。
    private static func both(_ label: String, _ path: WritableKeyPath<EffectSettings, Float> & Sendable) -> EffectDial { .init(label, -1...1, path) }
    private static func boosted(_ label: String, _ path: WritableKeyPath<EffectSettings, Float> & Sendable) -> EffectDial { .init(label, 0...1.5, path) }

    // 名前と並びは Android の `EffectsPanel` と同じ。
    public static let shape = [
        one("小顔", \.shape.slim), one("目の大きさ", \.shape.eyeSize), one("えら", \.shape.jaw), both("あご先", \.shape.chin),
        one("頬骨", \.shape.cheekbone), both("額", \.shape.forehead), both("目の間隔", \.shape.eyeDistance), both("目尻", \.shape.eyeTilt),
        one("鼻筋", \.shape.noseBridge), one("小鼻", \.shape.noseWing), both("口の大きさ", \.shape.mouthSize), one("口角", \.shape.mouthCorner),
    ]
    public static let skin = [
        one("なめらかさ", \.smoothing), both("肌の明るさ", \.skin.brightness), both("血色", \.skin.tone), one("つや", \.skin.gloss),
        one("くま", \.skin.darkCircle), one("ほうれい線", \.skin.smileLine), one("歯", \.skin.teeth), one("瞳", \.skin.eyes), one("立体感", \.skin.contour),
    ]
    public static let makeup = [
        one("全体", \.makeup.amount), boosted("唇", \.makeup.lip), boosted("チーク", \.makeup.cheek), boosted("まゆ", \.makeup.brow),
        boosted("まぶた", \.makeup.shadow), boosted("アイライン", \.makeup.liner),
    ]
    public static let filter = [EffectDial(filter: "濃さ")]
    public static let color = [
        both("明るさ", \.brightness), both("くっきり", \.contrast), both("鮮やかさ", \.saturation), both("あたたかさ", \.warmth),
    ]
}

extension EffectSettings {
    /// メイクを選ぶ。部位ごとの濃さは残す。nil で全部やめる。
    public func choosing(makeup id: String?) -> EffectSettings {
        changing { if id == nil { $0.makeup = Makeup() } else { $0.makeup.look = id } }
    }

    /// フィルターを選ぶ。濃さは前のものを引き継ぐ。
    public func choosing(filter id: String?) -> EffectSettings {
        changing { effects in effects.filter = id.map { FilterChoice($0, amount: effects.filter?.amount ?? FilterChoice($0).amount) } }
    }

    public func choosing(accessory id: String?) -> EffectSettings { changing { $0.accessory = id } }

    private func changing(_ change: (inout EffectSettings) -> Void) -> EffectSettings {
        var next = self
        change(&next)
        next.preset = nil
        return next
    }
}
