package app.livecaster.core.scene

import app.livecaster.core.LiveCasterJson
import app.livecaster.core.qr.QrCode
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** 保存した場面が読めない・形が壊れている。[Exception.message] に秘密（ウィジェットの URL）を入れない。 */
class SceneFormatException(message: String) : Exception(message)

/** 場面の保存と読み込み。壊れた場面を保存しない・読み込まないよう、両方で [validate] を通す。 */
object SceneCodec {
    const val VERSION = 1

    /** ウィジェットは1枚ごとに熱と電池を使うので、枚数に上限を置く（F-07）。 */
    const val MAX_WIDGETS = 3
    const val MAX_WIDGET_FPS = 15
    const val MAX_LAYERS = 50
    const val MAX_PLAYLIST_ITEMS = 20

    /** 映像に重ねるコメントの件数。これより多いと、ほかの絵が隠れて読めない。 */
    const val MAX_COMMENTS = 10

    /** 読み取れる粗さの QR に収まる長さ（UTF-8 のバイト数）。 */
    const val MAX_QR_BYTES = QrCode.MAX_BYTES
    const val MAX_STROKES = 200

    /** 絵1枚の点の合計。場面の保存がふくらみすぎないように。 */
    const val MAX_STROKE_POINTS = 20_000

    /** 「無し」（文字のふち・下地）も書く。省くと、読むときに既定の黒いふちへ戻ってしまう。iOS も同じ形で書く。 */
    private val json = Json(LiveCasterJson) { explicitNulls = true }

    private val LAYERS = ListSerializer(Layer.serializer())

    private val COLOR = Regex("#[0-9A-Fa-f]{8}")

    /** [url] で、ウィジェットの URL を別の字（保管の番号）に替えて書ける。URL は、それ自体が鍵になることがあるため。 */
    fun encode(collection: SceneCollection, url: (Scene, Layer.Widget) -> String = { _, widget -> widget.url }): String {
        validate(collection)
        return json.encodeToString(SceneCollection.serializer(), collection.copy(scenes = collection.scenes.map { it.withUrls(url) }))
    }

    /** 場面1枚の部品だけを書く。 */
    fun encodeLayers(scene: Scene, url: (Scene, Layer.Widget) -> String): String {
        validate(scene)
        return json.encodeToString(LAYERS, scene.withUrls(url).layers)
    }

    /** [scene] に、[encodeLayers] で書いた部品を入れて返す。[url] は、書いてある字から URL に戻す。 */
    fun decodeLayers(scene: Scene, layers: String, url: (String) -> String): Scene {
        val read = try {
            scene.copy(layers = LiveCasterJson.decodeFromString(LAYERS, layers))
        } catch (e: IllegalArgumentException) {
            throw SceneFormatException("部品の形が正しくない（${e.javaClass.simpleName}）")
        }
        return read.withUrls { _, widget -> url(widget.url) }.also(::validate)
    }

    private fun Scene.withUrls(url: (Scene, Layer.Widget) -> String) =
        copy(layers = layers.map { if (it is Layer.Widget) it.copy(url = url(this, it)) else it })

    /** @throws SceneFormatException 壊れている、または新しい版のアプリが保存したもの。呼ぶ側は元の保存を消さずに残す。 */
    fun decode(json: String, url: (String) -> String = { it }): SceneCollection {
        val collection = try {
            val version = LiveCasterJson.parseToJsonElement(json).jsonObject["version"]?.jsonPrimitive?.int
                ?: throw SceneFormatException("版が書かれていない")
            if (version > VERSION) throw SceneFormatException("新しい版（$version）で保存された場面")
            LiveCasterJson.decodeFromString(SceneCollection.serializer(), json).let { read ->
                read.copy(scenes = read.scenes.map { scene -> scene.withUrls { _, widget -> url(widget.url) } })
            }
        } catch (e: IllegalArgumentException) {
            // SerializationException もこの仲間。元の例外の文には JSON の一部（ウィジェットの URL）が入りうるので、引き継がない。
            throw SceneFormatException("場面の形が正しくない（${e.javaClass.simpleName}）")
        }
        validate(collection)
        return collection
    }

    fun validate(collection: SceneCollection) {
        check(collection.scenes.isNotEmpty()) { "場面が1つも無い" }
        check(collection.scenes.map { it.id }.isDistinct()) { "場面の ID が重なっている" }
        check(collection.scenes.any { it.id == collection.activeSceneId }) { "使う場面が見つからない" }
        collection.scenes.forEach(::validate)
        collection.opening?.let { opening ->
            check(collection.scenes.any { it.id == opening.sceneId }) { "オープニングの場面が見つからない" }
            check(opening.durationMs in 1_000..600_000) { "オープニングの長さは1秒〜10分" }
        }
    }

    fun validate(scene: Scene) {
        check(scene.id.isNotBlank()) { "場面の ID が空" }
        check(scene.layers.size <= MAX_LAYERS) { "置けるのは $MAX_LAYERS 個まで" }
        check(scene.layers.map { it.id }.isDistinct()) { "貼り付けの ID が重なっている" }
        check(scene.layers.count { it is Layer.Camera } <= 1) { "主のカメラは1つまで" }
        check(scene.layers.count { it is Layer.CameraPip } <= 1) { "小窓は1つまで" }
        check(scene.layers.count { it is Layer.Widget } <= MAX_WIDGETS) { "ウィジェットは $MAX_WIDGETS 枚まで" }
        check(scene.layers.count { it is Layer.Playlist } <= 1) { "動画は1つまで" }
        check(scene.layers.count { it is Layer.Comments } <= 1) { "コメントの表示は1つまで" }
        check(scene.layers.count { it is Layer.Captions } <= 1) { "字幕は1つまで" }
        check(scene.layers.count { it is Layer.Drawing } <= 1) { "お絵描きは1つまで" }
        check(scene.layers.filterIsInstance<Layer.Feed>().map { it.source.name }.isDistinct()) { "同じ外の映像は1つまで" }
        scene.layers.forEach(::validate)
    }

