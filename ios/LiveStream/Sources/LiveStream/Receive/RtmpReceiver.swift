import Foundation
import LiveCore
import Synchronization

public protocol RtmpReceiverListener: EncodedFrameSink {
    func onConnected()

    /// 切れた・相手が終えた。また同じ合言葉でつなげる。
    func onDisconnected(_ problem: ReceiveProblem?)
}

/// 同じ回線の機器（アクションカメラ・別のスマートフォン・PC）から RTMP の映像を1本受ける（F-17）。
///
/// - 合言葉が違う機器には、同じ相手から `maxWrongKeys` 回で、しばらく話を聞かない
/// - 同じ合言葉で新しくつながったら、前の接続を捨てて入れ替える。電波が切れた機器が戻ったとき、古い接続の時間切れを待たせないため
/// - `RtmpReceiverListener` は1つずつ呼ぶ。待たせない
public final class RtmpReceiver: Sendable {
    /// 1935 が RTMP の決まりの番号。ほかのアプリが使っていれば次を試す。
    public static let defaultPorts = Array(1_935...1_939)
    /// 合言葉の前に付く名前。どの機器でも打ちやすいように短い決まった語にする。
    public static let app = "live"
    public static let maxWrongKeys = 5
    static let maxConnections = 4
    static let handshakeMs: Int64 = 5_000
    /// これだけ何も届かなければ切れたとみなす。電波の切れは、相手からの知らせが来ないため。
    static let silenceMs: Int64 = 5_000

    private struct State {
        var closed = false
        var nextID = 0
        var connections: [Int: any ByteChannel] = [:]
        var publishing: Int?
        var gate = KeyGate()
    }

    private let key: Secret
    private let clock: any LiveClock
    private let server: any ByteListener
    private let listener: any RtmpReceiverListener
    private let source: ReceiveSource
    private let state = Mutex(State())
    /// 知らせの順を保つ。状態の鍵とは分け、相手の実装を鍵の中で呼んで固まらないようにする。
    private let delivery = NSRecursiveLock()

    public init(
        key: Secret, clock: any LiveClock, server: any ByteListener, listener: any RtmpReceiverListener, source: ReceiveSource = .externalCamera
    ) {
        self.source = source
        self.key = key
        self.clock = clock
        self.server = server
        self.listener = listener
    }

    /// 待ち受けを始め、番号を返す。どの番号でも待ち受けられなければ投げる。
    public func start(ports: [Int] = RtmpReceiver.defaultPorts) async throws -> Int {
        guard !key.value.isEmpty else { throw ContractError("合言葉が空") }
        var failure: any Error = ChannelError.lost("no-port")
        for port in ports {
            do {
                return try await server.start(port: port) { [weak self] in self?.accept($0) }
            } catch {
                failure = error
            }
        }
        throw failure
    }

    /// 待ち受けが続けられなくなるまで待つ。
    public func waitUntilStopped() async { await server.waitUntilStopped() }

    public func close() {
        server.close()
        delivery.withLock {
            let (channels, wasPublishing) = state.withLock { state in
                defer { state.publishing = nil }
                state.closed = true
                return (Array(state.connections.values), state.publishing != nil)
            }
            for channel in channels { channel.abort() }
            if wasPublishing { listener.onDisconnected(nil) }
        }
    }

    private func accept(_ channel: any ByteChannel) {
        let now = clock.monotonicMs()
        let id = state.withLock { state -> Int? in
            guard !state.closed, state.connections.count < Self.maxConnections, !state.gate.isBlocked(channel.remoteHost, nowMs: now) else { return nil }
            state.nextID += 1
            state.connections[state.nextID] = channel
            return state.nextID
        }
        guard let id else { return channel.abort() }
        Task { await self.serve(channel, id) }
    }

    /// 相手が最後に何か送ってきた時刻と、手順がどこまで進んだか。
    private struct Progress {
        var atMs: Int64
        var publishing = false
    }

