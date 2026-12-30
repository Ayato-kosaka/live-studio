import Foundation
import LiveCore
import Synchronization

/// RTMP・RTMPS の接続1本。
final class RtmpLink: PublishLink {
    static let version: UInt8 = 3
    static let handshakeBytes = 1_536
    /// 小分けにして書く。細い回線でも、少しずつ進んでいることと、詰まって動かないことを見分けるため。
    private static let pieceBytes = 16 * 1024
    private static let chunkBytes = 4_096
    private static let ping = 6
    private static let pong = 7
    /// 相手の側で配信が終わったという知らせ。
    private static let ended: Set<String> = [
        "NetStream.Unpublish.Success", "NetConnection.Connect.Closed", "NetConnection.Connect.Rejected",
    ]

    private struct Writing {
        var writer = ChunkWriter()
        var payload = ByteSink(capacity: 64 * 1024)
        var chunks = ByteSink(capacity: 64 * 1024)
        var streamId = 0
        /// OS に渡して、まだ終わりの知らせが来ていない数。
        var pending = 0
        /// 最後に1つ進んだ時刻。
        var movedAtMs: Int64 = 0
    }

    private struct Reading {
        var parser = ChunkParser()
        var receivedBytes: Int64 = 0
        var acknowledgedBytes: Int64 = 0
        var ackWindow: Int64 = 2_500_000
    }

    private struct Shared {
        var channel: (any ByteChannel)?
        var aborted = false
        var finishing = false
        var key = ""
    }

    private let clock: any LiveClock
    private let channels: any ByteChannelFactory
    private let onBytesSent: @Sendable (Int) -> Void
    private let writing = Mutex(Writing())
    private let reading = Mutex(Reading())
    private let shared = Mutex(Shared())

    init(clock: any LiveClock, channels: any ByteChannelFactory, onBytesSent: @escaping @Sendable (Int) -> Void) {
        self.clock = clock
        self.channels = channels
        self.onBytesSent = onBytesSent
    }

    private func guarded<Value>(_ body: () async throws -> Value) async throws -> Value {
        do {
            return try await body()
        } catch {
            throw PublishError(error)
        }
    }

    private func channel() throws -> any ByteChannel {
        guard let channel = shared.withLock({ $0.aborted ? nil : $0.channel }) else { throw ChannelError.lost("aborted") }
        return channel
    }

    // --- つなぐ ---

    func open(_ target: PublishTarget, codec: VideoCodec) async throws {
        try await guarded {
            let url = target.url
            let secure = url.scheme?.lowercased() == "rtmps"
            guard let host = url.host, !host.isEmpty else { throw PublishError(.network, "no-host") }
            let port = url.port ?? (secure ? 443 : 1_935)
            let key = target.streamKey.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let channel = channels.make(host: host, port: port, secure: secure)
            shared.withLock {
                $0.channel = channel
                $0.key = key
            }
            // 作っているあいだに手放されていたら、つながない。
            _ = try self.channel()
            try await channel.open()
            try await handshake()

            let path = url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")
            let app = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let authority = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            try await publish(app: app, tcUrl: "\(url.scheme ?? "rtmp")://\(authority):\(port)/\(app)", key: key, codec: codec)
        }
    }

    private func handshake() async throws {
        var hello = [UInt8](repeating: 0, count: 1 + Self.handshakeBytes)
        var random = SystemRandomNumberGenerator()
        for i in 9..<hello.count { hello[i] = UInt8.random(in: .min ... .max, using: &random) }
        hello[0] = Self.version
        try await send(Data(hello))
        let answer = try await readExactly(1 + Self.handshakeBytes)
        guard answer[0] == Self.version else { throw ProtocolError("version") }
        try await send(Data(answer.dropFirst()))
        _ = try await readExactly(Self.handshakeBytes)
    }

    /// 握手のあいだだけ使う。余りはチャンクの読み取りに回す。
    private func readExactly(_ count: Int) async throws -> [UInt8] {
        while true {
            let taken = reading.withLock { $0.parser.takeRaw(count) }
            if let taken { return taken }
            guard let data = try await channel().read() else { throw ChannelError.lost("closed") }
            reading.withLock { $0.parser.feed(data) }
        }
    }

    private func publish(app: String, tcUrl: String, key: String, codec: VideoCodec) async throws {
        var connection: AmfValue.KeyValuePairs = [
            "app": .string(app),
            "type": "nonprivate",
            "flashVer": "FMLE/3.0 (compatible; LiveCaster)",
            "tcUrl": .string(tcUrl),
        ]
        if codec == .hevc { connection.add("fourCcList", .array(["hvc1"])) }
        try await command("connect", 1, .object(connection))
        _ = try await result(of: 1)

        try await control(MessageType.setChunkSize) { $0.u32(Int64(Self.chunkBytes)) }
        writing.withLock { $0.writer.chunkSize = Self.chunkBytes }
        let name = AmfValue.string(key)
        try await command("releaseStream", 2, .null, name)
        try await command("FCPublish", 3, .null, name)
        try await command("createStream", 4, .null)
        guard let id = try await result(of: 4)?.number, id >= 0, id <= Double(UInt32.max) else { throw ProtocolError("stream-id") }
        writing.withLock { $0.streamId = Int(id) }

        try await command("publish", 5, .null, name, "live", onStream: true)
        while true {
            // 鍵が違うとき、理由を言わずに閉じるサーバーがある。鍵を渡した後に行儀よく閉じられたら、断られたとみなす。
            guard let reply = try await readReply() else { throw PublishError(.rejected, "closed-after-publish") }
            if reply.name == "onStatus", try checkStatus(reply.info) == "NetStream.Publish.Start" { return }
        }
    }

