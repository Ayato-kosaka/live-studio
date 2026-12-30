/// 顔の形（F-05）。0 で何も変えない。
/// 値の意味と、どれだけ動くかは `docs/beauty.md`。Android と同じ名前・同じ範囲。
public struct FaceShape: Codable, Hashable, Sendable {
    /// 小顔。輪郭の全体を内へ寄せる。
    @Amount<OneWay> public var slim: Float = 0
    /// あご先。正で短く、負で長く。
    @Amount<BothWays> public var chin: Float = 0
    @Amount<OneWay> public var jaw: Float = 0
    @Amount<OneWay> public var cheekbone: Float = 0
    /// 額。正で狭く、負で広く。
    @Amount<BothWays> public var forehead: Float = 0
    /// 目の大きさ。
    @Amount<OneWay> public var eyeSize: Float = 0
    /// 目の間隔。正で広く、負で狭く。
    @Amount<BothWays> public var eyeDistance: Float = 0
    /// 目尻。正で上げ、負で下げる。
    @Amount<BothWays> public var eyeTilt: Float = 0
    /// 鼻筋。細くして、まっすぐな光を通す。
    @Amount<OneWay> public var noseBridge: Float = 0
    /// 小鼻。
    @Amount<OneWay> public var noseWing: Float = 0
    /// 口の大きさ。正で大きく、負で小さく。
    @Amount<BothWays> public var mouthSize: Float = 0
    /// 口角。
    @Amount<OneWay> public var mouthCorner: Float = 0

    public init() {}

    public init(_ change: (inout FaceShape) -> Void) { change(&self) }

    public var isNeutral: Bool { self == FaceShape() }

    public static let dials: [WritableKeyPath<FaceShape, Float> & Sendable] = [
        \.slim, \.chin, \.jaw, \.cheekbone, \.forehead, \.eyeSize, \.eyeDistance, \.eyeTilt, \.noseBridge, \.noseWing, \.mouthSize, \.mouthCorner,
    ]
}

/// 肌と顔の光。なめらかさは `EffectSettings.smoothing`。
public struct SkinCare: Codable, Hashable, Sendable {
    /// 肌の明るさ。負で落ち着かせる。
    @Amount<BothWays> public var brightness: Float = 0
    /// 血色。正で桃色、負で小麦色へ。
    @Amount<BothWays> public var tone: Float = 0
    @Amount<OneWay> public var gloss: Float = 0
    /// 目の下のくま。
    @Amount<OneWay> public var darkCircle: Float = 0
    /// ほうれい線。
    @Amount<OneWay> public var smileLine: Float = 0
    @Amount<OneWay> public var teeth: Float = 0
    /// 白目と、瞳のくっきり。
    @Amount<OneWay> public var eyes: Float = 0
    /// 立体感。頬の下とあごに影、鼻と額に光。
    @Amount<OneWay> public var contour: Float = 0

    public init() {}

    public init(_ change: (inout SkinCare) -> Void) { change(&self) }

    public var isNeutral: Bool { self == SkinCare() }

    public static let dials: [WritableKeyPath<SkinCare, Float> & Sendable] = [
        \.brightness, \.tone, \.gloss, \.darkCircle, \.smileLine, \.teeth, \.eyes, \.contour,
    ]
}

/// メイク。`look` は組み合わせの ID（一覧は LiveMedia の `MakeupLooks`）。各部位は、その組み合わせの濃さに対する倍率。
public struct Makeup: Codable, Hashable, Sendable {
    public var look: String?
    /// 全体の濃さ。
    @Amount<OneWay> public var amount: Float = 0.7
    @Amount<Boosted> public var lip: Float = 1
    @Amount<Boosted> public var cheek: Float = 1
    @Amount<Boosted> public var brow: Float = 1
    @Amount<Boosted> public var shadow: Float = 1
    @Amount<Boosted> public var liner: Float = 1

    public init(_ look: String? = nil, amount: Float = 0.7) {
        self.look = look
        self.amount = amount
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        look = try c.decodeIfPresent(String.self, forKey: .look)
        if let read = try c.decodeIfPresent(Amount<OneWay>.self, forKey: .amount) { _amount = read }
        if let read = try c.decodeIfPresent(Amount<Boosted>.self, forKey: .lip) { _lip = read }
        if let read = try c.decodeIfPresent(Amount<Boosted>.self, forKey: .cheek) { _cheek = read }
        if let read = try c.decodeIfPresent(Amount<Boosted>.self, forKey: .brow) { _brow = read }
        if let read = try c.decodeIfPresent(Amount<Boosted>.self, forKey: .shadow) { _shadow = read }
        if let read = try c.decodeIfPresent(Amount<Boosted>.self, forKey: .liner) { _liner = read }
    }

    public var isNeutral: Bool { look == nil || amount == 0 }
}

/// 色のフィルター（3D LUT）。`id` の一覧は LiveMedia の `ColorFilters`。
public struct FilterChoice: Codable, Hashable, Sendable {
    public var id: String
    @Amount<OneWay> public var amount: Float = 0.8

    public init(_ id: String, amount: Float = 0.8) {
        self.id = id
        self.amount = amount
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        if let read = try c.decodeIfPresent(Amount<OneWay>.self, forKey: .amount) { _amount = read }
    }
}
