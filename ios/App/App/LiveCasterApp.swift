import BackgroundTasks
import LiveApp
import LiveCore
import SwiftUI
import UIKit

@main
struct LiveCasterApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase
    @State private var boot = Boot()

    var body: some SwiftUI.Scene {
        let boot = boot
        return WindowGroup {
            ZStack {
                Color("LaunchBackground").ignoresSafeArea()
                if let model = boot.model {
                    RootView()
                        .environment(model)
                        .environment(boot)
                        .onChange(of: model.settings.orientation, initial: true) { delegate.turn(to: model.settings.orientation) }
                }
            }
            .task { await boot.start() }
        }
        .onChange(of: phase) { if phase == .background { Housekeeping.request() } }
        .backgroundTask(.appRefresh(Housekeeping.id)) { @Sendable in
            await Housekeeping.request()
            await boot.forgetExpired()
        }
    }
}

/// アプリを開かない日が続いても、期限の来たものを消すために、1日に1回ほど起こしてもらう。
/// 起こすかどうかは OS が決める。起こされなくても、次に開いたときに、画面に出す前に消す。
@MainActor
enum Housekeeping {
    nonisolated static let id = (Bundle.main.bundleIdentifier ?? "app.livecaster") + ".forget"

    static func request() {
        let request = BGAppRefreshTaskRequest(identifier: id)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 24 * 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// 画面の向きは、端末の傾きではなく、選んだ配信の向きに合わせる（歩きながらでも勝手に回らないように）。
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    private var allowed = UIInterfaceOrientationMask.portrait

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        PageBar.dress()
        return true
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { allowed }

    func turn(to orientation: LiveCore.Orientation) {
        allowed = orientation == .portrait ? .portrait : .landscape
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed))
        }
    }
}
