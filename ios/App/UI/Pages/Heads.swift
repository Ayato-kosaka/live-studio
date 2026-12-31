import LiveApp
import LiveCore
import SwiftUI

/// 横向きや大きい画面で、行と字が横に伸びすぎない幅。
let pageWidth: CGFloat = 640

/// 画面に出すアプリの名前。`project.yml` の `CFBundleDisplayName` だけから出す。
let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""

/// 映像の無い画面の頭。その画面でいちばん伝えたいことを、黄の面に大きく出す。
/// 字を大きくしているときは、文が細い列に折れないように絵を小さくし、さらに大きければ出さない。
struct HeadPlace<Content: View, Picture: View>: View {
    /// 絵を下の縁に付ける。立っている物が浮いて見えないように。
    var standing = true
    @ViewBuilder let content: Content
    /// 渡すのは、絵を縮める割合。
    @ViewBuilder let picture: (CGFloat) -> Picture

    @TextScale private var scale

    var body: some View {
        HStack(alignment: standing ? .bottom : .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.vertical, 16)
                .padding(.trailing, Space.edge)
            if scale <= 1.6 {
                picture(scale > 1.3 ? 0.62 : 1).padding(.top, 8).padding(.trailing, 8)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Space.edge)
        .frame(minHeight: 96)
        .frame(maxWidth: pageWidth)
        .frame(maxWidth: .infinity)
        // 横向きでも、黄の面は端まで届かせる。
        .background { Paint.yellow.padding(.horizontal, -400) }
        .clipShape(WideBand())
        .onYellow()
    }
}

/// 上下だけを切り、左右へは広げた色を残す。
private struct WideBand: Shape {
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: -400, dy: 0)) }
}

/// 題と短い文と、絵1枚の頭。
struct Head: View {
    let title: String
    var note: String?
    var art: Art?
    var width: CGFloat = 150
    var standing = true

    var body: some View {
        HeadPlace(standing: standing) {
            Text(title).textStyle(.heading).accessibilityAddTraits(.isHeader)
            if let note { Words(note, .note) }
        } picture: { shrink in
            if let art { ArtImage(art).frame(width: width * shrink) }
        }
    }
}

extension Art {
    /// 高さ ÷ 幅。
    var ratio: CGFloat { image.map { $0.size.height / max($0.size.width, 1) } ?? 1 }
}

/// 縦に送る画面。行は画面の端まで続き、続きがあることを下の縁に出す。
struct ScrollPage<Content: View>: View {
    let title: String
    /// 頭の帯まで黄色くする。その画面だけで1日を振り返る所に使う。
    var yellow = false
    var spacing: CGFloat = 0
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .frame(maxWidth: pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollCue()
        .page(title)
        .environment(\.rowEdge, Space.edge)
        .yellowBar(yellow)
    }
}

