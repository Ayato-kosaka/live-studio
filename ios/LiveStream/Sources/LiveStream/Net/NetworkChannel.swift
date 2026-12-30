#if canImport(Network)
import Foundation
import Network
import Synchronization

/// `ByteChannel` を Network.framework で。iPhone の本番はこれ。
///
/// Linux では組み立てられないので、試験は `PosixChannel` で同じ約束を確かめている。ここは薄く保つ。
public final class NetworkChannel: ByteChannel {
    public struct Factory: ByteChannelFactory {
        public init() {}

        public func make(host: String, port: Int, secure: Bool) -> any ByteChannel { NetworkChannel(host: host, port: port, secure: secure) }
    }

    /// 相手から返事が無いまま送り直し続ける長さの上限（秒）。OS の中に溜まった分は送信待ちに見えないので、OS の側にも切らせる。
    private static let dropAfterSec = 10
    private static let connectSec = 8
    private static let maxRead = 64 * 1024

    private struct State {
        var started = false
        var aborted = false
        var ready = false
        var viable = true
        var opening: CheckedContinuation<Void, any Error>?
    }

    private let connection: NWConnection?
    private let queue = DispatchQueue(label: "app.livecaster.channel", qos: .userInitiated)
    private let state = Mutex(State())

    init(host: String, port: Int, secure: Bool) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = Self.connectSec
        tcp.connectionDropTime = Self.dropAfterSec
        // TLS の設定は変えない。証明書と名前の確認は OS の決まりどおりに行われる。
        let parameters = NWParameters(tls: secure ? NWProtocolTLS.Options() : nil, tcp: tcp)
        connection = UInt16(exactly: port).flatMap(NWEndpoint.Port.init(rawValue:)).map {
            NWConnection(host: NWEndpoint.Host(host), port: $0, using: parameters)
        }
    }

    /// 待ち受けた側。
    init(accepted: NWConnection) {
        connection = accepted
    }

    public var remoteHost: String? {
        guard case .hostPort(let host, _)? = connection?.endpoint else { return nil }
        return "\(host)"
    }

    public func open() async throws {
        guard let connection else { throw ChannelError.lost("port") }
        connection.stateUpdateHandler = { [weak self] in self?.onState($0) }
        connection.viabilityUpdateHandler = { [weak self] viable in self?.state.withLock { $0.viable = viable } }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            let aborted = state.withLock { state in
                if state.aborted { return true }
                state.opening = done
                state.started = true
                return false
            }
            if aborted { return done.resume(throwing: ChannelError.lost("aborted")) }
            connection.start(queue: queue)
        }
    }

    private func onState(_ new: NWConnection.State) {
        switch new {
        case .ready: finishOpening(nil)
        // 回線が無いとき、OS は戻るまで待ち続ける。いつつなぎ直すかはこちらで決めるので、待たずに失敗とする。
        case .waiting(let error), .failed(let error): finishOpening(Self.reason(error))
        case .cancelled: finishOpening(.lost("aborted"))
        default: break
        }
    }

    private func finishOpening(_ error: ChannelError?) {
        let done = state.withLock { state in
            defer { state.opening = nil }
            if error == nil { state.ready = true }
            return state.opening
        }
        if let error { done?.resume(throwing: error) } else { done?.resume() }
    }

    /// 文には、OS の番号だけを入れる。
    private static func reason(_ error: NWError) -> ChannelError {
        switch error {
        case .tls: .untrusted
        case .posix(let code): .lost("posix-\(code.rawValue)")
        case .dns(let code): .lost("dns-\(code)")
        default: .lost("network")
        }
    }

    public func write(_ data: Data, done: @escaping @Sendable (ChannelError?) -> Void) {
        guard let connection, state.withLock({ $0.started && !$0.aborted }) else {
            return queue.async { done(.lost("aborted")) }
        }
        connection.send(content: data, completion: .contentProcessed { done($0.map(Self.reason)) })
    }

    public func read() async throws -> Data? {
        guard let connection, state.withLock({ $0.started && !$0.aborted }) else { throw ChannelError.lost("aborted") }
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data?, any Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRead) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    done.resume(returning: data)
                } else if let error {
                    done.resume(throwing: Self.reason(error))
                } else if isComplete {
                    done.resume(returning: nil)
                } else {
                    done.resume(throwing: ChannelError.lost("empty"))
                }
            }
        }
    }

    public func finishWriting() {
        guard state.withLock({ $0.started && !$0.aborted }) else { return }
        connection?.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
    }

    public var isGone: Bool { state.withLock { $0.ready && !$0.viable } }

    public func abort() {
        let first = state.withLock { state in
            defer { state.aborted = true }
            return !state.aborted
        }
        if first { connection?.forceCancel() }
    }
}

/// `ByteListener` を Network.framework で。
public final class NetworkListener: ByteListener {
    public enum Reach: Sendable {
        /// 同じ回線の相手だけ。ローカルネットワークの許可が要る。
        case localNetwork
        /// この端末の中だけ。
        case thisDevice
    }

    private struct State {
        var listener: NWListener?
        var closed = false
        var starting: CheckedContinuation<Int, any Error>?
    }

    private let queue = DispatchQueue(label: "app.livecaster.listener", qos: .userInitiated)
    private let state = Mutex(State())
    private let stopped: AsyncStream<Void>
    private let stop: AsyncStream<Void>.Continuation

    private let reach: Reach

    public init(_ reach: Reach = .localNetwork) {
        self.reach = reach
        (stopped, stop) = AsyncStream.makeStream()
    }

    public func start(port: Int, onAccept: @escaping @Sendable (any ByteChannel) -> Void) async throws -> Int {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        switch reach {
        case .localNetwork: parameters.prohibitedInterfaceTypes = [.cellular]
        case .thisDevice: parameters.requiredInterfaceType = .loopback
        }
        guard let number = UInt16(exactly: port), let endpoint = number == 0 ? .any : NWEndpoint.Port(rawValue: number) else { throw ChannelError.lost("port") }
        let listener = try NWListener(using: parameters, on: endpoint)
        listener.newConnectionHandler = { onAccept(NetworkChannel(accepted: $0)) }
        listener.stateUpdateHandler = { [weak self] in self?.onState($0) }
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int, any Error>) in
            let closed = state.withLock { state in
                if state.closed { return true }
                state.listener = listener
                state.starting = done
                return false
            }
            if closed { return done.resume(throwing: ChannelError.lost("aborted")) }
            listener.start(queue: queue)
        }
    }

    private func onState(_ new: NWListener.State) {
        switch new {
        case .ready: finishStarting(nil)
        // `.waiting` は、ローカルネットワークの許可が無いか、回線が無い。許可が出れば、作り直したときに開ける。
        case .waiting, .failed, .cancelled:
            if !finishStarting(.lost("listen")) { stop.finish() }
        default: break
        }
    }

    /// 始めるのを待っていた人に答えたら true。
    @discardableResult
    private func finishStarting(_ error: ChannelError?) -> Bool {
        let (done, listener) = state.withLock { state in
            defer { state.starting = nil }
            return (state.starting, state.listener)
        }
        guard let done else { return false }
        if let error {
            listener?.cancel()
            done.resume(throwing: error)
        } else {
            done.resume(returning: Int(listener?.port?.rawValue ?? 0))
        }
        return true
    }

    public func waitUntilStopped() async { for await _ in stopped {} }

    public func close() {
        let listener = state.withLock { state in
            state.closed = true
            return state.listener
        }
        listener?.cancel()
        finishStarting(.lost("aborted"))
        stop.finish()
    }
}
#endif
