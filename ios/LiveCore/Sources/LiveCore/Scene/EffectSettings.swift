/// 顔の補正と色（F-05）。場面とは別に1つだけ持つ（場面を切り替えて顔の見え方が変わらないように）。
/// 強さは 0〜1、増減は -1〜1。保存した設定に無い項目は「何もしない」として読む。
public struct EffectSettings: Codable, Hashable, Sendable {
    /// 肌のなめらかさ。
    @Amount<OneWay> public var smoothing: Float = 0
    @Amount<BothWays> public var brightness: Float = 0
    @Amount<BothWays> public var contrast: Float = 0
    @Amount<BothWays> public var saturation: Float = 0
    /// 正で暖かく、負で青く。
    @Amount<BothWays> public var warmth: Float = 0
    /// 選んだプリセットの名前。手で動かしたら nil。
    public var preset: String?
    public var shape = FaceShape()
    public var skin = SkinCare()
    public var makeup = Makeup()
    public var filter: FilterChoice?
    /// 顔に付ける飾りの ID（一覧は LiveMedia の `Accessories`）。
    public var accessory: String?

    /// 何もしない設定。
    public init() {}

    public init(_ change: (inout EffectSettings) -> Void) { change(&self) }

    /// はみ出した値を、丸めずに断る。
    public init(
        smoothing: Float = 0, brightness: Float = 0, contrast: Float = 0, saturation: Float = 0, warmth: Float = 0, preset: String? = nil
    ) throws {
        try require((0...1).contains(smoothing), "強さは 0〜1")
        try require([brightness, contrast, saturation, warmth].allSatisfy { (-1...1).contains($0) }, "増減は -1〜1")
        self.smoothing = smoothing
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.warmth = warmth
        self.preset = preset
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _smoothing = try c.decode(Amount<OneWay>.self, forKey: .smoothing)
        _brightness = try c.decode(Amount<BothWays>.self, forKey: .brightness)
        _contrast = try c.decode(Amount<BothWays>.self, forKey: .contrast)
        _saturation = try c.decode(Amount<BothWays>.self, forKey: .saturation)
        _warmth = try c.decode(Amount<BothWays>.self, forKey: .warmth)
        preset = try c.decodeIfPresent(String.self, forKey: .preset)
        shape = try c.value(.shape, or: FaceShape())
        skin = try c.value(.skin, or: SkinCare())
        makeup = try c.value(.makeup, or: Makeup())
        filter = try c.decodeIfPresent(FilterChoice.self, forKey: .filter)
        accessory = try c.decodeIfPresent(String.self, forKey: .accessory)
    }

    /// 顔を探す必要があるか。無ければ、検出もその描画も丸ごと動かさない（切ると費用ゼロ）。
    public var needsFace: Bool {
        smoothing > 0 || !shape.isNeutral || !skin.isNeutral || !makeup.isNeutral || accessory != nil
    }

    /// 何もしない設定か。
    public var isNeutral: Bool {
        !needsFace && brightness == 0 && contrast == 0 && saturation == 0 && warmth == 0 && (filter?.amount ?? 0) == 0
    }
}
