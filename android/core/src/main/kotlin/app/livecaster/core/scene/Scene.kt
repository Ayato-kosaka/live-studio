package app.livecaster.core.scene

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class Orientation { PORTRAIT, LANDSCAPE }

@Serializable
enum class CameraFacing { BACK, FRONT }

/** カメラの代わり・追加に映す、外から届く映像。 */
@Serializable
enum class FeedSource {
    /** 同じ回線の別の機器が RTMP で送ってくる映像（F-17）。 */
    EXTERNAL_CAMERA,

    /** この端末の画面（F-20）。 */
    SCREEN,
}

/** 文字の動き。NONE なら、変わったときだけ描き直す。 */
@Serializable
enum class TextMotion {
    NONE,

    /** 右から左へ流す。 */
    SCROLL,

    /** ゆっくり明るさを変える。 */
    PULSE,

    /** 上下に小さく揺らす。 */
    BOUNCE,
}

/**
 * 配信画面の中の置き場所。画面の幅・高さを 1 とする割合なので、解像度を落としても見た目は変わらない。
 * ([x], [y]) は左上。はみ出してよい。[rotationDeg] は中心を軸に時計回り。
 */
@Serializable
data class Frame(
    val x: Float,
    val y: Float,
    val width: Float,
    val height: Float,
    val rotationDeg: Float = 0f,
) {
    companion object {
        val FULL = Frame(0f, 0f, 1f, 1f)
    }
}

/** 文字の見た目。色は `#AARRGGBB`。 */
@Serializable
data class TextStyle(
    /** 画面の短辺に対する割合。0.05 なら 1080p で 54 画素。 */
    val size: Float = 0.05f,
    val color: String = "#FFFFFFFF",
    val bold: Boolean = true,
    val align: Align = Align.LEFT,
    /** 縁取り。null なら無し。 */
    val outlineColor: String? = "#FF000000",
    /** 下地。null なら無し。 */
    val backgroundColor: String? = null,
) {
    @Serializable
    enum class Align { LEFT, CENTER, RIGHT }
}

/**
 * 場面に置くもの1つ。重なり順は [Scene.layers] の並びで、後ろのものほど手前に描く。
 *
 * [id] は場面の中で1つだけ。[locked] は指の操作で動かさない印で、描き方には関係しない。
 */
@Serializable
sealed interface Layer {
    val id: String
    val frame: Frame
    val visible: Boolean
    val opacity: Float
    val locked: Boolean

    /** 主のカメラ。場面に1つまで。[frame] を満たすように切り抜く。 */
    @Serializable
    @SerialName("camera")
    data class Camera(
        override val id: String,
        override val frame: Frame = Frame.FULL,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = true,
        val facing: CameraFacing = CameraFacing.BACK,
        /** 左右を逆にして映す（鏡の見え方）。視聴者からは文字が裏返る。 */
        val mirrored: Boolean = false,
    ) : Layer

    /** 前後同時のときの小窓。主と反対側のカメラを映す。場面に1つまで。非対応の機種では描かない。 */
    @Serializable
    @SerialName("cameraPip")
    data class CameraPip(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        /** 角の丸み。0 で四角、1 で短辺の半分（丸）。 */
        val cornerRadius: Float = 0.15f,
        val mirrored: Boolean = false,
    ) : Layer

    /** 画像。縦横比を保って [frame] に収める。 */
    @Serializable
    @SerialName("image")
    data class Image(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        /** アプリの領域に取り込んだ画像の名前。端末の写真の場所は持たない（消える・読めなくなるため）。 */
        val assetId: String,
    ) : Layer

    @Serializable
    @SerialName("text")
    data class Text(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        val text: String,
        val style: TextStyle = TextStyle(),
        val motion: TextMotion = TextMotion.NONE,
    ) : Layer

    @Serializable
    @SerialName("clock")
    data class Clock(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        /** 日時の書式。両 OS で通る Unicode（UTS #35）の書き方。秒を入れなければ毎分だけ描き直す。 */
        val pattern: String = "HH:mm",
        /** 例 `Europe/Sofia`。null なら端末の時間帯（旅先で自動で変わる）。 */
        val timeZone: String? = null,
        val style: TextStyle = TextStyle(),
    ) : Layer

    /** 固定したコメント。中身は [OverlayContent.pinnedComment]。固定が無いあいだは描かない。 */
    @Serializable
    @SerialName("pinnedComment")
    data class PinnedComment(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        val showAuthor: Boolean = true,
        val style: TextStyle = TextStyle(backgroundColor = "#99000000"),
        /** 固定してからこの長さで消す。null なら、固定を外すまで出す。 */
        val hideAfterMs: Long? = null,
    ) : Layer

    /** 投げ銭・メンバー加入の通知。中身は [OverlayContent.alert]。通知が無いあいだは描かない。 */
    @Serializable
    @SerialName("alert")
    data class Alert(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        val durationMs: Long = 8_000,
        /** これより低い段の投げ銭は知らせない。0 なら全部。 */
        val minTier: Int = 0,
        val showMembers: Boolean = true,
        val imageAssetId: String? = null,
        val soundAssetId: String? = null,
        val soundVolume: Float = 0.8f,
        val style: TextStyle = TextStyle(align = TextStyle.Align.CENTER),
    ) : Layer

