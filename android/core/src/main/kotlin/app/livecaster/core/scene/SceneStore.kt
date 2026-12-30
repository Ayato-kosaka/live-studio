package app.livecaster.core.scene

/**
 * 場面の置き場。途中で落ちても前の内容が残るように、別のファイルに書いてから置き換える。
 * 読めなかった保存は消さずに別名で残し、最初の場面から始める（利用者が作ったものなので、黙って捨てない）。
 */
interface SceneStore {
    /** まだ無ければ、カメラだけの場面を1つ返す。 */
    suspend fun load(): SceneCollection

    suspend fun save(collection: SceneCollection)
}
