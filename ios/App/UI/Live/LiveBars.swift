import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 画面の寸法と、切り欠き・端末の「ホームへ戻る」線を除いた、板の置き場所。
struct LiveFrame: Equatable {
    let size: CGSize
    let safe: EdgeInsets

    var sideways: Bool { size.width > size.height }
    /// 切り欠きの左右に板を置く端末か。板は2行にして、切り欠きに掛からない幅に収める。
    var ears: Bool { !sideways && safe.top >= 40 }
    /// 上端の板の高さ。
    var bar: CGFloat { sideways ? 34 : ears ? min(max(safe.top, 44), 48) : max(safe.top, 0) + 36 }
    /// 左上の板の上の端。
    var lens: CGFloat { bar + (sideways ? 14 : 12) }
    /// 下のボタンの下の端から、画面の下まで。
    var keys: CGFloat { safe.bottom > 0 ? safe.bottom + 2 : Space.gesture }
    /// 横向きで、右に並べるボタンの列の幅。
    var column: CGFloat { sideways ? 74 : 0 }
    /// 横向きで、左の板を端の丸みから離す長さ。
    var indent: CGFloat { sideways ? 16 : 0 }
    /// 切り欠きと右の列を除いた幅。
    var width: CGFloat { size.width - safe.leading - safe.trailing - column }
    /// これより狭い画面では、下のボタンを詰める。
    var narrow: Bool { size.width < 344 }

    /// 「コメントだけ」で、確かめに出す映像の大きさ。
    var monitor: CGSize {
        if sideways {
            let height = min(119, size.height * 0.28)
            return CGSize(width: height * 16 / 9, height: height)
        }
        let height = size.height * 0.165
        return CGSize(width: height * 9 / 16, height: height)
    }

    /// 確かめの映像の左上。
    var monitorOrigin: CGPoint {
        CGPoint(x: sideways ? safe.leading + 16 : size.width - safe.trailing - Space.edge - monitor.width, y: lens + Space.touch + 10)
    }

    /// 映像を広げて出したときの、画の全体の場所。画面と配信の向きが違うときは、広げると大半が切れるので、全体を見せる。
    func video(portrait: Bool, fill: Bool) -> CGRect {
        let ratio: CGFloat = portrait ? 9 / 16 : 16 / 9
        let fills = fill && portrait != sideways
        let width = fills ? max(size.width, size.height * ratio) : min(size.width, size.height * ratio)
        let height = width / ratio
        // 切らずに見せるときは、下と右の操作に掛からない側へ寄せる。
        let x = !fills && sideways && !portrait ? 0 : (size.width - width) / 2
        let y = fills || sideways ? (size.height - height) / 2 : portrait ? 0 : lens + Space.touch + Self.gap
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static let keyHeight: CGFloat = 56
    static let gap: CGFloat = 8
}

/// 上端の左の板。配信中か、途切れているか。下の縁の白い線は、いま入っている声の大きさ。
struct Tally: View {
    let status: LiveStatus
    let nowMs: Int64
    let frame: LiveFrame

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let connected = status.publish.isLive
        let elapsed = nowMs - (status.startedAtMs ?? nowMs)
        let voice = status.micMuted || !connected ? 0 : CGFloat(min(max(status.micPeak, 0), 1)).squareRoot()
        let layout = frame.ears ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
            HStack(spacing: 4) {
                Text(connected ? "配信中" : "途切れ").font(.custom(TextFont.bold, fixedSize: 12.5))
                if status.micMuted, frame.ears { LineIcon(.micOff, size: 15) }
            }
            Text(clockText(ms: elapsed)).font(.custom(TextFont.number, fixedSize: frame.ears ? 18.5 : 20).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
            if status.micMuted, !frame.ears { LineIcon(.micOff, size: 18) }
        }
        .foregroundStyle(Paint.white)
        .padding(.leading, frame.ears ? 18 : Space.edge)
        .padding(.trailing, frame.ears ? 4 : 13)
        .padding(.bottom, frame.ears ? 5 : 2)
        .frame(width: frame.ears ? 84 : nil, height: frame.bar, alignment: .bottomLeading)
        .frame(height: frame.bar, alignment: frame.ears ? .bottom : .center)
        .background(connected ? Paint.red : .slab)
        .overlay(alignment: .bottomLeading) {
            if connected, !status.micMuted {
                GeometryReader { space in
                    Paint.ink.opacity(0.45)
                    Paint.white.frame(width: space.size.width * voice).animation(reduceMotion ? nil : .linear(duration: 0.2), value: voice)
                }
                .frame(height: 4)
            }
        }
        .clipShape(CutShape(corner: .bottomTrailing))
        // 1日中同じ場所に赤を出し続けると画面に跡が残るので、1分ごとに少しだけ動かす。
        .offset(x: CGFloat(nowMs / 60_000 % 3))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(connected ? "配信中" : "途切れています")、\(durationText(ms: elapsed))\(status.micMuted ? "。マイクは切れています" : "")")
        .accessibilityIdentifier("tally")
    }
}

