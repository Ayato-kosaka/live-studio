import Foundation
import LiveCore
import LiveMediaCore
import LiveStore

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
    private let studio: Studio
    private let lane: any DiskLane
    private let lock = AsyncLock()
    private let clock: any LiveClock
    private let source: StateSource<[Asset]>
    private let usedSlots = StateSource<[AssetSlot: [String]]>([:])

    /// 新しい順。
    public var assets: StateValue<[Asset]> { source.state }

    public init(
        directory: URL, studio: Studio, clock: any LiveClock, lane: any DiskLane = QueueLane("assets"),
        freeBytes: @escaping @Sendable (URL) -> Int64 = Recorder.availableBytes
    ) {
        self.directory = directory
        self.freeBytes = freeBytes
        self.lane = lane
        self.clock = clock
        self.studio = studio
        source = StateSource(studio.assets().filter {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.id).path)
        })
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
            let done = await lane.run { [directory, studio] in
                let files = FileManager.default
                try? files.createDirectory(at: directory, withIntermediateDirectories: true)
                let target = directory.appendingPathComponent(asset.id)
                if write(target), studio.add(asset, bytes: Self.size(of: target)) { return true }
                try? files.removeItem(at: target)
                return false
            }
            guard done else { return nil }
            source.send([asset] + source.value)
            return asset
        }
    }

    public func rename(_ id: String, to name: String) async {
        let name = String(name.prefix(80))
        await lock.withLock {
            guard await lane.run({ [studio] in studio.rename(asset: id, to: name) }) else { return }
            source.send(source.value.map { asset in
                guard asset.id == id else { return asset }
                var renamed = asset
                renamed.name = name
                return renamed
            })
        }
    }

    /// 使っているところが残っていれば、消さずに false。先に外しておくこと。
    @discardableResult
    public func remove(_ id: String) async -> Bool {
        guard asset(id) != nil else { return true }
        return await lock.withLock {
            guard await lane.run({ [studio] in studio.remove(asset: id) }) else { return false }
            source.send(source.value.filter { $0.id != id })
            await lane.run { [directory] in try? FileManager.default.removeItem(at: directory.appendingPathComponent(id)) }
            return true
        }
    }

    /// 場面の外で使っている素材（待機の絵・サムネイル・曲）を、設定のとおりに覚える。
    func use(_ settings: AppSettings) async {
        let slots = settings.assetSlots
        await lock.withLock {
            // つまみを動かすたびに書かない。
            if slots == usedSlots.value { return }
            if await lane.run({ [studio] in studio.use(slots) }) { usedSlots.send(slots) }
        }
    }
}

extension AppSettings {
    var assetSlots: [AssetSlot: [String]] {
        [.standby: standbyImageId.map { [$0] } ?? [], .thumbnail: thumbnailAssetId.map { [$0] } ?? [], .bgm: bgm?.assetIds ?? []]
    }
}