    /// `transaction` の答えを待つ。それより前の、答えを使わない命令への返事は読み飛ばす。
    private func result(of transaction: Int) async throws -> AmfValue? {
        while let reply = try await readReply() {
            if reply.name == "onStatus" {
                _ = try checkStatus(reply.info)
            } else if reply.transaction == Double(transaction) {
                if reply.name == "_result" { return reply.info }
                if reply.name == "_error" { throw rejected(reply.info) }
            }
        }
        throw ChannelError.lost("closed")
    }

    /// 失敗の知らせなら投げる。
    private func checkStatus(_ info: AmfValue?) throws -> String {
        let code = safeStatusCode(info?["code"], streamKey: shared.withLock { $0.key })
        if info?["level"]?.string == "error" || Self.ended.contains(code) { throw rejected(info) }
        return code
    }

    private func rejected(_ info: AmfValue?) -> PublishError {
        PublishError(.rejected, safeStatusCode(info?["code"], streamKey: shared.withLock { $0.key }))
    }

    // --- 読む ---

    private struct Reply {
        let name: String
        let transaction: Double?
        let info: AmfValue?
    }

    /// 次の命令。行儀よく閉じられたら nil。
    private func readReply() async throws -> Reply? {
        while true {
            while let message = try reading.withLock({ try $0.parser.next() }) {
                let start: Int
                switch message.type {
                case MessageType.command: start = 0
                case MessageType.commandAmf3: start = 1
                default:
                    try await answer(message)
                    continue
                }
                var amf = AmfReader(message.payload, from: start)
                guard let name = try amf.value().string else { throw AmfError("command") }
                func next() throws -> AmfValue? { amf.hasMore ? try amf.value() : nil }
                let transaction = try next()?.number
                _ = try next()
                return Reply(name: name, transaction: transaction, info: try next())
            }
            guard let data = try await channel().read() else { return nil }
            reading.withLock {
                $0.receivedBytes += Int64(data.count)
                $0.parser.feed(data)
            }
        }
    }

    private func answer(_ message: RtmpMessage) async throws {
        switch message.type {
        case MessageType.windowAckSize:
            let window = try message.uint32()
            reading.withLock { $0.ackWindow = max(1, window) }
        case MessageType.setPeerBandwidth:
            let window = try message.uint32()
            try await control(MessageType.windowAckSize) { $0.u32(window) }
        case MessageType.userControl where message.payload.count >= 6 && message.payload[1] == Self.ping:
            let stamp = try message.uint32(at: 2)
            try await control(MessageType.userControl) {
                $0.u16(Self.pong)
                $0.u32(stamp)
            }
        default: break
        }
        let received = reading.withLock { state -> Int64? in
            guard state.receivedBytes - state.acknowledgedBytes >= state.ackWindow else { return nil }
            state.acknowledgedBytes = state.receivedBytes
            return state.receivedBytes
        }
        if let received { try await control(MessageType.acknowledgement) { $0.u32(received & 0xFFFF_FFFF) } }
    }

    func readUntilClosed() async throws {
        try await guarded {
            do {
                while true {
                    do {
                        guard let reply = try await readReply() else { throw ChannelError.lost("closed") }
                        if reply.name == "onStatus", !shared.withLock({ $0.finishing }) { _ = try checkStatus(reply.info) }
                    } catch is AmfError {
                        // 送れているあいだは、読めない知らせが1つ来ただけで切らない。
                    }
                }
            } catch is ChannelError where shared.withLock({ $0.finishing && !$0.aborted }) {
                // 終わりを告げた後に閉じられた。
            }
        }
    }

    // --- 書く ---

    func sendFormats(
        video: VideoFormat?, audio: AudioFormat?, newVideo: VideoFormat?, newAudio: AudioFormat?, timestampMs: Int64
    ) async throws {
        try await guarded {
            // 時刻の付いたメタデータを、字幕とみなす受け手がある。
            try await media(ChunkStream.command, MessageType.data, 0) { FlvPayload.metadata(video, audio, into: &$0) }
            if let newVideo {
                try await media(ChunkStream.video, MessageType.video, timestampMs) { try FlvPayload.videoHeader(newVideo, into: &$0) }
            }
            if let newAudio {
                try await media(ChunkStream.audio, MessageType.audio, timestampMs) { FlvPayload.audioHeader(newAudio, into: &$0) }
            }
        }
    }