/// 上端の右の板。見ている人と、いまの時刻。押すと、くわしい数字を出す。
struct People: View {
    let status: LiveStatus
    let epochMs: Int64
    let frame: LiveFrame
    let action: () -> Void

    var body: some View {
        let clock = timeText(epochMs: epochMs)
        let layout = frame.ears ? AnyLayout(VStackLayout(alignment: .trailing, spacing: -1)) : AnyLayout(HStackLayout(spacing: 9))
        Button(action: action) {
            layout {
                HStack(spacing: 5) {
                    if status.isRecording { LineIcon(.record, size: 15).foregroundStyle(Paint.danger) }
                    if let viewers = status.viewers {
                        (Text(countText(viewers)).font(.custom(TextFont.number, fixedSize: 18)) + Text("人").font(.custom(TextFont.bold, fixedSize: 11.5)))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                Text(clock).font(.custom(TextFont.number, fixedSize: 18).monospacedDigit())
            }
            .foregroundStyle(Paint.white)
            .padding(.leading, frame.ears ? 6 : 18)
            .padding(.trailing, frame.ears ? 18 : Space.edge)
            .padding(.bottom, frame.ears ? 3 : 2)
            .frame(width: frame.ears ? 84 : nil, height: frame.bar, alignment: .bottomTrailing)
            .frame(height: frame.bar, alignment: frame.ears ? .bottom : .center)
            .background(Paint.slab, in: CutShape(corner: .bottomLeading))
            // 板は細いまま、押せる範囲だけを下へ広げる。
            .frame(minHeight: Space.touch, alignment: .top)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel([status.viewers.map { "YouTube で見ている人 \(countText($0))人" }, clock, status.isRecording ? "録画中" : nil].compactMap(\.self).joined(separator: "、"))
        .accessibilityHint("いまの数字を見る")
        .accessibilityIdentifier("people")
    }
}

/// 映像の上の、絵と字のボタン。字は映像を隠さないよう大きくせず、長く押すと大きな名札を出す。
private struct LiveKey: View {
    let icon: AppIcon
    let label: String
    var spoken: String?
    var active = false
    var state = ""
    let width: CGFloat
    var height = LiveFrame.keyHeight
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                LineIcon(icon)
                Text(label).textStyle(.key).lineLimit(1).fixedSize()
            }
            .foregroundStyle(active ? Paint.buttonText : .text)
            .frame(width: width, height: height)
            .background(active ? Paint.button : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken ?? label)
        .accessibilityValue(state)
        .accessibilityAddTraits(.isButton)
        .accessibilityShowsLargeContentViewer { Label { Text(spoken ?? label) } icon: { LineIcon(icon) } }
    }
}

/// 左上の板。設定・倍率・カメラの前後。持つ手によらず左上に置く。
struct LensBar: View {
    let camera: CameraCapabilities?
    let zoom: Float
    let settingsOpen: Bool
    let onSettings: () -> Void
    let onZoom: (Float) -> Void
    let onFineZoom: () -> Void
    let onFlip: () -> Void

