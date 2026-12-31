package app.livecaster.data.db

import androidx.room3.Dao
import androidx.room3.Database
import androidx.room3.Insert
import androidx.room3.OnConflictStrategy
import androidx.room3.Query
import androidx.room3.RoomDatabase
import androidx.room3.Upsert

@Database(
    entities = [SceneRow::class, StateRow::class, AssetRow::class, SceneAssetRow::class, SlotRow::class, LookRow::class],
    version = StudioDatabase.VERSION,
)
internal abstract class StudioDatabase : RoomDatabase() {
    abstract fun dao(): StudioDao

    companion object {
        const val VERSION = 1
    }
}

/** 何をいつ書くかは [app.livecaster.data.StudioStore] が決める。 */
@Dao
internal interface StudioDao {
    @Query("SELECT * FROM scene ORDER BY position, scene_id")
    suspend fun sceneRows(): List<SceneRow>

    @Upsert
    suspend fun putScenes(rows: List<SceneRow>)

    @Query("DELETE FROM scene WHERE scene_id = :id")
    suspend fun deleteScene(id: String)

    @Query("SELECT * FROM studio_state WHERE id = 1")
    suspend fun state(): StateRow?

    @Upsert
    suspend fun put(state: StateRow)

    @Query("SELECT * FROM asset ORDER BY added_at_ms DESC, asset_id")
    suspend fun assets(): List<AssetRow>

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun addAssets(rows: List<AssetRow>)

    @Query("DELETE FROM asset WHERE asset_id = :id")
    suspend fun deleteAsset(id: String)

    /** 一覧に無い素材は結ばない（中身が失われた場面も、残して使えるように）。 */
    @Query("INSERT OR IGNORE INTO scene_asset (scene_id, asset_id) SELECT :sceneId, asset_id FROM asset WHERE asset_id = :assetId")
    suspend fun link(sceneId: String, assetId: String)

    @Query("DELETE FROM scene_asset WHERE scene_id = :sceneId")
    suspend fun unlink(sceneId: String)

    @Query("DELETE FROM scene_asset WHERE asset_id = :assetId")
    suspend fun unlinkAsset(assetId: String)

    @Query("SELECT EXISTS(SELECT 1 FROM scene_asset WHERE asset_id = :assetId)")
    suspend fun isUsed(assetId: String): Boolean

    @Query("SELECT * FROM scene_asset")
    suspend fun links(): List<SceneAssetRow>

    @Query("SELECT * FROM asset_slot ORDER BY slot, position")
    suspend fun slots(): List<SlotRow>

    @Upsert
    suspend fun put(slot: SlotRow)

    @Query("DELETE FROM asset_slot WHERE slot = :slot")
    suspend fun clearSlot(slot: String)

    @Query("DELETE FROM asset_slot WHERE asset_id = :assetId")
    suspend fun clearSlotsOf(assetId: String)
}
