import SwiftUI

/// 押す所の絵。24 の枠に、太さ 2・角の立った線で描き、塗りは1つの絵に1か所まで。形は SVG の `d` と同じ書き方で、Android と同じ字を使う。
/// 足すときも同じ決まりで描く（SF Symbols と混ぜると、線の太さと角が合わない）。
struct AppIcon: Equatable, Sendable {
    let line: Path
    let fill: Path

    init(_ line: String = "", fill: String = "") {
        self.line = Path(svg: line)
        self.fill = Path(svg: fill)
    }
}

extension AppIcon {
    static let mic = AppIcon("M9 3h6v10H9zM5 10v7h14v-7M12 17v5M8 22h8", fill: "M9 8h6v5H9z")
    static let micOff = AppIcon("M9 3h6v10H9zM5 10v7h14v-7M12 17v5M8 22h8M3 2l18 20")
    static let camera = AppIcon("M2 6h14v12H2zM16 11l6-4v10l-6-4z", fill: "M5 9h4v2H5z")
    static let flipCamera = AppIcon("M2.5 7.5h4.5l2-3h6l2 3h4.5v12h-19zM8.3 12.6a3.9 3.9 0 0 1 6.6-2M15.7 14.4a3.9 3.9 0 0 1-6.6 2", fill: "M16.7 8.2v4h-4zM7.3 18.8v-4h4z")
    static let torch = AppIcon("M7 3h10v5l-3 4v9h-4v-9L7 8zM7 7.5h10", fill: "M11 13.5h2V17h-2z")
    static let mirror = AppIcon("M12 2v20M9 6v12H2zM15 6v12h7z", fill: "M9 6v12H2z")
    static let steady = AppIcon("M7 5h10v14H7z", fill: "M2 8h2v8H2zM20 8h2v8h-2z")
    static let focus = AppIcon("M3 8V3h5M16 3h5v5M21 16v5h-5M8 21H3v-5", fill: "M9.5 9.5h5v5h-5z")
    static let exposure = AppIcon("M12 4a9 9 0 1 0 .01 0z", fill: "M11 7h2v7h-2zM9 1h6v2H9z")
    static let sliders = AppIcon("M3 6h18M3 12h18M3 18h18", fill: "M7 2.5h4v7H7zM14 8.5h4v7h-4zM5 14.5h4v7H5z")
    static let gear = AppIcon("M12 6.5a5.5 5.5 0 1 0 .01 0z", fill: "M10.3 1.5h3.4v5h-3.4zM10.3 17.5h3.4v5h-3.4zM1.5 10.3h5v3.4h-5zM17.5 10.3h5v3.4h-5zM3.4 5.8l2.4-2.4 3 3-2.4 2.4zM15.2 17.6l2.4-2.4 3 3-2.4 2.4zM18.2 3.4l2.4 2.4-3 3-2.4-2.4zM6.4 15.2l2.4 2.4-3 3-2.4-2.4z")
    static let face = AppIcon("M3 13.5a8 8 0 1 0 16 0a8 8 0 1 0 -16 0zM7.5 16.3c1.8 2.2 5.2 2.2 7 0", fill: "M7.3 11h2.2v2.8H7.3zM12.5 11h2.2v2.8h-2.2zM19.5 1l1.3 3.2L24 5.5l-3.2 1.3L19.5 10l-1.3-3.2L15 5.5l3.2-1.3z")
    static let colorFilter = AppIcon("M3 4h12v12H3zM9 9h12v12H9z", fill: "M9 9h6v7H9z")
    static let compare = AppIcon("M4 4h16v16H4z", fill: "M12 4h8v16h-8z")
    static let parts = AppIcon("M4 2h16v20H4z", fill: "M11.5 12.5H18V20h-6.5zM6.5 5h7v2h-7z")
    static let scene = AppIcon("M3 4h18v16H3z", fill: "M3 4h9v16H3z")
    static let more = AppIcon(fill: "M2.5 10h4v4h-4zM10 10h4v4h-4zM17.5 10h4v4h-4z")
    static let comment = AppIcon("M3 4h18v13H11l-5 4v-4H3z", fill: "M7 8h10v2H7zM7 12h6v2H7z")
    static let send = AppIcon(fill: "M3 4l19 8-19 8 3-8z")
    static let pin = AppIcon("M7 3h10M9 3v8l-3 4h12l-3-4V3M12 15v7", fill: "M9 11l-3 4h12l-3-4z")
    static let gift = AppIcon("M3 6h12l6 6-6 6H3z", fill: "M7 10.5h5v3H7z")
    static let clap = AppIcon("M9.5 21.5c-3.5-1-6.5-5-6-9.5L8 5.5l3 1.5 6-3.5 2.5 6-1 7c-1.5 4-5.5 6-9 5zM8 12l5-2.5M9.5 15.5l5.5-2.5", fill: "M1 3.5L2.5 2 5 5 3.5 6.3zM7 1h2l.5 3.5H7.7z")
    static let ban = AppIcon("M12 3a9 9 0 1 0 .01 0zM6 6l12 12")
    static let person = AppIcon("M12 3a4.5 4.5 0 1 0 .01 0zM3 21c1-5 4-7 9-7s8 2 9 7z")
    static let hand = AppIcon("M12 21.5H8.5V2.5h9.5v8", fill: "M4.5 6h6v3h-6zM4.5 10.5h6v3h-6zM4.5 15h6v3h-6zM12.5 9.5c1-1 2.3-.7 3.2.2l4.5 4.3c1.6 1.6 1.6 3.5 1 5.5l-.7 3h-6c.3-2.5 0-4.5-1.5-6l-.6-4.5c-.4-1-.5-1.9.1-2.5z")
    static let text = AppIcon("M4 7V4h16v3M12 4v17M8.5 21h7")
    static let textSize = AppIcon("M2 19L7 6l5 13M3.7 15h6.6M14 19l3.5-9 3.5 9M15.2 16.2h4.6")
    static let image = AppIcon("M3 4h18v16H3zM4 17l5-6 4 4 3-3 5 5", fill: "M15 7h3v3h-3z")
    static let web = AppIcon("M3 4h18v16H3zM3 9h18", fill: "M5.5 6h2v1.5h-2zM9 6h2v1.5H9z")
    static let music = AppIcon("M9 18V4h11v12M9 8h11", fill: "M3 15h6v6H3zM14 13h6v6h-6z")
    static let clock = AppIcon("M12 3a9 9 0 1 0 .01 0zM12 7v5.5l4 2.5")
    static let captions = AppIcon("M3 5h18v14H3z", fill: "M6 13h5v2.5H6zM13 13h5v2.5h-5z")
    static let draw = AppIcon("M4 20c4-1 2-6 6-7s3 5 7 4M13 9l6-6 2 2-6 6", fill: "M12 12l1-3 2 2z")
    static let film = AppIcon("M3 5h18v14H3z", fill: "M10 8.5l5.5 3.5-5.5 3.5z")
    static let document = AppIcon("M5 2h10l4 4v16H5zM8.5 11h7M8.5 15h7", fill: "M14 2l5 5h-5z")
    static let record = AppIcon("M3 5h18v14H3z", fill: "M8.5 12a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0 -7 0z")
    static let dim = AppIcon("M5 2h14v20H5z", fill: "M5 12h14v10H5zM8 7h8v2H8z")
    static let lock = AppIcon("M5 11h14v10H5zM8 11V3h8v8", fill: "M11 14.5h2V18h-2z")
    static let key = AppIcon("M9 14a4.5 4.5 0 1 0-.01 0zM12.5 12.5L20 20M16 16l3-3")
    static let bell = AppIcon("M5 18V10a7 7 0 0 1 14 0v8zM3 18h18", fill: "M9.5 20h5v2h-5z")
    static let vibrate = AppIcon("M8 4h8v16H8zM4 8v8M20 8v8M1.5 10v4M22.5 10v4")
    static let rotate = AppIcon("M3 8h9v13H3zM12 12h9v9h-9M9 4h7a4 4 0 0 1 4 4v1", fill: "M16.5 8.5h7L20 12.5z")
    static let remote = AppIcon("M7 9h10v13H7zM8 5.5a6 6 0 0 1 8 0", fill: "M10.5 12h3v3h-3z")
    static let mail = AppIcon("M2.5 5h19v14h-19zM3 6l9 7 9-7")
    static let auto = AppIcon("M3 17l5-5 4 4 8-9", fill: "M15 5h7v7z")
    static let spark = AppIcon("M12 2v6M12 16v6M2 12h6M16 12h6", fill: "M12 9l3 3-3 3-3-3z")
    static let frame = AppIcon("M3 8V4h4M17 4h4v4M21 16v4h-4M7 20H3v-4", fill: "M7 9h10v6H7z")
    static let signal = AppIcon(fill: "M2 16h3v5H2zM7.5 12h3v9h-3zM13 8h3v13h-3zM18.5 3h3v18h-3z")
    static let battery = AppIcon("M5 5h14v17H5z", fill: "M9 1.5h6V4H9zM8 11h8v8H8z")
    static let heat = AppIcon("M10 3h4v10l2 2.5V20H8v-4.5L10 13z", fill: "M11 9h2v8h-2z")
    static let warning = AppIcon("M12 3l10 18H2z", fill: "M11 9h2v6h-2zM11 16.5h2v2h-2z")
    static let wait = AppIcon("M6 3h12M6 21h12M7 3v4l10 10v4M17 3v4L7 17v4")
    static let close = AppIcon("M5 5l14 14M19 5L5 19")
    static let check = AppIcon("M4 12.5l5.5 5.5L20 6.5")
    static let add = AppIcon("M12 4v16M4 12h16")
    static let delete = AppIcon("M4 6h16M9 6V3h6v3M6 6l1 15h10l1-15", fill: "M10 10h1.8v7H10zM13 10h1.8v7H13z")
    static let edit = AppIcon("M4 16L15.5 4.5l4 4L8 20H4zM12.5 7.5l4 4", fill: "M4 16l4 4H4z")
    static let undo = AppIcon("M8 4L3 9l5 5M3.5 9H15a5 5 0 0 1 0 10H8")
    static let back = AppIcon("M14.5 4l-8 8 8 8M7 12h14")
    static let next = AppIcon("M9 5l7 7-7 7")
    static let up = AppIcon("M5 15l7-7 7 7")
    static let share = AppIcon("M12 15V3M7.5 7.5L12 3l4.5 4.5M5 11v10h14V11")
    static let save = AppIcon("M12 3v12M7.5 10.5L12 15l4.5-4.5M4 14v7h16v-7")
    static let eyeOff = AppIcon("M2 12c3-5 6-7 10-7s7 2 10 7c-3 5-6 7-10 7s-7-2-10-7zM4 3l16 18")
    static let cameraOff = AppIcon("M2 6h14v12H2zM16 11l6-4v10l-6-4zM3 2l18 20")
    static let eye = AppIcon("M2 12c3-5 6-7 10-7s7 2 10 7c-3 5-6 7-10 7s-7-2-10-7z", fill: "M9 9h6v6H9z")
    static let unlock = AppIcon("M5 11h14v10H5zM8 11V3h8v3", fill: "M11 14.5h2V18h-2z")
    static let down = AppIcon("M5 9l7 7 7-7")
    static let inset = AppIcon("M3 4h18v16H3z", fill: "M12 6.5h6.5v7H12z")
    static let portrait = AppIcon("M6 2h12v20H6z", fill: "M10 17.5h4v2h-4z")
    static let landscape = AppIcon("M2 6h20v12H2z", fill: "M17.5 10h2v4h-2z")
    static let call = AppIcon("M4 3h5l2 5-3 2c1 3 3 5 6 6l2-3 5 2v5c-9 2-19-8-17-17z")
    static let info = AppIcon("M12 3a9 9 0 1 0 .01 0z", fill: "M11 7h2v2.2h-2zM11 11h2v6h-2z")
    static let people = AppIcon("M8.5 5a3.7 3.7 0 1 0 .01 0zM1.5 20c.8-4 3.2-5.6 7-5.6s6.2 1.6 7 5.6z", fill: "M15.5 4.5h4.5v6h-4.5zM17 13.5h5.5V20H18z")
    static let storage = AppIcon("M5 2h10l4 4v16H5z", fill: "M8 5h2v4H8zM11.5 5h2v4h-2z")
    static let horn = AppIcon("M3 9h5l10-5v16L8 15H3zM6 15v6h4v-5", fill: "M20 10h3v4h-3z")
    static let openLink = AppIcon("M11 4H4v16h16v-7M12 12l8-8", fill: "M14 3h7v7z")
    static let history = AppIcon("M4.5 8.5a8.5 8.5 0 1 1-1 4M12 8v5l3.5 2", fill: "M2.5 3l7 6h-7z")
    static let heart = AppIcon("M12 20L3 11V6l3-2.5h3L12 6.5l3-3h3L21 6v5z")
    static let qrCode = AppIcon("M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3z", fill: "M14 14h3v3h-3zM18 18h3v3h-3zM18 13h3v3h-3zM13 19h3v2h-3z")
    static let speaker = AppIcon("M3 9h4l6-5v16l-6-5H3zM16.5 8a5.5 5.5 0 0 1 0 8M19 5a9.5 9.5 0 0 1 0 14")
    static let playlist = AppIcon("M3 6h18M3 12h9M3 18h9", fill: "M15 11l7 5-7 5z")
    static let library = AppIcon("M3 7h14v13H3zM7 7V3h14v13h-4", fill: "M6 16.5l3-4 3 3 1.5-1.5 1.5 2.5z")
    static let skip = AppIcon("M19 4v16", fill: "M4 4l12 8-12 8z")
    static let manage = AppIcon("M12 2.5l8.5 3v7c0 4-3 7-8.5 9.5-5.5-2.5-8.5-5.5-8.5-9.5v-7z", fill: "M12 6v12c-3-1.5-5-3-5-6V8z")
    static let calendar = AppIcon("M3 5h18v16H3zM3 10h18M8 2v5M16 2v5", fill: "M13 14h4v4h-4z")
    static let thumbUp = AppIcon("M8 11l4-8.5h2.5V9H21l-1.5 11H8", fill: "M2.5 10.5h4v10h-4z")
    static let copy = AppIcon("M8 8h13v13H8zM5 16H3V3h13v2")
    static let batteryCharging = AppIcon("M5 5h14v17H5z", fill: "M9 1.5h6V4H9zM12.5 7l-5 7.5h3.5L10.5 20l6-8h-3.5z")
    static let signalOff = AppIcon("M2 3l19 19", fill: "M2 16h3v5H2zM7.5 14.5l3 3V21h-3zM13 8h3v6.5l-3-3zM18.5 3h3v17z")
    static let viewComments = AppIcon(fill: "M5 5h14v2.5H5zM5 10.75h14v2.5H5zM5 16.5h8V19H5z")
    static let viewBoth = AppIcon("M6.5 3h11v18h-11z", fill: "M7.5 12h6v2.5h-6zM7.5 16.5h8V19h-8z")
    static let viewVideo = AppIcon("M6.5 3h11v18h-11z")
}