    private static let side: CGFloat = 52

    var body: some View {
        HStack(spacing: 0) {
            LiveKey(icon: settingsOpen ? .down : .sliders, label: settingsOpen ? "閉じる" : "設定", spoken: settingsOpen ? "カメラの設定を閉じる" : "カメラの設定", active: settingsOpen, width: Self.side, height: Space.touch, action: onSettings)
            divide
            if let steps = camera.map(zoomSteps), !steps.isEmpty {
                ZoomKeys(window: ZoomWindow(steps: steps), zoom: zoom, onZoom: onZoom, onFine: onFineZoom)
                divide
            }
            LiveKey(icon: .flipCamera, label: "前後", spoken: "カメラの前後", width: Self.side, height: Space.touch, action: onFlip)
        }
        .background(Paint.slab)
        .clipShape(CutShape(corner: .bottomTrailing))
        .accessibilityElement(children: .contain)
    }

    private var divide: some View { Paint.groove.frame(width: 1, height: 28) }
}

/// いまの倍率を中央に出す窓。左右の数字を押すとその倍率へ、横に引くと細かく替わり、下の目盛りのほうが動く。
private struct ZoomKeys: View {
    let window: ZoomWindow
    let zoom: Float
    let onZoom: (Float) -> Void
    let onFine: () -> Void

    @State private var start: Float = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let slot: CGFloat = 48

    var body: some View {
        let lower = window.steps.last { $0 < zoom - 0.05 }
        let upper = window.steps.first { $0 > zoom + 0.05 }
        HStack(spacing: 0) {
            slot(lower)
            Button(action: onFine) {
                (Text(number(zoom)).font(.custom(TextFont.number, fixedSize: 24)) + Text("×").font(.custom(TextFont.number, fixedSize: 13)))
                    .lineLimit(1).fixedSize()
                    .padding(.top, 3)
                    .frame(width: Self.slot, height: Space.touch, alignment: .top)
                    .contentShape(.rect)
            }
            .accessibilityLabel("いまの倍率 \(number(zoom))倍")
            .accessibilityHint("倍率を細かく合わせる")
            .accessibilityIdentifier("zoom")
            slot(upper)
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(Paint.text)
        .background {
            ZoomTicks(at: CGFloat(window.place(of: zoom)), steps: window.steps.count, slot: Self.slot)
                .animation(reduceMotion ? nil : Motion.dialSnap, value: zoom)
                .accessibilityHidden(true)
        }
        .gesture(HorizontalPan(onBegin: { start = window.place(of: zoom) }, onMove: { onZoom(window.zoom(at: start - Float($0 / Self.slot))) }, onEnd: { _, _ in }))
    }

    @ViewBuilder
    private func slot(_ step: Float?) -> some View {
        if let step {
            Button { onZoom(step) } label: {
                Text(number(step)).font(.custom(TextFont.number, fixedSize: 17)).foregroundStyle(Paint.text2)
                    .padding(.top, 8)
                    .frame(width: Self.slot, height: Space.touch, alignment: .top)
                    .contentShape(.rect)
            }
            .accessibilityLabel("\(number(step))倍にする")
        } else {
            Color.clear.frame(width: Self.slot, height: Space.touch)
        }
    }

    private func number(_ zoom: Float) -> String { String(zoomText(zoom).dropLast()) }
}

private struct ZoomTicks: View, Animatable {
    var at: CGFloat
    let steps: Int
    let slot: CGFloat

