import Foundation
import LiveCore
import LiveMediaCore
import LiveStream
import Observation

public enum Screen: Hashable, Sendable {
    case comments
    case restrictions
    case scenes
    case sceneEditor
    /// 編集中の場面に足す物を選ぶ。
    case parts
    case stickers
    case frames
    /// 始まりに流す場面と、その長さ。渡すのは場面の番号。
    case opening(String)
    case assets
    case settings
    case quality
    case handSettings
    case lookSettings
    /// 規約と、許可の取り消し方の入口。
    case rules
    case notices
    case feedback
    case recaps
    case reservations
    /// 予約を作る。
    case plan
    case setup
    case externalCamera
    case screenShare
    case companion
    case companionRemote
    case recap(String)
    case recapNumbers(String)
    case recapImage(String)
    case licenses
    case legal(LegalDocument)
    case revoke
}

/// ログインしているチャンネルと、続きから配信できる枠・予約した枠。
public struct AccountState: Equatable, Sendable {
    public var channel: MyChannel?
    public var active: [Broadcast] = []
    public var upcoming: [Broadcast] = []
    public var loading = false
    public var problem: String?
}

/// 画面が見る値と、画面からの頼みの全部。枠組み（SwiftUI）に頼らないので、Linux で試せる。
///
/// 値は、持ち主（進行・設定・場面など）が変えたものを写すだけ。画面は、ここの値を直接は変えない。
@MainActor
@Observable
public final class AppModel {
    static let notSaved = "保存できませんでした"
    static let notErased = "一部を消せませんでした。空き容量を増やして、開き直してください。"

    @ObservationIgnored public let services: AppServices
    @ObservationIgnored public let moderation: Moderation?
    /// 書いている途中の設定の数。
    @ObservationIgnored private var saving = 0
    /// 途中のチャンネルの読み取り。
    @ObservationIgnored var accountTask: Task<Void, Never>?
    @ObservationIgnored private var mirrors: [Task<Void, Never>] = []
    @ObservationIgnored private let orders: AsyncStream<@Sendable (LiveController) async -> Void>.Continuation

    // 写した値
    public private(set) var status: LiveStatus
    public private(set) var device: DeviceState
    public private(set) var settings: AppSettings
    /// 配信中は変わらない。
    public private(set) var remote: RemoteConfig
    public private(set) var scenes: SceneCollection
    private var savedRecaps: [Recap]
    public private(set) var assets: [Asset]
    public private(set) var suggestion: StartSuggestion?
    public private(set) var hasKey: Bool
    public private(set) var auth = AuthState.signedOut
    public private(set) var chat = ChatHubState()
    public private(set) var comments: [ChatEvent] = []
    public private(set) var pinned: ChatEvent?
    public private(set) var suspects: [SpamSuspect] = []
    public private(set) var restrictions: [Restriction] = []
    /// 見えないようにした人。
    public private(set) var hidden: [ChatAuthor] = []
    public private(set) var microphones: [AudioInput] = []
    public private(set) var externalCamera = ExternalCameraState.off

    // 画面だけのもの
    /// 開いているあいだに、規約に同意した。
    var agreed = false
    /// 開いている画面。空なら、準備か配信中の画面。
    public var path: [Screen] = []
    /// 操作の結果を短く知らせる。
    public private(set) var message: String?
    public internal(set) var account = AccountState()
    /// このチャンネルの管理者（F-33）。読めていなければ nil。
    public internal(set) var moderators: [Moderator]?
    /// YouTube に残っている、終えた配信（F-34）。
    public internal(set) var past: [Broadcast]?
    public internal(set) var categories: [VideoCategory] = []
    public private(set) var interrupted: OpenSession?
    public private(set) var profile: StreamProfile?
    /// 編集中の場面。画面の向きが変わっても失わないように、ここに持つ。
    public var draft: SceneDraft?

    /// 別の端末から操作される側と、操作する側（F-19）。使えない版では nil。
    @ObservationIgnored public private(set) lazy var desk = services.companion.map {
        CompanionDesk($0, clock: services.parts.clock, status: { [unowned self] in companionStatus }, apply: { [weak self] in self?.apply($0) })
    }
    @ObservationIgnored public private(set) lazy var companionRemote = services.companion.map {
        CompanionRemote($0, clock: services.parts.clock, name: services.app.deviceName)
    }