    func sendFrame(_ frame: EncodedFrame, codec: VideoCodec, timestampMs: Int64) async throws {
        try await guarded {
            switch frame.kind {
            case .video:
                try await media(ChunkStream.video, MessageType.video, timestampMs) { out in
                    // 絵が入っていなければ、何も送らない。
                    if !FlvPayload.video(frame, codec: codec, into: &out) { out.clear() }
                }
            case .audio:
                try await media(ChunkStream.audio, MessageType.audio, timestampMs) { FlvPayload.audio(frame, into: &$0) }
            }
        }
    }

    private func media(_ stream: Int, _ type: Int, _ timestampMs: Int64, _ fill: (inout ByteSink) throws -> Void) async throws {
        try await message(stream, type, onStream: true, timestampMs, fill)
    }

    private func control(_ type: Int, _ fill: (inout ByteSink) -> Void) async throws {
        try await message(ChunkStream.control, type, onStream: false, 0, fill)
    }

    private func command(_ name: String, _ transaction: Int, _ arguments: AmfValue..., onStream: Bool = false) async throws {
        try await message(ChunkStream.command, MessageType.command, onStream: onStream, 0) { out in
            out.amf(.string(name))
            out.amf(.number(Double(transaction)))
            for argument in arguments { out.amf(argument) }
        }
    }

    /// チャンクの並びが混ざらないよう、組み立てと「送る順番を取る」までを鍵の中で行い、外で送り終わりを待つ。
    private func message(
        _ stream: Int, _ type: Int, onStream: Bool, _ timestampMs: Int64, _ fill: (inout ByteSink) throws -> Void
    ) async throws {
        let channel = try channel()
        let ticket = try writing.withLock { state -> WriteTicket? in
            state.payload.clear()
            try fill(&state.payload)
            if state.payload.count == 0 { return nil }
            state.chunks.clear()
            let streamId = onStream ? state.streamId : 0
            state.writer.message(
                state.payload.bytes, stream: stream, type: type, streamId: streamId, timestampMs: timestampMs, into: &state.chunks
            )
            return enqueue(state.chunks.bytes, on: channel, &state)
        }
        try await ticket?.wait()
    }

    private func send(_ data: Data) async throws {
        let channel = try channel()
        try await writing.withLock { enqueue([UInt8](data), on: channel, &$0) }.wait()
    }

    private func enqueue(_ bytes: [UInt8], on channel: any ByteChannel, _ state: inout Writing) -> WriteTicket {
        let pieces = stride(from: 0, to: bytes.count, by: Self.pieceBytes).map { bytes[$0..<min($0 + Self.pieceBytes, bytes.count)] }
        let ticket = WriteTicket(pieces: pieces.count)
        if state.pending == 0 { state.movedAtMs = clock.monotonicMs() }
        state.pending += pieces.count
        for piece in pieces {
            let count = piece.count
            // 呼び終わりの知らせが、この場で（鍵を持ったまま）来ないことは `ByteChannel` の約束。
            channel.write(Data(piece)) { [self] error in
                writing.withLock {
                    $0.pending -= 1
                    $0.movedAtMs = clock.monotonicMs()
                }
                if error == nil { onBytesSent(count) }
                ticket.finishOne(error)
            }
        }
        return ticket
    }

    func finish() async throws {
        try await guarded {
            shared.withLock { $0.finishing = true }
            let (key, streamId) = (shared.withLock { $0.key }, writing.withLock { $0.streamId })
            try await command("FCUnpublish", 6, .null, .string(key))
            try await command("deleteStream", 7, .null, .number(Double(streamId)))
            try channel().finishWriting()
        }
    }

    func blockedMs() -> Int64 {
        writing.withLock { $0.pending > 0 ? clock.monotonicMs() - $0.movedAtMs : 0 }
    }

    var isGone: Bool { shared.withLock { $0.channel }?.isGone ?? false }

    func abort() {
        let channel = shared.withLock { state in
            state.aborted = true
            return state.channel
        }
        channel?.abort()
    }
}

/// 小分けにした書き込みが全部終わるのを待つ札。
private final class WriteTicket: Sendable {
    private struct Storage {
        var left: Int
        var error: ChannelError?
        var waiter: CheckedContinuation<Void, any Error>?
    }

    private let storage: Mutex<Storage>

    init(pieces: Int) {
        storage = Mutex(Storage(left: pieces))
    }

    func finishOne(_ error: ChannelError?) {
        let done = storage.withLock { state -> (CheckedContinuation<Void, any Error>, ChannelError?)? in
            state.left -= 1
            state.error = state.error ?? error
            guard state.left == 0 || state.error != nil, let waiter = state.waiter else { return nil }
            state.waiter = nil
            return (waiter, state.error)
        }
        guard let (waiter, error) = done else { return }
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, any Error>) in
            let result = storage.withLock { state -> Result<Void, any Error>? in
                if let error = state.error { return .failure(error) }
                if state.left <= 0 { return .success(()) }
                state.waiter = waiter
                return nil
            }
            if let result { waiter.resume(with: result) }
        }
    }
}
