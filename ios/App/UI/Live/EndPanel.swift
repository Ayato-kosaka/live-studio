import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 終える前の確かめ。
struct EndPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    private func end(complete: Bool, rest: Bool) {
        onClose()
        model.end(completeBroadcast: complete, sendingRest: rest)
    }

    var body: some View {
        let status = model.status
        BottomPanel(title: "配信を終えますか", onClose: onClose) {
            if let started = status.startedAtMs {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text("ここまで \(durationText(ms: model.nowMs - started))")
                        .foregroundStyle(Paint.text2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let broadcast = status.broadcast { ActingChannel(broadcastTitle: broadcast.title) }
            PrimaryButton(title: "配信を終える", color: Paint.red) { end(complete: true, rest: status.delayMs > 0) }
                .accessibilityIdentifier("endBroadcast")
            if status.delayMs > 0 {
                Note(text: "残りの\(status.delayMs / 1_000)秒を送ってから終わります。")
                SecondaryButton(title: "残りを送らずに終える") { end(complete: true, rest: false) }
            }
            if status.broadcast != nil {
                SecondaryButton(title: "この端末だけ止める") { end(complete: false, rest: false) }
                Note(text: "配信は残ります。別の端末の「続きから」で、同じ URL のまま続けられます。")
            }
            SecondaryButton(title: "配信を続ける", action: onClose)
        }
    }
}
