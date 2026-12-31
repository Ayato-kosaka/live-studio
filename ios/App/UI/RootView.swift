import AVFoundation
import LiveApp
import LiveCore
import Speech
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var allowed = Permissions.cameraAndMicrophone
    @State private var device = DeviceLight()

    /// 映像を出している画面。昼の設定でも、時計や電池の字を白くする。
    private var onVideo: Bool { model.path.isEmpty && model.hasConsented && allowed }

    private var night: Bool {
        switch model.settings.panelLight {
        case .auto: device.dark
        case .day: false
        case .night: true
        }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            HomeScreen(allowed: allowed) { allowed = Permissions.cameraAndMicrophone }
                .toolbar(.hidden, for: .navigationBar)
                .navigationTitle("配信")
                .navigationDestination(for: AppScreen.self) { destination($0) }
        }
        .overlay(alignment: .top) { MessageView() }
        .textStyle(.body)
        .tint(night ? SurfaceColors.night.text : SurfaceColors.day.text)
        .onPanel()
        .environment(\.night, night)
        .environment(\.leftHanded, model.settings.leftHanded)
        .preferredColorScheme(onVideo || night ? .dark : .light)
        .onChange(of: phase, initial: true) {
            // 端末の設定から許可して戻ったときや、外観モードを変えて戻ったときも、ここで分かる。
            device.read()
            allowed = Permissions.cameraAndMicrophone
            switch phase {
            case .active: model.onVisible(true, camera: allowed)
            case .background: model.onVisible(false, camera: allowed)
            default: break
            }
        }
        .onChange(of: onVideo) { device.read() }
        .onChange(of: allowed && model.hasConsented) { if allowed { model.openPreview() } }
    }

    @ViewBuilder
    private func destination(_ screen: AppScreen) -> some View {
        switch screen {
        case .comments: CommentsScreen()
        case .restrictions: RestrictionsScreen()
        case .scenes: ScenesScreen()
        case .sceneEditor: SceneEditorScreen()
        case .parts: PartsScreen()
        case .stickers: StickersScreen()
        case .frames: FramesScreen()
        case .opening(let id): OpeningScreen(sceneId: id)
        case .assets: AssetsScreen()
        case .settings: SettingsScreen()
        case .quality: QualityScreen()
        case .handSettings: HandSettingsScreen()
        case .lookSettings: LookSettingsScreen()
        case .rules: RulesScreen()
        case .notices: NoticesScreen()
        case .feedback: FeedbackScreen()
        case .reservations: ReservationsScreen()
        case .plan: PlanScreen()
        case .setup: SetupScreen()
        case .externalCamera: ExternalCameraScreen()
        case .screenShare: ScreenShareScreen()
        case .companion: CompanionScreen()
        case .companionRemote: CompanionRemoteScreen()
        case .recaps: RecapsScreen()
        case .recap(let id): RecapScreen(id: id)
        case .recapNumbers(let id): RecapNumbersScreen(id: id)
        case .recapImage(let id): RecapImageScreen(id: id)
        case .licenses: LicensesScreen()
        case .legal(let document): LegalScreen(document: document)
        case .revoke: RevokeScreen()
        }
    }
}

/// 端末の「外観モード」。`preferredColorScheme` を使うと、窓も場面（UIWindowScene）もその値に変わり、端末の側の値が読めなくなる。
/// 変わらずに残るのは UIScreen の値だけで、これは変わっても知らせが来ないので、戻ったときと画面が替わったときに読み直す。
@MainActor @Observable
private final class DeviceLight {
    private(set) var dark = false

    init() { read() }

    func read() {
        guard let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first else { return }
        let now = scene.screen.traitCollection.userInterfaceStyle == .dark
        if dark != now { dark = now }
    }
}

private struct HomeScreen: View {
    let allowed: Bool
    let onPermission: () -> Void

    @Environment(AppModel.self) private var model
    /// ほかの画面が載っているあいだは、映りを描かない（熱を増やさない）。
    @State private var onTop = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !model.hasConsented {
                ConsentScreen()
            } else if !allowed, !model.settings.handChosen {
                HandScreen()
            } else if !allowed {
                PermissionScreen(onChanged: onPermission)
            } else if model.status.stage == .preparing {
                PrepareScreen(showsPreview: onTop)
            } else {
                LiveScreen(showsPreview: onTop)
            }
        }
        .onChange(of: model.path.isEmpty, initial: true) { onTop = model.path.isEmpty }
    }
}
