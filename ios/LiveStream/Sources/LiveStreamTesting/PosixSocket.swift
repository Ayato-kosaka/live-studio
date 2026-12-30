import Dispatch
import Foundation
import LiveStream
import Synchronization

#if canImport(Glibc)
import Glibc
private let streamType = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
private let streamType = SOCK_STREAM
#endif

/// 1本のソケット。読み書きは待つので、呼ぶ側が専用のスレッドを用意する。
public final class PosixSocket: Sendable {
    private struct Storage {
        var descriptor: Int32
        var users = 0
        var closing = false
    }

    private let storage: Mutex<Storage>

    init(descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, Int32(IPPROTO_TCP), TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        storage = Mutex(Storage(descriptor: descriptor))
    }

    deinit { close() }

    static func address(_ port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = in_addr_t(0x7F00_0001).bigEndian
        return address
    }

    /// 127.0.0.1 につなぐ。
    public static func connect(port: Int, sendBuffer: Int32 = 256 * 1024) -> PosixSocket? {
        let descriptor = socket(AF_INET, streamType, 0)
        guard descriptor >= 0 else { return nil }
        var size = sendBuffer
        setsockopt(descriptor, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        var to = address(port)
        let result = withUnsafePointer(to: &to) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                systemConnect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            _ = systemClose(descriptor)
            return nil
        }
        return PosixSocket(descriptor: descriptor)
    }

    private func use<Value>(_ body: (Int32) -> Value) -> Value? {
        guard let descriptor = storage.withLock({ state -> Int32? in
            guard !state.closing else { return nil }
            state.users += 1
            return state.descriptor
        }) else { return nil }
        defer { release { $0.users -= 1 } }
        return body(descriptor)
    }

    private func release(_ change: (inout Storage) -> Void) {
        // 使っている最中の番号を閉じると、別のものに使い回されて混ざる。最後の1人が閉じる。
        let old = storage.withLock { state -> Int32? in
            change(&state)
            guard state.closing, state.users == 0, state.descriptor >= 0 else { return nil }
            defer { state.descriptor = -1 }
            return state.descriptor
        }
        if let old { _ = systemClose(old) }
    }

    /// 全部書く。切れていたら false。
    public func write(_ data: Data) -> Bool {
        use { descriptor in
            data.withUnsafeBytes { bytes in
                var at = 0
                while at < bytes.count {
                    let count = send(descriptor, bytes.baseAddress! + at, bytes.count - at, Int32(MSG_NOSIGNAL))
                    if count <= 0 { return false }
                    at += count
                }
                return true
            }
        } ?? false
    }

    /// 届いた分。閉じられたら空、切れたら nil。
    public func read(upTo count: Int = 64 * 1024) -> Data? {
        let result = use { descriptor -> Data? in
            var buffer = [UInt8](repeating: 0, count: count)
            let got = recv(descriptor, &buffer, count, 0)
            return got < 0 ? nil : Data(buffer.prefix(got))
        }
        return result ?? nil
    }

    public func finishWriting() {
        _ = use { shutdown($0, Int32(SHUT_WR)) }
    }

    public func close() {
        release { state in
            if !state.closing { shutdown(state.descriptor, Int32(SHUT_RDWR)) }
            state.closing = true
        }
    }
}

private func systemConnect(_ descriptor: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
    connect(descriptor, address, length)
}

private func systemClose(_ descriptor: Int32) -> Int32 { close(descriptor) }

/// 127.0.0.1 で待ち受け、つながるたびに `serve` を別のスレッドで呼ぶ。
public final class PosixListener: Sendable {
    public let port: Int
    private let descriptor: Int32
    private let accepted = Mutex<[PosixSocket]>([])
    private let closed = Atomic<Bool>(false)