/// アイコンを、まわりの字の色で描く。読み上げは、置いた所の字か名前に任せる。
struct LineIcon: View {
    let icon: AppIcon
    var size: CGFloat = 24
    /// 絵だけで意味を伝えるときの、読み上げる名前。となりに同じ意味の字があれば渡さない。
    var label: String?

    init(_ icon: AppIcon, size: CGFloat = 24, label: String? = nil) {
        self.icon = icon
        self.size = size
        self.label = label
    }

    var body: some View {
        let scale = CGAffineTransform(scaleX: size / 24, y: size / 24)
        ZStack {
            icon.line.applying(scale).stroke(style: StrokeStyle(lineWidth: size / 12, miterLimit: 8))
            icon.fill.applying(scale).fill()
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "")
        .accessibilityHidden(label == nil)
    }
}

extension Path {
    /// SVG の `d`。使っている命令（M L H V C S A Z）だけを読む。弧は、円の弧だけ。
    init(svg: String) {
        self.init()
        var marks = SvgMarks(text: Array(svg.unicodeScalars))
        var (at, start) = (CGPoint.zero, CGPoint.zero)
        // 前の曲線の、終わりの側の引っぱり。S は、これを折り返して使う。
        var pull: CGPoint?
        var command: Unicode.Scalar = "M"
        while let next = marks.command(after: command) {
            command = next
            let relative = command.properties.isLowercase
            let base = relative ? at : .zero
            func point() -> CGPoint { CGPoint(x: base.x + marks.number(), y: base.y + marks.number()) }
            let before = pull
            pull = nil
            switch command.properties.uppercaseMapping {
            case "M":
                at = point()
                start = at
                move(to: at)
                // 続きの点は、線になる。
                command = relative ? "l" : "L"
            case "L":
                at = point()
                addLine(to: at)
            case "H":
                at.x = base.x + marks.number()
                addLine(to: at)
            case "V":
                at.y = base.y + marks.number()
                addLine(to: at)
            case "C":
                let (first, second) = (point(), point())
                at = point()
                addCurve(to: at, control1: first, control2: second)
                pull = second
            case "S":
                let first = before.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                let second = point()
                at = point()
                addCurve(to: at, control1: first, control2: second)
                pull = second
            case "A":
                let radius = marks.number()
                _ = (marks.number(), marks.number())
                let (large, sweep) = (marks.number() != 0, marks.number() != 0)
                let end = point()
                addArc(from: at, to: end, radius: radius, large: large, sweep: sweep)
                at = end
            case "Z":
                closeSubpath()
                at = start
            default:
                // 読めない命令で、同じ所を読み続けて画面を止めない。
                assertionFailure("読めない命令 \(command): \(svg)")
                return
            }
        }
    }

