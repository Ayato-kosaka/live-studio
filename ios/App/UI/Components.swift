import LiveApp
import SwiftUI

/// 画面の主なボタン。1つの画面に1つだけ。
struct PrimaryButton: View {
    let title: String
    var icon: String?
    var color = Palette.accent
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? (color == Palette.accent ? Palette.onAccent : .white) : Palette.textMuted)
            .frame(maxWidth: .infinity, minHeight: 54)
            .padding(.horizontal, 16)
            .background(isEnabled ? color : Palette.surfaceHigh, in: .rect(cornerRadius: 18))
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }
}

struct SecondaryButton: View {
    let title: String
    var icon: String?
    var color = Palette.text
    let action: () -> Void

    var body: some View {
        Button(action: action) { SecondaryLabel(title: title, icon: icon, color: color) }.buttonStyle(.plain)
    }
}

/// `SecondaryButton` と同じ見た目。共有・写真を選ぶなど、OS の部品がボタンを持つときに使う。
struct SecondaryLabel: View {
    let title: String
    var icon: String?
    var color = Palette.text

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon) }
            Text(title)
        }
        .font(.subheadline.weight(.semibold))
        .multilineTextAlignment(.center)
        .foregroundStyle(isEnabled ? color : Palette.textMuted)
        .frame(maxWidth: .infinity, minHeight: 46)
        .padding(.horizontal, 14)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.outline))
        .contentShape(.rect(cornerRadius: 16))
    }
}

/// いまの値と、それを変えるボタン。
struct LabeledAction<Actions: View>: View {
    let label: String
    let value: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                Text(value).font(.subheadline).foregroundStyle(Palette.textMuted).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) { actions }.fixedSize()
        }
    }
}

/// 片手の親指で押す、映像のまわりの操作。`state` は読み上げに使う（「入」「切」など）。
struct ToolButton: View {
    let icon: String
    let label: String
    var active = false
    var alert = false
    var state: String?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(alert ? .white : active ? Palette.onAccent : Palette.text)
                    .frame(width: 48, height: 48)
                    .background(alert ? Palette.live : active ? Palette.accent : Palette.surfaceHigh, in: .circle)
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Palette.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(state ?? "")
        .accessibilityAddTraits(.isButton)
    }
}

/// 映像の上に載せる短い表示。
struct Pill<Content: View>: View {
    var color = Palette.scrim
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(minHeight: 32)
            .background(color, in: .capsule)
    }
}

/// 起きていることと、次の一手。読み上げにも、出たときに伝える。
struct NoticeBar: View {
    let text: String
    var tone = NoticeTone.warning
    var icon: String?
    var actionTitle: String?
    /// 読み上げる文。時間の付く知らせでは、毎秒読み直さないように時間を外して渡す。
    var spoken: String?
    var action: () -> Void = {}

    private var background: Color {
        switch tone {
        case .info: Palette.surfaceHigh
        case .warning: Palette.warning
        case .danger: Palette.live
        }
    }

    private var foreground: Color {
        switch tone {
        case .info: Palette.text
        case .warning: Palette.onWarning
        case .danger: .white
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon ?? (tone == .info ? "info.circle.fill" : "exclamationmark.triangle.fill"))
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.bold))
                    .frame(minHeight: 44)
            }
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 14)
        .padding(.vertical, actionTitle == nil ? 11 : 2)
        .background(background, in: .rect(cornerRadius: 14))
        .onChange(of: spoken ?? text, initial: true) { AccessibilityNotification.Announcement(spoken ?? text).post() }
    }
}

/// 進行中の時間が付く知らせは、時間だけを毎秒変える。
struct NoticeView: View {
    let notice: ScreenNotice
    let nowMs: Int64
    let perform: (ScreenNotice.Action) -> Void

    var body: some View {
        NoticeBar(
            text: notice.text(atMs: nowMs), tone: notice.tone, icon: notice.icon,
            actionTitle: notice.action?.label, spoken: notice.text
        ) { if let action = notice.action { perform(action) } }
    }
}

/// 選択肢を横に並べたもの。1つだけ選ぶ。
struct Choice<Value: Hashable>: View {
    let options: [Value]
    let selected: Value?
    let label: (Value) -> String
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let on = option == selected
                Button { onSelect(option) } label: {
                    Text(label(option))
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(on ? Palette.onAccent : Palette.text)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 4)
                        .background(on ? Palette.accent : .clear, in: .rect(cornerRadius: 11))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Palette.surfaceHigh, in: .rect(cornerRadius: 14))
    }
}