    public init(_ services: AppServices) {
        self.services = services
        let (controller, parts) = (services.controller, services.parts)
        moderation = parts.liveApi.flatMap { api in parts.chat.map { Moderation(api: api, hub: $0, clock: parts.clock) } }
        status = controller.status.value
        device = services.device.state.value
        settings = services.settings.value
        remote = controller.remote.value
        scenes = services.scenes.value
        savedRecaps = services.history.recaps.value
        assets = services.assets.assets.value
        hasKey = services.keys.hasKey.value
        // 押した順に1つずつ渡す。別々の仕事にすると、続けて押したときに順が入れ替わる。
        let (stream, orders) = AsyncStream.makeStream(of: (@Sendable (LiveController) async -> Void).self)
        self.orders = orders
        mirrors = [Task { for await order in stream { await order(controller) } }]
        mirror(controller.status) { me, status in
            let before = me.status
            me.status = status
            me.onStatus(before)
        }
        mirror(services.device.state) { $0.device = $1 }
        mirror(services.settings.state) { me, saved in
            if me.saving == 0 { me.settings = saved }
            Task { await services.assets.use(services.settings.value) }
        }
        mirror(controller.remote) { me, remote in
            me.remote = remote
            if !remote.isOn(.companion) { me.desk?.turn(false) }
        }
        mirror(services.scenes.collection) { $0.scenes = $1 }
        mirror(services.history.recaps) { $0.savedRecaps = $1 }
        mirror(services.assets.assets) { $0.assets = $1 }
        mirror(controller.suggestion) { $0.suggestion = $1 }
        mirror(controller.suspects) { $0.suspects = $1 }
        mirror(services.keys.hasKey) { $0.hasKey = $1 }
        mirror(parts.engine.audioInputs) { $0.microphones = $1 }
        mirror(parts.engine.externalCamera) { $0.externalCamera = $1 }
        if let chat = parts.chat {
            mirror(chat.state) { $0.chat = $1 }
            mirror(chat.display) { $0.comments = $1.events }
            mirror(chat.pinned) { $0.pinned = $1 }
            mirror(chat.hidden) { $0.hidden = $1 }
        }
        if let moderation { mirror(moderation.restrictions) { $0.restrictions = $1 } }
        if let signIn = services.signIn {
            mirror(signIn.state) { me, state in
                me.auth = state
                if state == .signedIn { if me.hasConsented { me.refreshAccount() } } else {
                    me.account = AccountState()
                    me.past = nil
                }
            }
        }
        if hasConsented { keepRemoteFresh() }
        Task { interrupted = await controller.interrupted() }
    }

    /// 同意の前に止めておいた通信を始める。
    func beginOnline() {
        keepRemoteFresh()
        if auth == .signedIn { refreshAccount() }
    }

    private func keepRemoteFresh() {
        mirrors.append(Task { [services] in await services.remote.keepFresh(clock: services.parts.clock) })
    }

    /// 写すのをやめる。アプリでは呼ばない（画面の試しと試験のため）。
    public func close() {
        mirrors.forEach { $0.cancel() }
        orders.finish()
    }

    private func mirror<Value: Sendable>(_ value: StateValue<Value>, _ write: @escaping @MainActor (AppModel, Value) -> Void) {
        mirrors.append(Task { [weak self] in
            for await next in value.values() {
                guard let self else { return }
                write(self, next)
            }
        })
    }

    private func onStatus(_ before: LiveStatus) {
        // 配信が終わったら、止めた人の一覧を残さない。
        if status.stage == .preparing, before.stage != .preparing {
            moderation?.clear()
            // 隠した人は、配信が終わったら忘れる。
            hidden.forEach(show)
            moderators = nil
        }
        if status.notRecorded, !before.notRecorded { say("配信の記録を保存できません。配信は続いています。") }
        if let id = status.finishedRecapId, id != before.finishedRecapId {
            path = [.recap(id)]
            order { await $0.recapShown() }
        }
    }