    private mutating func addArc(from: CGPoint, to: CGPoint, radius: CGFloat, large: Bool, sweep: Bool) {
        let half = CGPoint(x: (to.x - from.x) / 2, y: (to.y - from.y) / 2)
        let reach = hypot(half.x, half.y)
        // 弦が直径より長ければ、届く大きさまで広げる（SVG の決まり）。
        let radius = max(radius, reach)
        let height = sqrt(radius * radius - reach * reach) / reach * (large == sweep ? 1 : -1)
        let center = CGPoint(x: from.x + half.x + half.y * height, y: from.y + half.y - half.x * height)
        addArc(
            center: center, radius: radius, startAngle: .radians(atan2(from.y - center.y, from.x - center.x)),
            endAngle: .radians(atan2(to.y - center.y, to.x - center.x)), clockwise: !sweep
        )
    }
}

/// `d` を、命令と数に切り分ける。
private struct SvgMarks {
    let text: [Unicode.Scalar]
    private var index = 0

    init(text: [Unicode.Scalar]) { self.text = text }

    /// 次の命令。書かれていなければ、同じ命令の続き。
    mutating func command(after last: Unicode.Scalar) -> Unicode.Scalar? {
        skip()
        guard index < text.count else { return nil }
        guard text[index].properties.isAlphabetic else { return last }
        defer { index += 1 }
        return text[index]
    }

    mutating func number() -> CGFloat {
        skip()
        let from = index
        var hasPoint = false
        while index < text.count {
            let mark = text[index]
            let isSign = mark == "-" && index == from
            let isPoint = mark == "." && !hasPoint
            guard isSign || isPoint || ("0"..."9").contains(mark) else { break }
            hasPoint = hasPoint || isPoint
            index += 1
        }
        return CGFloat(Double(String(String.UnicodeScalarView(text[from..<index]))) ?? 0)
    }

    private mutating func skip() {
        while index < text.count, text[index] == " " || text[index] == "," { index += 1 }
    }
}
