import Foundation
import LiveCore

/// お知らせ1件（F-15）。`date` は `2027-01-15` の形。
public struct Notice: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let date: String
    public let title: String
    public let body: String
    public let url: String?

    public init(id: String, date: String, title: String, body: String = "", url: String? = nil) {
        self.id = id
        self.date = date
        self.title = title
        self.body = body
        self.url = url
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id), date: try c.decode(String.self, forKey: .date),
            title: try c.decode(String.self, forKey: .title), body: try c.value(.body, or: ""),
            url: try c.decodeIfPresent(String.self, forKey: .url)
        )
    }
}

public struct EffectPreset: Codable, Equatable, Sendable {
    public let name: String
    public let effects: EffectSettings

    public init(name: String, effects: EffectSettings) {
        self.name = name
        self.effects = effects
    }

    /// Android の `EffectPresets` と同じ値。
    public static let builtIn: [EffectPreset] = [
        preset("ナチュラル", smoothing: 0.3, brightness: 0.1, saturation: 0.05),
        preset("明るく", smoothing: 0.3, brightness: 0.35, contrast: -0.05),
        preset("あたたかく", smoothing: 0.3, brightness: 0.1, warmth: 0.35),
        preset("すっきり", smoothing: 0.3, brightness: 0.1, contrast: 0.1, warmth: -0.25),
        preset("あざやか", contrast: 0.15, saturation: 0.35),
        preset("夜の街", smoothing: 0.2, brightness: 0.4, contrast: 0.1, warmth: -0.1),
        preset("モノクロ", contrast: 0.15, saturation: -1),
    ]

    private static func preset(
        _ name: String, smoothing: Float = 0, brightness: Float = 0, contrast: Float = 0, saturation: Float = 0, warmth: Float = 0
    ) -> EffectPreset {
        EffectPreset(name: name, effects: .clamped(
            smoothing: smoothing, brightness: brightness, contrast: contrast, saturation: saturation, warmth: warmth, preset: name
        ))
    }
}

/// 貼り付けに使える画像。中身は `sha256` が合うものだけを使う。
public struct Material: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let url: String
    public let sha256: String
}

/// 遠隔設定（F-16）。設定と素材だけで、プログラムは配らない。
///
/// 1つの JSON に、機能を止める・数を変える項目（`decision`。読み方は両 OS で同じ）と、画面に出すものが並ぶ。
public struct RemoteConfig: Equatable, Sendable {
    public var decision = RemoteDecision()
    public var notices: [Notice] = []
    public var presets = EffectPreset.builtIn
    public var materials: [Material] = []
    /// これより古い版（`CFBundleVersion`）に、更新を案内する。
    public var recommendedBuild = 0

    public init() {}

    public func isOn(_ feature: Feature) -> Bool { decision.allows(feature) }

    private struct Content: Decodable {
        let notices: [Notice]?
        let presets: [EffectPreset]?
        let materials: [Material]?
        let recommendedIosBuild: Int?
    }

    /// 設定として読めなければ nil（前の設定で続ける）。画面に出すものの書き間違いで、機能を止める指示まで失わない。
    static func parse(_ json: String, context: RemoteContext) -> RemoteConfig? {
        guard (try? JSONSerialization.jsonObject(with: Data(json.utf8))) is [String: Any] else { return nil }
        let decision = RemoteConfigReader.read(json, context: context)
        if decision.ignored.contains("version") { return nil }
        var config = RemoteConfig()
        config.decision = decision
        if let content = try? LiveCasterJSON.decode(Content.self, from: Data(json.utf8)) {
            config.notices = content.notices ?? []
            config.presets = content.presets ?? config.presets
            config.materials = content.materials ?? []
            config.recommendedBuild = content.recommendedIosBuild ?? 0
        }
        return config
    }
}

/// 取りに行った結果。
public enum Fetched: Equatable, Sendable {
    case fresh(Data, etag: String?)
    case notModified
}

public protocol Downloader: Sendable {
    /// 失敗は投げる。`maxBytes` を超えたら読むのをやめて失敗にする。
    func get(_ url: String, etag: String?, maxBytes: Int) async throws -> Fetched
}

/// https だけを読む。
public struct HTTPSDownloader: Downloader {
    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    public func get(_ url: String, etag: String?, maxBytes: Int) async throws -> Fetched {
        guard url.hasPrefix("https://") else { throw ContractError("https だけ") }
        let response = try await transport.open(HTTPRequest(
            method: .get, url: url, headers: etag.map { ["If-None-Match": $0] } ?? [:], totalTimeoutMs: 60_000
        ))
        switch response.status {
        case 200: return .fresh(try await response.data(maxBytes: maxBytes), etag: response.header("ETag"))
        case 304: return .notModified
        default: throw ContractError("HTTP \(response.status)")
        }
    }
}

/// 遠隔設定の持ち主。取れなければ前に取れたもの、それも無ければ内蔵の既定値で動く。
/// `url` が空の版は通信しない。
public actor RemoteConfigRepository {
    /// 届いたままの文字で残す。アプリを更新したあと、新しい版の条件で読み直すため。
    private struct Saved: Codable, Sendable {
        var etag: String?
        var json: String
    }

    static let refreshEveryMs: Int64 = 60 * 60_000
    private static let maxConfigBytes = 256 * 1024
    private static let maxMaterialBytes = 8 * 1024 * 1024

    private let url: String
    private let context: RemoteContext
    private let downloader: any Downloader
    private let lane: any DiskLane
    private let file: JSONFile<Saved>
    private let source: StateSource<RemoteConfig>
    private var etag: String?

    public nonisolated var config: StateValue<RemoteConfig> { source.state }

    public init(url: String, directory: URL, context: RemoteContext, downloader: any Downloader, lane: any DiskLane = QueueLane()) {
        self.url = url
        self.context = context
        self.downloader = downloader
        self.lane = lane
        file = JSONFile(url: directory.appendingPathComponent("remote-config.json"))
        let saved = url.isEmpty ? nil : file.read()
        let config = saved.flatMap { RemoteConfig.parse($0.json, context: context) }
        etag = config == nil ? nil : saved?.etag
        source = StateSource(config ?? RemoteConfig())
    }

    /// 開いたとき1回と、そのあと1時間ごとに取りに行く。アプリを開いたままでも、次の配信には新しい設定を使う。
    /// 裏で止められていたあいだに1時間が過ぎていれば、前に出たときにすぐ取りに行く。
    public func keepFresh(clock: any LiveClock) async {
        guard !url.isEmpty else { return }
        repeat { await refresh() } while (try? await clock.sleep(ms: Self.refreshEveryMs)) != nil
    }

    /// 取りに行く。失敗しても今の設定のまま続ける。
    public func refresh() async {
        guard !url.isEmpty, case .fresh(let body, let etag)? = try? await downloader.get(url, etag: etag, maxBytes: Self.maxConfigBytes)
        else { return }
        let json = String(decoding: body, as: UTF8.self)
        guard let config = RemoteConfig.parse(json, context: context) else { return }
        self.etag = etag
        source.send(config)
        await lane.run { [file] in _ = file.write(Saved(etag: etag, json: json)) }
    }

    /// 素材を取ってくる。取れない・中身が違うときは nil。
    public func material(_ material: Material) async -> Data? {
        guard case .fresh(let body, _)? = try? await downloader.get(material.url, etag: nil, maxBytes: Self.maxMaterialBytes) else { return nil }
        let digest = SHA256.digest(Array(body)).map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
        return digest == material.sha256 ? body : nil
    }
}
