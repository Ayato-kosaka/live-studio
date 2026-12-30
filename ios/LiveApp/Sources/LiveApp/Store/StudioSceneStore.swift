import LiveCore
import LiveStore

/// 場面を `studio.db` に置く。読めないときは、カメラだけの場面から始める。
public struct StudioSceneStore: SceneStore {
    public static let initial = SceneCollection.cameraOnly(name: "カメラだけ")

    private struct NotSaved: Error {}

    private let studio: Studio
    private let clock: any LiveClock
    private let lane: any DiskLane

    public init(studio: Studio, clock: any LiveClock, lane: any DiskLane = QueueLane("studio")) {
        self.studio = studio
        self.clock = clock
        self.lane = lane
    }

    public func load() async -> SceneCollection { await lane.run { [studio] in studio.scenes() } ?? Self.initial }

    public func save(_ collection: SceneCollection) async throws {
        let now = clock.epochMs()
        guard await lane.run({ [studio] in studio.save(collection, nowMs: now) }) else { throw NotSaved() }
    }
}
