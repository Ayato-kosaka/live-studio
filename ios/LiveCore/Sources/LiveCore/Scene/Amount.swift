/// つまみの値の幅。
public protocol AmountRange: Sendable {
    static var range: ClosedRange<Float> { get }
}

public enum OneWay: AmountRange { public static let range: ClosedRange<Float> = 0...1 }
public enum BothWays: AmountRange { public static let range: ClosedRange<Float> = -1...1 }
public enum Boosted: AmountRange { public static let range: ClosedRange<Float> = 0...1.5 }

/// いつも決めた幅に収まる値。はみ出した値は端に、数でない値は 0 に丸める（配信中に、つまみの値で落とさないため）。
/// 保存した設定から読むときだけは、はみ出しを書き間違いとして断る。
@propertyWrapper
public struct Amount<Range: AmountRange>: Codable, Hashable, Sendable {
    private var value: Float

    public init(wrappedValue: Float) { value = Self.held(wrappedValue) }

    public var wrappedValue: Float {
        get { value }
        set { value = Self.held(newValue) }
    }

    private static func held(_ value: Float) -> Float {
        value.isNaN ? 0 : min(max(value, Range.range.lowerBound), Range.range.upperBound)
    }

    public init(from decoder: any Decoder) throws {
        value = try decoder.singleValueContainer().decode(Float.self)
        try require(Range.range.contains(value), "強さは \(Range.range.lowerBound)〜\(Range.range.upperBound)")
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

extension KeyedDecodingContainer {
    /// 保存した設定に無い項目は、「何もしない」として読む。
    func decode<Range>(_ type: Amount<Range>.Type, forKey key: Key) throws -> Amount<Range> {
        try decodeIfPresent(type, forKey: key) ?? Amount(wrappedValue: 0)
    }
}
