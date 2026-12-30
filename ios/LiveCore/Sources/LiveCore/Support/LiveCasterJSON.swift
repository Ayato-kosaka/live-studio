import Foundation

/// 保存・書き出し・試験データで使う JSON の決まり。Android の `LiveCasterJson` と同じ形にする。
///
/// - 種類の見分けは `"type"`。列挙は大文字の名前（例 `"NORMAL"`）
/// - 省略時の値も書き出す（読む側が既定値を持たなくてよいように）。nil の欄は書かない
/// - 知らない欄は読み飛ばす（新しい版が足した欄で、古い版が落ちないように）
///
/// Swift が自動で作る読み込みは「既定値のある欄が無い」と失敗するので、既定値のある型は `init(from:)` を自分で書く。
public enum LiveCasterJSON {
    /// 1行の JSON にする。欄は名前の順（同じ値は、いつも同じ文字列になる）。
    public static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}

enum TypeKey: String, CodingKey { case type }

extension KeyedDecodingContainer {
    /// 欄が無ければ [fallback]。
    func value<T: Decodable>(_ key: Key, or fallback: @autoclosure () throws -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }

    func value<T: Decodable>(_ key: Key) throws -> T {
        try decode(T.self, forKey: key)
    }
}

extension Decoder {
    /// `"type"` に書かれた種類の名前。
    func typeName() throws -> String {
        try container(keyedBy: TypeKey.self).decode(String.self, forKey: .type)
    }

    func unknownType(_ name: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: codingPath, debugDescription: "知らない種類"))
    }
}

extension Encoder {
    /// `"type"` と中身を、同じ段に並べて書く。
    func encode(type: String, _ body: some Encodable) throws {
        var container = container(keyedBy: TypeKey.self)
        try container.encode(type, forKey: .type)
        try body.encode(to: self)
    }
}
