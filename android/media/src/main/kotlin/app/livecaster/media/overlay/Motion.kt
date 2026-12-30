package app.livecaster.media.overlay

import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Reaction
import app.livecaster.core.scene.ReactionKind
import app.livecaster.core.scene.TextMotion
import app.livecaster.media.gl.ContentRect
import app.livecaster.media.gl.Geometry
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlin.random.Random

/**
 * 文字の動き（F-25）。絵は作り直さず、描く場所と濃さだけを時刻から決める。だから動かしても、増えるのは描く1回だけ。
 */
internal object TextMotions {
    /** 描き方の変わる分。 */
    class Look(val frame: Frame, val opacity: Float, val content: ContentRect, val textureMatrix: FloatArray)

    /**
     * [content] は、動いていないときの置き場所。[speed] は流す速さ（枠の幅を1とする、1秒あたり）。
     * @return いまは枠の外にいて、何も描かないなら null。
     */
    fun look(motion: TextMotion, frame: Frame, content: ContentRect, speed: Float, nowMs: Long): Look? = when (motion) {
        TextMotion.NONE -> Look(frame, 1f, content, Geometry.FLIP_Y)
        TextMotion.PULSE -> Look(frame, 0.65f + 0.35f * wave(nowMs, PULSE_MS), content, Geometry.FLIP_Y)
        TextMotion.BOUNCE -> Look(frame.copy(y = frame.y + BOUNCE * wave(nowMs, BOUNCE_MS)), 1f, content, Geometry.FLIP_Y)
        TextMotion.SCROLL -> scroll(frame, content, speed, nowMs)
    }

    /** 右の端から入り、左の端へ出きったら、また右から。 */
    private fun scroll(frame: Frame, content: ContentRect, speed: Float, nowMs: Long): Look? {
        val lap = 1 + content.width
        val x = 1 - (nowMs / 1_000.0 * speed).mod(lap.toDouble()).toFloat()
        val from = maxOf(0f, x)
        val to = minOf(1f, x + content.width)
        if (to <= from) return null
        // 枠からはみ出す分は、絵の側も同じだけ切って貼る。
        val part = (to - from) / content.width
        val skipped = (from - x) / content.width
        return Look(
            frame,
            1f,
            content.copy(x = from, width = to - from),
            Geometry.multiply(Geometry.FLIP_Y, Geometry.affine(part, 0f, skipped, 0f, 1f, 0f)),
        )
    }

    /** -1〜1 をゆっくり行き来する。 */
    private fun wave(nowMs: Long, periodMs: Long) = cos(2 * PI * (nowMs % periodMs) / periodMs).toFloat()

    private const val PULSE_MS = 2_400L
    private const val BOUNCE_MS = 1_600L

    /** 画面の高さに対する割合。 */
    private const val BOUNCE = 0.006f
}

/** 感情の効果（F-25）。1回押すと、絵文字がいくつも動いて数秒で消える。 */
internal class ReactionStage {
    /** 絵文字1つ。([x], [y]) は中心で、画面の幅・高さを1とする割合。[size] は短辺に対する割合。 */
    data class Particle(val x: Float, val y: Float, val size: Float, val rotationDeg: Float, val opacity: Float)

    private class Playing(val reaction: Reaction, val startedAtMs: Long)

    private var lastId: Long? = null
    private val playing = ArrayDeque<Playing>()

    /** 押された知らせ。続けて押されたら重ねるが、[MAX_AT_ONCE] を超えたら古いものから消す。 */
    fun update(reaction: Reaction?, allowed: Boolean, nowMs: Long) {
        if (!allowed) playing.clear()
        if (reaction == null || reaction.id == lastId) return
        lastId = reaction.id
        if (!allowed) return
        if (playing.size == MAX_AT_ONCE) playing.removeFirst()
        playing.addLast(Playing(reaction, nowMs))
    }

