package app.livecaster.core.scene

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class Orientation { PORTRAIT, LANDSCAPE }

@Serializable
enum class CameraFacing { BACK, FRONT }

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
}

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
) {
    val active: Scene get() = scenes.first { it.id == activeSceneId }
}
