import Foundation
import LiveCore
import LiveStream
import Synchronization

/// 端末の画面の受け口（F-20）。アプリの側。
///
/// 場面に画面を出した配信のあいだだけ、この端末の中からしか届かない口を開き、待ち合わせの紙（`ScreenLink`）を置く。
/// 拡張が来なくても・途中で止まっても、カメラの配信は変わらない。
final class ScreenReceiver: Sendable {
    private struct State {
        var shape: ScreenShape?
        /// 開いている口。開くまでは nil。
        var open: (port: Int, key: String)?
        var task: Task<Void, Never>?
    }

    private static let retryMs: Int64 = 1_000

    private let feed: EncodedFeed
    private let clock: any LiveClock
    private let directory: URL
    private let makeListener: @Sendable () -> any ByteListener
    private let state = Mutex(State())

    init(feed: EncodedFeed, clock: any LiveClock, directory: URL, makeListener: @escaping @Sendable () -> any ByteListener) {
        self.feed = feed
        self.clock = clock
        self.directory = directory
        self.makeListener = makeListener
        // 前に落ちた回の紙が残っていると、拡張が誰もいない口へ送り続ける。
        ScreenLink.remove(from: directory)
    }

    deinit { state.withLock { $0.task?.cancel() } }

    /// 開く・頼む形を変える・閉じる（nil）。
    func set(_ shape: ScreenShape?) {
        state.withLock { state in
            let was = state.shape
            state.shape = shape
            if (was == nil) != (shape == nil) {
                let old = state.task
                old?.cancel()
                state.task = Task { [weak self] in
                    await old?.value
                    if shape != nil, !Task.isCancelled { await self?.listen() }
                }
            }
            post(state)
        }
    }

    /// 紙を、いまの状態に合わせる。順番が入れ替わらないように、錠の中で書く。
    private func post(_ state: State) {
        if let open = state.open, let shape = state.shape {
            try? ScreenLink(port: open.port, key: open.key, shape: shape).write(to: directory)
        } else {
            ScreenLink.remove(from: directory)
        }
    }

    private func setOpen(_ open: (port: Int, key: String)?) {
        state.withLock { state in
            state.open = open
            post(state)
        }
    }

    private func listen() async {
        while !Task.isCancelled {
            let key = Self.randomKey()
            let receiver = RtmpReceiver(key: Secret(key), clock: clock, server: makeListener(), listener: Relay(feed), source: .ownScreen)
            if let port = try? await receiver.start(ports: [0]), !Task.isCancelled {
                setOpen((port, key))
                await withTaskCancellationHandler { await receiver.waitUntilStopped() } onCancel: { receiver.close() }
                setOpen(nil)
            }
            receiver.close()
            feed.onEnded()
            try? await clock.sleep(ms: Self.retryMs)
        }
    }

    private static func randomKey() -> String {
        var random = SystemRandomNumberGenerator()
        return (0..<4).map { _ in String(random.next() as UInt64, radix: 36) }.joined()
    }

    private final class Relay: RtmpReceiverListener {
        private let feed: EncodedFeed

        init(_ feed: EncodedFeed) { self.feed = feed }

        func onConnected() {}
        func onDisconnected(_ problem: ReceiveProblem?) { feed.onEnded() }
        func onVideoFormat(_ format: VideoFormat) { feed.onVideoFormat(format) }
        func onAudioFormat(_ format: AudioFormat) { feed.onAudioFormat(format) }
        func onFrame(_ frame: EncodedFrame) { feed.onFrame(frame) }
    }
}
