import Foundation
import LiveCore
import LiveMediaCore
import LiveStore
import LiveStream

/// 配信に要る部品の束。画面と `LiveController` は、ここにある口だけを見る。
///
/// アプリの中身は ios/App の `AppParts` だけ。仮の部品は試験のソースにしか無い。
public protocol LiveParts: Sendable {
    var clock: any LiveClock { get }
    var engine: any LiveEngine { get }
    var profileStore: any ProfileStore { get }
    var sessionLogs: any SessionLogs { get }

    /// ログインの設定が無い版では nil。そのとき画面にログインを出さず、配信キーだけで配信する（F-02）。
    var liveApi: (any LiveApi)? { get }

    /// 枠の設定・広告・管理者・数。どれが失敗しても配信は続く。`liveApi` が無い版では nil。
    var studio: (any StudioApi)? { get }

    /// ログインも API キーも無い版では、コメントを読めないので nil。
    var chat: (any ChatHub)? { get }

    /// この端末が1日に使ってよい、YouTube API の割り当て。遠隔の設定で配る。
    func limitQuota(_ units: Int)

    /// 前に呼んでから、コメントが届いてから渡すまでに遅れた最大。測れなければ nil。
    func takeChatLagMs() -> Int64?

    /// `decision` は、次の配信に使う遠隔の設定。
    func personalizer(_ decision: RemoteDecision) -> any Personalizer

    /// 配信1回ごとに作る。
    func newPublisher() -> any StreamPublisher & AnyObject

    /// 配信1回ごとに作る。
    func newQualityController(_ config: QualityConfig) -> sending any QualityController
}

/// 配信ごとの記録（F-14）の置き場。
public protocol SessionLogs: Sendable {
    /// 古い記録を片づけてから作る。
    func create(_ header: SessionHeader) async throws -> any SessionLog

    /// 終わった回・途中で落ちた回のまとめ。記録が無い・読めないなら nil。
    func summary(_ sessionId: String) async -> SessionSummary?

    func export(_ sessionId: String, to file: URL) async throws

    func delete(_ sessionId: String) async

    /// `startedBeforeEpochMs` より前か、`startedAfterEpochMs` より後に始まった回から、YouTube から受け取った数を消す。書いている途中の回には使わない。
    func forgetYouTube(startedBeforeEpochMs: Int64, startedAfterEpochMs: Int64) async

    /// 1回ぶんだけ消す。
    func forgetYouTube(_ sessionId: String) async
}

extension SessionLogs {
    /// 期限の来た回と、時計が進んでいたときの回から消す。
    func forgetExpired(nowMs: Int64) async {
        await forgetYouTube(startedBeforeEpochMs: nowMs - History.keepYouTubeMs, startedAfterEpochMs: nowMs + History.clockSlackMs)
    }
}

public struct StoredSessionLogs: SessionLogs {
    private let directory: SessionLogDirectory

    public init(directory: URL) {
        self.directory = SessionLogDirectory(directory: directory)
    }

    public func create(_ header: SessionHeader) async throws -> any SessionLog {
        await directory.prune()
        return try directory.create(header)
    }

    public func summary(_ sessionId: String) async -> SessionSummary? { try? await directory.summary(sessionId: sessionId) }

    public func export(_ sessionId: String, to file: URL) async throws { try await directory.export(sessionId: sessionId, to: file) }

    public func delete(_ sessionId: String) async { try? await directory.delete(sessionId: sessionId) }

    public func forgetYouTube(startedBeforeEpochMs: Int64, startedAfterEpochMs: Int64) async {
        await directory.forgetYouTube(startedBeforeEpochMs: startedBeforeEpochMs, startedAfterEpochMs: startedAfterEpochMs)
    }

    public func forgetYouTube(_ sessionId: String) async { await directory.forgetYouTube(sessionId: sessionId) }
}

/// 配信のあいだ、OS にアプリを止めさせないための備え（音の用意・画面を消さない・ロック画面の表示）。
public protocol LiveHost: Sendable {
    /// アプリが前に出ていないなど、始められないときは false。
    func enter() async -> Bool

    func leave() async
}

/// 端末のいまの状態。取れない値は nil のまま。
public struct DeviceState: Equatable, Sendable {
    public var online = false
    public var network: NetworkKind?
    public var thermal: ThermalStatus?
    public var batteryPercent: Int?
    public var charging: Bool?
    /// 通話中（電話・通話アプリ）。鳴っているだけの着信は含まない。
    public var inCall = false

    public init() {}
}

/// アプリが使っている量。
public struct ProcessLoad: Equatable, Sendable {
    public var cpuPercent: Float?
    public var memoryMb: Int?

    public init(cpuPercent: Float?, memoryMb: Int?) {
        self.cpuPercent = cpuPercent
        self.memoryMb = memoryMb
    }
}

public protocol DeviceMonitor: Sendable {
    var state: StateValue<DeviceState> { get }

    /// 回線が変わった・戻った。呼んだ後の分から流す。
    func networkChanges() -> AsyncStream<Void>

    /// どちらの許可も下りているか。尋ねはしない。
    func hasCameraAndMicrophone() -> Bool

    /// 前に呼んでからの平均。
    func processLoad() -> ProcessLoad
}

/// この版と、この端末の名前。記録と要望に使う。
public struct AppInfo: Equatable, Sendable {
    public let version: String
    public let build: Int
    /// 例 `iPhone12,3`。
    public let deviceModel: String
    public let osVersion: String
    /// リモコンの相手に見せる名前。
    public let deviceName: String

    public init(version: String, build: Int, deviceModel: String, osVersion: String, deviceName: String = "iPhone") {
        self.version = version
        self.build = build
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.deviceName = deviceName
    }
}
