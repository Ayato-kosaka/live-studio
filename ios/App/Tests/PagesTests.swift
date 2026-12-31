import AVFoundation
import LiveApp
import LiveCore
import LiveMedia
import LiveMediaCore
import LiveStream
import SwiftUI
import Testing
import UIKit
@testable import LiveCaster

/// 映像の無い画面の全部を、小さい機種・横向き・夜・大きい字で開く。
/// 題が出ることと、読み上げる名前の無いボタンが無いことを確かめ、見比べる絵を残す。
@MainActor
@Suite(.serialized)
struct PagesTests {
    enum Shape: String, CaseIterable, Sendable {
        /// 主力の実機。
        case pro
        /// いちばん小さい画面。
        case se
        case night, sideways
        /// 端末の「文字の大きさ」の、およそ 130% と 200%。
        case big, huge
        /// 送らないと見えない所まで、1枚に入れたもの。
        case tall

        var size: CGSize {
            switch self {
            case .pro, .night, .big, .huge: CGSize(width: 375, height: 812)
            case .se: CGSize(width: 375, height: 667)
            case .sideways: CGSize(width: 812, height: 375)
            case .tall: CGSize(width: 375, height: 2_000)
            }
        }

        var letters: DynamicTypeSize {
            switch self {
            case .big: .xxxLarge
            case .huge: .accessibility2
            default: .large
            }
        }
    }

    /// 開く画面と、上の帯の題。
    private static let pages: [(name: String, screen: AppScreen, title: String)] = [
        ("settings", .settings, "設定"), ("quality", .quality, "画質"), ("hand", .handSettings, "持つ手"), ("look", .lookSettings, "見え方"),
        ("rules", .rules, "規約と許可"), ("revoke", .revoke, "許可の取り消し方"), ("legal", .legal(.terms), "利用規約"), ("licenses", .licenses, "使っている部品"),
        ("notices", .notices, "お知らせ"), ("feedback", .feedback, "要望を送る"), ("reservations", .reservations, "予約した配信"), ("plan", .plan, "予約する"),
        ("setup", .setup, "配信の設定"), ("recaps", .recaps, "これまでの配信"), ("numbers", .recapNumbers("s-9"), "くわしい数字"),
        ("image", .recapImage("s-9"), "画像で保存"), ("scenes", .scenes, "場面"), ("editor", .sceneEditor, ""), ("parts", .parts, "画面に足す"),
        ("stickers", .stickers, "シール"), ("frames", .frames, "枠"), ("assets", .assets, "素材"), ("comments", .restrictions, "コメントの管理"),
        ("camera", .externalCamera, "外部カメラ"), ("cast", .screenShare, "画面の配信"), ("companion", .companion, "リモコン"),
        ("remote", .companionRemote, "リモコン"),
    ]

    @Test(arguments: Shape.allCases) func everyPageOpens(shape: Shape) async throws {
        let rig = try await Rig(filled: true)
        rig.model.change { $0.panelLight = shape == .night ? .night : .day }
        for (name, screen, title) in Self.pages {
            let page = Page(rig, [screen], shape)
            try await page.settle()
            // 場面の編集だけは、上の帯を自分で持つ。
            if !title.isEmpty { #expect(page.title == title, "\(name)") }
            #expect(page.namelessButtons.isEmpty, "\(name): 名前の無いボタン \(page.namelessButtons)")
            try page.keep(name)
            page.close()
        }
        let recap = Page(rig, [.recap("s-9")], shape)
        try await recap.settle()
        #expect(recap.title?.contains("月") == true)
        try recap.keep("recap")
        recap.close()
    }

    /// まだ何も無いときの画面。
    @Test(arguments: [Shape.pro, .se, .sideways, .huge]) func nothingYet(shape: Shape) async throws {
        let rig = try await Rig(filled: false)
        rig.model.change { $0.panelLight = .day }
        for (name, screen, title) in [("recaps", AppScreen.recaps, "これまでの配信"), ("notices", .notices, "お知らせ"), ("reservations", .reservations, "予約した配信"), ("assets", .assets, "素材")] {
            let page = Page(rig, [screen], shape)
            try await page.settle()
            #expect(page.title == title)
            try page.keep("empty-\(name)")
            page.close()
        }
        for (name, view) in [("consent", AnyView(ConsentScreen())), ("hand-first", AnyView(HandScreen())), ("permission", AnyView(PermissionScreen {}))] {
            let page = Page(rig, view, shape)
            try await page.settle()
            try page.keep("first-\(name)")
            page.close()
        }
    }

    /// 盤面と、リモコンの操作の面。
    @Test(arguments: [Shape.pro, .sideways, .night, .huge]) func panels(shape: Shape) async throws {
        let rig = try await Rig(filled: true)
        rig.model.change { $0.panelLight = shape == .night ? .night : .day }
        for (name, view) in [("sound", AnyView(SoundPanel {})), ("scene-panel", AnyView(ScenePanel {})), ("remote-pad", AnyView(RemotePad(status: Self.remote, reconnecting: false, enabled: true, send: { _ in }, leave: {})))] {
            let page = Page(rig, AnyView(ZStack(alignment: .bottom) { Color.gray.ignoresSafeArea(); view }), shape)
            try await page.settle()
            try page.keep(name)
            page.close()
        }
    }

    private static var remote: CompanionStatus {
        var status = CompanionStatus(live: true)
        (status.elapsedMs, status.zoom, status.minZoom, status.maxZoom) = (8_048_000, 1.4, 0.5, 8)
        (status.viewers, status.sentKbps, status.batteryPercent, status.bgmVolume) = (312, 5_800, 64, 0.4)
        (status.commentPinned, status.recording) = (true, true)
        status.scenes = [("a", "歩く"), ("b", "話す"), ("c", "ひと休み")].map { CompanionStatus.Item(id: $0.0, name: $0.1) }
        status.activeSceneId = "a"
        status.layers = [CompanionStatus.LayerItem(id: "x", name: "時計", visible: true), CompanionStatus.LayerItem(id: "y", name: "コメント欄", visible: false)]
        return status
    }
}

/// 1つの画面を載せた窓。
@MainActor
private struct Page {
    private let window: UIWindow
    private let shape: PagesTests.Shape

