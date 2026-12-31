import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 省電力表示。画面をほぼ消して、熱と電池を抑える。配信は続く。
/// ポケットの中で触れても何も起きないように、長押しだけで戻る。異常があるときだけ、字の色を変える。
struct DimScreen: View {
    let onWake: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var before: CGFloat?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let status = model.status
            let minute = Int(model.nowMs / 60_000)
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    Rectangle().fill(status.publish.isLive ? Paint.red : .yellow).frame(width: 10, height: 10)
                    if let started = status.startedAtMs {
                        Text(clockText(ms: model.nowMs - started)).textStyle(.value)
                    }
                }
                .foregroundStyle(Paint.text2)
                ForEach(dimLines(status), id: \.self) {
                    Text($0).textStyle(.row).foregroundStyle(Paint.yellow).multilineTextAlignment(.center).padding(.horizontal, 32)
                }
                HStack(spacing: 12) {
                    LineIcon(status.micMuted ? .micOff : .mic, label: status.micMuted ? "マイクは切れています" : "マイクは入っています")
                        .foregroundStyle(status.micMuted ? Paint.danger : .text2)
                    if let percent = model.device.batteryPercent { Text("\(percent)%").monospacedDigit() }
                }
                Text("長押しで戻る").textStyle(.note)
            }
            .foregroundStyle(Paint.text2)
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