    private fun validate(layer: Layer) {
        check(layer.id.isNotBlank()) { "貼り付けの ID が空" }
        val f = layer.frame
        check(listOf(f.x, f.y, f.width, f.height, f.rotationDeg).all { it.isFinite() }) { "置き場所が数でない" }
        check(f.width > 0 && f.height > 0) { "大きさが 0 以下" }
        check(layer.opacity in 0f..1f) { "濃さは 0〜1" }
        when (layer) {
            is Layer.Camera -> Unit
            is Layer.CameraPip -> check(layer.cornerRadius in 0f..1f) { "角の丸みは 0〜1" }
            is Layer.Image -> validateAsset(layer.assetId)
            is Layer.Text -> validateStyle(layer.style)
            is Layer.Clock -> {
                check(layer.pattern.isNotBlank()) { "時計の書式が空" }
                validateStyle(layer.style)
            }
            is Layer.PinnedComment -> {
                validateHide(layer.hideAfterMs)
                validateStyle(layer.style)
            }
            is Layer.Alert -> {
                check(layer.durationMs in 1_000..60_000) { "通知の長さは1〜60秒" }
                check(layer.soundVolume in 0f..1f) { "音量は 0〜1" }
                layer.imageAssetId?.let(::validateAsset)
                layer.soundAssetId?.let(::validateAsset)
                validateStyle(layer.style)
            }
            is Layer.Widget -> {
                check(layer.url.startsWith("https://", ignoreCase = true)) { "ウィジェットの URL は https だけ" }
                check(layer.pageWidth in 1..1920 && layer.pageHeight in 1..1920) { "ウィジェットの大きさは 1920 まで" }
                check(layer.maxFps in 1..MAX_WIDGET_FPS) { "ウィジェットの更新は毎秒 $MAX_WIDGET_FPS 回まで" }
            }
            is Layer.Feed -> check(layer.cornerRadius in 0f..1f) { "角の丸みは 0〜1" }
            is Layer.Playlist -> {
                check(layer.assetIds.size in 1..MAX_PLAYLIST_ITEMS) { "並べられるのは1〜$MAX_PLAYLIST_ITEMS 個" }
                layer.assetIds.forEach(::validateAsset)
                check(layer.volume in 0f..1f) { "音量は 0〜1" }
                check(layer.stillMs in 1_000..600_000) { "画像を出す長さは1秒〜10分" }
            }
            is Layer.Qr -> {
                check(layer.content.isNotBlank()) { "QR の中身が空" }
                check(layer.content.toByteArray().size <= MAX_QR_BYTES) { "QR の中身が長すぎる" }
                check(listOf(layer.color, layer.backgroundColor).all(COLOR::matches)) { "色は #AARRGGBB" }
            }
            is Layer.Comments -> {
                check(layer.maxCount in 1..MAX_COMMENTS) { "重ねるコメントは $MAX_COMMENTS 件まで" }
                validateHide(layer.hideAfterMs)
                validateStyle(layer.style)
            }
            is Layer.Captions -> validateStyle(layer.style)
            is Layer.Drawing -> {
                check(layer.strokes.size <= MAX_STROKES) { "線は $MAX_STROKES 本まで" }
                check(layer.strokes.sumOf { it.points.size / 2 } <= MAX_STROKE_POINTS) { "線の点が多すぎる" }
                layer.strokes.forEach(::validate)
            }
        }
    }

    private fun validate(stroke: Stroke) {
        check(stroke.points.isNotEmpty() && stroke.points.size % 2 == 0) { "線の点は x・y の組" }
        check(stroke.points.all { it.isFinite() }) { "線の点が数でない" }
        check(stroke.width.isFinite() && stroke.width > 0f && stroke.width <= 0.2f) { "線の太さは 0〜0.2" }
        check(COLOR.matches(stroke.color)) { "色は #AARRGGBB" }
    }

    private fun validateHide(ms: Long?) {
        check(ms == null || ms in 1_000..600_000) { "消えるまでの長さは1秒〜10分" }
    }

    /** 素材の名前はファイル名としてそのまま使うので、置き場の外を指せないようにする。 */
    private fun validateAsset(id: String) {
        check(id.isNotBlank() && id.none { it == '/' || it == '\\' } && !id.startsWith(".")) { "素材の名前が正しくない" }
    }

    private fun validateStyle(style: TextStyle) {
        check(style.size.isFinite() && style.size > 0f && style.size <= 1f) { "文字の大きさは 0〜1" }
        check(listOfNotNull(style.color, style.outlineColor, style.backgroundColor).all(COLOR::matches)) { "色は #AARRGGBB" }
    }

    private fun List<String>.isDistinct() = toSet().size == size

    private inline fun check(ok: Boolean, message: () -> String) {
        if (!ok) throw SceneFormatException(message())
    }
}
