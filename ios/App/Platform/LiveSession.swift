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
    /// 出している印の番号。印そのものは OS の並びから引く（スレッドをまたいで持ち回れないため）。
    private var activityId: String?
    private var shown: LockScreenState?

    /// 取り消すまで続ける。変わったときだけ OS に渡す。
    func run(_ controller: LiveController, clock: any LiveClock) async {
        // 前の回が途中で落ちていたら、印だけが残っている。
        await Self.endAll()
        var startedAt: Int64?
        var wasActive = false
        for await status in controller.status.values() {
            startedAt = status.stage == .live ? startedAt ?? (clock.epochMs() - (clock.monotonicMs() - (status.startedAtMs ?? clock.monotonicMs()))) : nil
            let state = startedAt.flatMap { LockScreenState(status, startedAtEpochMs: $0) }
            // OS は8時間で印を終わらせ、裏にいるアプリには出し直しを許さない。画面に戻ったときに、消えていれば出し直す。
            let isActive = UIApplication.shared.applicationState == .active
            if isActive, !wasActive, state != nil, !isShowing {
                activityId = nil
                shown = nil
                await Self.endAll()
            }
            wasActive = isActive
            guard state != shown else { continue }
            shown = state
            await show(state)
        }
    }

    private var isShowing: Bool { Activity<LiveAttributes>.activities.contains { $0.id == activityId && $0.activityState == .active } }

    private func show(_ state: LockScreenState?) async {
        guard let state else {
            activityId = nil
            return await Self.endAll()
        }
        let next = LiveAttributes.ContentState(
            startedAt: Date(timeIntervalSince1970: Double(state.startedAtEpochMs) / 1_000), reconnecting: state.reconnecting, micMuted: state.micMuted
        )
        if let activityId {
            await Self.update(activityId, next)
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            activityId = (try? Activity.request(attributes: LiveAttributes(), content: ActivityContent(state: next, staleDate: nil)))?.id
        }
    }

    private nonisolated static func update(_ id: String, _ state: LiveAttributes.ContentState) async {
        for activity in Activity<LiveAttributes>.activities where activity.id == id { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    private nonisolated static func endAll() async {
        for activity in Activity<LiveAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}
