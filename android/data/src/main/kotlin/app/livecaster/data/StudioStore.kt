package app.livecaster.data

import android.content.Context
import app.livecaster.core.scene.FileSceneStore
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Opening
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.SceneFormatException
import app.livecaster.core.scene.SceneStore
import app.livecaster.core.scene.usedAssetIds
import app.livecaster.data.db.AssetRow
import app.livecaster.data.db.LocalDatabase
import app.livecaster.data.db.SceneRow
import app.livecaster.data.db.SlotRow
import app.livecaster.data.db.StateRow
import app.livecaster.data.db.StudioDao
import app.livecaster.store.SecretStore
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext

/** 取り込んだ素材1つの控え。中身はファイルで持つ。[kind] は `AssetKind` の名前。 */
data class StoredAsset(val id: String, val kind: String, val title: String, val bytes: Long, val addedAtMs: Long)

/**
 * 配信の画面の作り（`studio.db`）。場面・使っている場面・オープニング・素材の一覧と、素材の割り当てを持つ。
 *
 * - 場面は、保存のたびに同じ中身を `scenes.json` にも書く。データベースが開けない・壊れたときは、そこから戻す
 * - ウィジェットの URL は投げ銭サービスの鍵を含むことがあるので、どちらにも書かず、暗号化した [secrets] に置いて番号だけを書く
 */