    nonisolated var animatableData: CGFloat {
        get { at }
        set { at = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let (middle, bottom) = (size.width / 2, size.height)
            for tick in 0...(steps - 1) * 8 {
                let x = middle + (CGFloat(tick) / 8 - at) * slot
                guard x > 2, x < size.width - 2 else { continue }
                let long = tick % 8 == 0
                let (width, height): (CGFloat, CGFloat) = long ? (2.5, 11) : (1.5, 6)
                var line = context
                line.opacity = long ? 1 : 0.6
                line.fill(Path(CGRect(x: x - width / 2, y: bottom - height, width: width, height: height)), with: .style(Paint.text))
            }
            let mark = Path { path in
                path.addLines([CGPoint(x: middle - 7, y: bottom), CGPoint(x: middle, y: bottom - 10), CGPoint(x: middle + 7, y: bottom)])
                path.closeSubpath()
            }
            context.stroke(mark, with: .style(Paint.ink), lineWidth: 3.5)
            context.fill(mark, with: .style(Paint.yellow))
        }
    }
}

/// 終了。握り直しで終わらないよう、押し続けたときだけ確認へ進む。読み上げでは、2回触るだけで進む。
struct EndKey: View {
    let onAsk: () -> Void
    let onShort: () -> Void

    @State private var held = false
    @State private var filled: CGFloat = 0
    @State private var since = Date.distantPast

    private static let hold = 0.8

    var body: some View {
        Text(held ? "押し続けて終了へ" : "終了")
            .font(.custom(TextFont.extraBold, fixedSize: held ? 14 : 15))
            .foregroundStyle(Paint.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.leading, 4)
            .frame(width: held ? 150 : 66, height: Space.touch)
            .background(alignment: .leading) {
                GeometryReader { space in Paint.red.frame(width: max(4, space.size.width * filled)) }
            }
            .background(Paint.slab)
            .clipShape(CutShape(corner: .bottomLeading))
            .contentShape(.rect)
            .onLongPressGesture(minimumDuration: Self.hold, maximumDistance: 80) {
                onAsk()
            } onPressingChanged: { pressing in
                if pressing {
                    since = .now
                    held = true
                    withAnimation(.linear(duration: Self.hold)) { filled = 1 }
                } else {
                    // 押し切ったときも、ここを通る。
                    if held, Date.now.timeIntervalSince(since) < Self.hold - 0.05 { onShort() }
                    held = false
                    withAnimation(Motion.restore) { filled = 0 }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("配信を終了")
            .accessibilityHint("確認へ進む")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, onAsk)
            .accessibilityIdentifier("end")
            .accessibilityShowsLargeContentViewer { Text("終了") }
    }
}

/// 表示の切り替え。横に引けない人・片手がふさがっている人のために、いつも同じ場所に置く。
struct ViewKeys: View {
    let view: LiveView
    let narrow: Bool
    let onPick: (LiveView) -> Void

    @Environment(\.leftHanded) private var leftHanded

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LiveView.allCases, id: \.self) { each in
                let on = each == view
                let outer = each == (leftHanded ? .video : .comments)
                LiveKey(icon: each.icon, label: each.label, active: on, width: outer && !narrow ? 58 : 48) { onPick(each) }
                    .overlay(alignment: .top) { if on { SelectedMark() } }
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background(Paint.slab)
        .clipShape(CutShape(corner: leftHanded ? .topLeading : .topTrailing))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("画面の表示")
    }
}

/// 右下のボタン。マイクは親指にいちばん近い端に、離した別の板で置く。左手では並びが逆になる。横向きでは縦に並べ、「書く」も出す。
struct LiveKeys: View {
    let muted: Bool
    let frame: LiveFrame
    let onMute: () -> Void
    /// nil なら、顔と色を直せない版。
    let onFace: (() -> Void)?
    /// nil なら、書き込めない配信。
    let onWrite: (() -> Void)?
    let onMore: () -> Void

    @Environment(\.leftHanded) private var leftHanded

    private var width: CGFloat { frame.sideways ? 66 : frame.narrow ? 48 : 55 }