    init(_ rig: Rig, _ path: [AppScreen], _ shape: PagesTests.Shape) {
        rig.model.path = path
        self.init(rig, AnyView(RootView()), shape)
    }

    init(_ rig: Rig, _ view: AnyView, _ shape: PagesTests.Shape) {
        self.shape = shape
        guard let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first else { preconditionFailure("窓の場面が無い") }
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: shape.size)
        window.rootViewController = UIHostingController(
            rootView: view.onPanel().environment(\.night, shape == .night).environment(rig.model).environment(rig.boot).environment(\.dynamicTypeSize, shape.letters)
        )
        window.isHidden = false
    }

    /// 裏で読む絵と、開いたときに読むものを待つ。
    func settle() async throws {
        for _ in 0..<5 {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
        }
    }

    var title: String? {
        func find(_ view: UIView) -> UINavigationBar? { (view as? UINavigationBar) ?? view.subviews.lazy.compactMap(find).first }
        return find(window)?.topItem?.title
    }

    /// 読み上げに「ボタン」とだけ言われる物の場所。
    var namelessButtons: [CGRect] {
        func elements(_ object: NSObject) -> [NSObject] {
            let inside = (object.accessibilityElements as? [NSObject]) ?? (object as? UIView)?.subviews ?? []
            return [object] + inside.flatMap(elements)
        }
        return elements(window).filter { $0.isAccessibilityElement && $0.accessibilityTraits.contains(.button) && ($0.accessibilityLabel ?? "").isEmpty }.map(\.accessibilityFrame)
    }

