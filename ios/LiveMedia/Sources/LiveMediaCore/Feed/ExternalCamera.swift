import Foundation
import LiveCore
import LiveStream
import Synchronization

/// 外部カメラの受け口（F-17）。合言葉があるあいだだけ待ち受ける。切れても・待ち受けられなくても、カメラの配信は変わらない。
final class ExternalCamera: Sendable {
    /// 住所を見直す間隔。回線を替えたら、画面の表示も替わる。
    private static let addressEveryMs: Int64 = 3_000
    private static let retryMs: Int64 = 5_000

    private let feed: EncodedFeed
    private let clock: any LiveClock
    private let makeListener: @Sendable () -> any ByteListener
    private let addresses: @Sendable () -> [String]
    private let source: StateSource<ExternalCameraState>
    private let task = Mutex<(key: Secret?, task: Task<Void, Never>?)>((nil, nil))

    init(
        feed: EncodedFeed, clock: any LiveClock, makeListener: @escaping @Sendable () -> any ByteListener,
        addresses: @escaping @Sendable () -> [String], source: StateSource<ExternalCameraState>
    ) {
        self.feed = feed
        self.clock = clock
        self.makeListener = makeListener
        self.addresses = addresses
        self.source = source
    }

    deinit { task.withLock { $0.task?.cancel() } }

    func set(_ key: Secret?) {
        task.withLock { state in
            guard state.key != key else { return }
            let old = state.task
            old?.cancel()
            state.key = key
            state.task = Task { [weak self] in
                // 前の待ち受けが番号を放してから始める。
                await old?.value
                guard let key else { return }
                await self?.listen(key)
            }
        }
    }

    private func listen(_ key: Secret) async {
        defer { source.send(.off) }
        while !Task.isCancelled {
            let received = Received(feed)
            let receiver = RtmpReceiver(key: key, clock: clock, server: makeListener(), listener: received)
            if let port = try? await receiver.start(), !Task.isCancelled {
                // どちらかが先に終わったら、もう片方も止めて開き直す。
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await receiver.waitUntilStopped() }
                    group.addTask { [self] in
                        while !Task.isCancelled {
                            source.send(received.state(urls: addresses().map { "rtmp://\($0):\(port)/\(RtmpReceiver.app)" }))
                            await received.waitChange(clock, Self.addressEveryMs)
                        }
                    }
                    await group.next()
                    group.cancelAll()
                    receiver.close()
                }
            }
            receiver.close()
            feed.onEnded()
            if Task.isCancelled { return }
            source.send(.unavailable)
            try? await clock.sleep(ms: Self.retryMs)
        }
    }

    /// 受信のスレッドから呼ばれる。
    private final class Received: RtmpReceiverListener {
        private struct State {
            var connected = false
            var problem: ReceiveProblem?
            var size: (width: Int, height: Int)?
        }

        private let feed: EncodedFeed
        private let now = Mutex(State())
        private let changes = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

        init(_ feed: EncodedFeed) { self.feed = feed }

        func state(urls: [String]) -> ExternalCameraState {
            let now = now.withLock { $0 }
            if now.connected, let size = now.size { return .connected(width: size.width, height: size.height) }
            return urls.isEmpty ? .unavailable : .waiting(urls: urls, problem: now.problem)
        }

        /// 何か変わるか、`ms` 経つまで待つ。
        func waitChange(_ clock: any LiveClock, _ ms: Int64) async {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [stream = changes.stream] in for await _ in stream { return } }
                group.addTask { try? await clock.sleep(ms: ms) }
                await group.next()
                group.cancelAll()
            }
        }

        private func change(_ edit: (inout State) -> Void) {
            now.withLock { edit(&$0) }
            changes.continuation.yield()
        }

        func onConnected() {
            change {
                $0.connected = true
                $0.problem = nil
                $0.size = nil
            }
        }

        func onDisconnected(_ problem: ReceiveProblem?) {
            feed.onEnded()
            change {
                $0.connected = false
                $0.problem = problem
            }
        }

        func onVideoFormat(_ format: VideoFormat) {
            feed.onVideoFormat(format)
            change { $0.size = (format.width, format.height) }
        }

        func onAudioFormat(_ format: AudioFormat) { feed.onAudioFormat(format) }

        func onFrame(_ frame: EncodedFrame) { feed.onFrame(frame) }
    }
}