    /// 終わった配信。新しい順。期限を過ぎたものは、消し終わっていなくても見せない。
    public var recaps: [Recap] {
        let now = services.parts.clock.epochMs()
        return savedRecaps.map { $0.shown(atEpochMs: now) }
    }

    /// 配信の進行への頼み。押した順に届く。
    func order(_ work: @escaping @Sendable (LiveController) async -> Void) { orders.yield(work) }

    // MARK: 画面の行き来

    public func open(_ screen: Screen) {
        if path.last != screen { path.append(screen) }
    }

    public func back() { _ = path.popLast() }

    public func home() { path = [] }

    public func say(_ text: String) { message = text }

    /// 前の知らせが消える時刻に、あとから出した知らせまで消さない。
    public func messageShown(_ text: String) {
        if message == text { message = nil }
    }

    /// 単調時計。経過時間の表示に使う。
    public var nowMs: Int64 { services.parts.clock.monotonicMs() }

    // MARK: 使えるもの

    public func isOn(_ feature: Feature) -> Bool { remote.isOn(feature) }

    public var capabilities: EngineCapabilities { services.parts.engine.capabilities }

    /// ログインの設定が無い版では、画面にログインを出さない。
    public var canSignIn: Bool { services.signIn != nil && services.parts.liveApi != nil }

    /// 枠を作る・題を変えるところまで、このアプリでできる。
    public var canUseAccount: Bool { canSignIn && isOn(.broadcastApi) }

    /// ログインなしで、公開の配信のコメントを読める版か。
    public var canReadPublicChat: Bool { services.publicLives != nil && services.parts.chat != nil && isOn(.publicChat) && isOn(.chat) }

    /// コメントを読める版か。
    public var hasChat: Bool { services.parts.chat != nil && isOn(.chat) }

    /// いま読んでいる配信のコメントがあるか。
    public var isReadingChat: Bool { hasChat && (status.broadcast?.liveChatId != nil || status.publicLive != nil) }

    /// いま映しているカメラでできること。
    public var activeCamera: CameraCapabilities? {
        guard let facing = scenes.active?.camera?.facing else { return nil }
        return capabilities.cameras.first { $0.facing == facing }
    }

    /// 読んでいないお知らせか、新しい版がある。
    public var hasNews: Bool { hasUpdate || remote.notices.contains { !settings.readNotices.contains($0.id) } }

    public var hasUpdate: Bool { remote.recommendedBuild > services.app.build }

    // MARK: 準備と配信

    /// 画面が前に出た・許可が下りたとき。向きや画質を変えたときは、進行の側が開き直す。
    /// アプリが前に出た・裏に回った。`camera` は、カメラとマイクを使ってよいか。
    public func onVisible(_ on: Bool, camera: Bool) {
        companionRemote?.setVisible(on)
        guard on else { return closePreview() }
        order { await $0.forgetExpired() }
        // リモコンにしているあいだは、手元のカメラを開かない。
        if camera, path.last != .companionRemote { openPreview() }
    }

    /// リモコンにする画面を開いた・閉じた。手元のカメラは要らない。開いたままだと、電池と熱を使う。
    public func onRemoteScreen(_ shown: Bool, camera: Bool) {
        if shown { return closePreview() }
        companionRemote?.disconnect()
        if camera { openPreview() }
    }

    public func openPreview() {
        guard hasConsented else { return }
        order { await $0.openPreview() }
    }

    public func closePreview() { order { await $0.closePreview() } }

    public func useOwnSettings() { order { await $0.useOwnSettings() } }

    /// 選ぶまでは、ログインできる版ではログインを先に見せる。ログインの無い版では、いつも配信キー。
    public var destination: Destination { canUseAccount ? settings.destination ?? .account : .streamKey }

    /// 始めるのに足りないものが無いか。
    public var canStart: Bool {
        switch destination {
        case .streamKey: hasKey
        case .account: auth == .signedIn && !settings.title.allSatisfy(\.isWhitespace) && settings.madeForKids != nil
        }
    }

    /// 足りない設定があれば false。足りていれば始める。
    public func start() -> Bool {
        guard canStart else { return false }
        let request: StartRequest = switch destination {
        case .streamKey: .streamKey
        case .account: .new(
            title: settings.title.trimmingCharacters(in: .whitespacesAndNewlines), privacy: settings.privacy,
            madeForKids: settings.madeForKids ?? false
        )
        }
        order { await $0.start(request) }
        return true
    }