extension View {
    /// 上の帯を黄にする。すぐ下に、黄の頭を置く画面で使う。
    @ViewBuilder
    func yellowBar(_ on: Bool = true) -> some View {
        if on {
            background(alignment: .top) { Paint.yellow.frame(height: 200).ignoresSafeArea() }
                .toolbarBackground(StudioTokens.yellow, for: .navigationBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
                .toolbarColorScheme(.light, for: .navigationBar)
        } else {
            self
        }
    }
}

/// 中身がまだ無い画面。全面を黄にして、何が並ぶ所かを大きい絵で見せ、次の一手を下に1つだけ置く。
struct EmptyPage<Extra: View, Picture: View>: View {
    let heading: String
    let text: String
    var button: String?
    var onButton: () -> Void = {}
    /// 文の下に足す、この画面に要る決まりの表示。
    @ViewBuilder let extra: Extra
    @ViewBuilder let picture: Picture

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { space in
                if space.size.width > space.size.height {
                    HStack(spacing: 0) {
                        ScrollView { words }.scrollCue().frame(width: space.size.width * 0.56)
                        picture.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            words
                            picture
                                .frame(maxWidth: .infinity)
                                .frame(height: min(max(space.size.height * 0.55, 180), 400))
                                .padding(.horizontal, 16)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollCue()
                }
            }
            if let button {
                PrimaryButton(title: button, action: onButton)
                    .frame(maxWidth: pageWidth)
                    .padding(.horizontal, Space.edge)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background { Paint.ink.ignoresSafeArea() }
                    .onVideo()
            }
        }
        .background { Paint.yellow.ignoresSafeArea() }
        .onYellow()
        .yellowBar()
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 10) {
            BigTitle(heading, by: 1.2)
            Words(text)
            extra
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

extension EmptyPage where Extra == EmptyView {
    init(heading: String, text: String, button: String? = nil, onButton: @escaping () -> Void = {}, @ViewBuilder picture: () -> Picture) {
        self.init(heading: heading, text: text, button: button, onButton: onButton, extra: { EmptyView() }, picture: picture)
    }
}

/// 決まった大きさより大きく出す字。記録の時間や、案内の題に使う。
struct BigTitle: View {
    let text: String
    let kind: TextKind
    let by: CGFloat
    @TextScale private var scale

    init(_ text: String, _ kind: TextKind = .title, by: CGFloat) {
        self.text = text
        self.kind = kind
        self.by = by
    }

    var body: some View {
        Text(text)
            .font(.custom(kind.spec.font, fixedSize: kind.spec.size * by * min(scale, kind.spec.most)).monospacedDigit())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(kind == .title ? .isHeader : [])
    }
}

/// 数字の書体の大きい値。後ろに付く単位は、読める大きさの字にする（数字の書体に、かなと漢字は入っていない）。
struct BigNumber: View {
    let text: String
    var by: CGFloat = 1
    var unit: TextKind = .heading
    @TextScale private var scale

    var body: some View {
        Text(styled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var styled: AttributedString {
        let number = Font.custom(TextFont.number, fixedSize: TextKind.value.spec.size * by * min(scale, TextKind.value.spec.most)).monospacedDigit()
        var result = AttributedString()
        for piece in numberPieces(text) {
            var part = AttributedString(piece.text)
            part.font = piece.isNumber ? number : unit.font(scale: scale)
            result += part
        }
        return result
    }
}

/// まとまりの見出し。下の太い線で、前のまとまりと分ける。
struct PageSection: View {
    let title: String
    var kind = TextKind.label
    var color = Paint.text2
    @Environment(\.rowEdge) private var edge

    init(_ title: String, kind: TextKind = .label, color: Paint = .text2) {
        self.title = title
        self.kind = kind
        self.color = color
    }

    var body: some View {
        Words(title, kind)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, edge)
            .padding(.bottom, 7)
            .overlay(alignment: .bottom) { Paint.text.frame(height: Space.outline) }
            .padding(.top, 24)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 行の下の本文。
struct PageNote: View {
    let text: String
    @Environment(\.rowEdge) private var edge

    init(_ text: String) { self.text = text }

    var body: some View { Note(text: text).padding(.horizontal, edge).padding(.vertical, 6) }
}

/// 絵の付いた1行の説明。押せない。
struct Fact<Trailing: View>: View {
    let icon: AppIcon
    let title: String
    var note: String?
    @ViewBuilder let trailing: Trailing
    @Environment(\.rowEdge) private var edge

    var body: some View {
        HStack(spacing: 14) {
            LineIcon(icon, size: 26)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).textStyle(.row)
                if let note { Words(note, .note).foregroundStyle(Paint.text2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, edge)
        .padding(.vertical, 9)
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }
}

extension Fact where Trailing == EmptyView {
    init(icon: AppIcon, title: String, note: String? = nil) { self.init(icon: icon, title: title, note: note) { EmptyView() } }
}

/// 済んだことの印。色だけに頼らず、字でも書く。
struct Done: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            LineIcon(.check, size: 20)
            Text(text).textStyle(.label)
        }
        .fixedSize()
    }
}

/// 名前の頭の1文字。字を大きくしても、四角は伸びない。
struct Avatar: View {
    let name: String
    /// 起動のたびに同じ色にするための物。名前は変わることがあるので、番号があれば番号を渡す。
    var key: String?
    var side: CGFloat = 40

    /// どれも、白い字が 4.5:1 以上で読める濃さ。
    private static let colors: [UInt32] = [0x3E4A4E, 0x5B4636, 0x2F5661, 0x5A3E57, 0x44552F, 0x6A3B34]

    var body: some View {
        let sum = (key ?? name).unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        Text(name.first { $0 != "@" }.map(String.init) ?? "？")
            .font(.custom(TextFont.bold, fixedSize: side * 0.45))
            .foregroundStyle(Paint.white)
            .frame(width: side, height: side)
            .background(Color(hex: Self.colors[sum % Self.colors.count]))
            .accessibilityHidden(true)
    }
}

/// 白い縁の付いた、切り貼りの写真。
struct Pasted: ViewModifier {
    var edge: CGFloat = 5

    func body(content: Content) -> some View { content.padding(edge).background(Paint.white) }
}

/// 押すと外のページを開く行。
struct LinkRow: View {
    let title: String
    let url: URL
    var icon = AppIcon.web
    var note: String?

    var body: some View {
        Link(destination: url) { SettingLabel(title: title, note: note, icon: icon) }.buttonStyle(PressStyle())
    }
}
