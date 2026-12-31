import SwiftUI

/// 字の大きさの組。`.textStyle(.row)` で使う。
///
/// 端末の「文字の大きさ」に合わせて大きくなる。見出し・ボタン・目盛りの値は、決めた倍率で止める（値と操作が画面から押し出されないように）。
enum TextKind: CaseIterable {
    case title, heading
    /// ボタンの中。
    case button
    case row, body, note, small
    /// 小さい見出し・目盛りの名前。
    case label
    /// 上端・左上・下のボタンの字。映像を隠さないよう大きくせず、長く押すと大きな名札が出る。
    case key
    case commentOnVideo, comment
    /// 目盛りの指標の真上に置く値。
    case value
    case timer
    /// 行の右の値・一覧の数字。
    case number

    struct Spec {
        let font: String
        let size: CGFloat
        /// 大きくする倍率の上限。
        var most = CGFloat.infinity
    }

    var spec: Spec {
        switch self {
        case .title: Spec(font: TextFont.extraBold, size: 24, most: 1.35)
        case .heading: Spec(font: TextFont.extraBold, size: 20, most: 1.35)
        case .button: Spec(font: TextFont.extraBold, size: 16.5, most: 1.45)
        case .row: Spec(font: TextFont.bold, size: 15.5)
        case .body: Spec(font: TextFont.medium, size: 15)
        case .note: Spec(font: TextFont.medium, size: 14)
        case .small: Spec(font: TextFont.medium, size: 13)
        case .label: Spec(font: TextFont.bold, size: 13)
        case .key: Spec(font: TextFont.bold, size: 12, most: 1)
        case .commentOnVideo: Spec(font: TextFont.bold, size: 16.5)
        case .comment: Spec(font: TextFont.bold, size: 18.5)
        case .value: Spec(font: TextFont.number, size: 42, most: 1.1)
        case .timer: Spec(font: TextFont.number, size: 20, most: 1)
        case .number: Spec(font: TextFont.numberSemiBold, size: 18)
        }
    }

    /// `scale` は、端末の「文字の大きさ」の倍率。
    func font(scale: CGFloat) -> Font { .custom(spec.font, fixedSize: spec.size * min(scale, spec.most)) }
}

/// 同梱した書体の名前（`Info.plist` の `UIAppFonts`）。
enum TextFont {
    static let medium = "MPLUS1p-Medium"
    static let bold = "MPLUS1p-Bold"
    static let extraBold = "MPLUS1p-ExtraBold"
    /// 数字だけに使う。幅のそろった数字なので、毎秒変わっても揺れない。かなや漢字は入っていない。
    static let number = "BarlowSemiCondensed-Bold"
    static let numberSemiBold = "BarlowSemiCondensed-SemiBold"
    static let all = [medium, bold, extraBold, number, numberSemiBold]
}

/// 端末の「文字の大きさ」の倍率。1 をそのまま渡すと、画面の画素に丸められて段が粗くなる。
@propertyWrapper
struct TextScale: DynamicProperty {
    @ScaledMetric(relativeTo: .body) private var hundred: CGFloat = 100

    var wrappedValue: CGFloat { hundred / 100 }
}

extension View {
    func textStyle(_ kind: TextKind) -> some View { modifier(TypeStyle(kind: kind)) }
}

private struct TypeStyle: ViewModifier {
    let kind: TextKind
    @TextScale private var scale

    func body(content: Content) -> some View { content.font(kind.font(scale: scale).monospacedDigit()) }
}

/// 字の1まとまり。中の数字だけを、数字の書体で少し大きくする。
struct Words: View {
    let text: String
    var kind = TextKind.body
    @TextScale private var scale

    init(_ text: String, _ kind: TextKind = .body) {
        self.text = text
        self.kind = kind
    }

    var body: some View { Text(styled).textStyle(kind) }

    private var styled: AttributedString {
        let number = Font.custom(TextFont.number, fixedSize: kind.spec.size * min(scale, kind.spec.most) * 1.12).monospacedDigit()
        var result = AttributedString()
        for piece in numberPieces(text) {
            var part = AttributedString(piece.text)
            if piece.isNumber { part.font = number }
            result += part
        }
        return result
    }
}

/// 数字と、その前後の記号（¥・+・%・:）をひとまとまりにして切り分ける。
func numberPieces(_ text: String) -> [(text: String, isNumber: Bool)] {
    var pieces: [(text: String, isNumber: Bool)] = []
    var rest = text[...]
    while let match = rest.firstMatch(of: /[+\-−¥]?[0-9][0-9,.:\/]*%?/) {
        if match.range.lowerBound > rest.startIndex { pieces.append((String(rest[..<match.range.lowerBound]), false)) }
        pieces.append((String(match.output), true))
        rest = rest[match.range.upperBound...]
    }
    if !rest.isEmpty { pieces.append((String(rest), false)) }
    return pieces
}
