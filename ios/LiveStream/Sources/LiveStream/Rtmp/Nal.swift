import Foundation
import LiveCore

enum Nal {
    /// 開始符号から始まっているか。始まっていないものは中身の区切りが分からず、送ると受け手の絵が崩れる。
    static func isAnnexB(_ data: Data) -> Bool {
        data.withUnsafeBytes { startCodeLength($0, 0) > 0 }
    }

    /// Annex B の NAL を順に `each` に渡す（始まりと終わりの位置）。
    /// SPS・PPS・VPS と区切りの印は、形として別に送る決まりなので飛ばす。
    static func forEachPicture(_ data: UnsafeRawBufferPointer, codec: VideoCodec, _ each: (Range<Int>) -> Void) {
        var start = nextStartCode(data, 0)
        while start < data.count {
            let from = start + startCodeLength(data, start)
            let next = nextStartCode(data, from)
            var to = next
            // NAL の最後は必ず 0 以外。後ろに付いた詰め物の 0 は中身ではない。
            while to > from, data[to - 1] == 0 { to -= 1 }
            if to > from, !isConfiguration(data[from], codec) { each(from..<to) }
            start = next
        }
    }

    static func isConfiguration(_ header: UInt8, _ codec: VideoCodec) -> Bool {
        switch codec {
        case .h264: (7...9).contains(header & 0x1F)
        case .hevc: (32...35).contains(header >> 1 & 0x3F)
        }
    }

    static func startCodeLength(_ data: UnsafeRawBufferPointer, _ at: Int) -> Int {
        guard at + 3 <= data.count, data[at] == 0, data[at + 1] == 0 else { return 0 }
        if data[at + 2] == 1 { return 3 }
        return at + 4 <= data.count && data[at + 2] == 0 && data[at + 3] == 1 ? 4 : 0
    }

    static func nextStartCode(_ data: UnsafeRawBufferPointer, _ from: Int) -> Int {
        var at = from
        while at + 3 <= data.count {
            // 3つ目が 1 より大きければ、そこまでのどこからも開始符号は始まらない。
            if data[at + 2] > 1 {
                at += 3
            } else if startCodeLength(data, at) > 0 {
                return at
            } else {
                at += 1
            }
        }
        return data.count
    }
}

/// SPS の項目を順に読む。偽の開始符号を避けるために挟まれた 03 を外してから読む。
struct SpsBits {
    private var data: [UInt8] = []
    private var at = 0

    init(_ nal: some Collection<UInt8>, skipBytes: Int) {
        var zeros = 0
        for value in nal.dropFirst(skipBytes) {
            if zeros >= 2, value == 3 {
                zeros = 0
                continue
            }
            zeros = value == 0 ? zeros + 1 : 0
            data.append(value)
        }
    }

    mutating func bits(_ count: Int) throws -> Int {
        var value = 0
        for _ in 0..<count { value = value << 1 | (try bit()) }
        return value
    }

    mutating func flag() throws -> Bool { try bit() == 1 }

    mutating func skip(_ count: Int) { at += count }

    /// 指数ゴロム符号。
    mutating func ue() throws -> Int {
        var zeros = 0
        while try bit() == 0 {
            zeros += 1
            if zeros > 31 { throw ProtocolError("sps") }
        }
        return (1 << zeros) - 1 + (try bits(zeros))
    }

    mutating func se() throws -> Int {
        let code = try ue()
        return code % 2 == 0 ? -code / 2 : (code + 1) / 2
    }

    private mutating func bit() throws -> Int {
        guard at < data.count * 8 else { throw ProtocolError("sps") }
        defer { at += 1 }
        return Int(data[at / 8] >> (7 - at % 8)) & 1
    }
}
