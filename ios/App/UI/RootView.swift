import AVFoundation
import LiveApp
import LiveCore
import Speech
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var allowed = Permissions.cameraAndMicrophone

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            HomeScreen(allowed: allowed) { allowed = Permissions.cameraAndMicrophone }
                .toolbar(.hidden, for: .navigationBar)
                .navigationTitle("配信")
                .navigationDestination(for: AppScreen.self) { destination($0) }
        }
        .overlay(alignment: .top) { MessageView() }
        .foregroundStyle(Palette.text)
        .tint(Palette.accent)
        .preferredColorScheme(.dark)
        .onChange(of: phase, initial: true) {
            // 端末の設定から許可して戻ったときも、ここで分かる。
            allowed = Permissions.cameraAndMicrophone
            switch phase {
            case .active: model.onVisible(true, camera: allowed)
            case .background: model.onVisible(false, camera: allowed)
            default: break
            }
        }
        .onChange(of: allowed && model.hasConsented) { if allowed { model.openPreview() } }
    }

    @ViewBuilder
    private func destination(_ screen: AppScreen) -> some View {
        switch screen {
        case .comments: CommentsScreen()
        case .restrictions: RestrictionsScreen()
        case .scenes: ScenesScreen()
        case .sceneEditor: SceneEditorScreen()
        case .assets: AssetsScreen()
        case .settings: SettingsScreen()
        case .notices: NoticesScreen()
        case .feedback: FeedbackScreen()
        case .reservations: ReservationsScreen()
        case .setup: SetupScreen()
        case .externalCamera: ExternalCameraScreen()
        case .screenShare: ScreenShareScreen()
        case .companion: CompanionScreen()
        case .companionRemote: CompanionRemoteScreen()
        case .recaps: RecapsScreen()
        case .recap(let id): RecapScreen(id: id)
        case .licenses: LicensesScreen()
        case .legal(let document): LegalScreen(document: document)
        case .revoke: RevokeScreen()
        }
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

enum Permissions {
    static var cameraAndMicrophone: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// 一度断ると OS は尋ねる画面を出さなくなるので、端末の設定へ案内する。
    static var refused: Bool {
        [AVMediaType.video, .audio].contains { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: $0)) }
    }

    static func request() async {
        _ = await AVCaptureDevice.requestAccess(for: .video)
        _ = await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// 字幕のために話した言葉を読む許可。もう許してあれば、すぐ返る。
    static func requestSpeech() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { done in
            // OS は別のスレッドから呼び返す。
            SFSpeechRecognizer.requestAuthorization { @Sendable status in done.resume(returning: status == .authorized) }
        }
    }
}

/// カメラとマイクが使えるようになるまで出す。
struct PermissionScreen: View {
    let onChanged: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var refused = Permissions.refused

    var body: some View {
        VStack(spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("配信に使うものを\n許可してください").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    row("video.fill", "カメラ", "配信を始めると、映した映像を YouTube へ送ります。アプリを離れると、待機の絵に替わります")
                    row("mic.fill", "マイク", "声とまわりの音を、映像と一緒に YouTube へ送ります。アプリを離れても、配信を終えるまで続きます")
                    if refused { NoticeBar(text: "端末の設定で、カメラとマイクを許可してください。", tone: .info) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 60)
            }
            PrimaryButton(title: refused ? "端末の設定を開く" : "許可する") {
                if refused {
                    if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                } else {
                    Task {
                        await Permissions.request()
                        refused = Permissions.refused
                        onChanged()
                    }
                }
            }
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(Palette.background.ignoresSafeArea())
    }

    private func row(_ icon: String, _ title: String, _ note: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .foregroundStyle(Palette.accent)
                .frame(width: 48, height: 48)
                .background(Palette.surfaceHigh, in: .rect(cornerRadius: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(note).font(.subheadline).foregroundStyle(Palette.textMuted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
