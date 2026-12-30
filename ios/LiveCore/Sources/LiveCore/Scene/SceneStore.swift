/// 場面の置き場。途中で落ちても前の内容が残るように、別のファイルに書いてから置き換える。
/// 読めなかった保存は消さずに別名で残し、最初の場面から始める（利用者が作ったものなので、黙って捨てない）。
public protocol SceneStore: Sendable {
    /// まだ無ければ、カメラだけの場面を1つ返す。
    func load() async -> SceneCollection

    func save(_ collection: SceneCollection) async throws
}
