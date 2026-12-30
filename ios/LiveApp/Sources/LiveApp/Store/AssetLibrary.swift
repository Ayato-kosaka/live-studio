import Foundation
import LiveCore
import LiveMediaCore

public enum AssetKind: String, Codable, Sendable, CaseIterable {
    case image = "IMAGE"
    /// GIF・動く WebP。
    case animation = "ANIMATION"
    case video = "VIDEO"
    case audio = "AUDIO"
}

/// 取り込んだ素材1つ（F-36）。`id` は置き場の中のファイル名で、場面の `assetId` になる。
public struct Asset: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public let kind: AssetKind
    public let addedAtEpochMs: Int64
}

/// 場面に貼る画像・動画・曲の置き場。端末のものを写して持つ（元が消えても配信の画面が欠けないように）。
public final class AssetLibrary: AssetResolver {
    public static let maxImageSide = 1_920
    static let maxBytes: [AssetKind: Int] = [
        .image: 30_000_000, .animation: 30_000_000, .video: 2_000_000_000, .audio: 200_000_000,
    ]

    /// これより小さいものは、空きを見ずに写す。
    static let largeBytes: Int64 = 10_000_000
    /// 録画を止める境目（`RecordingConfig.minFreeBytes`）より多めに残す。
    static let keepFreeBytes: Int64 = 1_500_000_000

    private let directory: URL
    private let freeBytes: @Sendable (URL) -> Int64
    private let index: JSONFile<[Asset]>
    private let lane: any DiskLane
    private let lock = AsyncLock()
    private let clock: any LiveClock
    private let source: StateSource<[Asset]>

    /// 新しい順。
    public var assets: StateValue<[Asset]> { source.state }

    public init(
        directory: URL, clock: any LiveClock, lane: any DiskLane = QueueLane("assets"),
        freeBytes: @escaping @Sendable (URL) -> Int64 = Recorder.availableBytes
    ) {
        self.directory = directory
        self.freeBytes = freeBytes
        self.lane = lane
        self.clock = clock
        index = JSONFile(url: directory.appendingPathComponent("index.json"))
        let present = (index.read() ?? []).filter {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.id).path)
        }
        source = StateSource(present)
    }

    public func asset(_ id: String) -> Asset? { source.value.first { $0.id == id } }

    public func resolve(_ assetId: String) -> URL? {
        // 一覧にある名前しか引かない（場面の文字から、置き場の外をたどらせない）。
        asset(assetId).map { directory.appendingPathComponent($0.id) }
    }

    /// 写しても、録画を続けられるだけの空きが残るか。
    public func hasRoom(for file: URL) async -> Bool {
        let bytes = Self.size(of: file)
        guard bytes > Self.largeBytes else { return true }
        return await lane.run { [directory, freeBytes] in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return freeBytes(directory) - bytes >= Self.keepFreeBytes
        }
    }

    private static func size(of file: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// `file` を写して足す。大きすぎる・読めないなら nil。元のファイルは消さない。
    public func add(file: URL, name: String, kind: AssetKind) async -> Asset? {
        let bytes = Self.size(of: file)
        guard bytes > 0, bytes <= Int64(Self.maxBytes[kind] ?? 0) else { return nil }
        return await add(name: name, kind: kind, fileExtension: file.pathExtension) { target in
            (try? FileManager.default.copyItem(at: file, to: target)) != nil
        }
    }

    public func add(data: Data, name: String, kind: AssetKind, fileExtension: String) async -> Asset? {
        guard !data.isEmpty, data.count <= Self.maxBytes[kind] ?? 0 else { return nil }
        return await add(name: name, kind: kind, fileExtension: fileExtension) { Files.write(data, to: $0) }
    }

    private func add(
        name: String, kind: AssetKind, fileExtension: String, _ write: @escaping @Sendable (URL) -> Bool
    ) async -> Asset? {
        let ending = fileExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(5)
        let asset = Asset(
            id: UUID().uuidString.lowercased() + (ending.isEmpty ? "" : ".\(ending)"),
            name: String(name.prefix(80)), kind: kind, addedAtEpochMs: clock.epochMs()
        )
        return await lock.withLock {
            let all = [asset] + source.value
            let done = await lane.run { [directory, index] in
                let files = FileManager.default
                try? files.createDirectory(at: directory, withIntermediateDirectories: true)
                let target = directory.appendingPathComponent(asset.id)
                if write(target), index.write(all) { return true }
                try? files.removeItem(at: target)
                return false
            }
            guard done else { return nil }
            source.send(all)
            return asset
        }
    }

    public func rename(_ id: String, to name: String) async {
        await change { $0.map { asset in
            guard asset.id == id else { return asset }
            var renamed = asset
            renamed.name = String(name.prefix(80))
            return renamed
        } }
    }

    public func remove(_ id: String) async {
        guard asset(id) != nil else { return }
        await change { $0.filter { $0.id != id } }
        await lane.run { [directory] in try? FileManager.default.removeItem(at: directory.appendingPathComponent(id)) }
    }

    private func change(_ change: @Sendable ([Asset]) -> [Asset]) async {
        await lock.withLock {
            let all = change(source.value)
            await lane.run { [index] in _ = index.write(all) }
            source.send(all)
        }
    }
}
