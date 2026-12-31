import Foundation
import LiveCore

public enum AssetKind: String, Codable, Sendable, CaseIterable {
    case image = "IMAGE"
    /// GIF・動く WebP。
    case animation = "ANIMATION"
    case video = "VIDEO"
    case audio = "AUDIO"

    /// 一覧を失ったときに、ファイルの名前から決める。知らない形は nil。
    init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "webp": self = .image
        case "gif": self = .animation
        case "mp4", "mov", "m4v": self = .video
        case "m4a", "mp3", "aac", "wav", "caf", "aif", "aiff": self = .audio
        default: return nil
        }
    }
}

/// 取り込んだ素材1つ（F-36）。`id` は置き場の中のファイル名で、場面の `assetId` になる。
public struct Asset: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public let kind: AssetKind
    public let addedAtEpochMs: Int64

    public init(id: String, name: String, kind: AssetKind, addedAtEpochMs: Int64) {
        self.id = id
        self.name = name
        self.kind = kind
        self.addedAtEpochMs = addedAtEpochMs
    }
}

/// 場面の外で使う素材。正は設定のファイルで、表は「使っている素材を消さない」ための写し。
public enum AssetSlot: String, CaseIterable, Sendable {
    case standby = "STANDBY"
    case thumbnail = "THUMBNAIL"
    case bgm = "BGM"
}

/// 利用者が作ったもの（`studio.db`）。呼んだスレッドで読み書きするので、アプリでは1本の列から呼ぶ。
public final class Studio: Sendable {
    /// ウィジェットの URL を入れておく、秘密の置き場の名前。
    public static let secretName = WidgetURLs.name

    public let condition: StoreCondition
    private let file: DatabaseFile
    private let database: DatabaseBox
    private let backup: URL
    private let vault: any SecretVault
    private let assetDirectory: URL

    /// 前の版の保存（`scenes.json` と、素材の置き場の `index.json`）があれば、ここで1回だけ取り込む。
    public init(directory: URL, assets: URL, vault: any SecretVault, nowMs: Int64) {
        assetDirectory = assets
        backup = directory.appendingPathComponent("scenes.json")
        self.vault = vault
        file = DatabaseFile(directory: directory, schema: .studio)
        let opened = file.open()
        condition = opened.condition
        database = DatabaseBox(opened.database)
        sceneBackup.sealOldOnes()
        importAssets(isNew: opened.isNew, nowMs: nowMs)
        importScenes(nowMs: nowMs)
    }

    private var urls: WidgetURLs { WidgetURLs(vault: vault) }
    private var sceneBackup: SceneBackup { SceneBackup(file: backup, urls: urls) }

    func attempt<Result>(_ work: (Database) throws -> Result) -> Result? { database.attempt(onBroken: file.markBroken, work) }

    private func done(_ work: (Database) throws -> Void) -> Bool { attempt(work) != nil }

    public func close() { database.close() }

    // MARK: 場面

    /// 保存した場面。まだ無ければ nil。
    public func scenes() -> SceneCollection? {
        guard condition.isOpen else { return sceneBackup.read() }
        // 読めなかっただけのときに「まだ無い」と答えると、次の保存で、場面と控えの両方がカメラだけの場面に替わる。
        guard let saved = attempt({ try Self.scenes($0) }) else { return sceneBackup.read() }
        guard let saved else { return nil }
        let opened = urls.opened(saved)
        if (try? SceneCodec.validate(opened)) != nil { return opened }
        // 次に保存すると表が書き換わる。同じ中身の控えを、別の名前で残しておく。
        sceneBackup.setAside()
        return nil
    }

    private static func scenes(_ db: Database) throws -> SceneCollection? {
        guard let (active, opening, durationMs) = try db.query("SELECT active_scene_id, opening_scene_id, opening_duration_ms FROM studio_state", [], {
            ($0[0].text ?? "", $0[1].text, $0[2].int ?? 0)
        }).first else { return nil }
        let scenes = try db.query("SELECT scene_id, name, orientation, layers_json FROM scene ORDER BY position") { row in
            Scene(
                id: row[0].text ?? "", name: row[1].text ?? "", orientation: row[2].text.flatMap(Orientation.init) ?? .portrait,
                // 読めない場面は空にして、検査で落とす（使う場面の番号が合わなくなる前に気付く）。
                layers: (try? LiveCasterJSON.decode([Layer].self, from: Data((row[3].text ?? "").utf8))) ?? [unreadable, unreadable]
            )
        }
        return SceneCollection(activeSceneId: active, scenes: scenes, opening: opening.map { Opening(sceneId: $0, durationMs: durationMs) })
    }

    /// 決まりに合わない（主のカメラが2つの）場面にする印。
    private static let unreadable = Layer.camera(Layer.Camera(id: "unreadable", frame: .full))

    /// 決まりに合わない・書けないなら false で、前の保存が残っている。
    public func save(_ collection: SceneCollection, nowMs: Int64) -> Bool {
        guard condition.isOpen, (try? SceneCodec.validate(collection)) != nil, let sealed = urls.sealed(collection), done({ try Self.save(sealed, nowMs: nowMs, $0) }) else { return false }
        sceneBackup.write(sealed)
        urls.drop(except: sealed)
        return true
    }

