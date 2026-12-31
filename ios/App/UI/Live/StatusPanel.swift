import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 配信の状態の数字。
struct StatusPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.status
        BottomPanel(title: "配信の状態", onClose: onClose) {
            if let quality = status.quality {
                fact("画質", "\(resolutionText(quality.resolution))・\(quality.fps)コマ", note: qualityNote(quality))
            }
            fact("送っている量", speedText(kbps: status.sentKbps), note: reconnects(status.publish))
            if status.delayMs > 0 { fact("遅らせている長さ", "\(status.delayMs / 1_000)秒") }
            if let percent = model.device.batteryPercent { fact("電池", "\(percent)%", note: model.device.charging == true ? "充電しています" : nil) }
            if case .on(_, let bytes, _, let remainingSec) = status.recording {
                fact("録画", sizeText(bytes: bytes), note: "あと約\(durationText(ms: remainingSec * 1_000))撮れます")
            }
        }
    }

    private func qualityNote(_ quality: QualityState) -> String? {
        if let heat = model.status.heatText { "\(heat)冷めると戻ります。" } else if quality.limits.contains(.network) {
            "回線に合わせて下げています。空くと戻ります。"
        } else { nil }
    }

    private func reconnects(_ state: PublishState) -> String? {
        if case .live(_, let count) = state, count > 0 { "この配信でつなぎ直した回数 \(count)" } else { nil }
    }

    private func fact(_ label: String, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).foregroundStyle(Paint.text2)
                Spacer()
                Text(value).textStyle(.row)
            }
            if let note { Note(text: note) }
        }
        .accessibilityElement(children: .combine)
    }
}
