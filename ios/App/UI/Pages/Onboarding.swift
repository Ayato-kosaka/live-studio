import LiveApp
import LiveCore
import SwiftUI

/// 使い始めるまでの段。目盛りの上に並べて、あといくつかを見せる。
private let guideSteps = ["持つ手", "許可", "配信先", "準備"]

/// 初回の案内の1段。上に大きい絵と題、下に選ぶ物。決めるボタンは、字を大きくしても画面の下から動かさない。
struct GuideStep<Picture: View, Content: View>: View {
    let step: Int
    let title: String
    let button: String
    /// 縦持ちで、絵の面が使う高さの割合。
    let artShare: CGFloat
    let onButton: () -> Void
    @ViewBuilder let picture: Picture
    @ViewBuilder let content: Content

    @TextScale private var scale

    var body: some View {
        GeometryReader { space in
            let sideways = space.size.width > space.size.height
            // 絵の面は、上の時計の後ろまで届かせる。
            let full = space.size.height + space.safeAreaInsets.top + space.safeAreaInsets.bottom
            let share = scale > 1.5 ? artShare * 0.66 : scale > 1.2 ? artShare * 0.86 : artShare
            if sideways {
                HStack(spacing: 0) {
                    top(over: true).frame(width: space.size.width * 0.44)
                    choices
                }
            } else {
                VStack(spacing: 0) {
                    top(over: scale <= 1.2).frame(height: max(full * share - space.safeAreaInsets.top, 0))
                    choices
                }
            }
        }
        .background { Paint.panel.ignoresSafeArea() }
        .onPanel()
        .environment(\.rowEdge, Space.edge)
    }

    /// `over` なら、題を絵に重ねる。字を大きくしているときは重なって読めないので、題の下に絵を置く。
    private func top(over: Bool) -> some View {
        let name = BigTitle(title, by: 1.12).padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        return Group {
            if over {
                ZStack(alignment: .topLeading) {
                    picture.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    name
                }
            } else {
                VStack(spacing: 0) {
                    name
                    picture.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                }
            }
        }
        .background { Paint.yellow.ignoresSafeArea(edges: [.top, .leading]) }
        .onYellow()
    }

    private var choices: some View {
        VStack(spacing: 0) {
            GuideDial(step: step)
            ScrollView { VStack(alignment: .leading, spacing: 0) { content }.padding(.bottom, 12) }
                .scrollBounceBehavior(.basedOnSize)
                .scrollCue()
            PrimaryButton(title: button, action: onButton).padding(.horizontal, Space.edge).padding(.top, 6).padding(.bottom, 10)
        }
    }
}

/// いま何段目か。目盛りは飾りではなく、段の数だけ長い線がある。
private struct GuideDial: View {
    let step: Int
    @TextScale private var scale

    var body: some View {
        let narrow = scale > 1.2
        Canvas { context, size in
            let center = size.width / 2
            let gap: CGFloat = 88
            for tick in 0...((guideSteps.count - 1) * 4) {
                let x = center + (CGFloat(tick) / 4 - CGFloat(step)) * gap
                let long = tick % 4 == 0
                guard x >= 0, x <= size.width else { continue }
                context.opacity = long ? 1 : 0.62
                context.fill(Path(CGRect(x: x - 1, y: 0, width: long ? 3 : 1.8, height: long ? 22 : 11)), with: .style(Paint.text))
                context.opacity = 1
                guard long, tick / 4 != step, !narrow else { continue }
                let name = context.resolve(Text(guideSteps[tick / 4]).font(.custom(TextFont.bold, fixedSize: 13)).foregroundStyle(Paint.text2))
                let half = name.measure(in: size).width / 2
                if x - half > 6, x + half < size.width - 6 { context.draw(name, at: CGPoint(x: x, y: 26), anchor: .top) }
            }
            let now = Text(guideSteps[step]).font(.custom(TextFont.extraBold, fixedSize: 15.5 * min(scale, 1.6))).foregroundStyle(Paint.text)
            context.draw(now, at: CGPoint(x: center, y: 38), anchor: .top)
        }
        .overlay(alignment: .top) { SelectedMark().scaleEffect(1.7, anchor: .top) }
        .frame(height: narrow ? 74 : 62)
        .accessibilityElement()
        .accessibilityLabel("はじめの案内 \(guideSteps.count)つのうち\(step + 1)つ目、\(guideSteps[step])")
    }
}

