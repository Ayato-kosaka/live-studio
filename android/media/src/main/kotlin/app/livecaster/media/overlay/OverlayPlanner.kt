package app.livecaster.media.overlay

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.TextStyle
import kotlin.math.roundToInt

/**
 * 絵に起こす中身。これが前と等しいあいだは、テクスチャを作り直さない（仕様2章）。
 * 動かしただけ・回しただけ・濃さを変えただけでは変わらないように、置き場所は入れない。
 */
internal sealed interface Artwork {
    data class Image(val assetId: String) : Artwork

    /** [width]・[height] は貼り付けの枠の大きさ（基準の画面での画素）。 */
    data class Text(
        val lines: Paragraphs,
        val style: TextStyle,
        val width: Int,
        val height: Int,
        val imageAssetId: String? = null,
    ) : Artwork
}

/** [heading] は投稿者の名前や額。無ければ本文だけ。 */
internal data class Paragraphs(val heading: String?, val body: String)

/**
 * 絵を作る大きさの基準。配信の解像度を熱で下げても作り直さずに済むよう、いつも 1080p で作って GPU で縮める。
 */
internal class DesignCanvas(landscape: Boolean) {
    val width = if (landscape) 1_920 else 1_080
    val height = if (landscape) 1_080 else 1_920
    val shortSide = 1_080
}

internal object OverlayPlanner {
    /** この貼り付けに要る絵。描かないものは null（空の文字・固定の無いとき・通知の無いとき）。 */
    fun artwork(layer: Layer, content: OverlayContent, clockText: (Layer.Clock) -> String, canvas: DesignCanvas): Artwork? {
        if (!layer.visible) return null
        return when (layer) {
            is Layer.Image -> Artwork.Image(layer.assetId)
            is Layer.Text -> text(Paragraphs(null, layer.text), layer.style, layer.frame, canvas)
            is Layer.Clock -> text(Paragraphs(null, clockText(layer)), layer.style, layer.frame, canvas)
            is Layer.PinnedComment -> content.pinnedComment?.let { event ->
                text(ChatWords.pinned(event, layer.showAuthor), layer.style, layer.frame, canvas)
            }
            is Layer.Alert -> content.alert?.takeIf { shows(layer, it) }?.let { event ->
                text(ChatWords.alert(event), layer.style, layer.frame, canvas, layer.imageAssetId)
            }
            is Layer.Captions -> content.caption?.let { text(Paragraphs(null, it), layer.style, layer.frame, canvas) }
            // 映像として別に描くもの。
            is Layer.Camera, is Layer.CameraPip, is Layer.Widget, is Layer.Feed -> null
            // 置き方だけ決まっていて、まだ描かないもの（F-22〜F-24・F-26）。画面にも足す口を出さない。
            is Layer.Playlist, is Layer.Qr, is Layer.Comments, is Layer.Drawing -> null
        }
    }

    /** この通知を、この貼り付けで知らせるか。 */
    fun shows(layer: Layer.Alert, event: ChatEvent.Support): Boolean = when (event) {
        is ChatEvent.SuperChat -> event.tier >= layer.minTier
        is ChatEvent.SuperSticker -> event.tier >= layer.minTier
        // ジュエルのギフトには段が無い。段で絞っていても知らせる（黙って落とすより、出す方が害が小さい）。
        is ChatEvent.Gift -> true
        is ChatEvent.NewMember,
        is ChatEvent.MemberMilestone,
        is ChatEvent.MembershipGift,
        -> layer.showMembers
        // 贈った側の通知で知らせている。受け取った人の数だけ鳴らさない。
        is ChatEvent.MembershipGiftReceived -> layer.showMembers && event.giftEventId == null
    }

    /** 場面の中の、通知を出す貼り付け。出さない通知なら null。 */
    fun alertLayer(scene: Scene?, event: ChatEvent.Support?): Layer.Alert? = event?.let {
        scene?.layers?.firstNotNullOfOrNull { layer -> (layer as? Layer.Alert)?.takeIf { it.visible && shows(it, event) } }
    }

