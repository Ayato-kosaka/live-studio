import Foundation
import LiveCore

/// 流す曲。中身は `AssetLibrary` に取り込んである。
public struct BgmChoice: Codable, Equatable, Sendable {
    /// 前から順に流す。
    public var assetIds: [String]
    public var volume: Float
    public var loop: Bool
    public var duckWhileSpeaking: Bool

    public init(assetIds: [String], volume: Float = 0.3, loop: Bool = true, duckWhileSpeaking: Bool = true) {
        self.assetIds = assetIds
        self.volume = volume
        self.loop = loop
        self.duckWhileSpeaking = duckWhileSpeaking
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            assetIds: try c.value(.assetIds, or: []),
            volume: try c.value(.volume, or: 0.3),
            loop: try c.value(.loop, or: true),
            duckWhileSpeaking: try c.value(.duckWhileSpeaking, or: true)
        )
    }
}

/// 音ごとの大きさ（F-29）。1 で元のまま。
public struct Mix: Codable, Equatable, Sendable {
    public var mic: Float = 1
    public var alert: Float = 1
    public var playlist: Float = 1
    public var externalCamera: Float = 1
    public var screen: Float = 1

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mic = try c.value(.mic, or: 1)
        alert = try c.value(.alert, or: 1)
        playlist = try c.value(.playlist, or: 1)
        externalCamera = try c.value(.externalCamera, or: 1)
        screen = try c.value(.screen, or: 1)
    }
}

extension BroadcastSetup {
    static let standard = try! BroadcastSetup()
}

/// 指で直す盤面の明るさ。auto は、端末の明るい・暗いの設定に合わせる。
public enum PanelLight: String, Codable, CaseIterable, Sendable {
    case auto, day, night
}

/// 利用者が選んだこと。配信キーはここに入れない（`StreamKeyStore`）。
public struct AppSettings: Codable, Equatable, Sendable {
    /// 同意した、プライバシーポリシーと利用規約の版。0 なら、まだ。
    public var consentVersion = 0
    /// 選ぶまでは nil。
    public var destination: Destination?
    public var title = ""
    public var privacy = Privacy.unlisted
    /// 子ども向けかどうか。YouTube が必ず答えさせるので、選ぶまでは nil。
    public var madeForKids: Bool?
    public var orientation = Orientation.portrait
    public var quality = QualityTarget()
    public var hevc = false
    public var keyFrameSec = 2
    public var effects = EffectSettings()
    public var stabilization = true
    /// 通話中は、話し声が配信に入らないようにマイクを切る。
    public var muteDuringCalls = true
    public var bgm: BgmChoice?
    public var mix = Mix()
    /// 使うマイク。nil か、抜けていれば端末に任せる。
    public var microphoneId: String?
    public var noiseReduction = false
    /// カメラを隠しているあいだと、アプリを離れているあいだに出す絵。nil なら `standbyText`。
    public var standbyImageId: String?
    /// 手元の映りを、空いているところいっぱいに広げる。配信に出る絵は変わらない。
    /// 前の版の既定の「全体」が `fillPreview` の名前で残っているので、名前を替えて読み直す。
    private var largePreview = true
    public var fillPreview: Bool {
        get { largePreview }
        set { largePreview = newValue }
    }
    /// 左手で持つ。下のボタンと、盤面を閉じる札を左へ寄せる。
    public var leftHanded = false
    /// 映像を2回触って、カメラの前後を切り替える。片手では、左上のボタンに届きにくいため。
    public var doubleTapFlips = false
    public var panelLight = PanelLight.auto
    public var autoRecord = false
    public var recordSplitMinutes = 15
    public var showComments = true
    public var commentScale: Float = 1
    /// 操作が無いまま、この分数が過ぎたら省電力表示にする。0 なら自動では切り替えない。
    public var dimAfterMinutes = 0
    public var readNotices: Set<String> = []
    /// 次の配信へ引き継ぐ枠の設定（F-31）。
    public var setup = BroadcastSetup.standard
    public var thumbnailAssetId: String?
    /// 送る側で遅らせる長さ（F-30）。
    public var delaySec = 0
    /// 外部カメラ（F-17）を待ち受ける。
    public var externalCamera = false
    /// 配信中の映像を横に引けることを、もう伝えた。
    public var swipeShown = false
    /// お礼を言った投げ銭・加入。
    public var thanked = Thanked()