/// 丸い札の選択。数が多いときは `FlowLayout` に並べる。
struct ChoiceChip: View {
    let title: String
    let selected: Bool
    var icon: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title).lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(selected ? Palette.onAccent : Palette.text)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(selected ? Palette.accent : Palette.surfaceHigh, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// つまみ。動かしているあいだは指の位置をそのまま見せ、離したら持ち主の値に戻る。
struct LabeledSlider: View {
    let label: String
    let value: Float
    var range: ClosedRange<Float> = 0...1
    /// 真ん中（0）に吸い付ける幅。「切ったつもりで切れていない」を防ぐ。
    var snapsToZero: Float = 0
    var text: (Float) -> String = { "\(Int(($0 * 100).rounded()))" }
    let onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    @State private var dragged: Float?

    private var shown: Float { min(max(dragged ?? value, range.lowerBound), range.upperBound) }

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(text(shown)).foregroundStyle(Palette.textMuted).monospacedDigit()
            }
            .font(.subheadline)
            Slider(
                value: Binding(get: { shown }, set: { next in
                    let snapped = abs(next) < snapsToZero ? 0 : next
                    dragged = snapped
                    onChange(snapped)
                }),
                in: range
            ) { editing in
                if editing { return }
                onEnd()
                dragged = nil
            }
            .accessibilityLabel(label)
            .accessibilityValue(text(shown))
        }
    }
}

struct SwitchRow: View {
    let title: String
    var note: String?
    let isOn: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        // 関数をそのまま渡さず、必ず { } で包む。Xcode 26.6 の Swift 6.3.3 は、`Binding` へ関数を渡すと落ちる（docs/decisions.md）。
        Toggle(isOn: Binding(get: { isOn }, set: { onChange($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note { Text(note).font(.subheadline).foregroundStyle(Palette.textMuted) }
            }
        }
        .tint(Palette.accent)
        .frame(minHeight: 44)
    }
}

struct SectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.accent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 補足の1文。
struct Note: View {
    let text: String
    var color = Palette.textMuted

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    var note: String?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            if let note { Text(note) }
        }
    }
}

/// 幅に入らなければ次の行へ送る並べ方。
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(width, subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, arrange(bounds.width, subviews).places) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (places: [CGRect], width: CGFloat, height: CGFloat) {
        var places: [CGRect] = []
        var (x, y, line, widest) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                (x, y, line) = (0, y + line + spacing, 0)
            }
            places.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (places, widest, y + line)
    }
}

/// 操作の板。縦持ちでは下から、横持ちでは右から出す。映像を隠さないように、外側は暗くしない。
struct Panel<Content: View>: View {
    let title: String
    let onClose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("閉じる")
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .padding(.top, 10)
            ScrollView {
                VStack(spacing: 14) { content }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.surface)
        .overlay(alignment: .top) { MessageView() }
    }
}

extension View {
    /// 映像の上に出す板。`item` を nil にすると閉じる。
    func panel<Item: Identifiable, Content: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        modifier(PanelPresenter(item: item, panel: content))
    }
}

private struct PanelPresenter<Item: Identifiable, PanelContent: View>: ViewModifier {
    @Binding var item: Item?
    let panel: (Item) -> PanelContent

    /// 横持ちの iPhone では、下から出すと映像が全部隠れる。
    @Environment(\.verticalSizeClass) private var height

    private var sideways: Bool { height == .compact }

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { sideways ? nil : item }, set: { if !sideways { item = $0 } })) { item in
                panel(item)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Palette.surface)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .overlay(alignment: .trailing) {
                if sideways, let item {
                    panel(item)
                        .frame(width: 380)
                        .clipShape(.rect(topLeadingRadius: 24, bottomLeadingRadius: 24))
                        .background(Palette.surface.ignoresSafeArea())
                        .transition(.move(edge: .trailing))
                }
            }
            .animation(.snappy, value: sideways && item != nil)
    }
}

/// 操作の結果の短い知らせ。親指の届く下側の操作を隠さないように上に出し、触るのは受けない。
struct MessageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let text = model.message {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Palette.background)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Palette.text, in: .rect(cornerRadius: 14))
                .padding(.horizontal, 20)
                .padding(.top, 60)
                .allowsHitTesting(false)
                .task(id: text) {
                    AccessibilityNotification.Announcement(text).post()
                    guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                    model.messageShown(text)
                }
        }
    }
}

extension View {
    /// 映像の無い画面の共通の枠。
    func page(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .toolbarBackground(Palette.background, for: .navigationBar)
    }

    func card() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(Palette.surface, in: .rect(cornerRadius: 20))
    }

    func field() -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 12)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.outline))
    }
}
