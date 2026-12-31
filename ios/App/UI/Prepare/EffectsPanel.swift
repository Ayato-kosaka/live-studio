import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

/// 顔と色の盤面（F-05）。直した顔が見えるように、映像の下だけに置く。
/// 組み合わせから色までを1本の列に並べ、真ん中に来た1つを、その下の目盛りで動かす。
struct EffectsPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var height
    @State private var effects = EffectSettings()
    /// 手で直した顔。組み合わせを試したあとで、列から戻れる。
    @State private var own: EffectSettings?
    @State private var items: [FaceItem] = []
    /// 列の真ん中にある物。
    @State private var at: String?
    /// 映像の左から、元の顔を出している幅。0 なら出していない。
    @State private var original: Float = 0
    @State private var half = false
    @State private var moving = false

    private var item: FaceItem? { items.first { $0.id == at } ?? items.first }

    var body: some View {
        let sideways = height == .compact
        VStack(spacing: 0) {
            CompareBar(half: half, note: note) { held in compare(held ? 1 : half ? 0.5 : 0) } onHalf: {
                half.toggle()
                compare(half ? 0.5 : 0)
            }
            if let item {
                VStack(spacing: 0) {
                    FaceNotes()
                    FaceStrip(items: items, effects: effects, at: $at, onPick: choose) { save(item.group.cleared(effects)) }
                    DialRow(item: item, effects: effects) { next in
                        moving = true
                        show(next)
                        model.showEffects(next)
                    } onEnd: {
                        moving = false
                        model.setEffects(effects)
                    } onReset: { save($0) }
                    Groups(items: items, current: item.group, at: $at, effects: effects, onClose: onClose)
                }
                .background { Paint.panel.ignoresSafeArea(edges: sideways ? [.trailing, .bottom] : [.bottom, .horizontal]) }
                .contentShape(.rect)
                .overlay(alignment: .top) {
                    if moving, let dial = item.dial { ValueTag(text: dial.text(dial.value(effects)), label: item.label) }
                }
                .onPanel()
            }
        }
        .background { if half { HalfLine(at: original, name: effects.preset, onMove: compare) } }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, onClose)
        .onAppear {
            effects = model.settings.effects
            keepOwn(effects)
            items = faceItems(presets: model.remote.presets, own: own)
            at = (items.first { $0.isChoice && $0.isOn(effects) } ?? items.first)?.id
        }
        .onChange(of: own) { items = faceItems(presets: model.remote.presets, own: own) }
        // 閉じたあとに、元の顔を手元に出したままにしない。
        .onDisappear { model.showOriginal(0) }
    }

    /// 配信中だけ、視聴者にはどう見えているかを添える。
    private var note: String? {
        guard model.status.isOnAir else { return nil }
        return original > 0 ? "視聴者には、\n補正した顔のまま" : "視聴者にも、\nいま見えています"
    }

    private func choose(_ item: FaceItem) { if item.isChoice, !item.isOn(effects) { save(item.choosing(effects)) } }

    private func save(_ next: EffectSettings) {
        show(next)
        model.setEffects(next)
    }

    private func show(_ next: EffectSettings) {
        effects = next
        keepOwn(next)
    }

    private func keepOwn(_ effects: EffectSettings) { if effects.preset == nil, !effects.isNeutral { own = effects } }

    private func compare(_ share: Float) {
        original = share
        model.showOriginal(share)
    }
}

/// 映像が画面のどこに出ているか。半分ずつの境を、映像の上に正しく置くために使う。
@MainActor @Observable
final class VideoPlace {
    static let shared = VideoPlace()
    var frame = CGRect.zero
}

/// 元の顔と見比べる。手元の映りだけが変わり、配信に出る顔は変わらない。
private struct CompareBar: View {
    let half: Bool
    let note: String?
    let onHold: (Bool) -> Void
    let onHalf: () -> Void

