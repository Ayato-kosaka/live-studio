import CoreMedia
import LiveMediaBroadcast
import ReplayKit

/// 端末の画面の配信（F-20）の入口。OS が、利用者の許可のあとに別のプロセスとして起こす。中身は LiveMediaBroadcast にある。
final class SampleHandler: RPBroadcastSampleHandler, @unchecked Sendable {
    private lazy var broadcast = ScreenBroadcast { [weak self] in self?.finishBroadcastWithError($0) }

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) { broadcast.start() }

    override func broadcastPaused() { broadcast.setPaused(true) }

    override func broadcastResumed() { broadcast.setPaused(false) }

    override func broadcastFinished() { broadcast.finish() }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        broadcast.take(sampleBuffer, sampleBufferType)
    }
}
