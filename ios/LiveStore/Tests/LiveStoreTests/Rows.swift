import Foundation
import LiveCore
import LiveCoreTesting
import Testing
@testable import LiveStore

/// 試験ごとの置き場。終わったら消える。
final class Room: Sendable {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-store-\(UUID().uuidString)")

    init() { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: directory) }

    func file(_ name: String) -> URL { directory.appendingPathComponent(name) }

    func write(_ text: String, to name: String) throws {
        let file = file(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

    /// 置き場のどれかのファイル（データベースと WAL も）に `text` の字があるか。
    func contains(_ text: String) throws -> Bool {
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)!
        for case let file as URL in files {
            guard let data = try? Data(contentsOf: file) else { continue }
            if data.range(of: Data(text.utf8)) != nil { return true }
        }
        return false
    }
}

final class MemoryVault: SecretVault {
    private let saved = LockedBox<[String: Data]>([:])
    let refuses = LockedBox(false)

    func read(_ name: String) -> Data? { saved.value[name] }
    func write(_ data: Data, name: String) -> Bool {
        if refuses.value { return false }
        saved.change { $0[name] = data }
        return true
    }
    func delete(_ name: String) { saved.change { $0[name] = nil } }
}

final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Value
    init(_ value: Value) { held = value }
    var value: Value { lock.withLock { held } }
    func change(_ change: (inout Value) -> Void) { lock.withLock { change(&held) } }
}

/// 見本に書いた行を、そのまま入れる・比べるための値。
enum Cell: Codable, Equatable, Sendable {
    case null, int(Int64), real(Double), text(String)

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null } else if let value = try? c.decode(Int64.self) { self = .int(value) }
        else if let value = try? c.decode(Double.self) { self = .real(value) } else { self = .text(try c.decode(String.self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .int(let value): try c.encode(value)
        case .real(let value): try c.encode(value)
        case .text(let value): try c.encode(value)
        }
    }

    init(_ value: SQLValue) {
        self = switch value {
        case .null: .null
        case .int(let value): .int(value)
        case .real(let value): .real(value)
        case .text(let value): .text(value)
        }
    }

    var sql: SQLValue {
        switch self {
        case .null: .null
        case .int(let value): .int(value)
        case .real(let value): .real(value)
        case .text(let value): .text(value)
        }
    }
}

typealias Rows = [String: [[String: Cell]]]

/// 主キーの順（投げ銭だけは送られた順）。親の表が先。
let historyTables = [
    ("youtube_channel", "channel_id"), ("youtube_broadcast", "broadcast_id"), ("live_session", "session_id"),
    ("session_minute", "session_id, minute_index"), ("session_event", "session_id, seq"), ("recording_file", "file_name"),
    ("youtube_minute", "session_id, minute_index"), ("support_event", "published_at_ms, support_id"),
]
let studioTables = [
    ("scene", "position"), ("studio_state", "id"), ("asset", "asset_id"), ("scene_asset", "scene_id, asset_id"),
    ("asset_slot", "slot, position"), ("look", "look_id"),
]

extension Database {
    func insert(_ rows: Rows, _ tables: [(String, String)]) throws {
        #expect(Set(rows.keys).isSubset(of: tables.map(\.0)))
        for (table, _) in tables {
            for row in rows[table] ?? [] {
                let names = row.keys.sorted()
                try run(
                    "INSERT INTO \(table) (\(names.joined(separator: ", "))) VALUES (\(names.map { _ in "?" }.joined(separator: ", ")))",
                    names.map { row[$0]!.sql }
                )
            }
        }
    }

    func rows(_ tables: [(String, String)]) throws -> Rows {
        try Dictionary(uniqueKeysWithValues: tables.map { table, order in
            (table, try query("SELECT * FROM \(table) ORDER BY \(order)") { row in
                Dictionary(uniqueKeysWithValues: row.fields.map { ($0.name, Cell($0.value)) })
            })
        })
    }
}

extension RawCase {
    /// `expect` のうち、表の名前の欄を全部比べる。
    func check(_ rows: Rows, except others: Set<String> = []) throws {
        #expect(!expected.isEmpty)
        for table in expected where !others.contains(table) {
            let found = try #require(rows[table], "\(table) という表は無い")
            #expect(try mismatches(table, LiveCasterJSON.encode(found)) == [])
        }
    }
}

let day: Int64 = 24 * 60 * 60_000
let start: Int64 = 1_798_452_000_000
