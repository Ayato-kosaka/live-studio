import Foundation
import LiveCore
import LiveStream
import Synchronization

/// リモコンの側の人に伝える合言葉。1台つなぐと使い終わる。
public struct CompanionCode: Equatable, Sendable {
    public let code: String
    public let expiresAtMs: Int64
}

/// 配信中の端末の側（F-19）。同じ回線の `maxRemotes` 台までのリモコンを受ける。どの失敗もここで終わり、配信には関わらない。
///
/// - つなげるのは、`newCode` で出した合言葉を知っている相手だけ。合言葉は `codeLifeMs` で無効になり、1度つないでも、
///   どこからでも合わせて `maxWrong` 回間違えても無効になる
/// - 合言葉を知らない相手には、様子も名前も返さない
final class CompanionHost: Sendable {
    /// どれも、画面のスレッドの外から呼ばれる。
    struct Events: Sendable {
        var onCommand: @Sendable (CompanionCommand) -> Void
        /// つながっているリモコンの名前。増えた・減ったときに。
        var onRemotes: @Sendable ([String]) -> Void
        /// 合言葉が使い終わった・間違いが続いて無効になった。
        var onCodeGone: @Sendable (_ used: Bool) -> Void
    }

    /// 先頭が空いていれば、リモコンの側は番号を打たなくてよい。
    static let defaultPorts = Array(47_800...47_804)
    static let codeLifeMs: Int64 = 5 * 60_000
    static let maxWrong = 5
    static let maxRemotes = 3
    private static let maxConnections = 8
    private static let handshakeMs: Int64 = 5_000
    private static let maxName = 40

    private struct Offer {
        let code: CompanionCode
        let salt: Data
        let secret: Data
        var wrong = 0
    }

    /// つながっているリモコン1台。
    private final class Remote: Sendable {
        let name: String
        let channel: CompanionChannel
        let wake: AsyncStream<Void>
        let waker: AsyncStream<Void>.Continuation
        private let waiting = Mutex<Data?>(nil)

        init(_ name: String, _ channel: CompanionChannel) {
            self.name = name
            self.channel = channel
            (wake, waker) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        /// 遅いリモコンには、途中を飛ばしていちばん新しい様子だけを送る。
        func offer(_ message: Data) {
            waiting.withLock { $0 = message }
            waker.yield()
        }

        func take() -> Data? {
            waiting.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }
        }
    }

    private struct State {
        var closed = false
        var offer: Offer?
        var nextId = 0
        var connections: [Int: any ByteChannel] = [:]
        /// つながった順。
        var remotes: [(id: Int, remote: Remote)] = []
        var tickets: [String: Data] = [:]
        var status: Data?
    }

    private let clock: any LiveClock
    private let server: any ByteListener
    private let ciphers: any CompanionCiphers
    private let events: Events
    private let state = Mutex(State())

    init(clock: any LiveClock, server: any ByteListener, ciphers: any CompanionCiphers, events: Events) {
        self.clock = clock
        self.server = server
        self.ciphers = ciphers
        self.events = events
    }

