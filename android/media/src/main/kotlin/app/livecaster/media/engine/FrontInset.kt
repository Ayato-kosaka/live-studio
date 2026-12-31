package app.livecaster.media.engine

import app.livecaster.core.control.OptionalLoad
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.allows
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.InsetMode
import app.livecaster.media.InsetState
import app.livecaster.media.PhotoReason
import app.livecaster.media.camera.Cadence
import app.livecaster.media.camera.CadenceMeter
import app.livecaster.media.camera.PairProfile
import app.livecaster.media.camera.PairRate
import app.livecaster.media.camera.PairStore
import app.livecaster.media.camera.opposite

/** 小窓に求めること。 */
internal data class InsetWish(
    /** 小窓に映すカメラ。主はその反対側。null なら小窓は無い。 */
    val pip: CameraFacing? = null,
    /** 主が1倍より広い絵か。広いカメラは、反対側のカメラと同時には使えない。 */
    val wide: Boolean = false,
    val thermal: ThermalLevel = ThermalLevel.NORMAL,
    /** 配信中か。初めての組み合わせを、配信中には試さない。 */
    val live: Boolean = false,
)

/** いま開くカメラと、頼むコマ数。 */
internal data class InsetPlan(
    val openMain: Boolean = true,
    val openPip: Boolean = false,
    /** 主を映したまま小窓を足す。false なら、両方を開いてから映し始める。 */
    val joins: Boolean = true,
    /** null なら画質のとおり。 */
    val mainFps: Int? = null,
    val pipFps: Int = SHOT_FPS,
    val state: InsetState = InsetState(),
) {
    val isPair get() = openMain && openPip

    companion object {
        const val SHOT_FPS = 30
    }
}

/**
 * 前後のカメラの小窓を、動く映像・写真のどちらで出すかを決める。時計とカメラの知らせだけで動き、カメラにも GPU にも触らない。
 *
 * **どの失敗でも、主の映像を先に守る。** 小窓は写真に落ちてもよい部品として扱う。
 *
 * - この端末で試したことが無ければ、準備の画面で実際に両方を開き、[RATES] を順に試して、そろった間隔で届く組を [store] に残す
 * - 同時に使えない端末では、主をいったん閉じて小窓のカメラで1枚撮り、主に戻す
 * - 広い絵・熱・切断のあいだは、最後のコマを写真として残す。都合が戻れば動く映像に戻す
 *
 * GL のスレッドだけから使う。呼んだあとに [plan] が変わっていたら、カメラを開き直す。
 */