    /** いま描くもの。何も出ていなければ空で、費用はかからない。 */
    fun look(nowMs: Long): List<Pair<ReactionKind, List<Particle>>> {
        while (playing.firstOrNull()?.let { nowMs - it.startedAtMs >= DURATION_MS } == true) playing.removeFirst()
        return playing.map { it.reaction.kind to particles(it.reaction, (nowMs - it.startedAtMs).coerceAtLeast(0)) }
    }

    private fun particles(reaction: Reaction, elapsedMs: Long): List<Particle> {
        val random = Random(reaction.id)
        val path = pathOf(reaction.kind)
        if (path == Path.POP) return listOf(pop(elapsedMs))
        return List(COUNT) { i ->
            // 少しずつ遅れて出す。
            val delay = i * 60L
            val t = ((elapsedMs - delay).toFloat() / (DURATION_MS - COUNT * 60L))
            val at = random.nextFloat()
            val sway = random.nextFloat() * 2 - 1
            val size = 0.08f + 0.05f * random.nextFloat()
            if (t !in 0f..1f) return@List null
            val opacity = minOf(1f, t * 6, (1 - t) * 4)
            val swing = sin(t * 2 * PI + at * 6).toFloat() * 0.03f
            when (path) {
                Path.RISE -> Particle(0.1f + 0.8f * at + swing, 1.05f - t * (0.7f + 0.3f * random.nextFloat()), size, sway * 15, opacity)
                Path.FALL -> Particle(0.05f + 0.9f * at + swing, -0.05f + t * 1.05f, size, sway * 60 * t, opacity)
                Path.BURST -> {
                    // 中央から広がって、重さで落ちる。
                    val angle = 2 * PI * (i + at) / COUNT
                    val reach = 0.45f * (1 - (1 - t) * (1 - t))
                    Particle(
                        0.5f + (cos(angle) * reach).toFloat(),
                        0.5f + (sin(angle) * reach * 0.7f).toFloat() + 0.25f * t * t,
                        size,
                        sway * 90 * t,
                        opacity,
                    )
                }
                Path.POP -> error("1つだけのもの")
            }
        }.filterNotNull()
    }

    /** 真ん中に大きく1つ。飛び出して、少し揺れて、消える。 */
    private fun pop(elapsedMs: Long): Particle {
        val t = elapsedMs / 1_000f
        val grow = if (t < 0.25f) 0.3f + t / 0.25f * 0.85f else 1f + 0.15f * maxOf(0f, 1 - (t - 0.25f) / 0.15f)
        val left = (DURATION_MS - elapsedMs) / 400f
        return Particle(0.5f, 0.4f, 0.42f * grow, sin(t * 9) * 6 * maxOf(0f, 1 - t), minOf(1f, left).coerceAtLeast(0f))
    }

    private enum class Path { RISE, FALL, BURST, POP }

    private fun pathOf(kind: ReactionKind) = when (kind) {
        ReactionKind.LAUGH, ReactionKind.LOVE, ReactionKind.THANKS -> Path.RISE
        ReactionKind.SAD, ReactionKind.CHEER -> Path.FALL
        ReactionKind.CLAP, ReactionKind.ANGRY -> Path.BURST
        ReactionKind.SURPRISE -> Path.POP
    }

    companion object {
        const val DURATION_MS = 3_200L
        const val MAX_AT_ONCE = 3
        private const val COUNT = 14

        fun emoji(kind: ReactionKind): String = kind.emoji
    }
}

/** 効果の絵。操作の画面でも、同じものを見せる。 */
val ReactionKind.emoji: String
    get() = when (this) {
        ReactionKind.LAUGH -> "\uD83D\uDE02"
        ReactionKind.SURPRISE -> "\uD83D\uDE2E"
        ReactionKind.LOVE -> "\u2764\uFE0F"
        ReactionKind.SAD -> "\uD83D\uDE22"
        ReactionKind.ANGRY -> "\uD83D\uDCA2"
        ReactionKind.CLAP -> "\uD83D\uDC4F"
        ReactionKind.CHEER -> "\uD83C\uDF89"
        ReactionKind.THANKS -> "\uD83D\uDE4F"
    }