/// 持つ手と、前後の切り替え方を選ぶ。使い始める前に1回だけ聞き、あとは設定で変える。
/// 前後のボタンは映像の左上にあり、片手では指が届きにくいので、映像を2回触る切り替え方もここで選べる。
struct HandScreen: View {
    @Environment(AppModel.self) private var model
    @State private var left = false
    @State private var flips = false

    var body: some View {
        GuideStep(step: 0, title: "どちらの手で持ちますか", button: left ? "左手で使う" : "右手で使う", artShare: 0.56, onButton: decide) {
            HeldPhone(left: left)
        } content: {
            HandChoice(left: left) { left = $0 }.padding(.horizontal, Space.edge)
            PageNote("親指の届く側に、よく使うボタンを置きます。あとで変えられます。").padding(.vertical, 2)
            SwitchRow(title: "映像を2回触って、前と後ろを切り替える", note: "左上のボタンまで、指を伸ばさずに済みます", isOn: flips) { flips = $0 }
        }
        .onAppear { (left, flips) = (model.settings.leftHanded, model.settings.doubleTapFlips) }
    }

    private func decide() {
        let (left, flips) = (left, flips)
        model.change {
            $0.leftHanded = left
            $0.doubleTapFlips = flips
            $0.handChosen = true
        }
    }
}

/// 左手か右手か。
private struct HandChoice: View {
    let left: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            ForEach([true, false], id: \.self) { value in
                let on = left == value
                Button { onChange(value) } label: {
                    HStack(spacing: 9) {
                        if on { LineIcon(.check) }
                        Text(value ? "左手" : "右手").textStyle(.heading)
                    }
                    .foregroundStyle(on ? Paint.buttonText : .text)
                    .padding(8)
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .background(on ? Paint.button : .panel, in: .button)
                    .overlay { RoundedRectangle.button.strokeBorder(Paint.button, lineWidth: Space.outline) }
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// 端末を持つ手。画面の穴には、本当の配置と同じ見取り図を入れて、ボタンがどちら側に来るかを見せる。
struct HeldPhone: View {
    let left: Bool

    var body: some View {
        let art = left ? Art.handLeft : .handRight
        GeometryReader { space in
            let (wide, tall) = (space.size.width, space.size.height)
            // 題の下から始め、手首は下の縁で切る。
            let shown = tall * 0.86
            let width = min(wide * 1.3, shown / (handHole.maxY * art.ratio + 0.06))
            let height = width * art.ratio
            let top = tall - shown + 14 - max(height - tall, 0) / 2
            let side = (wide - width) / 2 + width * (left ? -0.02 : 0.02)
            let disc = min(wide * 1.02, tall)
            ZStack(alignment: .topLeading) {
                Circle().fill(Paint.white).frame(width: disc, height: disc)
                    .offset(x: left ? wide * 1.22 - disc : wide * -0.24, y: tall - disc * 0.7)
                LiveSketch(left: left)
                    .frame(width: width * handHole.width + 4, height: height * handHole.height + 4)
                    .offset(x: side + width * handHole.minX - 2, y: top + height * handHole.minY - 2)
                ArtImage(art).frame(width: width, height: height).offset(x: side, y: top)
            }
            .frame(width: wide, height: tall, alignment: .topLeading)
            .clipped()
        }
    }
}

/// 配信中の画面の見取り図。360pt の幅で組んでから、入れる枠に合わせて縮める。端末の文字の大きさには合わせない。
struct LiveSketch: View {
    let left: Bool

    var body: some View {
        GeometryReader { space in
            let shrink = max(space.size.width / 360, 0.01)
            screen
                .frame(width: 360, height: space.size.height / shrink)
                .clipped()
                .scaleEffect(shrink, anchor: .topLeading)
        }
        .background(Paint.ink)
        .dynamicTypeSize(.large)
        .onVideo()
        .accessibilityHidden(true)
    }

    private var screen: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.overlay { ArtImage(.viewHarbor, mode: .fill) }.clipped()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    tag("配信中 0:24:22", .red)
                    Spacer(minLength: 0)
                    tag("58人")
                }
                HStack(spacing: 16) {
                    key(.sliders, "設定")
                    ForEach(["0.5", "1", "2"], id: \.self) { Text($0).font(.custom(TextFont.number, fixedSize: $0 == "1" ? 24 : 19)) }
                    key(.flipCamera, "前後")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Paint.slab)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(["水がすごく静か", "このあと市場ですか？", "波の音も聞こえています"], id: \.self) { tag($0) }
                }
                .padding(.leading, 12)
                HStack(spacing: 0) {
                    if left { tools } else { views }
                    Spacer(minLength: 0)
                    if left { views } else { tools }
                }
            }
            .padding(.vertical, 34)
        }
    }

    private var views: some View {
        HStack(spacing: 14) {
            key(.viewComments, "コメント")
            key(.viewBoth, "両方")
            key(.viewVideo, "映像")
        }
        .padding(10)
        .background(Paint.slab)
    }

    private var tools: some View {
        let keys: [(AppIcon, String)] = [(.face, "顔と色"), (.more, "ほか"), (.mic, "マイク")]
        return HStack(spacing: 14) { ForEach(left ? keys.reversed() : keys, id: \.1) { key($0.0, $0.1) } }.padding(10).background(Paint.slab)
    }

    private func tag(_ text: String, _ color: Paint = .slab) -> some View {
        Text(text).textStyle(.commentOnVideo).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 6).background(color)
    }

    private func key(_ icon: AppIcon, _ name: String) -> some View {
        VStack(spacing: 0) {
            LineIcon(icon, size: 26)
            Text(name).textStyle(.key).lineLimit(1)
        }
        .fixedSize()
    }
}

