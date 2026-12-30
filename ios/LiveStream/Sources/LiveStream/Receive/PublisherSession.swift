import Foundation
import LiveCore

/// 送ってくる機器1台との RTMP の手順（受ける側）。通信も時計も持たず、届いたバイトを渡すと、することを返す。
struct PublisherSession {
    enum Step: Sendable {
        case send(Data)
        /// 合言葉が合ったかを `authorize` に聞き、`answer` を呼ぶ。それまで先へ進まない。
        case askKey(String)
        case media(IncomingMedia.Output)
        /// 相手が終えた。
        case ended
    }

    static let maxMessageBeforePublish = 64 * 1024
    /// 1080p の最初の1枚が収まる大きさ。
    static let maxMessage = 4 << 20
    private static let handshakeBytes = 1_536
    private static let ackWindowBytes: Int64 = 2_500_000
    private static let streamId = 1

    private enum Phase { case hello, echo, commands, asking }

    private var phase = Phase.hello
    private var parser: ChunkParser
    private var writer = ChunkWriter()
    private var media: IncomingMedia
    private var receivedBytes: Int64 = 0
    private var acknowledgedBytes: Int64 = 0
    private var ackWindow = PublisherSession.ackWindowBytes
    private(set) var isPublishing = false

    init(_ source: ReceiveSource = .externalCamera) {
        media = IncomingMedia(source)
        parser = ChunkParser()
        parser.maxMessage = Self.maxMessageBeforePublish
    }

    mutating func feed(_ data: Data) {
        parser.feed(data)
        receivedBytes += Int64(data.count)
    }

    /// 次にすること。無ければ nil で、もっと届くのを待つ。手順に合わない相手には投げる。
    mutating func next() throws -> Step? {
        while true {
            switch phase {
            case .hello:
                guard let hello = parser.takeRaw(1 + Self.handshakeBytes) else { return nil }
                guard hello[0] == RtmpLink.version else { throw ProtocolError("version") }
                phase = .echo
                var random = SystemRandomNumberGenerator()
                let filler = (0..<Self.handshakeBytes).map { $0 < 8 ? 0 : UInt8.random(in: .min ... .max, using: &random) }
                return .send(Data([RtmpLink.version] + filler + hello.dropFirst()))
            case .echo:
                guard parser.takeRaw(Self.handshakeBytes) != nil else { return nil }
                phase = .commands
            case .asking: return nil
            case .commands:
                if receivedBytes - acknowledgedBytes >= ackWindow {
                    acknowledgedBytes = receivedBytes
                    let total = receivedBytes & 0xFFFF_FFFF
                    return .send(control(MessageType.acknowledgement) { $0.u32(total) })
                }
                guard let message = try parser.next() else { return nil }
                if let step = try handle(message) { return step }
            }
        }
    }

    /// `askKey` への答え。違えば、断りの返事を送ってから閉じる。
    mutating func answer(_ right: Bool) -> Data {
        phase = .commands
        guard right else {
            return command("onStatus", 0, .null, status("error", "NetStream.Publish.BadName"), onStream: true)
        }
        isPublishing = true
        parser.maxMessage = Self.maxMessage
        return control(MessageType.userControl) {
            $0.u16(0)
            $0.u32(Int64(Self.streamId))
        } + command("onStatus", 0, .null, status("status", "NetStream.Publish.Start"), onStream: true)
    }

    private mutating func handle(_ message: RtmpMessage) throws -> Step? {
        switch message.type {
        case MessageType.video where isPublishing: return try media.video(message.payload, timestampMs: message.timestampMs).map(Step.media)
        case MessageType.audio where isPublishing: return media.audio(message.payload, timestampMs: message.timestampMs).map(Step.media)
        case MessageType.command: return try command(AmfReader(message.payload))
        case MessageType.commandAmf3: return try command(AmfReader(message.payload, from: 1))
        case MessageType.data:
            // 飾りの情報なので、読めなくても映像は受けられる。
            var amf = AmfReader(message.payload)
            while amf.hasMore, let value = try? amf.value() { if value["framerate"] != nil || value["videodatarate"] != nil { media.metadata(value) } }
        case MessageType.windowAckSize: ackWindow = max(1, try message.uint32())
        case MessageType.userControl where message.payload.count >= 6 && message.payload[1] == 6:
            let stamp = try message.uint32(at: 2)
            return .send(control(MessageType.userControl) {
                $0.u16(7)
                $0.u32(stamp)
            })
        default: break
        }
        return nil
    }

    private mutating func command(_ reader: AmfReader) throws -> Step? {
        var amf = reader
        guard let name = try amf.value().string else { throw ProtocolError("command") }
        func next() throws -> AmfValue { amf.hasMore ? try amf.value() : .null }
        let transaction = try next().number ?? 0
        _ = try next()
        switch name {
        case "connect":
            return .send(
                control(MessageType.windowAckSize) { $0.u32(Self.ackWindowBytes) }
                    + control(MessageType.setPeerBandwidth) {
                        $0.u32(Self.ackWindowBytes)
                        $0.u8(2)
                    }
                    + command(
                        "_result", transaction, .object(["fmsVer": "FMS/3,0,1,123", "capabilities": 31]),
                        status("status", "NetConnection.Connect.Success")
                    )
            )
        case "createStream": return .send(command("_result", transaction, .null, .number(Double(Self.streamId))))
        case "releaseStream", "FCPublish": return .send(command("_result", transaction, .null, .null))
        case "publish" where !isPublishing:
            phase = .asking
            // 名前の後ろに設定を付けて送る機器がある。
            let given = (try next().string ?? "").split(separator: "?", omittingEmptySubsequences: false)[0]
            return .askKey(given.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")))
        case "deleteStream", "closeStream", "FCUnpublish": return isPublishing ? .ended : nil
        default: return nil
        }
    }

    private func status(_ level: String, _ code: String) -> AmfValue {
        .object(["level": .string(level), "code": .string(code), "description": .string(code), "objectEncoding": 0])
    }

    private mutating func command(_ name: String, _ transaction: Double, _ arguments: AmfValue..., onStream: Bool = false) -> Data {
        message(ChunkStream.command, MessageType.command, onStream ? Self.streamId : 0) { out in
            out.amf(.string(name))
            out.amf(.number(transaction))
            for argument in arguments { out.amf(argument) }
        }
    }

    private mutating func control(_ type: Int, _ fill: (inout ByteSink) -> Void) -> Data { message(ChunkStream.control, type, 0, fill) }

    private mutating func message(_ stream: Int, _ type: Int, _ streamId: Int, _ fill: (inout ByteSink) -> Void) -> Data {
        var (payload, out) = (ByteSink(), ByteSink())
        fill(&payload)
        writer.message(payload.bytes, stream: stream, type: type, streamId: streamId, timestampMs: 0, into: &out)
        return Data(out.bytes)
    }
}
