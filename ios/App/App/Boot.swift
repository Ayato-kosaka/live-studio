import Foundation
import LiveApp
import LiveCore
import LiveFace
import LiveMedia
import LiveMediaCore
import LiveStream
import UIKit
import WebKit

/// 起動。部品を1回だけ組み、画面が消えても動き続けるものを始める。
@MainActor
@Observable
final class Boot {
    private(set) var model: AppModel?
    @ObservationIgnored private var started = false
    /// アプリが終わるまで続ける。
    @ObservationIgnored private var running: [Task<Void, Never>] = []
    /// 画面を開かずに行っている消去。
    @ObservationIgnored private var forgetting: Task<Void, Never>?

    func start() async {
        guard !started else { return }
        started = true
        await forgetting?.value
        let bundle = Bundle.main
        let bundleId = bundle.bundleIdentifier ?? "app.livecaster"
        let vault = KeychainVault(service: bundleId)
        vault.forgetIfReinstalled()
        LiveSession.prepareSound()

        var configuration = AppConfiguration(info: bundle.infoDictionary ?? [:], bundleId: bundleId)
        let directory = Self.directory()
        #if DEBUG
        TestStand.apply(to: &configuration, directory: directory, vault: vault)
        #endif

        // 顔の点のモデルと、塗る場所・飾りの絵。Android と同じファイル。
        let faces = bundle.url(forResource: "face", withExtension: nil)
        let platform = AppPlatform(
            transport: URLSessionTransport(), device: DeviceWatch(), host: LiveSession(), vault: vault,
            makeEngine: { DefaultLiveEngine(assets: $0, clock: $1, faces: faces.map { ($0, { try LiteRtNets(directory: $0) }) }) },
            makePublisher: { RtmpStreamPublisher(clock: $0, channels: NetworkChannel.Factory()) },
            consent: { await GoogleConsent.shared.ask($0, callbackScheme: $1) },
            companion: CompanionNetwork(
                listener: { NetworkListener() }, channels: NetworkChannel.Factory(), ciphers: SystemCiphers(), address: LocalAddress.current
            )
        )
        let services = await AppServices.assemble(
            configuration, app: Self.info(bundle), legal: Self.legal(bundle), osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            directory: directory, platform: platform
        )
        let (engine, controller) = (services.parts.engine, services.controller)
        let board = PictureBoard(engine: engine, painter: ScreenPainter())
        let widgets = WidgetPainter(engine: engine)
        let lockScreen = LockScreen()
        running = [
            // 絵を描く重さで、画面の動きを止めない。
            Task.detached(priority: .utility) { await board.run(controller.pictured) },
            Task { await widgets.run(controller) },
            Task { await lockScreen.run(controller, clock: platform.clock) },
        ]
        model = AppModel(services)
    }

    /// この端末のデータを全部消して、初めて開いたときの形から組み直す。消せないときは false。
    func deleteEverything() async -> Bool {
        guard let old = model, await old.deleteEverything() else { return false }
        model = nil
        for task in running { task.cancel() }
        running = []
        // ウィジェットのページが覚えたログインなど。
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        started = false
        await start()
        return true
    }

    /// OS に起こされたとき。期限の来た、YouTube から受け取ったものを消す。
    func forgetExpired() async {
        if let model { return await model.services.controller.forgetExpired() }
        // 組み立てているところなら、そこで消す。
        if started { return }
        let task = forgetting ?? Task {
            await LocalStorage.forgetExpired(LiveFiles(Self.directory()), app: Self.info(.main))
        }
        forgetting = task
        await task.value
        forgetting = nil
    }

    /// 設定・記録・素材・録画の置き場。端末の控え（iCloud・パソコン）には入れない。
    private static func directory() -> URL {
        var directory = URL.applicationSupportDirectory.appending(path: "live")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        return directory
    }

    /// 同意の画面が無いまま動かさない。入れ忘れは、組み立ての間違い。
    private static func legal(_ bundle: Bundle) -> Legal {
        guard let file = bundle.url(forResource: "legal", withExtension: "json", subdirectory: "legal"), let legal = try? Legal(contentsOf: file) else {
            fatalError("legal.json が入っていない")
        }
        return legal
    }

    private static func info(_ bundle: Bundle) -> AppInfo {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return AppInfo(
            version: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            build: (bundle.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0,
            deviceModel: model, osVersion: "iOS \(UIDevice.current.systemVersion)", deviceName: UIDevice.current.name
        )
    }
}
