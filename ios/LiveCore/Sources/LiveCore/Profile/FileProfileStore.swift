import Foundation

/// `ProfileStore` のファイル版。`file` ごとに1つだけ作る。
public final class FileProfileStore: ProfileStore {
    private let file: URL
    private let lane = FileLane("profile")

    public init(file: URL) {
        self.file = file
    }

    public func load() async -> StreamProfile {
        await lane.run { [file] in Self.read(file) }
    }

    public func save(_ profile: StreamProfile) async throws {
        try await lane.run { [file] in try Self.write(profile, file) }
    }

    public func reset() async throws {
        try await lane.run { [file] in try Self.write(StreamProfile(enabled: Self.read(file).enabled), file) }
    }

    /// 無い・形が壊れている・新しい版のときは初期状態。学び直せるので、残さず作り直す。
    private static func read(_ file: URL) -> StreamProfile {
        guard let data = try? Data(contentsOf: file),
              let profile = try? LiveCasterJSON.decode(StreamProfile.self, from: data),
              profile.version <= StreamProfile.currentVersion
        else { return StreamProfile() }
        return profile
    }

    private static func write(_ profile: StreamProfile, _ file: URL) throws {
        try AtomicFile.write(LiveCasterJSON.encode(profile), to: file)
    }
}