    @State private var held = false

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 9) {
                LineIcon(.compare, size: 22)
                Text("押すあいだ\n元の顔").textStyle(.label)
            }
            .foregroundStyle(held ? Paint.ink : .white)
            .padding(.leading, Space.edge)
            .padding(.trailing, 18)
            .frame(minHeight: 56, maxHeight: .infinity)
            .background(held ? Paint.white : .slab, in: CutShape(corner: .topTrailing))
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !held { hold(true) } }.onEnded { _ in hold(false) })
            .accessibilityElement(children: .ignore)
            .accessibilityRepresentation { Toggle("元の顔と比べる", isOn: Binding(get: { held }, set: { hold($0) })) }
            Group {
                if let note {
                    Text(note)
                        .textStyle(.label)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Paint.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Paint.slab, in: .button)
                        .onChange(of: note) { AccessibilityNotification.Announcement(note.replacing("\n", with: "")).post() }
                }
            }
            .frame(maxWidth: .infinity)
            Button(action: onHalf) {
                Text("半分\nずつ")
                    .textStyle(.label)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(half ? Paint.ink : .white)
                    .padding(.horizontal, 24)
                    .frame(minHeight: 56, maxHeight: .infinity)
                    .background(half ? Paint.yellow : .slab, in: CutShape(corner: .topLeading))
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityRepresentation { Toggle("元の顔と半分ずつ", isOn: Binding(get: { half }, set: { _ in onHalf() })) }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func hold(_ on: Bool) {
        held = on
        onHold(on)
    }
}

/// 半分ずつの境。左が元の顔。引いて動かせる。
private struct HalfLine: View {
    let at: Float
    /// 右側の顔の名前。
    let name: String?
    let onMove: (Float) -> Void

    @State private var start: Float = 0.5