    public static let standbyText = "しばらくお待ちください"

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        consentVersion = try c.value(.consentVersion, or: 0)
        destination = try c.decodeIfPresent(Destination.self, forKey: .destination)
        title = try c.value(.title, or: "")
        privacy = try c.value(.privacy, or: .unlisted)
        madeForKids = try c.decodeIfPresent(Bool.self, forKey: .madeForKids)
        orientation = try c.value(.orientation, or: .portrait)
        quality = try c.value(.quality, or: QualityTarget())
        hevc = try c.value(.hevc, or: false)
        keyFrameSec = min(max(try c.value(.keyFrameSec, or: 2), 1), 3)
        effects = try c.value(.effects, or: EffectSettings())
        stabilization = try c.value(.stabilization, or: true)
        muteDuringCalls = try c.value(.muteDuringCalls, or: true)
        bgm = try c.decodeIfPresent(BgmChoice.self, forKey: .bgm)
        mix = try c.value(.mix, or: Mix())
        microphoneId = try c.decodeIfPresent(String.self, forKey: .microphoneId)
        noiseReduction = try c.value(.noiseReduction, or: false)
        standbyImageId = try c.decodeIfPresent(String.self, forKey: .standbyImageId)
        largePreview = try c.value(.largePreview, or: true)
        leftHanded = try c.value(.leftHanded, or: false)
        doubleTapFlips = try c.value(.doubleTapFlips, or: false)
        panelLight = try c.value(.panelLight, or: .auto)
        autoRecord = try c.value(.autoRecord, or: false)
        recordSplitMinutes = max(try c.value(.recordSplitMinutes, or: 15), 1)
        showComments = try c.value(.showComments, or: true)
        commentScale = try c.value(.commentScale, or: 1)
        dimAfterMinutes = max(try c.value(.dimAfterMinutes, or: 0), 0)
        readNotices = try c.value(.readNotices, or: [])
        setup = try c.value(.setup, or: .standard)
        thumbnailAssetId = try c.decodeIfPresent(String.self, forKey: .thumbnailAssetId)
        delaySec = try c.value(.delaySec, or: 0)
        externalCamera = try c.value(.externalCamera, or: false)
        swipeShown = try c.value(.swipeShown, or: false)
        thanked = try c.value(.thanked, or: Thanked())
    }

    /// YouTube のおすすめの範囲に合わせた、解像度・コマ数ごとの既定。
    public static func defaultBitrateKbps(_ resolution: Resolution, fps: Int) -> Int {
        switch resolution {
        case .p1440: fps > 30 ? 18_000 : 12_000
        case .p1080: fps > 30 ? 9_000 : 6_000
        case .p720: fps > 30 ? 6_000 : 4_000
        case .p480: 2_000
        }
    }

    /// 解像度に見合わない組は、縮めた画質よりも荒れるので出さない。
    public static func bitrateChoices(for target: QualityTarget) -> [Int] {
        let limit = switch target.resolution {
        case .p1440: 24_000
        case .p1080: 12_000
        case .p720: 9_000
        case .p480: 4_000
        }
        return bitratesKbps.filter { $0 <= limit }
    }

    public static let bitratesKbps = [2_000, 3_000, 4_000, 6_000, 9_000, 12_000, 18_000, 24_000]
    public static let delaySeconds = [0, 30, 60]
    public static let keyFrameSeconds = [1, 2, 3]
    public static let splitMinutes = [5, 15, 30, 60]
    public static let dimMinutes = [0, 1, 3, 10]
    public static let commentScales: [Float] = [0.85, 1, 1.25, 1.5]
}

/// 設定の持ち主。画面と配信の進行の両方が、ここの同じ値を見る。
public final class SettingsStore: Sendable {
    private let file: JSONFile<AppSettings>
    private let lane: any DiskLane
    private let lock = AsyncLock()
    private let source: StateSource<AppSettings>

    public var state: StateValue<AppSettings> { source.state }
    public var value: AppSettings { source.value }

    /// 作るときにその場で読む（小さいので、起動の最初の画面から正しい値で出せる方を採る）。
    public init(directory: URL, lane: any DiskLane = QueueLane()) {
        file = JSONFile(url: directory.appendingPathComponent("settings.json"))
        self.lane = lane
        source = StateSource(file.read() ?? AppSettings())
    }

    /// 変えて残す。端末の空きが無いなどで書けなければ、変えずに false（録画で空きが無くなっても、配信を落とさない）。
    @discardableResult
    public func save(_ change: @Sendable (inout AppSettings) -> Void) async -> Bool {
        await lock.withLock {
            var next = source.value
            change(&next)
            if next == source.value { return true }
            let saved = await lane.run { [file, next] in file.write(next) }
            if saved { source.send(next) }
            return saved
        }
    }
}
