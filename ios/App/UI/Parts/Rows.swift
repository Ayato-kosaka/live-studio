import SwiftUI

extension View {
    /// 行の下の区切り。
    func groove() -> some View { overlay(alignment: .bottom) { Paint.groove.frame(height: Space.hairline) } }
}

/// 設定の行。右に値・矢印を置く。`action` が無ければ、押せない行。
struct SettingRow: View {
    let title: String
    var note: String?
    var icon: AppIcon?
    var value: String?
    var badge = false
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { SettingLabel(title: title, note: note, icon: icon, value: value, badge: badge) }.buttonStyle(PressStyle())
        } else {
            SettingLabel(title: title, note: note, icon: icon, value: value, badge: badge, next: false).accessibilityElement(children: .combine)
        }
    }
}

/// `SettingRow` と同じ見た目。リンクなど、OS の部品がボタンを持つときに使う。
struct SettingLabel: View {
    let title: String
    var note: String?
    var icon: AppIcon?
    var value: String?
    var badge = false
    var next = true

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.rowEdge) private var edge
    @TextScale private var scale

    var body: some View {
        // 字を大きくしていると横に並ばないので、値を下に置く。
        let stacked = scale > 1.3
        HStack(spacing: 0) {
            if let icon { LineIcon(icon).padding(.trailing, 13) }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).textStyle(.row)
                if let note { Words(note, .note).foregroundStyle(Paint.text2) }
                if let value, stacked { Words(value, .row).foregroundStyle(Paint.text2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if badge { NewsMark().padding(.leading, 8).accessibilityLabel("新しいお知らせ") }
            if let value, !stacked {
                Words(value, .row).foregroundStyle(Paint.text2).multilineTextAlignment(.trailing).frame(maxWidth: 160, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 12)
            }
            if next { LineIcon(.next, size: 20).foregroundStyle(Paint.text2).padding(.leading, 6) }
        }
        .foregroundStyle(isEnabled ? Paint.text : .text2)
        .multilineTextAlignment(.leading)
        .padding(.vertical, 9)
        .padding(.horizontal, edge)
        .frame(minHeight: Space.row)
        .contentShape(.rect)
        .groove()
    }
}

/// 入と切。行のどこを押しても替わる。
struct SwitchRow: View {
    let title: String
    var note: String?
    let isOn: Bool
    let onChange: (Bool) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.rowEdge) private var edge

    var body: some View {
        Button { onChange(!isOn) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).textStyle(.row)
                    if let note { Words(note, .note).foregroundStyle(Paint.text2) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(isOn ? "入" : "切").textStyle(.button)
                SwitchMark(on: isOn)
            }
            .foregroundStyle(isEnabled ? Paint.text : .text2)
            .padding(.vertical, 7)
            .padding(.horizontal, edge)
            .frame(minHeight: Space.row)
            .contentShape(.rect)
            .groove()
        }
        .buttonStyle(PressStyle())
        // 読み上げには、OS の入切として見せる。
        .accessibilityRepresentation {
            // 関数をそのまま渡さず、必ず { } で包む。Xcode 26.6 の Swift 6.3.3 は、`Binding` へ関数を渡すと落ちる（docs/decisions.md）。
            Toggle(isOn: Binding(get: { isOn }, set: { onChange($0) })) {
                Text(title)
                if let note { Text(note) }
            }
        }
    }
}

/// 端末の形の溝を、四角が上下に動く。色だけでなく、四角の位置でも分かるようにする。
private struct SwitchMark: View {
    let on: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ink = isEnabled ? Paint.button : .text2
        ZStack(alignment: on ? .top : .bottom) {
            Rectangle().fill(on ? ink : .clear).strokeBorder(ink, lineWidth: Space.outline)
            Rectangle().fill(on ? Paint.buttonText : .clear).strokeBorder(on ? .buttonText : ink, lineWidth: Space.outline).frame(height: 16).padding(4)
        }
        .frame(width: 28, height: 42)
        .animation(reduceMotion ? nil : Motion.restore, value: on)
    }
}

/// 選択肢を横に並べたもの。1つだけ選ぶ。
struct Choice<Value: Hashable>: View {
    let options: [Value]
    let selected: Value?
    let label: (Value) -> String
    let onSelect: (Value) -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let on = option == selected
                Button { onSelect(option) } label: {
                    Text(label(option))
                        .textStyle(.row)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(on ? Paint.buttonText : isEnabled ? .text : .text2)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: Space.touch, maxHeight: .infinity)
                        .background(on ? Paint.button : .clear)
                        .overlay(alignment: .top) { if on { SelectedMark() } }
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Paint.sunk)
        .clipShape(.button)
    }
}

/// 札の選択。数が多いときは `FlowLayout` に並べる。
struct ChoiceChip: View {
    let title: String
    let selected: Bool
    var icon: AppIcon?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon { LineIcon(icon, size: 20) }
                Text(title).textStyle(.row).lineLimit(1)
            }
            .foregroundStyle(selected ? Paint.buttonText : .text)
            .padding(.horizontal, 14)
            .frame(minHeight: Space.touch)
            .background(selected ? Paint.button : .sunk)
            .overlay(alignment: .top) { if selected { SelectedMark() } }
            .clipShape(.button)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// いまの値と、それを変えるボタン。
struct LabeledAction<Actions: View>: View {
    let label: String
    let value: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(label).textStyle(.row)
                Words(value, .note).foregroundStyle(Paint.text2).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) { actions }.fixedSize()
        }
    }
}

struct SectionTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .textStyle(.row)
            .foregroundStyle(Paint.text2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 補足の1文。
struct Note: View {
    let text: String
    var color = Paint.text2

    var body: some View { Words(text, .note).foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading) }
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
