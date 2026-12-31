import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 暗い画面。ほぼ消して、熱と電池を抑える。配信は続く。
/// ポケットの中で触れても何も起きないように、長押しだけで戻る。異常があるときだけ、字の色を変える。
struct DimScreen: View {
    let onWake: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var before: CGFloat?

    /// 真っ黒の上で読めて、光る量の少ない灰色。
    private static let quiet = Color(hex: 0x7C868E)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let minute = Int(model.nowMs / 60_000)
            words
                // 有機 EL の焼き付きを避けるため、1分ごとに場所をずらす。
                .offset(x: CGFloat(minute % 5 * 10 - 20), y: CGFloat(minute % 7 * 14 - 42))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .onVideo()
        .contentShape(.rect)
        .onLongPressGesture(minimumDuration: 0.6, perform: onWake)
        .accessibilityAction(named: "画面を戻す", onWake)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { darken() }
        .onDisappear { restore() }
        .onChange(of: phase) { if phase == .active { darken() } else { restore() } }
    }

    private var words: some View {
        let status = model.status
        let connected = status.publish.isLive
        let gifts = model.gifts
        return ViewThatFits(in: .vertical) {
            column(status, connected, gifts, note: true)
            column(status, connected, gifts, note: false)
        }
        .padding(.horizontal, 32)
    }

    private func column(_ status: LiveStatus, _ connected: Bool, _ gifts: Gifts, note: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Rectangle().fill(connected ? StudioTokens.red : Self.quiet).frame(width: 11, height: 11)
                Text(connected ? "配信中" : "途切れ").textStyle(.row)
            }
            if let started = status.startedAtMs {
                Text(clockText(ms: model.nowMs - started))
                    .font(.custom(TextFont.numberSemiBold, fixedSize: 78).monospacedDigit())
                    .foregroundStyle(Color(hex: 0x9AA29E))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.vertical, -12)
            }
            Words(numbers(status), .heading)
            LineIcon(status.micMuted ? .micOff : .mic, size: 22, label: status.micMuted ? "マイクは切れています" : "マイクは入っています")
                .foregroundStyle(status.micMuted ? SurfaceColors.video.danger : Self.quiet)
            ForEach(dimLines(status), id: \.self) { Text($0).textStyle(.button).foregroundStyle(Paint.danger) }
            if let gift = gifts.latest {
                Words([gift.amount?.display ?? gift.headline, gift.author?.displayName].compactMap(\.self).joined(separator: "　"), .heading).foregroundStyle(Paint.yellow).lineLimit(2)
            }
            if !gifts.owed.isEmpty { Words("お礼まだ \(gifts.owed.count)件", .row).foregroundStyle(Paint.yellow) }
            if note { Text("投げ銭と回線切れは、ここに出ます。\n長く押すと、元の明るさに戻ります。").textStyle(.note).padding(.top, 20) } else { Text("長く押すと、戻ります").textStyle(.note) }
        }
        .foregroundStyle(Self.quiet)
    }

    private func numbers(_ status: LiveStatus) -> String {
        [status.viewers.map { "\(countText($0))人" }, timeText(epochMs: model.services.parts.clock.epochMs()), model.device.batteryPercent.map { "電池 \($0)%" }]
            .compactMap(\.self).joined(separator: "　")
    }

    private var screen: UIScreen? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first }

    private func darken() {
        guard before == nil, let screen else { return }
        before = screen.brightness
        screen.brightness = 0.01
    }

    private func restore() {
        if let before { screen?.brightness = before }
        before = nil
    }
}