    var body: some View {
        GeometryReader { space in
            let here = space.frame(in: .global).origin, video = VideoPlace.shared.frame
            let x = video.minX + video.width * CGFloat(at) - here.x
            ZStack {
                ZStack {
                    Paint.ink.frame(width: 6)
                    Paint.yellow.frame(width: 3)
                }
                .frame(width: Space.touch, height: video.height)
                .contentShape(.rect)
                .gesture(HorizontalPan(onBegin: { start = at }, onMove: { move(start + Float($0 / max(video.width, 1))) }, onEnd: { _, _ in }))
                .accessibilityElement()
                .accessibilityLabel("元の顔と直した顔の境")
                .accessibilityValue("左から\(Int((at * 100).rounded()))%が元の顔")
                .accessibilityAdjustableAction { move(at + ($0 == .increment ? 0.1 : -0.1)) }
                .position(x: x, y: video.midY - here.y)
                HStack(spacing: 3) {
                    tag("元の顔", .slab, .white, .topLeading).frame(maxWidth: .infinity, alignment: .trailing)
                    tag(name ?? "直した顔", .yellow, .ink, .topTrailing).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 280)
                .position(x: x, y: -30)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private func tag(_ text: String, _ color: Paint, _ ink: Paint, _ corner: CutShape.Corner) -> some View {
        Text(text).textStyle(.label).lineLimit(1).foregroundStyle(ink).padding(.horizontal, 14).padding(.vertical, 9).background(color, in: CutShape(corner: corner))
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func move(_ share: Float) { onMove(min(max(share, 0.1), 0.9)) }
}

/// 効き方の断り。
private struct FaceNotes: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // 前の顔が小窓に写っているとき。大きい映像の人には掛からない。
        if model.scenes.active?.pip?.visible == true, model.scenes.active?.camera?.facing != .front {
            Note(text: "補正は、前のカメラの顔に掛かります").padding(.horizontal, Space.edge).padding(.vertical, 6)
        }
    }
}

private enum Card {
    static let width: CGFloat = 78
    static let height: CGFloat = 106
    static let name: CGFloat = 25
    /// 真ん中の札が、ほかより高くなる分。
    static let lift: CGFloat = 12
}

/// 部位をまたぐ1本の列。止まった所の物を選ぶ。
private struct FaceStrip: View {
    let items: [FaceItem]
    let effects: EffectSettings
    @Binding var at: String?
    let onPick: (FaceItem) -> Void
    let onClear: () -> Void

    /// 指で送ったか。見出しから飛んだときは、止まっても選ばない。
    @State private var byHand = false
    @State private var width: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let group = items.first { $0.id == at }?.group ?? items[0].group
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    FaceCard(item: item, effects: effects, centered: item.id == at) {
                        withAnimation(reduceMotion ? nil : Motion.viewSettle) { at = item.id }
                        onPick(item)
                    }
                    .padding(.leading, index > 0 && items[index - 1].group != item.group ? 5 : 0)
                    .padding(.trailing, index + 1 < items.count && items[index + 1].group != item.group ? 5 : 0)
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, max((width - Card.width) / 2, 0), for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $at, anchor: .center)
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { byHand = true }
            guard phase == .idle, byHand else { return }
            byHand = false
            if let item = items.first(where: { $0.id == at }) { onPick(item) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .sensoryFeedback(trigger: at) { _, _ in byHand ? .selection : nil }
        .frame(height: Card.height + Card.lift)
        .overlay(alignment: .bottomLeading) { if group.isChoice { none(group) } }
    }

    private func none(_ group: FaceGroup) -> some View {
        let on = !items.contains { $0.group == group && $0.isChoice && $0.isOn(effects) }
        return Button(action: onClear) {
            VStack(spacing: 0) {
                LineIcon(.ban, size: 28).frame(maxWidth: .infinity, maxHeight: .infinity).background(Paint.sunk)
                CardName(text: "なし", marked: on)
            }
            .frame(width: Card.width, height: Card.height)
            .padding(.trailing, 8)
            .background(Paint.panel)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.rawValue)を使わない")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

private struct FaceCard: View {
    let item: FaceItem
    let effects: EffectSettings
    let centered: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let on = item.isOn(effects)
        let marked = item.isChoice ? on : centered
        // 真ん中の物の値は、目盛りに出ている。
        let value = item.dial.flatMap { on && (!item.isChoice || !centered) ? $0.text($0.value(effects)) : nil }
        Button(action: action) {
            VStack(spacing: 0) {
                ArtImage(Art(rawValue: item.picture) ?? .faceNone, mode: .fill)
                    .frame(width: Card.width, height: Card.height - Card.name + (centered ? Card.lift : 0))
                    .clipped()
                    .overlay(alignment: .topTrailing) {
                        if let value {
                            Text(value).font(.custom(TextFont.numberSemiBold, fixedSize: 15)).foregroundStyle(Paint.white)
                                .padding(.horizontal, 7).padding(.vertical, 3).background(Paint.slab)
                        }
                    }
                CardName(text: item.label, marked: marked)
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .animation(reduceMotion ? nil : Motion.dialSnap, value: centered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
        .accessibilityValue(value ?? "")
        .accessibilityAddTraits(marked ? [.isButton, .isSelected] : .isButton)
    }
}

private struct CardName: View {
    let text: String
    let marked: Bool

    @TextScale private var scale

    var body: some View {
        Text(text)
            .font(TextKind.label.font(scale: min(scale, 1.15)))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(marked ? Paint.ink : .white)
            .padding(.horizontal, 2)
            .frame(width: Card.width, height: Card.name)
            .background(marked ? Paint.yellow : .ink)
    }
}

/// 真ん中の物の目盛り。動かせないときは、その理由。
private struct DialRow: View {
    let item: FaceItem
    let effects: EffectSettings
    let onChange: (EffectSettings) -> Void
    let onEnd: () -> Void
    let onReset: (EffectSettings) -> Void

    var body: some View {
        Group {
            if let dial = item.dial, item.isAdjustable(effects) {
                let value = dial.value(effects)
                Dial(
                    label: item.label, value: value,
                    scale: DialScale(range: dial.range, step: 0.01, major: 10, mid: 5, origin: item.isChoice ? 0 : dial.initial, spacing: 6.5),
                    valueText: dial.text(value), tickText: dial.text, onChange: { onChange(dial.setting($0, in: effects)) }, onEnd: onEnd
                )
                .overlay(alignment: .trailing) { if abs(value - dial.initial) > 0.004 { undo(dial) } }
                // 別の物に移ったとき、動かしている途中の値を持ち越さない。
                .id(item.id)
            } else {
                Note(text: hint).padding(.horizontal, Space.edge).padding(.vertical, 8)
            }
        }
        .frame(minHeight: 78)
    }

    private func undo(_ dial: FaceDial) -> some View {
        Button { onReset(dial.setting(dial.initial, in: effects)) } label: {
            VStack(spacing: 2) {
                LineIcon(.undo, size: 22)
                Text(dial.text(dial.initial)).font(.custom(TextFont.numberSemiBold, fixedSize: 15))
            }
            .frame(width: 60, height: 74)
            .background(Paint.panel)
            .overlay(alignment: .leading) { Paint.groove.frame(width: Space.hairline) }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.label)を\(dial.text(dial.initial))に戻す")
        .accessibilityAddTraits(.isButton)
    }

    private var hint: String {
        if !item.isChoice { return "先に、上の列からメイクを選びます" }
        if item.isOn(effects) { return item.group == .accessory ? "顔の動きに付いてきます" : "部位の目盛りを動かすと、ここに残ります" }
        return item.dial == nil ? "押すと、この顔になります" : "押すと使えます。濃さはここで決めます"
    }
}

/// 列の中の、いまいる組。押すと、その組の選んである物へ飛ぶ（飛ぶだけで、選びはしない）。
private struct Groups: View {
    let items: [FaceItem]
    let current: FaceGroup
    @Binding var at: String?
    let effects: EffectSettings
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            PageIcon(icon: .close, label: "閉じる", action: onClose)
            Paint.groove.frame(width: Space.hairline, height: Space.touch)
            ScrollViewReader { row in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(FaceGroup.allCases, id: \.self) { group in
                            let here = group == current
                            Button { jump(to: group) } label: {
                                Text(group.rawValue)
                                    .textStyle(here ? .button : .label)
                                    .foregroundStyle(here ? Paint.text : .text2)
                                    .padding(.horizontal, 11)
                                    .frame(minHeight: Space.touch + 4)
                                    .overlay(alignment: .top) { if here { HereMark() } }
                                    .contentShape(.rect)
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityAddTraits(here ? .isSelected : [])
                            .id(group)
                        }
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .onChange(of: current, initial: true) { withAnimation(reduceMotion ? nil : Motion.viewSettle) { row.scrollTo(current, anchor: .center) } }
            }
        }
        .frame(minHeight: Space.touch + 4)
        .overlay(alignment: .top) { Paint.groove.frame(height: Space.hairline) }
    }

    private func jump(to group: FaceGroup) {
        let all = items.filter { $0.group == group }
        guard let item = all.first(where: { $0.isChoice && $0.isOn(effects) }) ?? all.first else { return }
        // 遠い組へは、途中の顔を全部送って見せない。
        at = item.id
    }

    private struct HereMark: View {
        var body: some View {
            Canvas { context, size in
                let mark = Path { path in
                    path.addLines([.zero, CGPoint(x: size.width, y: 0), CGPoint(x: size.width / 2, y: size.height)])
                    path.closeSubpath()
                }
                context.fill(mark, with: .style(Paint.text))
            }
            .frame(width: 16, height: 9)
        }
    }
}

/// 動かしているあいだの値。指で目盛りが隠れても読める。
private struct ValueTag: View {
    let text: String
    let label: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).textStyle(.label)
            Text(text).textStyle(.value)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .foregroundStyle(Paint.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Paint.slab, in: .button)
        .offset(y: -66)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
