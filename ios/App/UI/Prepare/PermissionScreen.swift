import AVFoundation
import LiveApp
import LiveCore
import Speech
import SwiftUI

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
        GuideStep(step: 1, title: "配信に使う物を\n許可してください", button: refused ? "端末の設定を開く" : "許可する", artShare: 0.42, onButton: ask) {
            // 絵の円の上には題が来るので、下の縁にそろえる。
            GeometryReader { space in
                ArtImage(.permission).frame(height: space.size.height * 0.76).frame(width: space.size.width, height: space.size.height, alignment: .bottom)
            }
        } content: {
            if refused { NoticeBar(text: "端末の設定で、カメラとマイクを許可してください。", tone: .info).padding(.horizontal, Space.edge).padding(.vertical, 6) }
            fact(.camera, "カメラ", "配信を始めると、映した映像を YouTube へ送ります。アプリを離れると、待機の絵に替わります", .video)
            fact(.mic, "マイク", "声とまわりの音を、映像と一緒に YouTube へ送ります。アプリを離れても、配信を終えるまで続きます", .audio)
            PageNote("顔の補正は、この端末の中で行います。設定・配信の記録・録画も、この端末の中に残します。")
        }
    }

    private func fact(_ icon: AppIcon, _ title: String, _ note: String, _ kind: AVMediaType) -> some View {
        Fact(icon: icon, title: title, note: note) { if AVCaptureDevice.authorizationStatus(for: kind) == .authorized { Done(text: "済み") } }.groove()
    }

    private func ask() {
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