    /// `receiveBuffer` を小さくすると、受ける側に溜まらず、送る側から細さが見える。
    public init(port: Int = 0, receiveBuffer: Int32? = nil, serve: @escaping @Sendable (PosixSocket) -> Void) {
        descriptor = socket(AF_INET, streamType, 0)
        if var size = receiveBuffer { setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size)) }
        var at = PosixSocket.address(port)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let descriptor = descriptor
        let ok = withUnsafeMutablePointer(to: &at) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 16) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        precondition(ok, "待ち受けを開けない")
        self.port = Int(in_port_t(bigEndian: at.sin_port))
        startThread { [weak self] in
            while true {
                let client = accept(descriptor, nil, nil)
                guard client >= 0, let self else { return }
                let socket = PosixSocket(descriptor: client)
                if closed.load(ordering: .relaxed) { return socket.close() }
                accepted.withLock { $0.append(socket) }
                startThread { serve(socket) }
            }
        }
    }

    public var acceptedCount: Int { accepted.withLock { $0.count } }

    /// いまの接続を全部切る。待ち受けは続ける。
    public func cut() {
        for socket in accepted.withLock({ $0 }) { socket.close() }
    }

    public func close() {
        guard !closed.exchange(true, ordering: .relaxed) else { return }
        shutdown(descriptor, Int32(SHUT_RDWR))
        _ = systemClose(descriptor)
        cut()
    }
}

/// 待ちっぱなしになる仕事は、Swift の共有のスレッドを塞がないように自分のスレッドで行う。
func startThread(_ body: @escaping @Sendable () -> Void) {
    let thread = Thread(block: body)
    thread.stackSize = 512 * 1024
    thread.start()
}

/// `ByteChannel` を POSIX のソケットで。暗号化はしない。
public final class PosixChannel: ByteChannel {
    public struct Factory: ByteChannelFactory {
        public init() {}

        public func make(host: String, port: Int, secure: Bool) -> any ByteChannel { PosixChannel(port: port, secure: secure) }
    }

    private struct State {
        var socket: PosixSocket?
        var aborted = false
    }

    private let port: Int
    private let secure: Bool
    private let state: Mutex<State>
    private let writes = DispatchQueue(label: "posix.write")
    private let reads = DispatchQueue(label: "posix.read")

    init(port: Int, secure: Bool) {
        self.port = port
        self.secure = secure
        state = Mutex(State())
    }

    /// 待ち受けた側。
    init(accepted: PosixSocket) {
        port = 0
        secure = false
        state = Mutex(State(socket: accepted))
    }

    public var remoteHost: String? { "127.0.0.1" }

    public func open() async throws {
        if state.withLock({ $0.socket != nil }) { return }
        if secure { throw ChannelError.untrusted }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            reads.async { [self] in
                guard let socket = PosixSocket.connect(port: port) else { return done.resume(throwing: ChannelError.lost("connect")) }
                let aborted = state.withLock {
                    $0.socket = socket
                    return $0.aborted
                }
                if aborted { socket.close() }
                done.resume()
            }
        }
    }

    public func write(_ data: Data, done: @escaping @Sendable (ChannelError?) -> Void) {
        let socket = state.withLock { $0.socket }
        writes.async { done(socket?.write(data) == true ? nil : .lost("write")) }
    }

    public func read() async throws -> Data? {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data?, any Error>) in
            let socket = state.withLock { $0.socket }
            reads.async {
                guard let data = socket?.read() else { return done.resume(throwing: ChannelError.lost("read")) }
                done.resume(returning: data.isEmpty ? nil : data)
            }
        }
    }

    public func finishWriting() {
        let socket = state.withLock { $0.socket }
        writes.async { socket?.finishWriting() }
    }

    public var isGone: Bool { false }

    public func abort() {
        let socket = state.withLock {
            $0.aborted = true
            return $0.socket
        }
        socket?.close()
    }
}

/// `ByteListener` を POSIX のソケットで。
public final class PosixByteListener: ByteListener {
    private let listener = Mutex<PosixListener?>(nil)
    private let (stopped, stop) = AsyncStream.makeStream(of: Void.self)

    public init() {}

    public func start(port: Int, onAccept: @escaping @Sendable (any ByteChannel) -> Void) async throws -> Int {
        let made = PosixListener(port: port) { onAccept(PosixChannel(accepted: $0)) }
        listener.withLock { $0 = made }
        return made.port
    }

    public func waitUntilStopped() async { for await _ in stopped {} }

    public func close() {
        listener.withLock { $0 }?.close()
        stop.finish()
    }
}
