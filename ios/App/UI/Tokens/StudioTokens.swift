import SwiftUI

/// 置かれた面の色の組。部品は面を選ばず、置かれた面の組で描く（`Paint`）。
struct SurfaceColors: Equatable, Sendable {
    var panel: Color
    /// 切になっている物・まとまりの下地。
    var sunk: Color
    /// 区切りの線。意味は持たせない。
    var groove: Color
    var text: Color
    var text2: Color
    var button: Color
    var buttonText: Color
    /// 人を外す・消すなど、戻せない操作の字。
    var danger: Color

    /// 指で直す盤面。日なたで読めるよう、昼は明るい。
    static let day = SurfaceColors(
        panel: Color(hex: 0xE4E6E1), sunk: Color(hex: 0xCDD1CB), groove: Color(hex: 0xA3AAA4), text: StudioTokens.ink, text2: Color(hex: 0x454C4B),
        button: StudioTokens.ink, buttonText: StudioTokens.white, danger: Color(hex: 0xB0140C)
    )
    static let night = SurfaceColors(
        panel: Color(hex: 0x1C2124), sunk: Color(hex: 0x111517), groove: Color(hex: 0x465053), text: Color(hex: 0xE9ECE6), text2: Color(hex: 0xAEB7B2),
        button: Color(hex: 0xE9ECE6), buttonText: StudioTokens.ink, danger: Color(hex: 0xFF8A7F)
    )
    /// 映像の上と、コメントだけの面。
    static let video = SurfaceColors(
        panel: StudioTokens.slab, sunk: Color(hex: 0x2A3033), groove: StudioTokens.white.opacity(0.22), text: StudioTokens.white, text2: StudioTokens.white2,
        button: StudioTokens.white, buttonText: StudioTokens.ink, danger: Color(hex: 0xFF8A7F)
    )
    /// 黄色い面（初回の案内・記録やコメントが無いとき・設定の頭）。
    static let yellow = SurfaceColors(
        panel: StudioTokens.yellow, sunk: Color(hex: 0xE8B400), groove: Color(hex: 0x7A6010), text: StudioTokens.ink, text2: StudioTokens.ink,
        button: StudioTokens.ink, buttonText: StudioTokens.white, danger: StudioTokens.ink
    )
}

/// 面の色によらない色。画面では `Paint` で使う。
enum StudioTokens {
    static let ink = Color(hex: 0x14171A)
    static let white = Color(hex: 0xF4F6F1)
    static let white2 = Color(hex: 0xC6CDC8)
    /// 映像の上の板。いちばん明るい映像の上でも、白い字が 11:1 で読める濃さ。
    static let slab = Color(hex: 0x111416).opacity(0.86)
    static let yellow = Color(hex: 0xFFCB1F)
    static let red = Color(hex: 0xD3180F)
}

/// 画面で使う色。上の8つは、置かれた面（昼・夜・映像の上・黄）に合う色になる。
enum Paint: ShapeStyle {
    case panel, sunk, groove, text, text2, button, buttonText, danger
    case ink, white, slab
    /// 「いま」と、お礼を待つ投げ銭だけ。昼の盤面の上では、墨の縁を付ける。
    case yellow
    /// 配信中・途切れ・断られた・終了・人を外すだけ。
    case red
    case clear

    func resolve(in environment: EnvironmentValues) -> Color {
        let surface = environment.surface
        return switch self {
        case .panel: surface.panel
        case .sunk: surface.sunk
        case .groove: surface.groove
        case .text: surface.text
        case .text2: surface.text2
        case .button: surface.button
        case .buttonText: surface.buttonText
        case .danger: surface.danger
        case .ink: StudioTokens.ink
        case .white: StudioTokens.white
        case .slab: StudioTokens.slab
        case .yellow: StudioTokens.yellow
        case .red: StudioTokens.red
        case .clear: .clear
        }
    }
}

extension Paint: View {
    var body: some View { Rectangle().fill(self) }
}

extension EnvironmentValues {
    @Entry var surface = SurfaceColors.day
    /// 盤面を暗くするか。映像の上に出した盤面でも、昼と夜を取り違えないように、面とは別に持つ。
    @Entry var night = false
    /// 左手で持つか。親指の届く側に、下のボタンと盤面を閉じる札を寄せる。左上のカメラの操作と右上の終了は動かさない。
    @Entry var leftHanded = false
    /// 行の左右の余白。まわりが余白を持っていれば 0、画面の端まで続く一覧では `Space.edge` を渡す。
    @Entry var rowEdge: CGFloat = 0
}

extension View {
    /// 映像の上に置く。
    func onVideo() -> some View { environment(\.surface, .video).environment(\.colorScheme, .dark).foregroundStyle(Paint.text) }

    /// 指で直す盤面に置く。昼か夜かは、いちばん外（`RootView`）で決まる。
    func onPanel() -> some View { modifier(PanelSurface()) }

    /// 黄色い面に置く。
    func onYellow() -> some View { environment(\.surface, .yellow).environment(\.colorScheme, .light).foregroundStyle(Paint.text) }
}

private struct PanelSurface: ViewModifier {
    @Environment(\.night) private var night

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Paint.text)
            .environment(\.surface, night ? .night : .day)
            // 入力欄の字とカーソルなど、OS が描くところも同じ明るさにする。
            .environment(\.colorScheme, night ? .dark : .light)
    }
}

enum Space {
    /// 画面の端から字まで。
    static let edge: CGFloat = 14
    static let row: CGFloat = 56
    static let touch: CGFloat = 48
    static let button: CGFloat = 10
    /// 下のボタンと、端末の「ホームへ戻る」線のあいだ。
    static let gesture: CGFloat = 6
    /// 45度の切り口。
    static let cut: CGFloat = 10
    static let cutComment: CGFloat = 8
    /// ボタンの角。ほかの角は 0。
    static let corner: CGFloat = 3
    static let hairline: CGFloat = 1
    static let outline: CGFloat = 1.5
    static let selected: CGFloat = 3
}

/// 動くのは、指が動かした物と、いま届いた物だけ。跳ね返りと点滅は使わない。
enum Motion {
    static let press = easeOut(0.08)
    static let viewSettle = easeOut(0.24)
    static let panelIn = easeOut(0.22)
    static let panelOut = easeOut(0.16)
    static let giftIn = easeOut(0.32)
    static let giftOut = easeOut(0.2)
    static let dialSnap = easeOut(0.12)
    static let retract = easeOut(0.32)
    static let restore = easeOut(0.16)
    /// 「視差効果を減らす」のときは、移動をやめて、この時間で濃さだけを変える。
    static let reduced = easeOut(0.12)

    /// 触らないまま、この秒数で操作を端へ引っこめる。
    static let idleRetract = 8.0

    private static func easeOut(_ seconds: Double) -> Animation { .timingCurve(0.215, 0.61, 0.355, 1, duration: seconds) }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// 保存した色 `#AARRGGBB`（貼り付けた字・お絵描き）。
    init(argb text: String) {
        let value = UInt32(text.dropFirst(), radix: 16) ?? 0xFFFF_FFFF
        self = Color(hex: value & 0xFF_FFFF).opacity(Double(value >> 24 & 0xFF) / 255)
    }
}
