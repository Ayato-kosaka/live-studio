package app.livecaster.data.db

import androidx.room3.ColumnInfo
import androidx.room3.Entity
import androidx.room3.ForeignKey
import androidx.room3.Index

/*
 * studio.db の表。正本は `testdata/db/studio.sql`（iPhone と同じ表にするため）で、同じ表になることを試験で比べる。
 * 列の意味は `docs/data/database.md` 4章。種類の値は字のまま持ち、知らない字は読む側が飛ばす。
 */

/** 場面。[layersJson] に秘密（ウィジェットの URL）を入れない。 */
@Entity(
    tableName = "scene",
    primaryKeys = ["scene_id"],
)
internal data class SceneRow(
    @ColumnInfo(name = "scene_id") val sceneId: String,
    @ColumnInfo(name = "name") val name: String,
    @ColumnInfo(name = "orientation") val orientation: String,
    @ColumnInfo(name = "position") val position: Long,
    @ColumnInfo(name = "layers_json") val layersJson: String,
    @ColumnInfo(name = "format_version", defaultValue = "1") val formatVersion: Long = 1,
    @ColumnInfo(name = "updated_at_ms") val updatedAtMs: Long,
)

/** 使っている場面と、オープニング。つねに1行。 */
@Entity(
    tableName = "studio_state",
    primaryKeys = ["id"],
    foreignKeys = [
        ForeignKey(entity = SceneRow::class, parentColumns = ["scene_id"], childColumns = ["opening_scene_id"], onDelete = ForeignKey.SET_NULL),
        ForeignKey(entity = SceneRow::class, parentColumns = ["scene_id"], childColumns = ["active_scene_id"], onDelete = ForeignKey.RESTRICT),
    ],
    indices = [
        Index(value = ["opening_scene_id"], name = "index_studio_state_opening_scene_id"),
        Index(value = ["active_scene_id"], name = "index_studio_state_active_scene_id"),
    ],
)
internal data class StateRow(
    @ColumnInfo(name = "id") val id: Long,
    @ColumnInfo(name = "active_scene_id") val activeSceneId: String,
    @ColumnInfo(name = "opening_scene_id") val openingSceneId: String? = null,
    @ColumnInfo(name = "opening_duration_ms", defaultValue = "30000") val openingDurationMs: Long = 30000,
)

/** 取り込んだ素材。中身は `assets/` のファイル。 */
@Entity(
    tableName = "asset",
    primaryKeys = ["asset_id"],
    indices = [
        Index(value = ["kind", "added_at_ms"], name = "index_asset_kind_added_at_ms"),
    ],
)
internal data class AssetRow(
    @ColumnInfo(name = "asset_id") val assetId: String,
    @ColumnInfo(name = "kind") val kind: String,
    @ColumnInfo(name = "title", defaultValue = "") val title: String = "",
    @ColumnInfo(name = "origin", defaultValue = "USER") val origin: String = "USER",
    @ColumnInfo(name = "byte_size") val byteSize: Long,
    @ColumnInfo(name = "width") val width: Long? = null,
    @ColumnInfo(name = "height") val height: Long? = null,
    @ColumnInfo(name = "duration_ms") val durationMs: Long? = null,
    @ColumnInfo(name = "added_at_ms") val addedAtMs: Long,
)

/** 場面が使う素材。使っている素材を消せないようにする。 */
@Entity(
    tableName = "scene_asset",
    primaryKeys = ["scene_id", "asset_id"],
    foreignKeys = [
        ForeignKey(entity = AssetRow::class, parentColumns = ["asset_id"], childColumns = ["asset_id"], onDelete = ForeignKey.RESTRICT),
        ForeignKey(entity = SceneRow::class, parentColumns = ["scene_id"], childColumns = ["scene_id"], onDelete = ForeignKey.CASCADE),
    ],
    indices = [
        Index(value = ["asset_id"], name = "index_scene_asset_asset_id"),
    ],
)
internal data class SceneAssetRow(
    @ColumnInfo(name = "scene_id") val sceneId: String,
    @ColumnInfo(name = "asset_id") val assetId: String,
)

/** 場面の外で使う素材。 */
@Entity(
    tableName = "asset_slot",
    primaryKeys = ["slot", "position"],
    foreignKeys = [
        ForeignKey(entity = AssetRow::class, parentColumns = ["asset_id"], childColumns = ["asset_id"], onDelete = ForeignKey.RESTRICT),
    ],
    indices = [
        Index(value = ["asset_id"], name = "index_asset_slot_asset_id"),
    ],
)
internal data class SlotRow(
    @ColumnInfo(name = "slot") val slot: String,
    @ColumnInfo(name = "position", defaultValue = "0") val position: Long = 0,
    @ColumnInfo(name = "asset_id") val assetId: String,
)

/** 名前を付けて残した補正の組み合わせ。 */
@Entity(
    tableName = "look",
    primaryKeys = ["look_id"],
)
internal data class LookRow(
    @ColumnInfo(name = "look_id") val lookId: String,
    @ColumnInfo(name = "name") val name: String,
    @ColumnInfo(name = "position") val position: Long,
    @ColumnInfo(name = "effects_json") val effectsJson: String,
    @ColumnInfo(name = "format_version", defaultValue = "1") val formatVersion: Long = 1,
    @ColumnInfo(name = "updated_at_ms") val updatedAtMs: Long,
)
