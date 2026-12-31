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
        VStack(spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("配信に使うものを\n許可してください").textStyle(.title).accessibilityAddTraits(.isHeader)
                    row(.camera, "カメラ", "配信を始めると、映した映像を YouTube へ送ります。アプリを離れると、待機の絵に替わります")
                    row(.mic, "マイク", "声とまわりの音を、映像と一緒に YouTube へ送ります。アプリを離れても、配信を終えるまで続きます")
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Paint.panel.ignoresSafeArea())
        .onPanel()
    }

    private func row(_ icon: AppIcon, _ title: String, _ note: String) -> some View {
        HStack(spacing: 16) {
            LineIcon(icon)
                .frame(width: 48, height: 48)
                .background(Paint.sunk, in: .button)
            VStack(alignment: .leading) {
                Text(title).textStyle(.row)
                Text(note).textStyle(.note).foregroundStyle(Paint.text2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
