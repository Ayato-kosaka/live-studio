import Foundation

/// 少しずつ届くバイト列から、いちばん外側の JSON オブジェクトを1つずつ切り出す。
///
/// streamList の応答は、Google の REST の決まり（gRPC の連続の応答）では1つの配列 `[{…},{…}]` を少しずつ送る形だが、
/// 公式文書は配列かどうかを書いていない。配列でも、オブジェクトが続くだけでも、改行区切りでも読めるようにしておく。
struct JSONObjectSplitter {
    /// JSON の並びではない。
    struct Malformed: Error {}

    private let maxObjectBytes: Int
    private var current = Data()
    private var depth = 0
    private var inString = false
    private var escaped = false

    init(maxObjectBytes: Int = 16 * 1024 * 1024) {
        self.maxObjectBytes = maxObjectBytes
    }

    /// オブジェクトの途中か。ここで終わったら、応答が途中で切れている。
    var isMidObject: Bool { depth > 0 }

    /// `chunk` で完成したオブジェクトを順に返す。JSON の並びとして読めなければ `Malformed`。
    mutating func feed(_ chunk: Data) throws -> [Data] {
        var done: [Data] = []
        var start = chunk.startIndex
        for (i, byte) in zip(chunk.indices, chunk) {
            if depth == 0 {
                switch byte {
                case UInt8(ascii: "{"):
                    depth = 1
                    start = i
                case UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: ","), 0x20, 0x0A, 0x0D, 0x09:
                    break
                default:
                    throw Malformed()
                }
                continue
            }
            // UTF-8 の2バイト目以降は必ず 0x80 以上なので、下の記号と取り違えない。
            if escaped {
                escaped = false
            } else if inString {
                if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if byte == UInt8(ascii: "{") {
                depth += 1
            } else if byte == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 {
                    current += chunk[start...i]
                    done.append(current)
                    current = Data()
                }
            }
        }
        if depth > 0 { current += chunk[start...] }
        if current.count > maxObjectBytes { throw Malformed() }
        return done
    }
}
