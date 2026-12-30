import Foundation
import Synchronization

/// 送る側と受信サーバーの間に立つ中継。回線を細くする・黙って止める・切る。
public final class Relay: Sendable {
    private final class Rate: Sendable {
        let value = Atomic<Int>(.max)
    }

    private let rate = Rate()
    private let listener: PosixListener

    public init(to upstreamPort: Int) {
        let rate = rate
        // 中継の側に溜まると、送る側から細さが見えない。
        listener = PosixListener(receiveBuffer: 16 * 1024) { client in
            guard let upstream = PosixSocket.connect(port: upstreamPort) else { return client.close() }
            startThread {
                while let data = upstream.read(), !data.isEmpty, client.write(data) {}
                client.close()
            }
            while true {
                while rate.value.load(ordering: .relaxed) == 0 { usleep(10_000) }
                guard let data = client.read(upTo: 4_096) else { return upstream.close() }
                if data.isEmpty { return upstream.finishWriting() }
                guard upstream.write(data) else { return client.close() }
                let limit = rate.value.load(ordering: .relaxed)
                if limit > 0, limit < 100_000_000 { usleep(UInt32(data.count * 1_000_000 / limit)) }
            }
        }
    }

    public var port: Int { listener.port }

    /// 1秒に通す量（バイト）。0 なら黙って止まる（切れたとは知らせない）。
    public var bytesPerSecond: Int {
        get { rate.value.load(ordering: .relaxed) }
        set { rate.value.store(newValue, ordering: .relaxed) }
    }

    public func cut() { listener.cut() }

    public func close() { listener.close() }
}
