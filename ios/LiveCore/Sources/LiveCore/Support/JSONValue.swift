import Foundation

/// 形を決めずに読み書きする JSON。YouTube の応答は欄が増えることがあり、更新のときは知らない欄も写して返すので、これで扱う。
package enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    package static func parse(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    package func data() throws -> Data { try LiveCasterJSON.encode(self) }

    /// 欄の値。オブジェクトでない・欄が無いときは `.null`。
    package subscript(_ name: String) -> JSONValue {
        if case .object(let fields) = self { fields[name] ?? .null } else { .null }
    }

    package var object: [String: JSONValue]? {
        if case .object(let fields) = self { fields } else { nil }
    }

    package var array: [JSONValue] {
        if case .array(let items) = self { items } else { [] }
    }

    /// 文字・数・真偽を文字で。YouTube は大きい数を文字で返すので、数と文字を分けずに読む。
    package var text: String? {
        switch self {
        case .string(let value): value
        case .int(let value): String(value)
        case .double(let value): String(value)
        case .bool(let value): String(value)
        case .null, .array, .object: nil
        }
    }

    package var int64: Int64? { text.flatMap { Int64($0) } }

    package var isTrue: Bool { text == "true" }

    /// ここから下は、書いた形のままだけを読む（文字の `"1"` を数とみなさない）。設定のように、間違いに気付きたいもの用。
    package var string: String? {
        if case .string(let value) = self { value } else { nil }
    }

    /// 1つ以上の文字の並び。文字でないものが混ざっていれば nil。
    package var strings: [String]? {
        guard case .array(let items) = self, !items.isEmpty else { return nil }
        let strings = items.compactMap(\.string)
        return strings.count == items.count ? strings : nil
    }

    /// 32ビットに入る整数。
    package var int: Int? {
        if case .int(let value) = self { Int32(exactly: value).map(Int.init) } else { nil }
    }

    package var number: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value) where value.isFinite: value
        default: nil
        }
    }
}

extension JSONValue: Codable {
    package init(from decoder: any Decoder) throws {
        if let c = try? decoder.container(keyedBy: AnyKey.self) {
            var fields: [String: JSONValue] = [:]
            for key in c.allKeys { fields[key.stringValue] = try c.decode(JSONValue.self, forKey: key) }
            self = .object(fields)
            return
        }
        if var c = try? decoder.unkeyedContainer() {
            var items: [JSONValue] = []
            while !c.isAtEnd { items.append(try c.decode(JSONValue.self)) }
            self = .array(items)
            return
        }
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Int64.self) {
            self = .int(value)
        } else {
            self = .double(try c.decode(Double.self))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        switch self {
        case .object(let fields):
            var c = encoder.container(keyedBy: AnyKey.self)
            for (name, value) in fields { try c.encode(value, forKey: AnyKey(name)) }
        case .array(let items):
            var c = encoder.unkeyedContainer()
            for item in items { try c.encode(item) }
        case .null:
            var c = encoder.singleValueContainer()
            try c.encodeNil()
        case .bool(let value):
            var c = encoder.singleValueContainer()
            try c.encode(value)
        case .int(let value):
            var c = encoder.singleValueContainer()
            try c.encode(value)
        case .double(let value):
            var c = encoder.singleValueContainer()
            try c.encode(value)
        case .string(let value):
            var c = encoder.singleValueContainer()
            try c.encode(value)
        }
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { nil }
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByDictionaryLiteral {
    package init(stringLiteral value: String) { self = .string(value) }
    package init(booleanLiteral value: Bool) { self = .bool(value) }
    package init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }
}
