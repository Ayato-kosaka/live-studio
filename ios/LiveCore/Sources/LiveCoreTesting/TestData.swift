import Foundation
import LiveCore

/// `testdata/` の読み口。
public enum TestData {
    /// 環境変数 `LIVECASTER_TESTDATA`。無ければ、このファイルの場所から探す。
    public static let root: URL = {
        if let path = ProcessInfo.processInfo.environment["LIVECASTER_TESTDATA"] { return URL(fileURLWithPath: path) }
        // <root>/ios/LiveCore/Sources/LiveCoreTesting/TestData.swift
        return (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
            .appendingPathComponent("testdata")
    }()

    /// `dir` の下の `*.json` を名前順に返す。1つも無ければ投げる（空のまま通さない）。
    public static func files(_ dir: String) throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if files.isEmpty { throw ContractError("testdata/\(dir) に見本が無い") }
        return files
    }

    /// `dir` の下を全部読む。知らない欄があれば投げる。
    static func cases<Case: Codable>(_ dir: String) throws -> [Case] {
        try files(dir).map { file in
            do {
                return try decodeStrictly(Case.self, from: Data(contentsOf: file))
            } catch {
                throw ContractError("testdata/\(dir)/\(file.lastPathComponent): \(error)")
            }
        }
    }

    /// 欄の名前を書き間違えた見本が、何も確かめないまま通ってしまわないように、知らない欄があれば投げる。
    /// 読んだものを書き戻し、元にある欄が全部残っているかで見分ける。
    public static func decodeStrictly<Value: Codable>(_ type: Value.Type, from data: Data) throws -> Value {
        guard let written = JSONValue.parse(data) else { throw ContractError("JSON として読めない") }
        let value = try LiveCasterJSON.decode(type, from: data)
        let unknown = lost(written, try json(value), "$")
        if !unknown.isEmpty { throw ContractError("知らない欄: \(unknown.joined(separator: ", "))") }
        return value
    }

    /// 比べるための JSON にする。
    package static func json(_ value: some Encodable) throws -> JSONValue {
        guard let json = JSONValue.parse(try LiveCasterJSON.encode(value)) else { throw ContractError("JSON にならない") }
        return json
    }

    private static func lost(_ written: JSONValue, _ read: JSONValue, _ path: String) -> [String] {
        switch (written, read) {
        case (.object(let fields), .object(let kept)):
            return fields.sorted { $0.key < $1.key }.flatMap { name, value in
                guard let value2 = kept[name] else { return value == .null ? [] : ["\(path).\(name)"] }
                return lost(value, value2, "\(path).\(name)")
            }
        case (.array(let items), .array(let kept)):
            return items.count == kept.count ? zip(items, kept).enumerated().flatMap { lost($1.0, $1.1, "\(path)[\($0)]") } : [path]
        default:
            return []
        }
    }
}