    private static func save(_ sealed: SceneCollection, nowMs: Int64, _ db: Database) throws {
        for (position, scene) in sealed.scenes.enumerated() {
            let layers = String(decoding: try LiveCasterJSON.encode(scene.layers), as: UTF8.self)
            let values: [SQLValue] = [.text(scene.name), .text(scene.orientation.rawValue), SQLValue(position), .text(layers), SQLValue(SceneCodec.version)]
            try db.insert("scene", [
                "scene_id": .text(scene.id), "name": values[0], "orientation": values[1], "position": values[2], "layers_json": values[3],
                "format_version": values[4], "updated_at_ms": .int(nowMs),
            ], or: "IGNORE")
            // 変えた場面だけを書き直す。
            try db.run("""
                UPDATE scene SET name = ?, orientation = ?, position = ?, layers_json = ?, format_version = ?, updated_at_ms = ?
                WHERE scene_id = ? AND NOT (name = ? AND orientation = ? AND position = ? AND layers_json = ? AND format_version = ?)
                """, values + [.int(nowMs), .text(scene.id)] + values)
            try db.run("DELETE FROM scene_asset WHERE scene_id = ?", [.text(scene.id)])
            for asset in SceneCollection(activeSceneId: scene.id, scenes: [scene]).usedAssetIds {
                // 端末から無くなった素材を指していても、場面は保存できるようにする。
                try db.run("INSERT INTO scene_asset (scene_id, asset_id) SELECT ?, asset_id FROM asset WHERE asset_id = ?", [.text(scene.id), .text(asset)])
            }
        }
        let opening = sealed.opening
        try db.insert("studio_state", ["id": .int(1), "active_scene_id": .text(sealed.activeSceneId)], or: "IGNORE")
        try db.update("studio_state", [
            "active_scene_id": .text(sealed.activeSceneId), "opening_scene_id": SQLValue(opening?.sceneId),
            "opening_duration_ms": .int(opening?.durationMs ?? 30_000),
        ], where: "id = 1", [])
        let kept = Set(sealed.scenes.map(\.id))
        for id in try db.query("SELECT scene_id FROM scene", [], { $0[0].text ?? "" }) where !kept.contains(id) {
            try db.run("DELETE FROM scene WHERE scene_id = ?", [.text(id)])
        }
    }

    private func importScenes(nowMs: Int64) {
        guard condition.isOpen, attempt({ try $0.int("SELECT COUNT(*) FROM studio_state") }) == 0, let saved = sceneBackup.read() else { return }
        // 書けなければ、ファイルを残したまま、次に開いたときにもう一度取り込む。
        _ = save(saved, nowMs: nowMs)
    }

    // MARK: 素材

    /// 新しい順。
    public func assets() -> [Asset] {
        attempt { db in
            try db.query("SELECT asset_id, title, kind, added_at_ms FROM asset ORDER BY added_at_ms DESC, rowid DESC") { row in
                Asset(id: row[0].text ?? "", name: row[1].text ?? "", kind: row[2].text.flatMap { AssetKind(rawValue: $0) } ?? .image, addedAtEpochMs: row[3].int ?? 0)
            }
        } ?? found(nowMs: 0)
    }

    public func add(_ asset: Asset, bytes: Int64) -> Bool { done { try Self.insert(asset, bytes: bytes, $0) } }

    private static func insert(_ asset: Asset, bytes: Int64, _ db: Database) throws {
        try db.insert("asset", [
            "asset_id": .text(asset.id), "kind": .text(asset.kind.rawValue), "title": .text(asset.name), "byte_size": .int(bytes),
            "added_at_ms": .int(asset.addedAtEpochMs),
        ], or: "IGNORE")
    }

    public func rename(asset id: String, to name: String) -> Bool {
        done { try $0.update("asset", ["title": .text(name)], where: "asset_id = ?", [.text(id)]) }
    }

    /// 使っているところがあれば、消さずに false。
    public func remove(asset id: String) -> Bool { done { try $0.run("DELETE FROM asset WHERE asset_id = ?", [.text(id)]) } }

    /// 場面の外で使っている素材を、設定のとおりに書き直す。
    @discardableResult
    public func use(_ slots: [AssetSlot: [String]]) -> Bool {
        done { db in
            try db.run("DELETE FROM asset_slot")
            for (slot, ids) in slots {
                for (position, id) in ids.enumerated() {
                    try db.run(
                        "INSERT INTO asset_slot (slot, position, asset_id) SELECT ?, ?, asset_id FROM asset WHERE asset_id = ?",
                        [.text(slot.rawValue), SQLValue(position), .text(id)]
                    )
                }
            }
        }
    }

    private func importAssets(isNew: Bool, nowMs: Int64) {
        guard condition.isOpen else { return }
        let index = assetDirectory.appendingPathComponent("index.json")
        guard let data = try? Data(contentsOf: index) else {
            // 一覧だけを失った。名前は戻らないが、場面の絵と曲は出せる。
            if isNew { _ = add(found(nowMs: nowMs)) }
            return
        }
        let listed = (try? LiveCasterJSON.decode([Asset].self, from: data)) ?? found(nowMs: nowMs)
        let present = listed.filter { FileManager.default.fileExists(atPath: assetDirectory.appendingPathComponent($0.id).path) }
        if add(present) { try? FileManager.default.removeItem(at: index) }
    }

    /// `assets` は新しい順。同じ時刻のものも、並びが変わらないように古い方から入れる。
    private func add(_ assets: [Asset]) -> Bool {
        done { db in
            for asset in assets.reversed() {
                try Self.insert(asset, bytes: StoreFiles.size(assetDirectory.appendingPathComponent(asset.id)), db)
            }
            for asset in assets where try db.int("SELECT COUNT(*) FROM asset WHERE asset_id = ?", [.text(asset.id)]) != 1 {
                throw DatabaseError(code: 0, message: "取り込んだ件数が合わない")
            }
        }
    }

    /// 置き場にあるファイルから作った一覧。
    private func found(nowMs: Int64) -> [Asset] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: assetDirectory.path)) ?? []
        return names.sorted().compactMap { name in
            AssetKind(fileExtension: (name as NSString).pathExtension).map { Asset(id: name, name: "", kind: $0, addedAtEpochMs: nowMs) }
        }
    }
}
