#if os(iOS)
import AVFoundation
import LiveCore
import LiveMediaCore
import LiveMediaParts
import LiveStream
import UIKit

extension DefaultLiveEngine {
    /// 本物の部品で組む。アプリに1つだけ作る。
    /// `faces` は、顔の網・モデル・飾りの絵の置き場と、そこからモデルを開く方法（使い始めるときに1度だけ呼ぶ）。nil なら顔の補正を持たない。
    public convenience init(
        assets: any AssetResolver, clock: any LiveClock, faces: (directory: URL, openNets: @Sendable (URL) throws -> any FaceNets)? = nil
    ) {
        self.init(assets: assets, clock: clock, parts: EngineParts(
            cameras: Self.cameraDriver(), renderer: MetalRenderer(faceDirectory: faces?.directory), videoEncoders: ToolboxEncoders(), audioEncoders: AacEncoders(),
            painter: CoreTextPainter(assets: assets), media: AssetMediaReader(), mic: EngineMicrophone(), speech: OnDeviceSpeech(),
            decoders: ToolboxDecoders(),
            videoQueue: DispatchWorkQueue("video", qos: .userInteractive), paintQueue: DispatchWorkQueue("paint", qos: .utility),
            feedQueue: DispatchWorkQueue("feed", qos: .userInteractive),
            limits: .init(maxFps: 60, maxResolution: .p1440),
            watchBackground: watchAppBackground, addresses: { NetworkAddresses.local() }, makeListener: { NetworkListener() },
            faces: faces.map { FaceParts(directory: $0.directory, queue: DispatchWorkQueue("face", qos: .userInitiated), openNets: $0.openNets) },
            screen: Self.screenAccess()
        ))
    }

    private static func cameraDriver() -> any CameraDriver {
        #if targetEnvironment(simulator)
        SimulatedCameras()
        #else
        CaptureCameras()
        #endif
    }

    /// 拡張との共有の置き場。組み立ての設定（App Group）に無ければ、画面の配信だけが使えない。
    private static func screenAccess() -> EngineParts.ScreenAccess? {
        let group = ScreenShare.groupId(bundleId: Bundle.main.bundleIdentifier ?? "")
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group).map { directory in
            EngineParts.ScreenAccess(directory: directory) { NetworkListener(.thisDevice) }
        }
    }
}

extension RtmpStreamPublisher {
    public convenience init(clock: any LiveClock) { self.init(clock: clock, channels: NetworkChannel.Factory()) }
}

/// 裏に回った・戻ったを知らせ続ける。アプリが終わるまで外さない。
private func watchAppBackground(_ onChange: @escaping @Sendable (Bool) -> Void) {
    let center = NotificationCenter.default
    for (name, background) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
        _ = center.addObserver(forName: name, object: nil, queue: nil) { _ in onChange(background) }
    }
    Task { @MainActor in onChange(UIApplication.shared.applicationState == .background) }
}
#endif