    /// 配信中の枠に続ける。予約した枠を始めるときもこれ。
    public func start(_ broadcast: Broadcast) { order { await $0.start(.resume(broadcastId: broadcast.id)) } }

    public func cancelStart() { order { await $0.cancelStart() } }

    public func dismissStartFailure() { order { await $0.dismissStartFailure() } }

    public func dismissStartedLowered() { order { await $0.dismissStartedLowered() } }

    public func dismissApiProblem() { order { await $0.dismissApiProblem() } }

    public func dismissSetupProblems() { order { await $0.dismissSetupProblems() } }

    public func end(completeBroadcast: Bool, sendingRest: Bool = false) {
        order { await $0.end(completeBroadcast: completeBroadcast, sendingRest: sendingRest) }
    }

    /// 途中で落ちた配信を、同じ送り先で続ける。
    public func continueInterrupted() {
        guard let session = interrupted else { return }
        interrupted = nil
        Task {
            await services.controller.keepInterrupted(session)
            await save { $0.orientation = session.orientation }
            order { await $0.start(session.broadcastId.map { .resume(broadcastId: $0) } ?? .streamKey) }
        }
    }

    public func discardInterrupted() {
        guard let session = interrupted else { return }
        interrupted = nil
        Task { await services.controller.keepInterrupted(session) }
    }

    public func toggleMute() {
        let on = !status.micMuted
        order { await $0.setMuted(on) }
    }

    public func flipCamera() { order { await $0.flipCamera() } }

    /// 小窓を指で動かしている途中。保存しない。
    public func showPip(_ frame: Frame) { order { await $0.showPip(frame) } }

    public func changePip(_ change: @escaping @Sendable (Layer.CameraPip) -> Layer.CameraPip) { order { await $0.changePip(change) } }

    public func setCameraOff(_ on: Bool) { order { await $0.setCameraOff(on) } }

    public func setZoom(_ zoom: Float) { order { await $0.setZoom(zoom) } }

    public func setTorch(_ on: Bool) { order { await $0.setTorch(on) } }

    public func adjustCamera(_ change: @escaping @Sendable (inout CameraControls) -> Void) { order { await $0.adjustCamera(change) } }

    /// 保存せずに見せるだけ。つまみを動かしている途中に使う。
    public func showEffects(_ effects: EffectSettings) { order { await $0.showEffects(effects) } }

    /// 前と同じものを選び直したときは、保存しても何も流れない。「補正前」を見せたままにしないよう、必ず映像へ渡す。
    public func setEffects(_ effects: EffectSettings) {
        showEffects(effects)
        change { $0.effects = effects }
    }

    public func setRecording(_ on: Bool) { order { await $0.setRecording(on) } }

    public func react(_ kind: ReactionKind) { order { await $0.react(kind) } }

    public func skipOpening() { order { await $0.skipOpening() } }

    public func updateBroadcast(title: String, privacy: Privacy) {
        // 通信を待つあいだ、ほかの操作を止めない。
        let controller = services.controller
        Task { await controller.updateBroadcast(title: title.trimmingCharacters(in: .whitespacesAndNewlines), privacy: privacy) }
    }

    // MARK: 設定

    public func change(_ change: @escaping @Sendable (inout AppSettings) -> Void) {
        show(change)
        Task { await write(change) }
    }

    @discardableResult
    func save(_ change: @Sendable (inout AppSettings) -> Void) async -> Bool {
        show(change)
        return await write(change)
    }

    /// 書き終わるのを待たずに見せる。待つと、入れたスイッチが一瞬戻って見える。
    private func show(_ change: (inout AppSettings) -> Void) {
        change(&settings)
        saving += 1
    }

    private func write(_ change: @Sendable (inout AppSettings) -> Void) async -> Bool {
        let saved = await services.settings.save(change)
        saving -= 1
        if saving == 0 { settings = services.settings.value }
        if !saved { say(Self.notSaved) }
        return saved
    }

    public func setOrientation(_ orientation: Orientation) {
        Task {
            await save { $0.orientation = orientation }
            await services.scenes.update { $0.active(for: orientation) }
        }
    }

