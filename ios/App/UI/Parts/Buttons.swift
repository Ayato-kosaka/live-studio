import SwiftUI

/// 画面の主なボタン。1つの画面に1つだけ。`color` に赤を渡すのは、配信を始める・終えるときだけ。
struct PrimaryButton: View {
    let title: String
    var icon: AppIcon?
    var color = Paint.button
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    private var content: Paint { !isEnabled ? .text2 : color == .button ? .buttonText : color == .yellow ? .ink : .white }

    var body: some View {
        Button(action: action) {
            ButtonFace(title: title, icon: icon)
                .foregroundStyle(content)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(isEnabled ? color : Paint.sunk, in: .button)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }
}

struct SecondaryButton: View {
    let title: String
    var icon: AppIcon?
    var color = Paint.text
    let action: () -> Void

    var body: some View {
        Button(action: action) { SecondaryLabel(title: title, icon: icon, color: color) }.buttonStyle(PressStyle())
    }
}

/// `SecondaryButton` と同じ見た目。共有・写真を選ぶなど、OS の部品がボタンを持つときに使う。
struct SecondaryLabel: View {
    let title: String
    var icon: AppIcon?
    var color = Paint.text

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        ButtonFace(title: title, icon: icon)
            .foregroundStyle(isEnabled ? color : Paint.text2)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 50)
            .overlay { RoundedRectangle.button.strokeBorder(isEnabled ? color : Paint.groove, lineWidth: Space.outline) }
            .contentShape(.rect)
    }
}

private struct ButtonFace: View {
    let title: String
    let icon: AppIcon?

    var body: some View {
        HStack(spacing: 9) {
            if let icon { LineIcon(icon, size: 22) }
            Text(title).textStyle(.button).multilineTextAlignment(.center)
        }
        .padding(.vertical, 10)
    }
}

/// 映像のまわりの操作。続けて並べ、板（`Paint.slab`）の上に置く。`state` は読み上げに使う（「入」「切」など）。
/// 切になったこと・動いていることは、`active` で明るい板に替えて示す。
struct ToolButton: View {
    let icon: AppIcon
    let label: String
    var active = false
    var state: String?
    /// 名前の長いボタンを並べる板では2行にする。
    var lines = 1
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                LineIcon(icon)
                Text(label).textStyle(.key).multilineTextAlignment(.center).lineLimit(lines)
            }
            .foregroundStyle(!isEnabled ? Paint.text2 : active ? .buttonText : .text)
            .opacity(isEnabled ? 1 : 0.5)
            .padding(.horizontal, 2)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(active ? Paint.button : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(state ?? "")
        .accessibilityAddTraits(.isButton)
        // 小さい字のまま大きくしないので、大きい文字を使う人には、長く押すと名札が出るようにする。
        .accessibilityShowsLargeContentViewer { Text(label) }
    }
}

/// 盤面と画面の、字の無いボタン。
struct PageIcon: View {
    let icon: AppIcon
    let label: String
    var color = Paint.text
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            LineIcon(icon)
                .foregroundStyle(isEnabled ? color : Paint.text2)
                .opacity(isEnabled ? 1 : 0.5)
                .frame(width: Space.touch, height: Space.touch)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }
}
