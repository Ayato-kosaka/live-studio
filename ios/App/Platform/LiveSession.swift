import ActivityKit
import AVFoundation
import LiveApp
import LiveCore
import UIKit

/// 配信のあいだ、画面を消さず、アプリを離れても音で配信を続けられるようにする。
struct LiveSession: LiveHost {
    /// マイクを使い、BGM とほかのアプリの音も止めない。起動のときに1回だけ決める。
    static func prepareSound() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP])
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
    }

    func enter() async -> Bool {
        guard await UIApplication.shared.applicationState != .background else { return false }
        await MainActor.run { UIApplication.shared.isIdleTimerDisabled = true }
        // 通話中は使えない。そのときも無音で始められ、通話が終わればマイクの側が開き直す。
        try? AVAudioSession.sharedInstance().setActive(true)
        return true
    }

    func leave() async {
        await MainActor.run { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

/// ロック画面と Dynamic Island に、配信中の印を出す（PF-067）。出せなくても、配信には関わらない。
@MainActor
final class LockScreen {
    private var activity: Activity<LiveAttributes>?
    private var shown: LockScreenState?

    /// 取り消すまで続ける。変わったときだけ OS に渡す。
    func run(_ controller: LiveController, clock: any LiveClock) async {
        // 前の回が途中で落ちていたら、印だけが残っている。
        for left in Activity<LiveAttributes>.activities { await left.end(nil, dismissalPolicy: .immediate) }
        var startedAt: Int64?
        for await status in controller.status.values() {
            startedAt = status.stage == .live ? startedAt ?? (clock.epochMs() - (clock.monotonicMs() - (status.startedAtMs ?? clock.monotonicMs()))) : nil
            let state = startedAt.flatMap { LockScreenState(status, startedAtEpochMs: $0) }
            guard state != shown else { continue }
            shown = state
            await show(state)
        }
    }

    private func show(_ state: LockScreenState?) async {
        guard let state else {
            await activity?.end(nil, dismissalPolicy: .immediate)
            activity = nil
            return
        }
        let content = ActivityContent(state: LiveAttributes.ContentState(
            startedAt: Date(timeIntervalSince1970: Double(state.startedAtEpochMs) / 1_000), reconnecting: state.reconnecting, micMuted: state.micMuted
        ), staleDate: nil)
        if let activity {
            await activity.update(content)
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            activity = try? Activity.request(attributes: LiveAttributes(), content: content)
        }
    }
}
