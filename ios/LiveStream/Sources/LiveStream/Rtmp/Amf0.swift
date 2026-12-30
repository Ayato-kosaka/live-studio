import Foundation

/// RTMP の命令とメタデータの値（AMF0）。使う型だけを扱う。
enum AmfValue: Equatable, Sendable {
    case null
    case number(Double)
    case bool(Bool)
    case string(String)
    case object(KeyValuePairs)
    /// 映像と音のメタデータだけは、受け手が連想配列を期待する。
    case ecmaArray(KeyValuePairs)
    case array([AmfValue])

    /// 書いた順を保つ名前つきの値。
    struct KeyValuePairs: Equatable, Sendable, ExpressibleByDictionaryLiteral {
        struct Entry: Equatable, Sendable {
            let key: String
            let value: AmfValue
        }

        var entries: [Entry]

        init(_ entries: [Entry] = []) { self.entries = entries }

        init(dictionaryLiteral elements: (String, AmfValue)...) {
            entries = elements.map { Entry(key: $0.0, value: $0.1) }
        }

        mutating func add(_ key: String, _ value: AmfValue) { entries.append(Entry(key: key, value: value)) }

        subscript(key: String) -> AmfValue? { entries.first { $0.key == key }?.value }
    }

    var string: String? { if case .string(let value) = self { value } else { nil } }

    var number: Double? { if case .number(let value) = self { value } else { nil } }

    subscript(key: String) -> AmfValue? {
        switch self {
        case .object(let pairs), .ecmaArray(let pairs): pairs[key]
        default: nil
        }
    }
}

extension AmfValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    init(stringLiteral value: String) { self = .string(value) }

    init(integerLiteral value: Int) { self = .number(Double(value)) }
}

extension ByteSink {
    mutating func amf(_ value: AmfValue) {
        switch value {
        case .null: u8(Marker.null)
        case .number(let number):
            u8(Marker.number)
            f64(number)
        case .bool(let flag):
            u8(Marker.boolean)
            u8(flag ? 1 : 0)
        case .string(let text):
            let utf8 = Array(text.utf8)
            if utf8.count > 0xFFFF {
                u8(Marker.longString)
                u32(Int64(utf8.count))
            } else {
                u8(Marker.string)
                u16(utf8.count)
            }
            append(utf8)
        case .array(let items):
            u8(Marker.strictArray)
            u32(Int64(items.count))
            for item in items { amf(item) }
        case .object(let pairs):
            u8(Marker.object)
            properties(pairs)
        case .ecmaArray(let pairs):
            u8(Marker.ecmaArray)
            u32(Int64(pairs.entries.count))
            properties(pairs)
        }
    }

    private mutating func properties(_ pairs: AmfValue.KeyValuePairs) {
        for entry in pairs.entries {
            let name = Array(entry.key.utf8)
            u16(name.count)
            append(name)
            amf(entry.value)
        }
        u16(0)
        u8(Marker.objectEnd)
    }
}

/// 相手から届いた AMF0 を読む。届いたものは信用せず、長さと深さを確かめる。壊れていれば `AmfError`。
struct AmfReader {
    private static let maxDepth = 16
    private let data: [UInt8]
    private var at: Int

    init(_ data: [UInt8], from start: Int = 0) {
        self.data = data
        at = min(start, data.count)
    }

    var hasMore: Bool { at < data.count }

    /// 残りを全部読む。途中で壊れていたら、そこまでを返さずに投げる。
    mutating func values() throws -> [AmfValue] {
        var result: [AmfValue] = []
        while hasMore { result.append(try value()) }
        return result
    }

    mutating func value(depth: Int = 0) throws -> AmfValue {
        guard depth <= Self.maxDepth else { throw AmfError("amf-depth") }
        switch try u8() {
        case Marker.number: return .number(try f64())
        case Marker.boolean: return .bool(try u8() != 0)
        case Marker.string: return .string(try text(u16()))
        case Marker.longString, Marker.xml: return .string(try text(length(u32())))
        case Marker.object: return .object(try properties(depth))
        case Marker.ecmaArray:
            _ = try u32()
            return .ecmaArray(try properties(depth))
        case Marker.strictArray:
            let count = try length(u32())
            var items: [AmfValue] = []
            for _ in 0..<count { items.append(try value(depth: depth + 1)) }
            return .array(items)
        case Marker.date:
            let time = try f64()
            _ = try u16()
            return .number(time)
        case Marker.null, Marker.undefined, Marker.unsupported: return .null
        default: throw AmfError("amf-type")
        }
    }

    private mutating func properties(_ depth: Int) throws -> AmfValue.KeyValuePairs {
        var result = AmfValue.KeyValuePairs()
        while true {
            let name = try text(u16())
            if name.isEmpty, at < data.count, data[at] == Marker.objectEnd {
                at += 1
                return result
            }
            result.add(name, try value(depth: depth + 1))
        }
    }

    private mutating func text(_ length: Int) throws -> String {
        try need(length)
        defer { at += length }
        return String(decoding: data[at..<at + length], as: UTF8.self)
    }

    /// 1つの値は少なくとも1バイト使うので、残りより多い数は嘘。大きな配列を作らされないように先に断る。
    private func length(_ value: Int) throws -> Int {
        guard value <= data.count - at else { throw AmfError("amf-length") }
        return value
    }

    private mutating func u8() throws -> Int {
        try need(1)
        defer { at += 1 }
        return Int(data[at])
    }

    private mutating func u16() throws -> Int { try u8() << 8 | u8() }

    private mutating func u32() throws -> Int { try u16() << 16 | u16() }

    private mutating func f64() throws -> Double {
        let high = UInt64(try u32())
        return Double(bitPattern: high << 32 | UInt64(try u32()))
    }

    private func need(_ count: Int) throws {
        guard data.count - at >= count else { throw AmfError("amf-truncated") }
    }
}

private enum Marker {
    static let number = 0x00
    static let boolean = 0x01
    static let string = 0x02
    static let object = 0x03
    static let null = 0x05
    static let undefined = 0x06
    static let ecmaArray = 0x08
    static let objectEnd = 0x09
    static let strictArray = 0x0A
    static let date = 0x0B
    static let longString = 0x0C
    static let unsupported = 0x0D
    static let xml = 0x0F
}