internal class FrontInset(
    private val store: PairStore,
    /** OS が前後同時の組を宣言している。そのときは決まりどおり、両方を開いてから映し始める。 */
    private val declared: Boolean,
    /** このカメラの絵が、まだ手元に残っているか。 */
    private val hasPicture: (CameraFacing) -> Boolean,
) {
    private sealed interface Stage

    private data object Off : Stage

    private class Checking(val index: Int, val joins: Boolean, val sinceMs: Long) : Stage {
        /** 両方のカメラから絵が届いた時刻。 */
        var readyAtMs: Long? = null
        val main = CadenceMeter()
        val pip = CadenceMeter()
        val rate get() = RATES[index]
    }

    private class Moving(
        val profile: PairProfile,
        val sinceMs: Long,
        /** 主が映っているところに、小窓を足した。すぐ後に主が止まったら、小窓のせいとみなす。 */
        val joined: Boolean,
    ) : Stage {
        /** 最後に頼みを変えた時刻。変えた直後の途切れは、切断と取り違えない。 */
        var changedAtMs = sinceMs
    }

    private class Photo(val reason: PhotoReason, val retryAtMs: Long? = null) : Stage

    private class Shooting(val sinceMs: Long, val next: Photo) : Stage {
        var firstAtMs: Long? = null
    }

    /** 撮り終えて、主が戻るのを待っている。 */
    private class Returning(val shotAtMs: Long, val sinceMs: Long, val next: Photo) : Stage

    private var wish = InsetWish()
    private var stage: Stage = Off
    private val lastFrameMs = HashMap<CameraFacing, Long>()

    /** 確かめた候補のうち、そろってはいないが止まらなかったもの。 */
    private val passable = ArrayList<Pair<PairRate, Cadence>>()

    /** 確かめ終わる前に配信が始まったときの、その配信だけの組。 */
    private var provisional: PairProfile? = null

    /** 続けられなかったので、この配信のあいだは同時に開かない。 */
    private var demoted = false
    private var retried = false

    /** 同時に開けなかった。主だけなら映ると分かったら、そう残す（ほかのアプリに取られていただけの失敗と分けるため）。 */
    private var suspected = false

    /** 絵が1枚も無いときに、頼まれなくても撮った。置くたびに1回だけ。 */
    private var shotUnasked = false
    private var restartMain = false

    /** まだ端末の結果を残していないときに撮った、写真1枚の止まる時間。 */
    private var measuredShotMs: Int? = null
    private val shotMs get() = measuredShotMs ?: store.profile?.shotMs

    private val main get() = wish.pip?.opposite()
    private val profile get() = store.profile ?: provisional

    val plan: InsetPlan
        get() = when (val now = stage) {
            Off -> InsetPlan()
            is Checking -> pair(now.joins, now.rate, InsetMode.CHECKING)
            is Moving -> pair(now.profile.joins, now.profile.rate(checkNotNull(main)), InsetMode.MOVING)
            is Photo -> InsetPlan(state = photoState(InsetMode.PHOTO, now.reason))
            is Shooting -> InsetPlan(openMain = false, openPip = true, state = photoState(InsetMode.SHOOTING, now.next.reason))
            is Returning -> InsetPlan(state = photoState(InsetMode.SHOOTING, now.next.reason))
        }

    private fun pair(joins: Boolean, rate: PairRate, mode: InsetMode): InsetPlan {
        val pipFps = if (wish.thermal < ThermalLevel.WARM) rate.pip else minOf(rate.pip, WARM_PIP_FPS)
        return InsetPlan(
            openPip = true,
            joins = joins,
            mainFps = rate.main,
            pipFps = pipFps,
            state = InsetState(mode, shotMs = shotMs, mainFps = rate.main, pipFps = pipFps),
        )
    }

    private fun photoState(mode: InsetMode, reason: PhotoReason) =
        InsetState(mode, reason, photoAtMs = wish.pip?.takeIf(hasPicture)?.let(lastFrameMs::get), shotMs = shotMs)

    /** 主が止まったままなので開き直してほしい。1度だけ true を返す。 */
    fun takeRestartMain(): Boolean = restartMain.also { restartMain = false }

    fun update(next: InsetWish, nowMs: Long) {
        val before = wish
        if (next == before) return
        wish = next
        if (!next.live && (before.live || before.pip == null)) {
            // 配信が終わった・置き直した。前の配信での失敗を引きずらない。
            demoted = false
            retried = false
            provisional = null
        }
        stage = when {
            next.pip == null -> Off
            before.pip == null -> {
                shotUnasked = false
                aim(nowMs)
            }
            else -> revise(stage, before, nowMs)
        }
    }

    private fun revise(now: Stage, before: InsetWish, nowMs: Long): Stage {
        val reason = blocked()
        val swapped = wish.pip != before.pip
        return when (now) {
            Off -> aim(nowMs)
            is Checking -> when {
                reason != null -> photo(Photo(reason), nowMs)
                wish.live -> keepUnproven(now, nowMs)
                swapped -> aim(nowMs)
                else -> now
            }
            is Moving -> when {
                reason != null -> photo(Photo(reason), nowMs)
                // 両方が動いているので、入れ替えても開き直さない。確かめていない向きなら、映したまま確かめる。
                swapped && !wish.live && main !in now.profile.rates -> check(now.profile.joins, nowMs)
                else -> now.also { if (swapped || wish.thermal != before.thermal) it.changedAtMs = nowMs }
            }
            is Shooting, is Returning -> if (swapped || wish.thermal >= ThermalLevel.CRITICAL) aim(nowMs) else now
            is Photo -> when {
                reason != null -> photo(Photo(reason), nowMs)
                now.reason == PhotoReason.WIDE -> aim(nowMs, mainReopens = true)
                // 戻すと主が一度止まる端末では、勝手に戻さない。
                now.reason == PhotoReason.HEAT -> if (profile?.joins == false) Photo(PhotoReason.COOLED) else aim(nowMs)
                before.live && !wish.live -> aim(nowMs)
                swapped -> photo(now, nowMs)
                else -> now
            }
        }
    }

    /** 利用者が「撮り直す」「動画に戻す」を押した。 */
    fun refresh(nowMs: Long) {
        val now = stage as? Photo ?: return
        when {
            now.reason == PhotoReason.COOLED -> stage = aim(nowMs, mainReopens = true)
            wish.thermal < ThermalLevel.CRITICAL -> stage = Shooting(nowMs, Photo(now.reason, now.retryAtMs))
        }
    }

    /** 利用者が「確かめ直す」を押した。前の結果を捨てて、準備の画面で初めて置いたときと同じに試す。 */
    fun recheck(nowMs: Long) {
        if (wish.pip == null || wish.live) return
        measuredShotMs = shotMs
        store.profile = null
        provisional = null
        demoted = false
        retried = false
        stage = aim(nowMs)
    }

    fun onFrame(facing: CameraFacing, timestampNs: Long, skipped: Int, nowMs: Long) {
        lastFrameMs[facing] = nowMs
        val isMain = facing == main
        when (val now = stage) {
            is Checking -> {
                val ready = now.readyAtMs
                if (ready == null) {
                    if (CameraFacing.entries.all { (lastFrameMs[it] ?: -1) >= now.sinceMs }) now.readyAtMs = nowMs
                } else if (nowMs - ready >= SETTLE_MS) {
                    (if (isMain) now.main else now.pip).add(timestampNs, skipped)
                }
            }
            is Shooting -> if (!isMain && now.firstAtMs == null) now.firstAtMs = nowMs
            is Returning -> if (isMain) {
                measuredShotMs = (nowMs - now.shotAtMs).toInt()
                store.profile?.let { store.profile = it.copy(shotMs = shotMs) }
                stage = now.next
                settleSuspicion()
            }
            is Photo -> if (isMain) settleSuspicion()
            else -> Unit
        }
        tick(nowMs)
    }

    /** 小窓を閉じたら主が映った。同時には使えない端末と分かる。 */
    private fun settleSuspicion() {
        if (!suspected) return
        suspected = false
        store.profile = PairProfile(together = false, shotMs = shotMs)
    }

    /** 開けない・取り上げられた。 */
    fun onLost(facing: CameraFacing, nowMs: Long) {
        val isMain = facing == main
        when (val now = stage) {
            is Checking -> stage = nextWay(now, nowMs)
            is Moving -> when {
                !isMain -> pipLost(nowMs)
                now.joined && nowMs - now.sinceMs < JOIN_WINDOW_MS -> demote(mainStopped = true)
                // 電話やほかのアプリに、両方とも取り上げられた。主が戻っても、しばらくは主だけにする。
                else -> stage = Photo(PhotoReason.TROUBLE, nowMs + BOTH_LOST_WAIT_MS)
            }
            is Shooting -> if (!isMain) stage = Returning(now.sinceMs, nowMs, now.next)
            else -> Unit
        }
    }

    /** 小窓があるあいだ、[TICK_MS] ごとに呼ぶ。 */
    fun tick(nowMs: Long) {
        when (val now = stage) {
            is Checking -> {
                val ready = now.readyAtMs
                if (ready == null) {
                    if (nowMs - now.sinceMs >= OPEN_WAIT_MS) stage = nextWay(now, nowMs)
                } else if (nowMs - ready >= SETTLE_MS + MEASURE_MS) {
                    judge(now, nowMs)
                }
            }
            is Moving -> watch(now, nowMs)
            is Photo -> if (now.retryAtMs != null && nowMs >= now.retryAtMs && blocked() == null && isFlowing(main, nowMs)) stage = aim(nowMs)
            is Shooting -> {
                val first = now.firstAtMs
                val done = if (first == null) nowMs - now.sinceMs >= SHOT_WAIT_MS else nowMs - first >= EXPOSE_MS
                if (done) stage = Returning(now.sinceMs, nowMs, now.next)
            }
            // 主が戻らなくても、撮ったままで止まらない。主を開き直すのは、カメラの側が続ける。
            is Returning -> if (nowMs - now.sinceMs >= RETURN_WAIT_MS) stage = now.next
            Off -> Unit
        }
    }

    // --- 決める ---

    private fun blocked(): PhotoReason? = when {
        // 1倍に戻しても冷めても動かないので、広い絵や熱のせいにしない。
        demoted -> PhotoReason.TROUBLE
        profile?.together == false -> PhotoReason.DEVICE
        wish.wide -> PhotoReason.WIDE
        !wish.thermal.allows(OptionalLoad.SECOND_CAMERA) -> PhotoReason.HEAT
        else -> null
    }

    /** [mainReopens] は、主もこれから開き直すところか。 */
    private fun aim(nowMs: Long, mainReopens: Boolean = false): Stage {
        val known = profile
        val reason = blocked()
        return when {
            reason != null -> photo(Photo(reason), nowMs)
            known?.together == true ->
                if (!wish.live && main !in known.rates) {
                    check(known.joins, nowMs)
                } else {
                    Moving(known, nowMs, joined = known.joins && !mainReopens && isFlowing(main, nowMs))
                }
            wish.live -> photo(Photo(PhotoReason.UNPROVEN), nowMs)
            else -> check(joins = !declared, nowMs)
        }
    }

    /** 絵が1枚も無ければ、先に撮る。置いたのに何も出ないと、壊れたように見えるため。 */
    private fun photo(next: Photo, nowMs: Long): Stage {
        val pip = wish.pip ?: return Off
        if (hasPicture(pip) || shotUnasked || wish.thermal >= ThermalLevel.CRITICAL) return next
        shotUnasked = true
        return Shooting(nowMs, next)
    }

    // --- 確かめる ---

    private fun check(joins: Boolean, nowMs: Long): Checking {
        passable.clear()
        return Checking(index = 0, joins, nowMs)
    }

    private fun judge(now: Checking, nowMs: Long) {
        val mainCadence = now.main.result(now.rate.main)
        val pipCadence = now.pip.result(now.rate.pip)
        if (mainCadence != null && pipCadence != null && mainCadence.flows && pipCadence.flows) {
            if (mainCadence.keeps(now.rate.main)) return adopt(now, now.rate, nowMs)
            passable += now.rate to mainCadence
        }
        if (now.index < RATES.lastIndex) {
            stage = Checking(now.index + 1, now.joins, nowMs)
            return
        }
        // どれもそろわなければ、いちばんばらつきの少なかった組。
        val best = passable.minWithOrNull(compareBy({ it.second.uneven }, { -it.first.main }))
        if (best == null) stage = nextWay(now, nowMs) else adopt(now, best.first, nowMs)
    }

    private fun adopt(now: Checking, rate: PairRate, nowMs: Long) {
        val facing = main ?: return
        val old = store.profile?.takeIf { it.together } ?: PairProfile(together = true, shotMs = shotMs)
        val found = old.copy(joins = now.joins, rates = old.rates + (facing to rate))
        store.profile = found
        stage = Moving(found, nowMs, joined = false)
    }

    /** 映したまま足せなければ、両方を開いてからでもう一度。それもだめなら写真にする。 */
    private fun nextWay(now: Checking, nowMs: Long): Stage {
        // 反対の向きでは続いた端末。そのまま使ってみて、続かなければ見張りが写真に落とす。
        store.profile?.takeIf { it.together && it.rates.isNotEmpty() }?.let { return Moving(it, nowMs, joined = false) }
        if (now.joins) return check(joins = false, nowMs)
        suspected = true
        return photo(Photo(PhotoReason.DEVICE), nowMs)
    }

    /** 確かめの途中で配信が始まった。両方届いていたら、そのまま使う。結果は残さず、次の準備で確かめ直す。 */
    private fun keepUnproven(now: Checking, nowMs: Long): Stage {
        val facing = main
        if (now.readyAtMs == null || facing == null) return photo(Photo(PhotoReason.UNPROVEN), nowMs)
        val using = PairProfile(together = true, joins = now.joins, rates = mapOf(facing to now.rate))
        provisional = using
        return Moving(using, nowMs, joined = false)
    }

    // --- 見張る ---

    private fun isFlowing(facing: CameraFacing?, nowMs: Long) = lastFrameMs[facing]?.let { nowMs - it < FLOWING_MS } == true

    private fun watch(now: Moving, nowMs: Long) {
        val changing = nowMs - now.changedAtMs < CHANGE_GRACE_MS
        fun silentMs(facing: CameraFacing?) = nowMs - maxOf(lastFrameMs[facing] ?: 0, now.changedAtMs)
        when {
            now.joined && nowMs - now.sinceMs < JOIN_WINDOW_MS && silentMs(main) >= JOIN_STALL_MS -> {
                restartMain = true
                demote(mainStopped = true)
            }
            silentMs(main) >= CHANGE_GRACE_MS -> stage = Photo(PhotoReason.TROUBLE, nowMs + BOTH_LOST_WAIT_MS)
            silentMs(wish.pip) >= if (changing) CHANGE_GRACE_MS else PIP_STALL_MS -> pipLost(nowMs)
            nowMs - now.sinceMs >= STEADY_MS -> {
                retried = false
                store.profile?.takeIf { it.failures > 0 }?.let { store.profile = it.copy(failures = 0) }
            }
        }
    }

    /** 1回だけ開き直し、だめならこの配信のあいだは写真にする。 */
    private fun pipLost(nowMs: Long) {
        // 主は映り続けていたので、端末の失敗には数えない（電話やほかのアプリに取られただけのことがある）。
        if (retried) return demote(mainStopped = false)
        retried = true
        stage = Photo(PhotoReason.TROUBLE, nowMs + RETRY_MS)
    }

    /** 小窓をすぐ閉じて、この配信のあいだは試さない。ここで写真を撮りにいくと、止まったばかりの主をまた閉じるので、撮らない。 */
    private fun demote(mainStopped: Boolean) {
        demoted = true
        if (mainStopped) store.profile?.let {
            val failures = it.failures + 1
            store.profile = it.copy(failures = failures, together = it.together && failures < MAX_FAILURES)
        }
        stage = Photo(PhotoReason.TROUBLE)
    }

    companion object {
        /**
         * 試す順。Galaxy A56 では、コマ数を決めずに両方を開くと、どの大きさでも1台あたり毎秒21〜25コマで頭打ちになり、間隔もばらついた。
         * 「2台の合計に上限がある」なら、小窓を15に落とせば主は30のまま保てる。だめなら、ばらつく22より、そろった24か20にする。
         */
        val RATES = listOf(PairRate(30, 15), PairRate(24, 24), PairRate(20, 20))

        const val TICK_MS = 100L

        /** カメラが選べる固定のコマ数のうち、いちばん低いもの。 */
        private const val WARM_PIP_FPS = 15
        private const val OPEN_WAIT_MS = 4_000L

        /** コマ数を変えた直後の乱れを、測りに入れない。 */
        private const val SETTLE_MS = 700L
        private const val MEASURE_MS = 2_000L

        /** このあいだにコマが来ていれば、映っているとみなす。 */
        private const val FLOWING_MS = 500L
        private const val JOIN_WINDOW_MS = 5_000L

        /** 足した瞬間の短い引っかかりと取り違えない長さ。 */
        private const val JOIN_STALL_MS = 1_500L
        private const val PIP_STALL_MS = 1_000L
        private const val CHANGE_GRACE_MS = 3_000L
        private const val RETRY_MS = 5_000L
        private const val BOTH_LOST_WAIT_MS = 60_000L
        private const val STEADY_MS = 60_000L
        private const val MAX_FAILURES = 2

        /** 1枚も届かなければ、撮るのをあきらめて主に戻す。 */
        private const val SHOT_WAIT_MS = 2_000L

        /** 開いた直後は暗いので、明るさが落ち着くまで待ってから撮る。 */
        private const val EXPOSE_MS = 300L
        private const val RETURN_WAIT_MS = 5_000L
    }
}
