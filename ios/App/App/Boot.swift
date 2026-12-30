import Foundation
import LiveApp
import LiveCore
import LiveMedia
import LiveMediaCore
import LiveStream
import UIKit

/// 起動。部品を1回だけ組み、画面が消えても動き続けるものを始める。
@MainActor
@Observable
final class Boot {
    private(set) var model: AppModel?
    @ObservationIgnored private var started = false
    /// アプリが終わるまで続ける。
    @ObservationIgnored private var running: [Task<Void, Never>] = []

    func start() async {
        guard !started else { return }
        started = true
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

        let platform = AppPlatform(
            transport: URLSessionTransport(), device: DeviceWatch(), host: LiveSession(), vault: vault,
            makeEngine: { DefaultLiveEngine(assets: $0, clock: $1) }, makePublisher: { RtmpStreamPublisher(clock: $0, channels: NetworkChannel.Factory()) },
            consent: { await GoogleConsent.shared.ask($0, callbackScheme: $1) },
            companion: CompanionNetwork(
                listener: { NetworkListener() }, channels: NetworkChannel.Factory(), ciphers: SystemCiphers(), address: LocalAddress.current
            )
        )
        let services = await AppServices.assemble(
            configuration, app: Self.info(bundle), osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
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

    /// 設定・記録・素材・録画の置き場。端末の控え（iCloud・パソコン）には入れない。
    private static func directory() -> URL {
        var directory = URL.applicationSupportDirectory.appending(path: "live")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        return directory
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
