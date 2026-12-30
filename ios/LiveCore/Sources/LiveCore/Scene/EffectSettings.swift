/// 美肌と色（F-05）。場面とは別に1つだけ持つ（場面を切り替えて顔の見え方が変わらないように）。
/// 強さは 0〜1、増減は -1〜1。輪郭の変形は作らない（仕様3章）。
public struct EffectSettings: Codable, Hashable, Sendable {
    public let smoothing: Float
    public let brightness: Float
    public let contrast: Float
    public let saturation: Float
    /// 正で暖かく、負で青く。
    public let warmth: Float
    /// 選んだプリセットの名前。手で動かしたら nil。
    public let preset: String?

    /// 何もしない設定。
    public init() {
        smoothing = 0
        brightness = 0
        contrast = 0
        saturation = 0
        warmth = 0
        preset = nil
    }

    public init(
        smoothing: Float = 0,
        brightness: Float = 0,
        contrast: Float = 0,
        saturation: Float = 0,
        warmth: Float = 0,
        preset: String? = nil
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

    /// つまみの値から作る。はみ出した値は端に、数でない値は 0 に丸める（配信中に落とさないため）。
    public static func clamped(
        smoothing: Float,
        brightness: Float,
        contrast: Float,
        saturation: Float,
        warmth: Float,
        preset: String? = nil
    ) -> EffectSettings {
        func clamp(_ value: Float, _ range: ClosedRange<Float>) -> Float {
            value.isNaN ? 0 : min(max(value, range.lowerBound), range.upperBound)
        }
        return EffectSettings(
            safeSmoothing: clamp(smoothing, 0...1),
            brightness: clamp(brightness, -1...1),
            contrast: clamp(contrast, -1...1),
            saturation: clamp(saturation, -1...1),
            warmth: clamp(warmth, -1...1),
            preset: preset
        )
    }

    private init(safeSmoothing: Float, brightness: Float, contrast: Float, saturation: Float, warmth: Float, preset: String?) {
        smoothing = safeSmoothing
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.warmth = warmth
        self.preset = preset
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            smoothing: c.value(.smoothing, or: 0),
            brightness: c.value(.brightness, or: 0),
            contrast: c.value(.contrast, or: 0),
            saturation: c.value(.saturation, or: 0),
            warmth: c.value(.warmth, or: 0),
            preset: c.decodeIfPresent(String.self, forKey: .preset)
        )
    }

    /// 何もしない設定か。このとき描画の側は美肌の計算を丸ごと外す（切ると費用ゼロ）。
    public var isNeutral: Bool {
        smoothing == 0 && brightness == 0 && contrast == 0 && saturation == 0 && warmth == 0
    }
}