    private func serve(_ channel: any ByteChannel, _ id: Int) async {
        let progress = Shared(Progress(atMs: clock.monotonicMs()))
        let watch = Task { [clock] in
            while (try? await clock.sleep(ms: 500)) != nil {
                let (at, publishing) = progress.value.withLock { ($0.atMs, $0.publishing) }
                // 合言葉を言わないまま居座る相手は、少しずつ送ってきても時間を延ばさない。
                if clock.monotonicMs() - at > (publishing ? Self.silenceMs : Self.handshakeMs) { return channel.abort() }
            }
        }
        var problem: ReceiveProblem?
        do {
            try await talk(channel, id, progress)
        } catch let error as UnsupportedMedia {
            problem = error.problem
        } catch {
            // 切れた・手順が合わない。どちらも、相手がつなぎ直すのを待つ。
        }
        watch.cancel()
        channel.abort()
        delivery.withLock {
            let was = state.withLock { state in
                state.connections[id] = nil
                guard state.publishing == id else { return false }
                state.publishing = nil
                return true
            }
            if was { listener.onDisconnected(problem) }
        }
    }

    private func talk(_ channel: any ByteChannel, _ id: Int, _ progress: Shared<Progress>) async throws {
        try await channel.open()
        var session = PublisherSession(source)
        while let data = try await channel.read() {
            session.feed(data)
            if session.isPublishing { progress.value.withLock { $0.atMs = clock.monotonicMs() } }
            while let step = try session.next() {
                switch step {
                case .send(let answer): channel.write(answer) { _ in }
                case .askKey(let given):
                    let right = authorize(channel.remoteHost, given)
                    try await channel.writeAndWait(session.answer(right))
                    guard right, publish(id) else { return }
                    progress.value.withLock { $0 = Progress(atMs: clock.monotonicMs(), publishing: true) }
                case .media(let output): deliver(id, output)
                case .ended: return
                }
            }
        }
    }

    private func authorize(_ host: String?, _ given: String) -> Bool {
        let right = Self.isSame(given, key.value)
        state.withLock { $0.gate.onAttempt(host, right: right, nowMs: clock.monotonicMs()) }
        return right
    }

    /// 何文字目まで合っているかが、かかった時間から分からないように、最後まで比べる。
    static func isSame(_ given: String, _ wanted: String) -> Bool {
        let (a, b) = (Array(given.utf8), Array(wanted.utf8))
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | $1.0 ^ $1.1 } == 0
    }

    private func publish(_ id: Int) -> Bool {
        delivery.withLock {
            let result = state.withLock { state -> (old: (any ByteChannel)?, wasPublishing: Bool)? in
                guard !state.closed else { return nil }
                defer { state.publishing = id }
                return (state.publishing.flatMap { state.connections[$0] }, state.publishing != nil)
            }
            guard let result else { return false }
            result.old?.abort()
            if result.wasPublishing { listener.onDisconnected(nil) }
            listener.onConnected()
            return true
        }
    }

    private func deliver(_ id: Int, _ output: IncomingMedia.Output) {
        delivery.withLock {
            // 入れ替えられた古い接続の残りを、新しい映像に混ぜない。
            guard state.withLock({ $0.publishing == id }) else { return }
            switch output {
            case .videoFormat(let format): listener.onVideoFormat(format)
            case .audioFormat(let format): listener.onAudioFormat(format)
            case .frame(let frame): listener.onFrame(frame)
            }
        }
    }
}

private final class Shared<Value: Sendable>: Sendable {
    let value: Mutex<Value>

    init(_ value: Value) { self.value = Mutex(value) }
}

extension ByteChannel {
    func writeAndWait(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            write(data) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }
}

/// 合言葉を何度も間違える相手を、しばらく相手にしない。相手ごとに数えるので、ほかの機器の接続は止まらない。
struct KeyGate {
    static let blockMs: Int64 = 60_000
    private static let maxHosts = 64

    private struct Record {
        var wrong = 0
        var blockedUntilMs: Int64 = .min
        var touchedMs: Int64 = 0
    }

    private var records: [String: Record] = [:]

    func isBlocked(_ host: String?, nowMs: Int64) -> Bool { (records[host ?? ""]?.blockedUntilMs ?? .min) > nowMs }

    mutating func onAttempt(_ host: String?, right: Bool, nowMs: Int64) {
        let host = host ?? ""
        guard !right else {
            records[host] = nil
            return
        }
        if records[host] == nil, records.count >= Self.maxHosts, let oldest = records.min(by: { $0.value.touchedMs < $1.value.touchedMs }) {
            records[oldest.key] = nil
        }
        var record = records[host] ?? Record()
        record.touchedMs = nowMs
        record.wrong += 1
        if record.wrong >= RtmpReceiver.maxWrongKeys {
            record.wrong = 0
            record.blockedUntilMs = nowMs + Self.blockMs
        }
        records[host] = record
    }
}
