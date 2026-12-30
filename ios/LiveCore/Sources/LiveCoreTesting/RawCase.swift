import Foundation
import LiveCore

/// 中身の型を、読む側の Package が決める見本1つ（`testdata/db/`）。
public struct RawCase: Sendable {
    public let name: String
    private let fields: [String: JSONValue]

    /// `dir` の下を全部読む。`fields` に無い欄があれば投げる。
    public static func all(_ dir: String, fields: Set<String>) throws -> [RawCase] {
        try TestData.files(dir).map { file in
            guard let found = JSONValue.parse(try Data(contentsOf: file))?.object, let name = found["name"]?.string else {
                throw ContractError("testdata/\(dir)/\(file.lastPathComponent): 読めない")
            }
            let unknown = Set(found.keys).subtracting(fields).subtracting(["name", "expect"])
            if !unknown.isEmpty { throw ContractError("testdata/\(dir)/\(file.lastPathComponent): 知らない欄: \(unknown.sorted())") }
            return RawCase(name: name, fields: found)
        }
    }

    /// 無ければ nil。型に無い欄があれば投げる。
    public func field<Value: Codable>(_ name: String, as type: Value.Type) throws -> Value? {
        try fields[name].map { try TestData.decodeStrictly(type, from: $0.data()) }
    }

    /// 無ければ投げる。
    public func need<Value: Codable>(_ name: String, as type: Value.Type) throws -> Value {
        guard let value = try field(name, as: type) else { throw ContractError("\(self.name): \(name) が無い") }
        return value
    }

    /// 中身を決めずに JSON のまま。無ければ投げる。
    public func need(_ name: String) throws -> Data {
        guard let data = try fields[name]?.data() else { throw ContractError("\(self.name): \(name) が無い") }
        return data
    }

    /// `expect` の欄の名前。
    public var expected: [String] { fields["expect"]?.object?.keys.sorted() ?? [] }

    /// `expect` の `name` と合わないところ。空なら合格。
    public func mismatches(_ name: String, _ actual: Data) throws -> [String] {
        guard let expect = fields["expect"]?.object?[name], let actual = JSONValue.parse(actual) else { throw ContractError("\(name) が無い") }
        return Expect.mismatches(expect, actual, "\(self.name) \(name)")
    }
}
