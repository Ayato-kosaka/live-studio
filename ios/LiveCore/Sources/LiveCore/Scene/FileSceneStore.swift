import Foundation
import Synchronization

/// `SceneStore` のファイル版。`file` ごとに1つだけ作る。
///
/// 読めなかった保存は `<元の名前>.unreadable-1` から順に番号を付けて残す（ウィジェットの URL が入っているので、
/// 元と同じアプリだけの置き場から出さない）。
public final class FileSceneStore: SceneStore {
    private let file: URL
    private let initial: SceneCollection
    private let lane = FileLane("scene")

    /// 読めない保存が元の場所に残っている。上書きする前に、必ず別名へ移す。
    private let unreadable = Mutex(false)

    public init(file: URL, initial: SceneCollection = FileSceneStore.defaultScenes()) {
        self.file = file
        self.initial = initial
    }

    public func load() async -> SceneCollection {
        await lane.run { [self] in
            guard FileManager.default.fileExists(atPath: file.path) else { return initial }
            guard let data = try? Data(contentsOf: file) else {
                unreadable.withLock { $0 = true }
                return initial
            }
            do {
                let collection = try SceneCodec.decode(data)
                unreadable.withLock { $0 = false }
                return collection
            } catch {
                unreadable.withLock { $0 = true }
                // 移せなくても、配信は始められるようにする。次の保存でもう一度移す。
                try? setAside()
                return initial
            }
        }
    }

    /// 書けなければ投げる。そのとき前の保存は残っている。
    public func save(_ collection: SceneCollection) async throws {
        try await lane.run { [self] in
            let data = try SceneCodec.encode(collection)
            if unreadable.withLock({ $0 }) { try setAside() }
            try AtomicFile.write(data, to: file)
        }
    }

    private func setAside() throws {
        let files = FileManager.default
        if files.fileExists(atPath: file.path) {
            var number = 1
            while files.fileExists(atPath: aside(number).path) { number += 1 }
            try files.moveItem(at: file, to: aside(number))
        }
        unreadable.withLock { $0 = false }
    }

    private func aside(_ number: Int) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("\(file.lastPathComponent).unreadable-\(number)")
    }

    /// カメラだけの場面1つ。
    public static func defaultScenes(name: String = "カメラ", orientation: Orientation = .portrait) -> SceneCollection {
        let scene = Scene(id: "main", name: name, orientation: orientation)
        return SceneCollection(activeSceneId: scene.id, scenes: [scene])
    }
}
