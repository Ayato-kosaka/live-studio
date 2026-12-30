import LiveApp
import LiveCore
import SwiftUI
import UIKit

@main
struct LiveCasterApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var boot = Boot()

    var body: some SwiftUI.Scene {
        WindowGroup {
            ZStack {
                Palette.background.ignoresSafeArea()
                if let model = boot.model {
                    RootView()
                        .environment(model)
                        .onChange(of: model.settings.orientation, initial: true) { delegate.turn(to: model.settings.orientation) }
                }
            }
            .task { await boot.start() }
        }
    }
}

/// 画面の向きは、端末の傾きではなく、選んだ配信の向きに合わせる（歩きながらでも勝手に回らないように）。
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    private var allowed = UIInterfaceOrientationMask.portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { allowed }

    func turn(to orientation: LiveCore.Orientation) {
        allowed = orientation == .portrait ? .portrait : .landscape
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed))
        }
    }
}
