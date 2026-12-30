import Foundation

enum MessageType {
    static let setChunkSize = 1
    static let abort = 2
    static let acknowledgement = 3
    static let userControl = 4
    static let windowAckSize = 5
    static let setPeerBandwidth = 6
    static let audio = 8
    static let video = 9
    static let commandAmf3 = 17
    static let data = 18
    static let command = 20
}

/// チャンクの流れの番号。種類ごとに分けると、時刻を前との差だけで書ける。
enum ChunkStream {
    static let control = 2
    static let command = 3
    static let audio = 4
    static let video = 6
}

struct RtmpMessage: Equatable, Sendable {
    let type: Int
    let streamId: Int
    let timestampMs: Int64
    var payload: [UInt8]

    func uint32(at start: Int = 0) throws -> Int64 {
        guard payload.count >= start + 4 else { throw ProtocolError("control-size") }
        return payload[start..<start + 4].reduce(0) { $0 << 8 | Int64($1) }
    }
}

private let extendedMark = 0xFFFFFF
private let defaultChunkSize = 128

/// メッセージをチャンクに切って書く。1本の接続に1つ。
struct ChunkWriter {
    var chunkSize = defaultChunkSize
    private var lastTimestamp: [Int: Int64] = [:]

    /// `timestampMs` は接続をまたいで続く時刻。4時間39分を過ぎると24ビットに入らないので、拡張の欄に書く。
    mutating func message(
        _ payload: [UInt8], stream chunkStream: Int, type: Int, streamId: Int, timestampMs: Int64, into out: inout ByteSink
    ) {
        let previous = lastTimestamp.updateValue(timestampMs, forKey: chunkStream)
        // 同じ流れの2つ目からは、流れの番号を省いて差だけを書く。戻った時刻は差で書けないので全部書く。
        let delta = previous.flatMap { timestampMs >= $0 && chunkStream != ChunkStream.control ? timestampMs - $0 : nil }
        let time = delta ?? (timestampMs & 0xFFFF_FFFF)
        let extended = time >= Int64(extendedMark)

        out.u8((delta == nil ? 0 : 1 << 6) | chunkStream)
        out.u24(extended ? extendedMark : Int(time))
        out.u24(payload.count)
        out.u8(type)
        if delta == nil { out.u32LittleEndian(Int64(streamId)) }
        if extended { out.u32(time) }

        var at = 0
        while true {
            let end = min(at + chunkSize, payload.count)
            out.append(payload[at..<end])
            at = end
            if at == payload.count { return }
            out.u8(3 << 6 | chunkStream)
            if extended { out.u32(time) }
        }
    }
}

/// 届いたバイトをメッセージに戻す。足りないあいだは待たずに nil を返す（送る側と受ける側の両方で使う）。
struct ChunkParser {
    private struct Stream {
        var length = 0
        var type = 0
        var streamId = 0
        var timestamp: Int64 = 0
        /// 次のメッセージで進める分。
        var delta: Int64 = 0
        /// 拡張の欄の値。使っていなければ nil。
        var extended: Int64?
        var payload: [UInt8] = []
        var inMessage = false
    }

    private static let maxStreams = 64

    var maxMessage: Int
    private var chunkSize = defaultChunkSize
    private var streams: [Int: Stream] = [:]
    private var buffer: [UInt8] = []
    private var start = 0

    /// 壊れた長さでメモリを取らされないための上限 `maxMessage`。
    init(maxMessage: Int = 1 << 20) {
        self.maxMessage = maxMessage
    }

    mutating func feed(_ bytes: some Collection<UInt8>) {
        // 読み終えた分は、溜まってからまとめて捨てる。
        if start > 64 * 1024 || start == buffer.count {
            buffer.removeFirst(start)
            start = 0
        }
        buffer.append(contentsOf: bytes)
    }

    /// チャンクの始まる前（握手）の、決まった長さのバイト。足りなければ nil。
    mutating func takeRaw(_ count: Int) -> [UInt8]? {
        guard buffer.count - start >= count else { return nil }
        defer { start += count }
        return Array(buffer[start..<start + count])
    }

    /// 1つ読めたら返す。足りなければ nil。
    mutating func next() throws -> RtmpMessage? {
        while true {
            let message: RtmpMessage
            switch try chunk() {
            case .needMore: return nil
            case .partial: continue
            case .complete(let done): message = done
            }
            switch message.type {
            case MessageType.setChunkSize:
                let size = try message.uint32()
                guard size >= 1, size <= 0x7FFF_FFFF else { throw ProtocolError("chunk-size") }
                chunkSize = Int(size)
            case MessageType.abort:
                let id = Int(try message.uint32())
                streams[id]?.payload = []
                streams[id]?.inMessage = false
            default:
                return message
            }
        }
    }

    private enum Step {
        /// 届いた分では1チャンクに足りない。何も進めていない。
        case needMore
        case partial
        case complete(RtmpMessage)
    }

    private mutating func chunk() throws -> Step {
        var at = start
        func has(_ count: Int) -> Bool { buffer.count - at >= count }
        func number(_ count: Int) -> Int {
            defer { at += count }
            return buffer[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
        }

        guard has(1) else { return .needMore }
        let head = number(1)
        let format = head >> 6
        var id = head & 0x3F
        let idBytes = id < 2 ? id + 1 : 0
        guard has(idBytes + [11, 7, 3, 0][format]) else { return .needMore }
        if idBytes > 0 {
            id = 64 + number(1)
            if idBytes == 2 { id += number(1) << 8 }
        }
        guard var stream = streams[id] ?? (format == 3 ? nil : Stream()) else { throw ProtocolError("chunk-header") }
        if streams[id] == nil, streams.count >= Self.maxStreams { throw ProtocolError("chunk-streams") }

        if format <= 2 {
            let time = number(3)
            if format <= 1 {
                stream.length = number(3)
                stream.type = number(1)
                guard stream.length <= maxMessage else { throw ProtocolError("message-size") }
            }
            if format == 0 {
                stream.streamId = Int(buffer[at]) | Int(buffer[at + 1]) << 8 | Int(buffer[at + 2]) << 16 | Int(buffer[at + 3]) << 24
                at += 4
            }
            stream.extended = nil
            if time == extendedMark {
                guard has(4) else { return .needMore }
                stream.extended = Int64(number(4))
            }
            let value = stream.extended ?? Int64(time)
            if format == 0 { stream.timestamp = value }
            stream.delta = format == 0 ? 0 : value
            stream.inMessage = false
        } else if let extended = stream.extended {
            // 続きのチャンクに拡張の欄を書かない機器がある。書いてあれば同じ値なので、見比べて決める。
            guard has(4) else { return .needMore }
            let here = at
            if Int64(number(4)) != extended { at = here }
        }

        if !stream.inMessage {
            stream.inMessage = true
            stream.payload = []
            stream.payload.reserveCapacity(stream.length)
            stream.timestamp = (stream.timestamp + stream.delta) & 0xFFFF_FFFF
        }
        let count = min(chunkSize, stream.length - stream.payload.count)
        guard has(count) else { return .needMore }
        stream.payload.append(contentsOf: buffer[at..<at + count])
        start = at + count
        guard stream.payload.count == stream.length else {
            streams[id] = stream
            return .partial
        }
        let message = RtmpMessage(
            type: stream.type, streamId: stream.streamId, timestampMs: stream.timestamp, payload: stream.payload
        )
        stream.payload = []
        stream.inMessage = false
        streams[id] = stream
        return .complete(message)
    }
}
