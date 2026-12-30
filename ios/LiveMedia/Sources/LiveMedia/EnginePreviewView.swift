#if os(iOS)
@preconcurrency import AVFoundation
import CoreMedia
import LiveMediaCore
import LiveMediaParts
import UIKit

/// 出来上がりの画を映す面。配信に出るのと同じ画をそのまま渡すので、画面のために GPU をもう1度使わない。
public final class EnginePreviewView: UIView, PreviewOutput {
    private nonisolated let screen: Screen

    public override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    public init() {
        // `layerClass` の実体は、`super.init` のあとでしか取れない。
        let screen = Screen()
        self.screen = screen
        super.init(frame: .zero)
        backgroundColor = .black
        isUserInteractionEnabled = false
        guard let layer = layer as? AVSampleBufferDisplayLayer else { return }
        layer.videoGravity = .resizeAspect
        screen.connect(layer.sampleBufferRenderer)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { nil }

    public nonisolated func show(_ image: any MediaImage) { screen.show(image) }

    public nonisolated func clear() { screen.clear() }

    /// 映像の列から渡された画を、画面に送る。
    private final class Screen: @unchecked Sendable {
        private let lock = NSLock()
        private var renderer: AVSampleBufferVideoRenderer?
        private var format: CMVideoFormatDescription?

        func connect(_ renderer: AVSampleBufferVideoRenderer) { lock.withLock { self.renderer = renderer } }

        func show(_ image: any MediaImage) {
            guard let buffer = (image as? PixelImage)?.buffer else { return }
            lock.withLock {
                guard let renderer else { return }
                // 裏に回っているあいだに捨てられたら、作り直してから続ける。
                if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
                // 画面が追い付いていなければ、この1枚は出さない。溜めると遅れて見える。
                guard renderer.isReadyForMoreMediaData, let sample = sample(buffer) else { return }
                renderer.enqueue(sample)
            }
        }

        func clear() { lock.withLock { renderer?.flush(removingDisplayedImage: true, completionHandler: nil) } }

        private func sample(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
            if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: buffer) {
                format = nil
                CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
            }
            guard let format else { return nil }
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
            )
            guard let sample else { return nil }
            // 時刻を待たずに、届いたらすぐ出す。
            if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
                all.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
            }
            return sample
        }
    }
}
#endif