    private fun text(
        lines: Paragraphs,
        style: TextStyle,
        frame: Frame,
        canvas: DesignCanvas,
        imageAssetId: String? = null,
    ): Artwork.Text? {
        if (lines.body.isBlank() && lines.heading.isNullOrBlank() && imageAssetId == null) return null
        return Artwork.Text(
            lines,
            style,
            (frame.width * canvas.width).roundToInt().coerceIn(1, MAX_SIDE),
            (frame.height * canvas.height).roundToInt().coerceIn(1, MAX_SIDE),
            imageAssetId,
        )
    }

    /** 指で大きく広げても、GPU の上限とメモリを超えない。 */
    private const val MAX_SIDE = 2_048
}

/** コメントと通知の、映像に載せる言葉。 */
internal object ChatWords {
    fun pinned(event: ChatEvent, showAuthor: Boolean): Paragraphs = when (event) {
        is ChatEvent.Text -> Paragraphs(event.author.displayName.takeIf { showAuthor }, event.text)
        is ChatEvent.SuperChat -> {
            val name = if (showAuthor) "${event.author.displayName}  " else ""
            Paragraphs(name + event.amount.display, event.text)
        }
        is ChatEvent.Support -> alert(event).let { if (showAuthor) it else Paragraphs(null, it.body) }
        is ChatEvent.Notice -> Paragraphs(null, event.text)
        is ChatEvent.Poll -> Paragraphs(event.question, event.options.joinToString("\n") { "・${it.text}" })
        // 消えた知らせは固定できない。何も出さない。
        is ChatEvent.Deleted, is ChatEvent.UserBanned -> Paragraphs(null, "")
    }

    fun alert(event: ChatEvent.Support): Paragraphs {
        val name = event.author.displayName
        return when (event) {
            is ChatEvent.SuperChat -> Paragraphs("$name さん  ${event.amount.display}", event.text)
            is ChatEvent.SuperSticker -> Paragraphs("$name さん  ${event.amount.display}", event.altText)
            is ChatEvent.NewMember -> Paragraphs(
                "$name さん",
                if (event.isUpgrade) "メンバーシップのレベルが上がりました" else "メンバーになりました",
            )
            is ChatEvent.MemberMilestone -> Paragraphs("$name さん  メンバー歴 ${event.months} か月", event.text)
            is ChatEvent.MembershipGift -> Paragraphs("$name さん", "メンバーシップを ${event.count} 件贈りました")
            is ChatEvent.MembershipGiftReceived -> Paragraphs("$name さん", "メンバーシップを受け取りました")
            is ChatEvent.Gift -> Paragraphs(
                "$name さん",
                if (event.comboCount > 1) "${event.name} × ${event.comboCount}" else event.name,
            )
        }
    }
}

/** 通知の出入り。同じ通知は、決めた長さだけ出して消す。 */
internal class AlertTimeline {
    data class Look(val opacity: Float, val scale: Float)

    private var key: String? = null
    private var startedAtMs = 0L

    /** 新しい通知なら true。音を鳴らすきっかけにする。 */
    fun update(event: ChatEvent.Support?, nowMs: Long): Boolean {
        val next = event?.dedupeKey
        if (next == key) return false
        key = next
        startedAtMs = nowMs
        return next != null
    }

    /** いまの見え方。出し終わっていれば null。 */
    fun look(durationMs: Long, nowMs: Long): Look? {
        if (key == null) return null
        val t = nowMs - startedAtMs
        if (t !in 0..<durationMs) return null
        val entering = (t.toFloat() / IN_MS).coerceAtMost(1f)
        val leaving = ((durationMs - t).toFloat() / OUT_MS).coerceAtMost(1f)
        // 出るときだけ少し小さい所から広げる。終わりは静かに消す。
        val eased = 1 - (1 - entering) * (1 - entering)
        return Look(opacity = minOf(eased, leaving), scale = 0.85f + 0.15f * eased)
    }

    private companion object {
        const val IN_MS = 300
        const val OUT_MS = 400
    }
}