/// はじめの画面の絵と、右下の丘。丘は絵に入れず画面が描く。絵の倍率を変えても、画面の右の端まで届くように。
/// 線は、絵（1024×1536）と同じ座標。左の辺は手の白い縁の外側をなぞっている。
struct WelcomePicture: View {
    private static let ratio: CGFloat = 1.5
    private static let hill = Path(
        svg: "M489 1380C540 1377 575 1364 622 1346S700 1322 742 1300S812 1270 846 1240S912 1217 955 1217S1040 1232 1090 1252S1180 1262 1240 1236S1360 1210 1430 1238S1560 1262 1700 1240"
            + "L2800 1236V1540H345L348 1532L352 1524L355 1516L358 1508L362 1500L366 1492L371 1484L376 1476L381 1468L387 1460L394 1452L401 1444L411 1436L422 1428L433 1420L445 1412L457 1404L466 1396L478 1388Z"
    )

    var body: some View {
        GeometryReader { space in
            let (full, tall) = (space.size.width, space.size.height)
            // 少しだけ足りないときは幅いっぱいにして、空の上を切る。
            let width = tall / Self.ratio > full * 0.86 ? full : tall / Self.ratio
            let at = CGPoint(x: (full - width) / 2, y: tall - width * Self.ratio)
            ZStack(alignment: .topLeading) {
                ArtImage(.welcome).frame(width: width, height: width * Self.ratio).offset(x: at.x, y: at.y)
                Self.hill.applying(CGAffineTransform(translationX: at.x, y: at.y).scaledBy(x: width / 1_024, y: width / 1_024)).fill(Paint.ink)
            }
            .frame(width: full, height: tall, alignment: .topLeading)
            .clipped()
        }
        .background(Paint.yellow)
        .accessibilityHidden(true)
    }
}