    /**
     * ブラウザのウィジェット（F-07）。変化のあったときだけ取り込む。
     *
     * [url] には投げ銭サービスの鍵が入っていることが多いので、**秘密として扱う**: ログ・計測の記録・要望の送信に入れない。
     * 知らないページを開くので、アプリの機能に触れる橋渡し（JavaScript interface）を付けない。
     */
    @Serializable
    @SerialName("widget")
    data class Widget(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        val url: String,
        /** ページから見た画面の大きさ（CSS の画素）。 */
        val pageWidth: Int = 800,
        val pageHeight: Int = 600,
        /** 更新頻度の上限。熱の制御がさらに下げる。 */
        val maxFps: Int = 15,
    ) : Layer {
        override fun toString(): String = "Widget(id=$id, frame=$frame, url=***)"
    }

    /** 外から届く映像（F-17・F-20）。同じ [source] は場面に1つまで。届いていないあいだは描かない。 */
    @Serializable
    @SerialName("feed")
    data class Feed(
        override val id: String,
        override val frame: Frame = Frame.FULL,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        val source: FeedSource,
        /** true なら [frame] を満たすように切り抜く。false なら縦横比を保って収める。 */
        val fill: Boolean = false,
        /** 角の丸み。0 で四角、1 で短辺の半分（丸）。 */
        val cornerRadius: Float = 0f,
    ) : Layer

    /**
     * 端末に取り込んだ動画・画像・曲を順に流す（F-22）。1本だけの動画も、これで1つ並べる。
     * 復号器を1つ使うので、場面に1つまで。
     */
    @Serializable
    @SerialName("playlist")
    data class Playlist(
        override val id: String,
        override val frame: Frame = Frame.FULL,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        /** 流す順。画像は [stillMs] だけ出す。曲のあいだは絵を出さない。 */
        val assetIds: List<String>,
        val loop: Boolean = true,
        val volume: Float = 0.8f,
        val stillMs: Long = 8_000,
    ) : Layer

    /** QR コード（F-24）。 */
    @Serializable
    @SerialName("qr")
    data class Qr(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        /** 読み取ると出る URL や文字。 */
        val content: String,
        val color: String = "#FF000000",
        val backgroundColor: String = "#FFFFFFFF",
    ) : Layer

    /** コメントを流れるまま配信に重ねる（F-26）。中身は [OverlayContent.comments]。場面に1つまで。 */
    @Serializable
    @SerialName("comments")
    data class Comments(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        /** 同時に出す件数。 */
        val maxCount: Int = 5,
        /** 届いてからこの長さで消す。null なら、新しいコメントに押し出されるまで出す。 */
        val hideAfterMs: Long? = null,
        val showAuthor: Boolean = true,
        val style: TextStyle = TextStyle(size = 0.035f, backgroundColor = "#99000000"),
    ) : Layer

    /** 話した言葉の字幕（F-21）。中身は [OverlayContent.caption]。場面に1つまで。話していないあいだは描かない。 */
    @Serializable
    @SerialName("captions")
    data class Captions(
        override val id: String,
        override val frame: Frame,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        override val locked: Boolean = false,
        val style: TextStyle = TextStyle(align = TextStyle.Align.CENTER, backgroundColor = "#99000000"),
    ) : Layer

    /** 指で描いた線（F-23）。場面に1つまで。 */
    @Serializable
    @SerialName("drawing")
    data class Drawing(
        override val id: String,
        override val frame: Frame = Frame.FULL,
        override val visible: Boolean = true,
        override val opacity: Float = 1f,
        /** 指の操作で絵ごと動かないよう、はじめから固定する。 */
        override val locked: Boolean = true,
        /** 描いた順。 */
        val strokes: List<Stroke> = emptyList(),
    ) : Layer
}

/** 線1本。 */
@Serializable
data class Stroke(
    /** 点の並び。x・y の順に交互で、[Layer.frame] の幅・高さを 1 とする割合。 */
    val points: List<Float>,
    val color: String = "#FFFFFFFF",
    /** 太さ。画面の短辺に対する割合。 */
    val width: Float = 0.01f,
)

/** 場面。縦と横は別の場面として持つ（置き場所の意味が変わるため）。 */
@Serializable
data class Scene(
    val id: String,
    val name: String,
    val orientation: Orientation = Orientation.PORTRAIT,
    /** 奥から手前の順。 */
    val layers: List<Layer> = listOf(Layer.Camera(id = "camera")),
)

/** 保存する単位。 */
@Serializable
data class SceneCollection(
    /** 保存の形の版。古いアプリが読めない変え方をするときだけ上げる。 */
    val version: Int = SceneCodec.VERSION,
    val activeSceneId: String,
    val scenes: List<Scene>,
    /** 配信の始めに流す場面。null なら、すぐ [activeSceneId] から始める。 */
    val opening: Opening? = null,
) {
    val active: Scene get() = scenes.first { it.id == activeSceneId }
}

/** オープニング（F-22）。始めてから [durationMs] だけ [sceneId] を映し、使っている場面に自動で移る。 */
@Serializable
data class Opening(val sceneId: String, val durationMs: Long = 30_000)
