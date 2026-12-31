import SwiftUI

/// 画面の内側を向いた角。映像の上の板は、この1つだけを斜めに切る。ほかの角は 0。
struct CutShape: InsettableShape {
    enum Corner { case topLeading, topTrailing, bottomLeading, bottomTrailing }

    var corner = Corner.bottomTrailing
    var cut = Space.cut
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset)
        let cut = min(cut, rect.width, rect.height)
        func edge(_ at: Corner, _ x: CGFloat, _ y: CGFloat, _ before: CGVector, _ after: CGVector) -> [CGPoint] {
            corner == at ? [CGPoint(x: x + before.dx * cut, y: y + before.dy * cut), CGPoint(x: x + after.dx * cut, y: y + after.dy * cut)] : [CGPoint(x: x, y: y)]
        }
        return Path { path in
            path.addLines(
                edge(.topLeading, rect.minX, rect.minY, CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0))
                    + edge(.topTrailing, rect.maxX, rect.minY, CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1))
                    + edge(.bottomTrailing, rect.maxX, rect.maxY, CGVector(dx: 0, dy: -1), CGVector(dx: -1, dy: 0))
                    + edge(.bottomLeading, rect.minX, rect.maxY, CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: -1))
            )
            path.closeSubpath()
        }
    }

    func inset(by amount: CGFloat) -> CutShape { CutShape(corner: corner, cut: cut, inset: inset + amount) }
}

extension Shape where Self == RoundedRectangle {
    /// ボタンの形。
    static var button: RoundedRectangle { RoundedRectangle(cornerRadius: Space.corner, style: .circular) }
}

/// 映像の上に載せる短い表示。
struct SlabTag<Content: View>: View {
    var color = Paint.slab
    var corner = CutShape.Corner.bottomTrailing
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .textStyle(.key)
            .foregroundStyle(Paint.white)
            .padding(.horizontal, 13)
            .padding(.vertical, 5)
            .frame(minHeight: 32)
            .background(color, in: CutShape(corner: corner, cut: Space.cutComment))
            .contentShape(.rect)
    }
}

/// 字の無い、映像の上のボタン。`label` は読み上げる名前。
struct SlabIcon: View {
    let icon: AppIcon
    let label: String
    var badge = false
    var corner = CutShape.Corner.bottomTrailing
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LineIcon(icon)
                .foregroundStyle(Paint.white)
                .frame(width: Space.touch, height: Space.touch)
                .background(Paint.slab, in: CutShape(corner: corner))
                .overlay(alignment: .topTrailing) { if badge { NewsMark().padding(6) } }
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(badge ? "\(label)（新しいお知らせがあります）" : label)
    }
}

/// 新しいお知らせの印。
struct NewsMark: View {
    var body: some View { Rectangle().fill(Paint.yellow).strokeBorder(Paint.ink, lineWidth: 1.75).frame(width: 10, height: 10) }
}

/// 押しているあいだだけ、少し沈める。
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1).animation(Motion.press, value: configuration.isPressed)
    }
}

/// 選んだ物の上の縁に置く、下向きの黄色い指標。明るい面の上の黄は見えないので、いつも墨の縁を付ける。
struct SelectedMark: View {
    var body: some View {
        MarkShape().fill(Paint.yellow).stroke(Paint.ink, lineWidth: 1.75).frame(width: 12, height: 6).accessibilityHidden(true)
    }

    private struct MarkShape: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.addLines([CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.midX, y: rect.maxY)])
                path.closeSubpath()
            }
        }
    }
}

extension View {
    /// 映像や見取り図の上で、いま選んでいる所を囲む枠。どんな絵の上でも見えるように、黄の内側に墨を重ねる。
    /// `out` だけ外へ広げると、小さい物の中身に枠がかからない。
    func markFrame(_ on: Bool = true, out: CGFloat = 0) -> some View {
        overlay {
            if on {
                ZStack {
                    Rectangle().strokeBorder(Paint.ink, lineWidth: 4)
                    Rectangle().strokeBorder(Paint.yellow, lineWidth: 2)
                }
                .padding(-out)
            }
        }
    }
}