class StudioStore(
    context: Context,
    directory: File,
    private val secrets: SecretStore,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val epochMs: () -> Long = System::currentTimeMillis,
) : SceneStore {
    private val database = LocalDatabase(File(directory, "studio.db"), io, { openStudio(context, it, io) })

    /** 前の版のアプリは、ここだけに保存していた。取り込みと、壊れたときの復旧は、同じ1つの道。 */
    private val copyFile = File(directory, "scenes.json")
    private val copy = FileSceneStore(copyFile, io = io, urlToWrite = ::sealed, urlToRead = ::unsealed)
    val problems: StateFlow<Set<StoreProblem>> get() = database.problems

    // ---- 場面

    override suspend fun load(): SceneCollection = withContext(io) {
        val saved = try {
            database.use { Saved(it.dao().scenes()) }?.collection
        } catch (_: SceneFormatException) {
            null
        }
        if (saved != null) {
            // 前に取り込んだあと、番号に替える前に落ちていたとき。
            if (hasPlainUrl()) writeCopy(saved)
            copy.cleanAsides()
            return@withContext saved
        }
        copy.load().also { restored ->
            try {
                save(restored)
            } catch (_: IOException) {
                // 次に保存するときに、もう一度書く。
            }
        }
    }

    private class Saved(val collection: SceneCollection?)

    private suspend fun StudioDao.scenes(): SceneCollection? {
        val state = state() ?: return null
        val scenes = sceneRows().map { row ->
            if (row.formatVersion > SceneCodec.VERSION) throw SceneFormatException("新しい版（${row.formatVersion}）で保存された場面")
            val orientation = Orientation.entries.firstOrNull { it.name == row.orientation } ?: throw SceneFormatException("向きが分からない")
            SceneCodec.decodeLayers(Scene(id = row.sceneId, name = row.name, orientation = orientation), row.layersJson, ::unsealed)
        }
        return SceneCollection(
            activeSceneId = state.activeSceneId,
            scenes = scenes,
            opening = state.openingSceneId?.let { Opening(it, state.openingDurationMs) },
        ).also(SceneCodec::validate)
    }

    /** @throws IOException 書けなかった。前の保存は残っている。 */
    override suspend fun save(collection: SceneCollection) = withContext(io) {
        SceneCodec.validate(collection)
        val urls = collection.widgets().mapNotNull { (scene, widget) -> widget.url.takeIf { it != LOCKED_URL }?.let { secretName(scene, widget) to it } }.toMap()
        // 鍵を先に置く。番号だけが残って、中身が無くなることのないように。置くものが無ければ、保管が使えない端末でも場面は残す。
        if (urls.isNotEmpty() && !secrets.change(urls)) throw IOException("ウィジェットの URL を保管できない")
        database.use { it.dao().put(collection) } ?: throw IOException("場面を保存できない")
        if (writeCopy(collection)) {
            val used = collection.widgets().mapTo(HashSet()) { (scene, widget) -> secretName(scene, widget) }
            val unused = secrets.names().filter { it.startsWith(SecretStore.WIDGET) && it !in used }
            if (unused.isNotEmpty()) secrets.change(unused.associateWith { null })
        }
    }

    private suspend fun writeCopy(collection: SceneCollection): Boolean = try {
        copy.save(collection)
        true
    } catch (_: IOException) {
        false
    }

    private suspend fun StudioDao.put(collection: SceneCollection) {
        val before = sceneRows().associateBy { it.sceneId }
        val now = epochMs()
        putScenes(
            collection.scenes.mapIndexedNotNull { i, scene ->
                val row = SceneRow(scene.id, scene.name, scene.orientation.name, i.toLong(), SceneCodec.encodeLayers(scene, ::sealed), SceneCodec.VERSION.toLong(), now)
                row.takeIf { it != before[scene.id]?.copy(updatedAtMs = now) }
            },
        )
        val opening = collection.opening
        put(StateRow(STATE_ID, collection.activeSceneId, opening?.sceneId, opening?.durationMs ?: StateRow(STATE_ID, "").openingDurationMs))
        // 使っている場面を指し直したあとでないと、消せない。
        (before.keys - collection.scenes.map { it.id }.toSet()).forEach { deleteScene(it) }
        link(collection.scenes)
    }

    private suspend fun StudioDao.link(scenes: List<Scene>) {
        for (scene in scenes) {
            unlink(scene.id)
            SceneCollection(activeSceneId = scene.id, scenes = listOf(scene)).usedAssetIds().forEach { link(scene.id, it) }
        }
    }

    // ---- ウィジェットの URL

    private fun SceneCollection.widgets() = scenes.flatMap { scene -> scene.layers.filterIsInstance<Layer.Widget>().map { scene to it } }

    private fun secretName(scene: Scene, widget: Layer.Widget) = "${SecretStore.WIDGET}${scene.id}:${widget.id}"

    private fun sealed(scene: Scene, widget: Layer.Widget) = SEALED + secretName(scene, widget)

    /** 解けないときも、置き場所と大きさは残す。URL だけを入れ直してもらう。 */
    private fun unsealed(written: String): String = if (written.startsWith(SEALED)) secrets.read(written.removePrefix(SEALED)) ?: LOCKED_URL else written

    private fun hasPlainUrl(): Boolean = try {
        copyFile.exists() && SceneCodec.decode(copyFile.readText(), { if (it.startsWith(SEALED)) LOCKED_URL else it }).widgets().any { (_, widget) -> widget.url != LOCKED_URL }
    } catch (_: IOException) {
        false
    } catch (_: SceneFormatException) {
        false
    }

    // ---- 素材

    /**
     * 一覧を、いま在るファイル [found] に合わせる。ファイルの無い行を消し、行の無いファイルを足す。起動のときに1回呼ぶ。
     * 読めなければ null。
     */
    suspend fun matchAssets(found: List<StoredAsset>): List<StoredAsset>? = database.use { db ->
        val dao = db.dao()
        val known = dao.assets()
        val ids = found.mapTo(HashSet()) { it.id }
        for (gone in known.filter { it.assetId !in ids }) dao.deleteEverywhere(gone.assetId)
        val added = found.filter { asset -> known.none { it.assetId == asset.id } }
        dao.addAssets(added.map { it.toRow() })
        // 場面を先に取り込んでいたら、まだ結んでいない。
        if (added.isNotEmpty()) {
            try {
                dao.scenes()?.let { dao.link(it.scenes) }
            } catch (_: SceneFormatException) {
                // 読めない場面は、次に保存したときに結ぶ。
            }
        }
        dao.assets().map { it.toAsset() }
    }

    /** 残せなければ false。 */
    suspend fun addAsset(asset: StoredAsset): Boolean = database.use { it.dao().addAssets(listOf(asset.toRow())) } != null

    /** 場面で使っていれば false で、残る。書けないだけなら true（ファイルが消えていれば、次に開いたときの [matchAssets] で消える）。 */
    suspend fun removeAsset(id: String): Boolean = database.use {
        if (it.dao().isUsed(id)) return@use false
        it.dao().clearSlotsOf(id)
        it.dao().deleteAsset(id)
        true
    } ?: true

    /** カメラを隠しているあいだの絵。選ぶところは設定のままで、使っている素材だと分かるように写しておく。 */
    suspend fun useStandbyImage(assetId: String?) {
        database.use { db ->
            db.dao().clearSlot(STANDBY)
            if (assetId != null && db.dao().assets().any { it.assetId == assetId }) db.dao().put(SlotRow(STANDBY, assetId = assetId))
        }
    }

    private suspend fun StudioDao.deleteEverywhere(assetId: String) {
        unlinkAsset(assetId)
        clearSlotsOf(assetId)
        deleteAsset(assetId)
    }

    private fun StoredAsset.toRow() = AssetRow(assetId = id, kind = kind, title = title, byteSize = bytes, addedAtMs = addedAtMs)

    private fun AssetRow.toAsset() = StoredAsset(assetId, kind, title, byteSize, addedAtMs)

    /** 試験で、アプリが落ちたことにする。 */
    internal suspend fun close() = database.close()

    companion object {
        /** 保管から読めなかったウィジェットの URL。どこにもつながらない名前（RFC 6761）なので、開いても何も起きない。 */
        const val LOCKED_URL = "https://locked.invalid/"
        private const val SEALED = "secret:"
        private const val STANDBY = "STANDBY"
        private const val STATE_ID = 1L
    }
}
