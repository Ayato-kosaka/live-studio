#if os(iOS)
import CoreMedia
import CoreVideo
import Foundation
import LiveCore
import LiveMediaCore
import LiveMediaParts
import LiveStream
import ReplayKit

/// 端末の画面を撮る拡張（F-20）の中身。拡張の本体（ios/Broadcast）は、OS からの呼び出しをここへ渡すだけ。
///
/// iOS 27 では、ReplayKit の代わりに ScreenCaptureKit を使うよう案内されている。iOS 18〜26 には無いので、ここでは ReplayKit を使う。
public final class ScreenBroadcast: Sendable {
    private let sender: ScreenSender

    /// `onEnd` には、利用者に見せる文の入ったエラーを渡す。
    public init(onEnd: @escaping @Sendable (any Error) -> Void) {
        let group = ScreenShare.groupId(bundleId: Bundle.main.bundleIdentifier ?? "")
        sender = ScreenSender(
            directory: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
            parts: .init(
                encoders: ToolboxEncoders(pixelFormat: ToolboxFitter.pixelFormat), audioEncoders: AacEncoders(), fitter: ToolboxFitter(),
                publisher: RtmpStreamPublisher(clock: SystemLiveClock(), channels: NetworkChannel.Factory()),
                queue: DispatchWorkQueue("screen", qos: .userInteractive)
            )
        ) { onEnd(Self.message($0)) }
    }

    public func start() { sender.start() }

    public func setPaused(_ on: Bool) { sender.setPaused(on) }

    public func take(_ sample: CMSampleBuffer, _ type: RPSampleBufferType) {
        let atNs = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sample), timescale: 1_000_000_000, method: .default).value
        switch type {
        case .video:
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
            let orientation = CMGetAttachment(sample, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
            sender.offer(PixelImage(buffer), rotationDeg: ScreenTurn.degrees(exif: orientation?.intValue ?? 1), atNs: atNs)
        case .audioApp:
            guard let (samples, layout) = Self.read(sample) else { return }
            sender.offer(audio: samples, channels: layout.channels, sampleRate: layout.sampleRate, atNs: atNs)
        // 声は、アプリが拾って混ぜる。
        case .audioMic: break
        @unknown default: break
        }
    }

    /// 戻ると、拡張は OS に片づけられる。アプリに終わりを告げるあいだだけ待つ。
    public func finish() {
        let done = DispatchSemaphore(value: 0)
        Task { [sender] in
            await sender.stop()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    private static func read(_ sample: CMSampleBuffer) -> (samples: [Float], layout: PcmLayout)? {
        guard let format = CMSampleBufferGetFormatDescription(sample), let block = CMSampleBufferGetDataBuffer(sample),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM else { return nil }
        let flags = description.mFormatFlags
        let layout = PcmLayout(
            sampleRate: Int(description.mSampleRate), channels: Int(description.mChannelsPerFrame), bits: Int(description.mBitsPerChannel),
            isFloat: flags & kAudioFormatFlagIsFloat != 0, isBigEndian: flags & kAudioFormatFlagIsBigEndian != 0,
            isPlanar: flags & kAudioFormatFlagIsNonInterleaved != 0
        )
        var bytes = Data(count: CMBlockBufferGetDataLength(block))
        let status = bytes.withUnsafeMutableBytes { bytes in
            bytes.baseAddress.map { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: $0) } ?? kCMBlockBufferNoErr
        }
        guard status == kCMBlockBufferNoErr, let samples = layout.samples(bytes) else { return nil }
        return (samples, layout)
    }

    private static func message(_ end: ScreenSender.End) -> NSError {
        let text = switch end {
        case .notLive: "先に Live Caster で配信を始めてください。"
        case .liveEnded: "配信が終わったので、画面を映すのをやめました。"
        case .failed: "画面を映せませんでした。もう一度お試しください。"
        }
        return NSError(domain: "app.livecaster.broadcast", code: 0, userInfo: [NSLocalizedDescriptionKey: text, NSLocalizedFailureReasonErrorKey: text])
    }
}
#endif
