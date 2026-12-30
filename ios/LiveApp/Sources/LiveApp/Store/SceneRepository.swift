import Foundation
import LiveCore

public enum SceneUpdate: Sendable {
    case done
    /// 決まりに合わない（ウィジェットの枚数など）ので、変えていない。
    case rejected
    /// 配信には効いているが、保存できなかった。
    case notSaved
}

/// 場面の持ち主。画面と配信の両方が、ここの同じ値を見る。変えたらその場で保存する。
public final class SceneRepository: Sendable {
    private let store: any SceneStore
    private let lock = AsyncLock()
    private let source = StateSource(FileSceneStore.defaultScenes(name: "カメラだけ"))
    private let loaded = StateSource(false)

    public var collection: StateValue<SceneCollection> { source.state }
    public var value: SceneCollection { source.value }

    public init(store: any SceneStore) {
        self.store = store
    }

    public func load() async { await lock.withLock { await loadLocked() } }

    /// 決まりに合わない変更は捨てる。保存できなくても、配信には効かせる。
    @discardableResult
    public func update(_ change: @Sendable (SceneCollection) throws -> SceneCollection) async -> SceneUpdate {
        await lock.withLock {
            await loadLocked()
            let next: SceneCollection
            do {
                next = try change(source.value)
                try SceneCodec.validate(next)
            } catch {
                return .rejected
            }
            if next == source.value { return .done }
            source.send(next)
            do {
                try await store.save(next)
                return .done
            } catch {
                return .notSaved
            }
        }
    }

    private func loadLocked() async {
        if loaded.value { return }
        source.send(await store.load())
        loaded.send(true)
    }
}
