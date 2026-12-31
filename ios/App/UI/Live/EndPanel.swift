import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 終える前の確かめ。続けるほうを、いちばん大きく、押しやすい所に置く。
struct EndPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    private func end(complete: Bool, rest: Bool) {
        onClose()
        model.end(completeBroadcast: complete, sendingRest: rest)
    }

    var body: some View {
        let status = model.status
        let delayed = status.delayMs > 0
        BottomPanel(title: "配信を終えますか", onClose: onClose) {
            VStack(alignment: .leading, spacing: 6) {
                if let started = status.startedAtMs {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let time = clockText(ms: model.nowMs - started)
                        Words(status.viewers.map { "\(time) 配信して、いま \(countText($0)) 人が見ています。" } ?? "\(time) 配信しました。")
                    }
                }
                let owed = model.gifts.owed.count
                if owed > 0 { Words("お礼まだの投げ銭・加入が \(owed) 件あります。") }
            }
            .foregroundStyle(Paint.text2)
            .frame(maxWidth: .infinity, alignment: .leading)
            if delayed { Words("遅らせている \(status.delayMs / 1_000) 秒ぶんが、まだ視聴者に届いていません。", .row).frame(maxWidth: .infinity, alignment: .leading) }
            if let broadcast = status.broadcast { ActingChannel(broadcastTitle: broadcast.title) }
            Button(action: onClose) {
                Text("配信を続ける")
                    .textStyle(.heading)
                    .foregroundStyle(Paint.buttonText)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .background(Paint.button, in: .button)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            if status.broadcast != nil {
                Button { end(complete: false, rest: false) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("別の端末で続ける").textStyle(.button)
                        Text("配信は残します。別の端末の「続きから」で、同じ URL のまま続けられます。").textStyle(.small).foregroundStyle(Paint.text2)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, Space.edge)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                    .overlay { RoundedRectangle.button.strokeBorder(Paint.text, lineWidth: Space.outline) }
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
            }
            VStack(alignment: .leading, spacing: Space.button) {
                PrimaryButton(title: delayed ? "残りを送ってから終える" : "配信を終える", color: Paint.red) { end(complete: true, rest: delayed) }
                    .accessibilityIdentifier("endBroadcast")
                if delayed { SecondaryButton(title: "残りを捨てて、すぐ終える", color: .danger) { end(complete: true, rest: false) } }
            }
            // 「続ける」と押し間違えないように、離して、短くする。
            .modifier(Short(share: delayed ? 0.75 : 0.62))
            .padding(.top, 24)
        }
    }
}

/// 幅の一部だけを使って、左に寄せる。
private struct Short: ViewModifier {
    let share: CGFloat
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .frame(width: width > 0 ? width * share : nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