    var body: some View {
        if frame.sideways {
            VStack(alignment: .trailing, spacing: LiveFrame.gap) {
                VStack(spacing: 0) {
                    face
                    if let onWrite { LiveKey(icon: .comment, label: "書く", spoken: "コメントを書く", width: width, action: onWrite) }
                    more
                }
                .background(Paint.slab)
                .clipShape(CutShape(corner: .topLeading))
                mic
            }
        } else {
            HStack(spacing: LiveFrame.gap) {
                if leftHanded { mic }
                HStack(spacing: 0) {
                    if leftHanded {
                        more
                        face
                    } else {
                        face
                        more
                    }
                }
                .background(Paint.slab)
                .clipShape(CutShape(corner: leftHanded ? .topTrailing : .topLeading))
                if !leftHanded { mic }
            }
        }
    }

    private var mic: some View {
        LiveKey(
            icon: muted ? .micOff : .mic, label: muted ? "切" : "マイク", spoken: "マイク", active: muted, state: muted ? "切" : "入",
            width: frame.sideways ? 66 : frame.narrow ? 60 : 64, action: onMute
        )
        .background(Paint.slab)
        .clipShape(CutShape(corner: frame.sideways ? .bottomLeading : leftHanded ? .topTrailing : .topLeading))
    }

    @ViewBuilder
    private var face: some View {
        if let onFace { LiveKey(icon: .face, label: "顔と色", width: width, action: onFace) }
    }

    private var more: some View { LiveKey(icon: .more, label: "ほか", width: width, action: onMore) }
}

/// マイクを切った直後だけ、マイクの真上に出す。押し間違いを、見ないで戻せる。
struct MuteUndo: View {
    /// 読み上げのあいだは、時間で消さない。
    let timed: Bool
    let onUndo: () -> Void
    let onGone: () -> Void

    @State private var left: CGFloat = 1
    @Environment(\.leftHanded) private var leftHanded
    @TextScale private var scale

    static let width: CGFloat = 138
    private static let seconds = 3.0

    var body: some View {
        Button(action: onUndo) {
            HStack(spacing: 9) {
                LineIcon(.undo)
                VStack(alignment: .leading, spacing: 0) {
                    Text("戻す").textStyle(.button)
                    if scale < 1.3 { Text("マイクを切った").textStyle(.key).foregroundStyle(Paint.text2) }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Paint.text)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .frame(minWidth: Self.width, minHeight: 56)
            .fixedSize()
            .background(Paint.panel)
            .overlay(alignment: .bottomLeading) {
                GeometryReader { space in
                    Paint.yellow.overlay(alignment: .top) { Paint.ink.frame(height: 1.75) }.frame(width: space.size.width * left)
                }
                .frame(height: 6.5)
            }
            .clipShape(CutShape(corner: leftHanded ? .topTrailing : .topLeading))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("戻す。マイクを入れる")
        .accessibilityIdentifier("undoMute")
        .onPanel()
        .task(id: timed) {
            guard timed else { return }
            withAnimation(.linear(duration: Self.seconds)) { left = 0 }
            guard (try? await Task.sleep(for: .seconds(Self.seconds))) != nil else { return }
            onGone()
        }
    }
}

/// 触らないあいだ、右上に残す細い印。数字は、お礼がまだの件数。
struct OwedMark: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(count)")
                .font(.custom(TextFont.number, fixedSize: 19))
                .foregroundStyle(Paint.ink)
                .padding(.leading, 15)
                .padding(.trailing, 9)
                .frame(height: 28)
                .background(Paint.yellow, in: PointShape(point: 9, left: true))
                .frame(minWidth: Space.touch, minHeight: LiveFrame.keyHeight, alignment: .topTrailing)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("お礼まだ \(count)件")
    }
}

/// 片側が尖った板。
struct PointShape: Shape {
    let point: CGFloat
    var left = false

    func path(in rect: CGRect) -> Path {
        Path { path in
            if left {
                path.addLines([
                    CGPoint(x: rect.minX + point, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
                    CGPoint(x: rect.minX + point, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY),
                ])
            } else {
                path.addLines([
                    CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX - point, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
                    CGPoint(x: rect.maxX - point, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
                ])
            }
            path.closeSubpath()
        }
    }
}
