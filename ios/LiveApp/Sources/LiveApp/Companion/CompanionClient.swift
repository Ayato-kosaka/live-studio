import Foundation
import LiveCore
import LiveStream
import Synchronization

/// つなぐための、合言葉か札のどちらか。
enum CompanionCredential: Sendable {
    /// `CompanionCrypto.normalizeCode` でそろえたもの。
    case code(String)
    case ticket(CompanionTicket)
}

/// つながらなかった・切れた理由。
enum CompanionEnd: Equatable, Sendable {
    case refused(CompanionRefusal)
    /// 届かない・途中で切れた。札があれば、そのままつなぎ直せる。
    case lost
    /// 相手が合言葉を知らないまま答えた。別の端末か、なりすまし。
    case impostor
}

/// リモコンの側（F-19）の、つながり1本。`run` でつなぎに行き、切れるか `close` で終わる。つなぎ直すときは新しく作る。
final class CompanionClient: Sendable {
    /// 相手の計算の分だけ、長めに待つ。
    private static let handshakeMs: Int64 = 10_000
    private static let maxWaiting = 32

    private struct Ended: Error { let end: CompanionEnd }

    private struct Outbox {
        var open = false
        var waiting: [Data] = []
    }

    private let channel: any ByteChannel
    private let credential: CompanionCredential
    private let name: String
    private let clock: any LiveClock
    private let ciphers: any CompanionCiphers
    private let outbox = Mutex(Outbox())
    private let wake: AsyncStream<Void>
    private let waker: AsyncStream<Void>.Continuation

    init(_ channel: any ByteChannel, credential: CompanionCredential, name: String, clock: any LiveClock, ciphers: any CompanionCiphers) {
        self.channel = channel
        self.credential = credential
        self.name = name
        self.clock = clock
        self.ciphers = ciphers
        (wake, waker) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// 送れたら true。つながっていないあいだに押した分は、あとから効くと困るので溜めない。
    @discardableResult
    func send(_ command: CompanionCommand) -> Bool {
        guard let message = try? LiveCasterJSON.encode(command) else { return false }
        let taken = outbox.withLock { outbox in
            guard outbox.open, outbox.waiting.count < Self.maxWaiting else { return false }
            outbox.waiting.append(message)
            return true
        }
        if taken { waker.yield() }
        return taken
    }

    func close() {
        outbox.withLock { $0 = Outbox() }
        channel.abort()
    }

    /// 切れるまで戻らない。`onTicket` は、合言葉でつないだときに1度だけ。
    @concurrent
    func run(onTicket: @Sendable (CompanionTicket) -> Void, onStatus: @Sendable (CompanionStatus) -> Void) async -> CompanionEnd {
        let deadline = Task { [clock, channel] in
            if (try? await clock.sleep(ms: Self.handshakeMs)) != nil { channel.abort() }
        }
        defer {
            deadline.cancel()
            outbox.withLock { $0 = Outbox() }
            channel.abort()
        }
        do {
            try await channel.open()
            let link = try await join(CompanionWire(channel))
            deadline.cancel()
            outbox.withLock { $0.open = true }
            let writing = Task { [self] in
                await link.pump(wake, waker) { outbox.withLock { $0.waiting.isEmpty ? nil : $0.waiting.removeFirst() } }
            }
            defer { writing.cancel() }
            try await link.listen { plain in
                switch try? LiveCasterJSON.decode(CompanionMessage.self, from: plain) {
                case .ticket(let ticket)?: onTicket(ticket)
                case .status(let status)?: onStatus(status)
                case nil: break
                }
            }
            return .lost
        } catch {
            return (error as? Ended)?.end ?? .lost
        }
    }

    private func join(_ wire: CompanionWire) async throws -> CompanionChannel {
        let hello = try await wire.readJSON(CompanionHello.self)
        guard hello.v == CompanionWire.version else { throw Ended(end: .refused(.version)) }
        // 相手の言うとおりの回数を計算すると、いくらでも待たされる。少なすぎる回数は、なりすました相手が、こちらの証明から
        // 合言葉を総当たりで当てるためのもの（1回なら、合言葉の期限のうちに当たる）。
        guard (CompanionCrypto.iterations...CompanionCrypto.iterations * 10).contains(hello.iterations) else { throw ChannelError.lost("iterations") }
        let nonce = CompanionCrypto.random(CompanionCrypto.nonceBytes)
        let (secret, ticket): (Data, String?) = switch credential {
        case .code(let code): (ciphers.stretch(code, salt: hello.salt, iterations: hello.iterations), nil)
        case .ticket(let ticket): (ticket.secret, ticket.id)
        }
        let keys = CompanionKeys(secret: secret, hostNonce: hello.nonce, remoteNonce: nonce, ciphers)
        try await wire.writeJSON(CompanionJoin(nonce: nonce, proof: keys.remoteProof, name: name, ticket: ticket))
        let answer = try await wire.readJSON(CompanionAnswer.self)
        guard answer.ok else { throw Ended(end: .refused(answer.reason ?? .code)) }
        guard let proof = answer.proof, CompanionCrypto.isEqual(proof, keys.hostProof) else { throw Ended(end: .impostor) }
        return CompanionChannel(wire, clock: clock, sendKey: keys.remoteKey, receiveKey: keys.hostKey, ciphers)
    }
}

/// 打ち込まれたアドレスと合言葉を読む。
public enum CompanionInput {
    /// 合言葉を、そろった形にする。合言葉の形でなければ nil。
    public static func code(_ input: String) -> String? { CompanionCrypto.normalizeCode(input) }

    /// 「192.168.1.20」か「192.168.1.20:47801」。読めなければ nil。
    public static func address(_ input: String) -> (host: String, port: Int)? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard let host = parts.first, parts.count <= 2 else { return nil }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false)
        func number(_ text: Substring, _ range: ClosedRange<Int>) -> Int? {
            guard !text.isEmpty, text.count <= 5, text.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(text), range.contains(value) else { return nil }
            return value
        }
        guard numbers.count == 4, numbers.allSatisfy({ $0.count <= 3 && number($0, 0...255) != nil }) else { return nil }
        guard parts.count == 2 else { return (String(host), CompanionHost.defaultPorts[0]) }
        return number(parts[1], 1...65_535).map { (String(host), $0) }
    }
}