    /// 端末が続けられる組だけを残し、合うビットレートにする。
    public func setQuality(resolution: Resolution, fps: Int) {
        let kbps = AppSettings.defaultBitrateKbps(resolution, fps: fps)
        guard let quality = try? QualityTarget(resolution: resolution, fps: fps, videoBitrateKbps: kbps) else { return }
        change { $0.quality = quality }
    }

    public func setBitrate(_ kbps: Int) {
        let now = settings.quality
        guard let quality = try? QualityTarget(resolution: now.resolution, fps: now.fps, videoBitrateKbps: kbps) else { return }
        change { $0.quality = quality }
    }

    /// 使えない形なら false。
    public func saveStreamKey(_ input: String) async -> Bool {
        guard let key = StreamKeyStore.normalize(input) else { return false }
        guard services.keys.save(key) else {
            say(Self.notSaved)
            return true
        }
        hasKey = true
        await save { $0.destination = .streamKey }
        say("配信キーを保存しました")
        return true
    }

    public func deleteStreamKey() { services.keys.clear() }

    /// 外部カメラに入れてもらう合言葉。
    public var externalCameraKey: String { services.keys.externalCameraKey().value }

    public func renewExternalCameraKey() {
        services.keys.renewExternalCameraKey()
        guard settings.externalCamera else { return }
        Task {
            // 開き直して、前の合言葉でつながっている機器を切る。
            await save { $0.externalCamera = false }
            await save { $0.externalCamera = true }
        }
    }

    // MARK: 使う人に合わせた調整

    public func loadProfile() { Task { profile = await services.parts.profileStore.load() } }

    public func setPersonalize(_ on: Bool) {
        Task {
            await writeProfile {
                var profile = await $0.load()
                profile = StreamProfile(enabled: on, outcomes: profile.outcomes)
                try await $0.save(profile)
            }
            openPreview()
        }
    }

    public func resetProfile() {
        Task {
            let saved = await writeProfile { try await $0.reset() }
            openPreview()
            if saved { say("学んだ内容を消しました") }
        }
    }

    /// 端末の空きが無いときも落とさない。残せたら true。
    @discardableResult
    private func writeProfile(_ write: @Sendable (any ProfileStore) async throws -> Void) async -> Bool {
        let store = services.parts.profileStore
        var saved = true
        do { try await write(store) } catch {
            say(Self.notSaved)
            saved = false
        }
        profile = await store.load()
        return saved
    }

    // MARK: まとめ

    /// 残っている録画。
    public func recordings(_ recap: Recap) -> [URL] {
        recap.recordings.map { services.storage.files.recordings.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 計測の記録を、渡せるファイルにする。できなければ知らせて nil。
    public func exportRecord(_ recap: Recap) async -> URL? {
        let directory = services.storage.files.exports
        let file = directory.appendingPathComponent("live-\(recap.summary.header.startedAtEpochMs).json")
        do {
            // 前に渡したものは、もう要らない。
            try? FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await services.parts.sessionLogs.export(recap.id, to: file)
            return file
        } catch {
            say("書き出せませんでした")
            return nil
        }
    }

    /// 開いた回の移り変わりを読む。
    public func loadInsights(_ recap: Recap) async {
        if recap.insights == nil, recap.youTubeExpiresAtMs != nil { await services.history.loadInsights(recap.id) }
    }

    public func deleteRecap(_ recap: Recap) {
        let files = recordings(recap)
        back()
        Task {
            for file in files { try? FileManager.default.removeItem(at: file) }
            await services.parts.sessionLogs.delete(recap.id)
            await services.history.remove(recap.id)
        }
    }

    public func closeLeftOpen(_ recap: Recap) {
        Task { say(await services.controller.completeLeftOpen(recap) ? "YouTube の配信を終えました" : "まだ終えられません") }
    }

    // MARK: お知らせと要望

    public func markNoticesRead() {
        let ids = Set(remote.notices.map(\.id))
        if ids != settings.readNotices { change { $0.readNotices = ids } }
    }

    /// 直接送る版だけ使う。送れたら true。
    public func send(_ feedback: Feedback) async -> Bool { await services.feedback.send(feedback) }
}