    /// 待ち受けを始め、番号を返す。どの番号でも待ち受けられなければ投げる。
    func start(ports: [Int] = defaultPorts) async throws -> Int {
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
    func waitUntilStopped() async { await server.waitUntilStopped() }

    /// 新しい合言葉を出す。前のものは、その場で無効になる。計算が重いので、画面のスレッドの外で行う。
    @concurrent
    func newCode() async -> CompanionCode {
        let code = CompanionCode(code: CompanionCrypto.newCode(), expiresAtMs: clock.monotonicMs() + Self.codeLifeMs)
        let salt = CompanionCrypto.random(CompanionCrypto.saltBytes)
        let offer = Offer(code: code, salt: salt, secret: ciphers.stretch(code.code, salt: salt, iterations: CompanionCrypto.iterations))
        state.withLock { $0.offer = offer }
        return code
    }

    /// つながっているリモコン全部に、いまの様子を送る。待たない。
    func publish(_ status: CompanionStatus) {
        guard let message = try? LiveCasterJSON.encode(CompanionMessage.status(status)) else { return }
        let remotes = state.withLock { state in
            state.status = message
            return state.remotes.map(\.remote)
        }
        for remote in remotes { remote.offer(message) }
    }

    /// つながっているものを全部切り、合言葉なしでつなぎ直せないようにする。
    func disconnectAll() {
        let remotes = state.withLock { state in
            state.tickets = [:]
            return state.remotes.map(\.remote)
        }
        for remote in remotes { remote.channel.close() }
    }

    func close() {
        server.close()
        let connections = state.withLock { state in
            state.closed = true
            state.offer = nil
            state.tickets = [:]
            return Array(state.connections.values)
        }
        for connection in connections { connection.abort() }
    }

    private func accept(_ channel: any ByteChannel) {
        let id = state.withLock { state -> Int? in
            guard !state.closed, state.connections.count < Self.maxConnections else { return nil }
            state.nextId += 1
            state.connections[state.nextId] = channel
            return state.nextId
        }
        guard let id else { return channel.abort() }
        Task { await serve(channel, id) }
    }

    private func serve(_ channel: any ByteChannel, _ id: Int) async {
        // 1バイトずつ送って居座る相手を、名乗る前に切る。
        let deadline = Task { [clock] in
            if (try? await clock.sleep(ms: Self.handshakeMs)) != nil { channel.abort() }
        }
        var writing: Task<Void, Never>?
        do {
            try await channel.open()
            if let remote = try await greet(CompanionWire(channel), id) {
                deadline.cancel()
                writing = Task { await remote.channel.pump(remote.wake, remote.waker) { remote.take() } }
                try await remote.channel.listen { [events] plain in
                    // 新しい版だけにある頼みは、黙って捨てる。
                    if let command = try? LiveCasterJSON.decode(CompanionCommand.self, from: plain) { events.onCommand(command) }
                }
            } else {
                // 断る理由が届いてから切る。
                channel.finishWriting()
                _ = try? await channel.read()
            }
        } catch {
            // 切れた・手順が合わない。どちらも、相手がつなぎ直すのを待つ。
        }
        deadline.cancel()
        writing?.cancel()
        channel.abort()
        let names = state.withLock { state -> [String]? in
            state.connections[id] = nil
            guard state.remotes.contains(where: { $0.id == id }) else { return nil }
            state.remotes.removeAll { $0.id == id }
            return state.remotes.map(\.remote.name)
        }
        if let names { events.onRemotes(names) }
    }

    private enum Verdict {
        case welcome(CompanionKeys)
        case refused(CompanionRefusal)
    }

    /// 名乗りを確かめる。通ったら、様子を送る相手に加える。
    private func greet(_ wire: CompanionWire, _ id: Int) async throws -> Remote? {
        let offered = state.withLock { $0.offer }
        let hostNonce = CompanionCrypto.random(CompanionCrypto.nonceBytes)
        // 合言葉を出していないときも、同じ形で答える。
        let salt = offered?.salt ?? CompanionCrypto.random(CompanionCrypto.saltBytes)
        try await wire.writeJSON(CompanionHello(salt: salt, nonce: hostNonce, iterations: CompanionCrypto.iterations))
        let join = try await wire.readJSON(CompanionJoin.self)
        guard join.v == CompanionWire.version else { return try await refuse(.version, wire) }
        guard join.nonce.count == CompanionCrypto.nonceBytes else { throw ChannelError.lost("nonce") }

        let (verdict, codeGone) = judge(join, offered, hostNonce)
        if let codeGone { events.onCodeGone(codeGone) }
        guard case .welcome(let keys) = verdict else {
            if case .refused(let reason) = verdict { return try await refuse(reason, wire) }
            return nil
        }
        try await wire.writeJSON(CompanionAnswer(ok: true, proof: keys.hostProof))
        let channel = CompanionChannel(wire, clock: clock, sendKey: keys.hostKey, receiveKey: keys.remoteKey, ciphers)
        if join.ticket == nil {
            let ticket = CompanionTicket(
                id: CompanionCrypto.random(CompanionCrypto.nonceBytes).base64EncodedString(), secret: CompanionCrypto.random(CompanionCrypto.keyBytes)
            )
            state.withLock { if !$0.closed { $0.tickets[ticket.id] = ticket.secret } }
            try await channel.send(LiveCasterJSON.encode(CompanionMessage.ticket(ticket)))
        }
        let shown = join.name.filter { !$0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxName)
        let remote = Remote(shown.isEmpty ? "リモコン" : String(shown), channel)
        let (names, status) = try state.withLock { state in
            // 確かめているあいだに、閉じられた・ほかの端末で埋まった。
            guard !state.closed, state.remotes.count < Self.maxRemotes else { throw ChannelError.lost("closed") }
            state.remotes.append((id, remote))
            return (state.remotes.map(\.remote.name), state.status)
        }
        if let status { remote.offer(status) }
        events.onRemotes(names)
        return remote
    }

    /// 2つめは、合言葉がここで無効になったか（true なら使い終わり、false なら間違いが続いた）。
    private func judge(_ join: CompanionJoin, _ offered: Offer?, _ hostNonce: Data) -> (Verdict, codeGone: Bool?) {
        state.withLock { state in
            let current = state.offer.flatMap { $0.code == offered?.code ? $0 : nil }
            let secret = join.ticket.map { state.tickets[$0] } ?? current.flatMap { clock.monotonicMs() < $0.code.expiresAtMs ? $0.secret : nil }
            let keys = secret.map { CompanionKeys(secret: $0, hostNonce: hostNonce, remoteNonce: join.nonce, ciphers) }
            guard let keys, CompanionCrypto.isEqual(keys.remoteProof, join.proof) else {
                guard join.ticket == nil else { return (.refused(.ticket), nil) }
                guard current != nil else { return (.refused(.code), nil) }
                state.offer?.wrong += 1
                guard let wrong = state.offer?.wrong, wrong >= Self.maxWrong else { return (.refused(.code), nil) }
                state.offer = nil
                return (.refused(.code), false)
            }
            if state.closed || state.remotes.count >= Self.maxRemotes { return (.refused(.full), nil) }
            guard join.ticket == nil else { return (.welcome(keys), nil) }
            state.offer = nil
            return (.welcome(keys), true)
        }
    }

    private func refuse(_ reason: CompanionRefusal, _ wire: CompanionWire) async throws -> Remote? {
        try await wire.writeJSON(CompanionAnswer(ok: false, reason: reason))
        return nil
    }
}
