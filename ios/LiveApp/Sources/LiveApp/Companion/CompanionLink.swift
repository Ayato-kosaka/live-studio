import Foundation
import LiveCore
import LiveStream
import Synchronization

/// 配信中の端末が、つながった相手に最初に送る。ここに合言葉の手がかりは無い。
struct CompanionHello: Codable {
    var v = CompanionWire.version
    let salt: Data
    let nonce: Data
    let iterations: Int
}

/// リモコンの返事。`ticket` があれば、合言葉ではなく前に受け取った札でつなぐ。
struct CompanionJoin: Codable {
    var v = CompanionWire.version
    let nonce: Data
    let proof: Data
    let name: String
    var ticket: String?
}

struct CompanionAnswer: Codable {
    let ok: Bool
    var proof: Data?
    var reason: CompanionRefusal?
}

/// 断った理由。リモコンの画面が、次の一手に直す。
public enum CompanionRefusal: String, Codable, Sendable {
    /// 合言葉が違う・期限が切れた・もう使われた。どれかは教えない。
    case code = "CODE"
    /// 札が無効になった。合言葉でつなぎ直す。
    case ticket = "TICKET"
    /// つなげる台数がいっぱい。
    case full = "FULL"
    /// 手順の版が違う。どちらかのアプリが古い。
    case version = "VERSION"
}

/// つながったあとに、配信中の端末から送るもの。
enum CompanionMessage: Codable {
    /// 電波が切れたときに、合言葉なしでつなぎ直すための札。配信中の端末がリモコンをやめるまで使える。
    case ticket(CompanionTicket)
    case status(CompanionStatus)

    private enum Key: String, CodingKey { case type, id, secret, status }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .type) {
        case "ticket": self = .ticket(CompanionTicket(id: try c.decode(String.self, forKey: .id), secret: try c.decode(Data.self, forKey: .secret)))
        case "status": self = .status(try c.decode(CompanionStatus.self, forKey: .status))
        case let type: throw ContractError("知らない知らせ: \(type)")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .ticket(let ticket):
            try c.encode("ticket", forKey: .type)
            try c.encode(ticket.id, forKey: .id)
            try c.encode(ticket.secret, forKey: .secret)
        case .status(let status):
            try c.encode("status", forKey: .type)
            try c.encode(status, forKey: .status)
        }
    }
}

/// 前につないだ相手に、合言葉なしでつなぎ直すための札。端末には保存しない。
public struct CompanionTicket: Sendable, CustomStringConvertible {
    let id: String
    let secret: Data

    public var description: String { "CompanionTicket" }
}

/// 長さ（4バイト・大きい桁から）を頭に付けて送り合う。書くのも読むのも、それぞれ1つの仕事から。
final class CompanionWire: Sendable {
    static let version = 1
    static let maxBody = 64 * 1_024
    static let maxHandshake = 2 * 1_024

    private let channel: any ByteChannel
    private let buffer = Mutex(Data())

    init(_ channel: any ByteChannel) { self.channel = channel }

    func write(_ body: Data) async throws {
        guard body.count <= Self.maxBody else { throw ChannelError.lost("size") }
        let frame = Data((0..<4).map { UInt8(truncatingIfNeeded: body.count >> (24 - 8 * $0)) }) + body
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            channel.write(frame) { error in if let error { done.resume(throwing: error) } else { done.resume() } }
        }
    }

    /// 切れた・大きすぎるときは投げる。
    func read(limit: Int = maxBody) async throws -> Data {
        let size = try await take(4).reduce(0) { $0 << 8 | Int($1) }
        // 長さだけを先に見る。大きいものを、受け取ってから断らない。
        guard size <= limit else { throw ChannelError.lost("size") }
        return try await take(size)
    }

    private func take(_ count: Int) async throws -> Data {
        while true {
            let ready: Data? = buffer.withLock { buffer in
                guard buffer.count >= count else { return nil }
                defer { buffer = Data(buffer.dropFirst(count)) }
                return Data(buffer.prefix(count))
            }
            if let ready { return ready }
            guard let more = try await channel.read() else { throw ChannelError.lost("closed") }
            buffer.withLock { $0.append(more) }
        }
    }

    func writeJSON(_ value: some Encodable) async throws { try await write(LiveCasterJSON.encode(value)) }

    func readJSON<Value: Decodable>(_ type: Value.Type) async throws -> Value {
        try LiveCasterJSON.decode(type, from: await read(limit: Self.maxHandshake))
    }

    func close() { channel.abort() }
}

/// 証明が済んだあとの、暗号の中のやり取り。空の中身は、生きていることの知らせ。
final class CompanionChannel: Sendable {
    /// これだけ送るものが無ければ、空の中身を送る。
    static let aliveEveryMs: Int64 = 5_000
    /// これだけ何も届かなければ、切れたとみなす。
    static let silenceMs: Int64 = 15_000
    private static let tickMs: Int64 = 1_000

    private let wire: CompanionWire
    private let clock: any LiveClock
    private let sealing: Mutex<CompanionCipher>
    private let opening: Mutex<CompanionCipher>
    private let heardAtMs: Mutex<Int64>

    init(_ wire: CompanionWire, clock: any LiveClock, sendKey: Data, receiveKey: Data, _ ciphers: any CompanionCiphers) {
        self.wire = wire
        self.clock = clock
        sealing = Mutex(CompanionCipher(key: sendKey, ciphers))
        opening = Mutex(CompanionCipher(key: receiveKey, ciphers))
        heardAtMs = Mutex(clock.monotonicMs())
    }

    func close() { wire.close() }

    /// 1つの仕事だけから呼ぶ（順番がそのまま暗号の番号になる）。
    func send(_ plain: Data) async throws { try await wire.write(sealing.withLock { try $0.seal(plain) }) }

    /// 切れるまで読み続ける。空の知らせは渡さない。
    func listen(_ onMessage: (Data) -> Void) async throws {
        while true {
            let sealed = try await wire.read()
            let plain = try opening.withLock { try $0.open(sealed) }
            heardAtMs.withLock { $0 = clock.monotonicMs() }
            if !plain.isEmpty { onMessage(plain) }
        }
    }

    /// 切れるまで送り続ける。`next` は、いま送るもの（無ければ nil）。`wake` は、送るものができたという知らせ。
    /// 送るものが無いあいだの知らせと、相手が黙ったときに切ることも、ここが持つ。
    func pump(_ wake: AsyncStream<Void>, _ waker: AsyncStream<Void>.Continuation, next: () -> Data?) async {
        let ticking = Task { [self] in
            while (try? await clock.sleep(ms: Self.tickMs)) != nil {
                if clock.monotonicMs() - heardAtMs.withLock({ $0 }) > Self.silenceMs { return close() }
                waker.yield()
            }
        }
        defer { ticking.cancel() }
        var sentAtMs = clock.monotonicMs()
        do {
            for await _ in wake {
                while let message = next() {
                    try await send(message)
                    sentAtMs = clock.monotonicMs()
                }
                if clock.monotonicMs() - sentAtMs >= Self.aliveEveryMs {
                    try await send(Data())
                    sentAtMs = clock.monotonicMs()
                }
            }
        } catch {
            // 読む側にも同じ知らせが届く。
            close()
        }
    }
}