    /// `LC_PARTS` に置き場所を渡すと、そこへ書き出す（tools/e2e-ios.sh）。
    func keep(_ name: String) throws {
        let png = UIGraphicsImageRenderer(size: shape.size).pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        #expect(png.count > 20_000, "\(name) に何も描かれていない")
        guard let place = ProcessInfo.processInfo.environment["LC_PARTS"] else { return }
        let folder = URL(filePath: place).appending(path: "pages/\(shape.rawValue)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appending(path: "\(name).png"))
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
}

/// 見本の中身を入れたアプリ。通信は、決めた返事を返すだけ。
@MainActor
private struct Rig {
    let model: AppModel
    let boot = Boot()

    private struct Saved: Encodable { let recaps: [Recap] }

    init(filled: Bool) async throws {
        let directory = URL.temporaryDirectory.appending(path: "pages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if filled {
            try LiveCasterJSON.encode(Saved(recaps: Self.walks)).write(to: directory.appending(path: "recaps.json"))
        }
        var configuration = AppConfiguration(info: [:], bundleId: "app.livecaster.test")
        configuration.stand = AppConfiguration.Stand(youtube: "https://youtube.invalid", accessToken: Secret("fake"))
        if filled { configuration.remoteConfigUrl = "https://config.invalid/news.json" }
        let legal = try Legal(contentsOf: #require(Bundle.main.url(forResource: "legal", withExtension: "json", subdirectory: "legal")))
        let platform = AppPlatform(
            transport: Replies(filled: filled), device: DeviceWatch(), host: LiveSession(), vault: KeychainVault(service: "app.livecaster.pages"),
            makeEngine: { DefaultLiveEngine(assets: $0, clock: $1, faces: nil) },
            makePublisher: { RtmpStreamPublisher(clock: $0, channels: NetworkChannel.Factory()) }, consent: { _, _ in nil },
            companion: CompanionNetwork(listener: { NetworkListener() }, channels: NetworkChannel.Factory(), ciphers: SystemCiphers(), address: { "192.168.1.24" })
        )
        let services = await AppServices.assemble(
            configuration, app: AppInfo(version: "1.0", build: 1, deviceModel: "TEST-1", osVersion: "iOS 18"), legal: legal, osMajor: 18,
            directory: directory, platform: platform
        )
        model = AppModel(services)
        model.consent()
        model.change { $0.handChosen = true }
        guard filled else { return }
        for start in SceneStart.allCases where start != .camera {
            var picture: String?
            if let art = start.picture { picture = await model.placeArt(art)?.id }
            let scene = start.scene(name: start.title, .portrait, pictureId: picture)
            _ = await services.scenes.update { $0.withScene(scene) }
            if start == .rest { model.draft = SceneDraft(scene) }
        }
        _ = await model.addAsset(data: Data("ID3".utf8), name: "坂道の朝", kind: .audio, fileExtension: "mp3")
        if let song = model.assets.first(where: { $0.kind == .audio }) { model.addBgm(song.id) }
        model.change { $0.externalCamera = true }
        model.desk?.turn(true)
    }

    /// きのうまでの3回。
    private static var walks: [Recap] {
        let today = Calendar.current.startOfDay(for: .now).timeIntervalSince1970
        return [(9, "川沿いを、夕日まで歩く", 1.0, 9.0, 312, 1), (5, "雨の日の、傘をさして街歩き", 2, 13, 241, 0), (4, "喫茶店で、質問に答えます", 3, 19, 188, 0)].map { hours, title, daysAgo, clock, peak, drops in
            let from = Int64((today - daysAgo * 86_400 + clock * 3_600) * 1_000)
            let minutes = hours * 60
            var insights = SessionInsights(stepMs: 60_000)
            insights.viewers = (0..<minutes).map { InsightPoint(atMs: Int64($0) * 60_000, value: Int64(Double(peak) * (0.3 + 0.7 * abs(sin(Double($0) * 5.2 / Double(minutes)))))) }
            insights.chat = (0..<minutes).map { InsightPoint(atMs: Int64($0) * 60_000, value: Int64(1 + 7 * abs(sin(Double($0) * 9 / Double(minutes)))) + ($0 == minutes / 2 ? 40 : 0)) }
            insights.chatPeaks = [InsightPoint(atMs: Int64(minutes / 2) * 60_000, value: 44)]
            insights.money = [MoneyTotal(currency: "JPY", micros: 38_700_000_000, count: 14), MoneyTotal(currency: "USD", micros: 5_000_000, count: 1)]
            (insights.newMembers, insights.giftedMembers, insights.jewels, insights.likes) = (5, 5, 1_200, 214)
            let summary = SessionSummary(
                header: SessionHeader(sessionId: "s-\(hours)", startedAtEpochMs: from, deviceModel: "TEST-1", osVersion: "iOS 18", appVersion: "1.0"),
                durationMs: Int64(minutes + 9) * 60_000, sampleCount: 7_200, averageKbps: 5_800, averageFps: 29.9, disconnects: drops,
                disconnectedMs: Int64(drops) * 18_000, droppedByEncoder: 0, droppedByNetwork: 12, maxBatteryC: nil, batteryPercentUsed: 38, severeMs: nil,
                peakViewers: Int64(peak), chatReceived: 4_914
            )
            return Recap(summary: summary, title: title, watchUrl: "https://www.youtube.com/watch?v=sample0000\(hours)", insights: insights)
        }
    }

    fileprivate static let news = """
    {"version":1,"notices":[{"id":"n1","date":"2026-12-28","title":"録画の分け方を選べるようになりました","body":"設定の「録画のファイルを分ける長さ」から選べます。","url":"https://example.com/"},{"id":"n2","date":"2026-12-20","title":"夜の映りを明るくしました","body":"暗い所で、前より細かい所まで見えます。"}]}
    """
}

/// 決めた返事だけを返す相手。
private struct Replies: HTTPTransport {
    let filled: Bool

    func open(_ request: HTTPRequest) async throws -> HTTPResponse {
        let text = if request.url.contains("/channels") {
            #"{"items":[{"id":"UC-test","snippet":{"title":"見本のチャンネル"}}]}"#
        } else if request.url.contains("broadcastStatus=upcoming"), filled {
            #"{"items":[{"id":"plan-1","snippet":{"title":"朝の港から、坂の上まで","scheduledStartTime":"\#(Date.now.addingTimeInterval(20 * 3_600).ISO8601Format())"},"status":{"lifeCycleStatus":"ready","privacyStatus":"public"},"contentDetails":{}}]}"#
        } else if request.url.hasSuffix("news.json") {
            Rig.news
        } else if request.url.contains("videoCategories") {
            #"{"items":[{"id":"19","snippet":{"title":"旅行とイベント","assignable":true}},{"id":"22","snippet":{"title":"ブログ","assignable":true}}]}"#
        } else {
            #"{"items":[]}"#
        }
        return HTTPResponse(status: 200, headers: ["content-type": "application/json"], body: AsyncThrowingStream {
            $0.yield(Data(text.utf8))
            $0.finish()
        })
    }
}
