package app.livecaster.media.engine

import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.CameraFacing.BACK
import app.livecaster.core.scene.CameraFacing.FRONT
import app.livecaster.media.InsetMode
import app.livecaster.media.PhotoReason
import app.livecaster.media.camera.MemoryPairStore
import app.livecaster.media.camera.PairProfile
import app.livecaster.media.camera.PairRate
import app.livecaster.media.camera.opposite
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 仮の時計とカメラで、[FrontInset] の決めたとおりに開け閉めし、コマと失敗を返す。 */
private class Phone(
    val store: MemoryPairStore = MemoryPairStore(),
    declared: Boolean = false,
    /** 2台のとき、頼まれたコマ数の組に対して、1台ずつ何コマ出せるか。 */
    var pairLimit: (main: Int, pip: Int) -> Pair<Int, Int> = { main, pip -> main to pip },
) {
    private class Camera(val openedAt: Long, var nextAt: Double, var count: Int = 0)

    var nowMs = 100_000L
    val inset = FrontInset(store, declared) { it in pictures }
    private val pictures = HashSet<CameraFacing>()
    private val cameras = HashMap<CameraFacing, Camera>()
    val opened = HashMap<CameraFacing, Int>()

    /** 開こうとすると断られる向き。もう1台が開いているときだけ断るなら、[refusesSecond]。 */
    var broken = emptySet<CameraFacing>()
    var refusesSecond = false

    /** 開いているのにコマを出さない。 */
    var silent = emptySet<CameraFacing>()

    /** 小窓を足すと、主のコマが止まる。 */
    var pairStopsMain = false
    var wish = InsetWish()
        private set
    private var joins = true

    /** 主のコマが来なかった、いちばん長い間。 */
    var longestGapMs = 0L
    private var lastMainMs = 0L
    val restarts get() = restartCount
    private var restartCount = 0
    val plan get() = inset.plan
    val state get() = inset.plan.state
    private val main get() = wish.pip?.opposite() ?: BACK

    fun wish(next: InsetWish) {
        wish = next
        inset.update(next, nowMs)
        follow()
    }

    fun refresh() {
        inset.refresh(nowMs)
        follow()
    }

    fun recheck() {
        inset.recheck(nowMs)
        follow()
    }

    private fun follow() {
        val plan = inset.plan
        if (inset.takeRestartMain()) {
            restartCount++
            open(main)
        }
        val wanted = setOfNotNull(main.takeIf { plan.openMain }, wish.pip.takeIf { plan.openPip })
        cameras.keys.retainAll(wanted)
        if (plan.isPair && !plan.joins && joins) cameras.clear()
        joins = plan.joins
        for (facing in wanted) if (facing !in cameras) open(facing)
    }

    private fun open(facing: CameraFacing) {
        opened.merge(facing, 1, Int::plus)
        cameras[facing] = Camera(nowMs, nowMs + 600.0)
    }

    fun run(ms: Long) {
        val until = nowMs + ms
        while (nowMs < until) {
            nowMs++
            for (facing in CameraFacing.entries) step(facing)
            if (nowMs % FrontInset.TICK_MS == 0L && wish.pip != null) {
                inset.tick(nowMs)
                follow()
            }
            longestGapMs = maxOf(longestGapMs, nowMs - lastMainMs)
        }
    }

    private fun step(facing: CameraFacing) {
        val camera = cameras[facing] ?: return
        val isMain = facing == main
        if (nowMs == camera.openedAt + 50 && (facing in broken || (refusesSecond && !isMain && cameras.size > 1))) {
            cameras.remove(facing)
            lose(facing)
            return
        }
        if (nowMs < camera.nextAt || facing in silent || (pairStopsMain && isMain && cameras.size > 1)) return
        val plan = inset.plan
        val asked = if (isMain) plan.mainFps ?: 30 else plan.pipFps
        val limit = if (cameras.size > 1) pairLimit(plan.mainFps ?: 30, plan.pipFps).let { if (isMain) it.first else it.second } else asked
        val interval = 1_000.0 / minOf(asked, limit)
        // 頼まれた数を出せないカメラは、間隔もばらつく。
        val uneven = if (limit < asked) (if (camera.count++ % 2 == 0) 0.6 else 1.4) else 1.0
        camera.nextAt = maxOf(camera.nextAt, nowMs - 1.0) + interval * uneven
        pictures += facing
        if (isMain) lastMainMs = nowMs
        inset.onFrame(facing, nowMs * 1_000_000, 0, nowMs)
        follow()
    }

    fun lose(facing: CameraFacing) {
        inset.onLost(facing, nowMs)
        follow()
    }

    /** 主だけを映して、落ち着いたところから始める。 */
    fun settled() = apply {
        follow()
        run(2_000)
        longestGapMs = 0
    }
}

class FrontInsetTest {
    private val front = InsetWish(pip = FRONT)
    private val works = PairProfile(together = true, rates = mapOf(BACK to PairRate(30, 15), FRONT to PairRate(30, 15)))
    private val alternates = PairProfile(together = false, shotMs = 1_400)

    private fun working() = Phone(MemoryPairStore(works))

    // --- 確かめて選ぶ ---

    @Test
    fun 合計のコマ数に上限があれば小窓を15にして主を30に保つ() {
        // Galaxy A56 の実測は、1台あたり22から23コマ。合計45が上限なら 30+15 が通る。
        val phone = Phone(pairLimit = { main, pip -> if (main + pip <= 45) main to pip else 22 to 22 }).settled()
        phone.wish(front)
        assertEquals(InsetMode.CHECKING, phone.state.mode)
        phone.run(4_000)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertEquals(PairRate(30, 15), phone.store.profile?.rate(BACK))
        assertEquals(30 to 15, phone.plan.mainFps to phone.plan.pipFps)
        // 後ろは開き直さず、途切れない。
        assertEquals(1, phone.opened[BACK])
        assertTrue(phone.longestGapMs < 100, "${phone.longestGapMs}")
    }

    @Test
    fun 台ごとに上限があれば間隔のそろう20に落とす() {
        val phone = Phone(pairLimit = { _, _ -> 22 to 22 }).settled()
        phone.wish(front)
        phone.run(12_000)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertEquals(PairRate(20, 20), phone.store.profile?.rate(BACK))
        assertEquals(1, phone.opened[BACK])
        assertEquals(1, phone.opened[FRONT])
    }

    @Test
    fun どれもそろわなければばらつきの少ない組で動く映像を出す() {
        val phone = Phone(pairLimit = { _, _ -> 16 to 16 }).settled()
        phone.wish(front)
        phone.run(12_000)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertEquals(true, phone.store.profile?.together)
    }

    @Test
    fun 映したまま足せなければ両方を開いてから試しそれもだめなら写真にする() {
        val phone = Phone().settled()
        phone.refusesSecond = true
        phone.wish(front)
        phone.run(400)
        assertFalse(phone.plan.joins && phone.plan.isPair)
        phone.run(6_000)
        assertEquals(InsetMode.PHOTO, phone.state.mode)
        assertEquals(PhotoReason.DEVICE, phone.state.reason)
        // 絵が1枚も無いままにしない。
        assertTrue(phone.state.photoAtMs != null && phone.state.shotMs != null)
        assertEquals(false, phone.store.profile?.together)
    }

    @Test
    fun 主も映らないあいだは使えない端末と決めつけない() {
        val phone = Phone().settled()
        phone.broken = setOf(BACK, FRONT)
        phone.wish(front)
        phone.run(20_000)
        assertNull(phone.store.profile)
    }

    @Test
    fun 宣言のある端末は両方を開いてから映し始める() {
        val phone = Phone(declared = true).settled()
        phone.wish(front)
        assertFalse(phone.plan.joins)
        phone.run(5_000)
        assertEquals(false, phone.store.profile?.joins)
        assertEquals(InsetMode.MOVING, phone.state.mode)
    }

    @Test
    fun 記録があれば確かめずにすぐ動く映像を出す() {
        val phone = working().settled()
        phone.wish(front)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        phone.run(10_000)
        assertEquals(works, phone.store.profile)
    }

    @Test
    fun 配信中に初めて置いたら確かめずに写真を撮り終わってから確かめる() {
        val phone = Phone().settled()
        phone.wish(front.copy(live = true))
        assertEquals(InsetMode.SHOOTING, phone.state.mode)
        phone.run(5_000)
        // 使えない端末とは分けて伝える。
        assertEquals(PhotoReason.UNPROVEN, phone.state.reason)
        assertNull(phone.store.profile)
        phone.wish(front)
        assertEquals(InsetMode.CHECKING, phone.state.mode)
    }

    @Test
    fun 確かめの途中で配信を始めたら届いている組のまま続け結果は残さない() {
        val phone = Phone().settled()
        phone.wish(front)
        phone.run(1_000)
        phone.wish(front.copy(live = true))
        assertEquals(InsetMode.MOVING, phone.state.mode)
        phone.run(10_000)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertNull(phone.store.profile)
        assertEquals(1, phone.opened[BACK])
    }

    @Test
    fun まだ届いていないうちに配信を始めたら写真にする() {
        val phone = Phone().settled()
        phone.wish(front)
        phone.run(200)
        phone.wish(front.copy(live = true))
        phone.run(5_000)
        assertEquals(InsetMode.PHOTO to PhotoReason.UNPROVEN, phone.state.mode to phone.state.reason)
    }

    // --- 入れ替え ---

    @Test
    fun 動く映像のまま入れ替えてもカメラを開き直さない() {
        val phone = working().settled()
        phone.wish(front.copy(live = true))
        phone.run(3_000)
        phone.longestGapMs = 0
        phone.wish(InsetWish(pip = BACK, live = true))
        phone.run(3_000)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertEquals(1 to 1, phone.opened[BACK] to phone.opened[FRONT])
        assertEquals(30 to 15, phone.plan.mainFps to phone.plan.pipFps)
        assertTrue(phone.longestGapMs < 100, "${phone.longestGapMs}")
    }

    @Test
    fun 準備で入れ替えたら反対の向きも映したまま確かめる() {
        val phone = Phone().settled()
        phone.wish(front)
        phone.run(4_000)
        phone.wish(InsetWish(pip = BACK))
        assertEquals(InsetMode.CHECKING, phone.state.mode)
        phone.run(4_000)
        assertEquals(setOf(BACK, FRONT), phone.store.profile?.rates?.keys)
        assertEquals(1 to 1, phone.opened[BACK] to phone.opened[FRONT])
    }

    @Test
    fun 写真のときに入れ替えると止まった主の絵が小窓になる() {
        val phone = Phone(MemoryPairStore(alternates)).settled()
        phone.wish(front.copy(live = true))
        phone.run(5_000)
        val before = phone.opened[FRONT]
        phone.wish(InsetWish(pip = BACK, live = true))
        assertEquals(InsetMode.PHOTO, phone.state.mode)
        phone.run(3_000)
        // 主を前に替えるために1回開くだけ。撮り直しには行かない。
        assertEquals(before!! + 1, phone.opened[FRONT])
        assertEquals(1 + 1, phone.opened[BACK])
    }

    // --- 撮って戻す ---

    @Test
    fun 撮り直すと必ず主に戻り止まった時間を覚える() {
        val phone = Phone(MemoryPairStore(alternates)).settled()
        phone.wish(front.copy(live = true))
        phone.run(5_000)
        val first = phone.state.photoAtMs!!
        phone.refresh()
        assertEquals(InsetMode.SHOOTING, phone.state.mode)
        assertFalse(phone.plan.openMain)
        phone.run(5_000)
        assertEquals(InsetMode.PHOTO, phone.state.mode)
        assertTrue(phone.plan.openMain && !phone.plan.openPip)
        assertTrue(phone.state.photoAtMs!! > first)
        // 仮のカメラは開いて0.6秒でコマを出す。前と後ろの2回と、明るさを待つ0.3秒。
        assertTrue(phone.state.shotMs!! in 1_400..1_800, "${phone.state.shotMs}")
        assertTrue(phone.longestGapMs in 1_400..1_800, "${phone.longestGapMs}")
    }

    @Test
    fun 前のカメラが開けなくても来なくても主に戻る() {
        for (fault in listOf<Phone.() -> Unit>({ broken = setOf(FRONT) }, { silent = setOf(FRONT) })) {
            val phone = Phone(MemoryPairStore(alternates)).settled()
            phone.fault()
            phone.wish(front.copy(live = true))
            phone.run(6_000)
            assertEquals(InsetMode.PHOTO, phone.state.mode)
            assertNull(phone.state.photoAtMs)
            assertTrue(phone.plan.openMain)
            assertTrue(phone.longestGapMs < 3_000, "${phone.longestGapMs}")
            // 自分からは撮りに行き続けない。
            val tries = phone.opened[FRONT]
            phone.run(60_000)
            assertEquals(tries, phone.opened[FRONT])
        }
    }

    // --- 途中で落ちる ---

    @Test
    fun 小窓が途切れたら写真で待ち5秒後に1回だけ開き直す() {
        val phone = working().settled()
        phone.wish(front.copy(live = true))
        phone.run(10_000)
        phone.silent = setOf(FRONT)
        phone.run(1_300)
        assertEquals(PhotoReason.TROUBLE, phone.state.reason)
        assertTrue(phone.state.photoAtMs != null)
        phone.silent = emptySet()
        phone.run(5_500)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        phone.run(5_000)
        phone.lose(FRONT)
        phone.run(120_000)
        assertEquals(PhotoReason.TROUBLE, phone.state.reason)
        assertEquals(2, phone.opened[FRONT])
        assertEquals(1, phone.opened[BACK])
        assertTrue(phone.longestGapMs < 100, "${phone.longestGapMs}")
        // 配信が終われば、また試す。
        phone.wish(front)
        assertEquals(InsetMode.MOVING, phone.state.mode)
    }

    @Test
    fun 小窓だけが何度途切れても写真の端末にはしない() {
        val phone = working().settled()
        repeat(3) {
            phone.wish(front.copy(live = true))
            phone.run(10_000)
            phone.lose(FRONT)
            phone.run(10_000)
            phone.lose(FRONT)
            phone.run(10_000)
            assertEquals(PhotoReason.TROUBLE, phone.state.reason)
            phone.wish(front)
            assertEquals(InsetMode.MOVING, phone.state.mode)
            phone.run(2_000)
        }
        assertEquals(works, phone.store.profile)
    }

    @Test
    fun 写真の端末と残っていても準備の画面から確かめ直せる() {
        val phone = Phone(MemoryPairStore(alternates)).settled()
        phone.wish(front.copy(live = true))
        phone.run(5_000)
        phone.recheck()
        // 配信中には試さない。
        assertEquals(InsetMode.PHOTO to PhotoReason.DEVICE, phone.state.mode to phone.state.reason)
        phone.wish(front)
        phone.run(3_000)
        assertEquals(PhotoReason.DEVICE, phone.state.reason)
        phone.recheck()
        assertEquals(InsetMode.CHECKING, phone.state.mode)
        phone.run(5_000)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertEquals(true, phone.store.profile?.together)
    }

    /** 1倍に戻しても冷めても動かない端末に、「戻すと動きます」と言わない。 */
    @Test
    fun 同時に使えない端末では広い絵や熱を理由にしない() {
        val phone = Phone(MemoryPairStore(alternates)).settled()
        val live = front.copy(live = true)
        phone.wish(live)
        phone.run(5_000)
        for (next in listOf(live.copy(wide = true), live, live.copy(thermal = ThermalLevel.HOT), live)) {
            phone.wish(next)
            assertEquals(InsetMode.PHOTO to PhotoReason.DEVICE, phone.state.mode to phone.state.reason)
        }
    }

    @Test
    fun 小窓を足して主が止まったらすぐ閉じて開き直し2回続けば写真の端末にする() {
        val phone = working().settled()
        phone.pairStopsMain = true
        phone.wish(front.copy(live = true))
        phone.run(3_000)
        assertEquals(InsetMode.PHOTO, phone.state.mode)
        assertEquals(1, phone.restarts)
        assertEquals(1, phone.store.profile?.failures)
        assertTrue(phone.longestGapMs < 2_500, "${phone.longestGapMs}")
        phone.wish(front)
        phone.run(3_000)
        assertEquals(false, phone.store.profile?.together)
        val tries = phone.opened[FRONT]
        phone.wish(front.copy(live = true))
        phone.run(120_000)
        assertEquals(tries, phone.opened[FRONT])
    }

    @Test
    fun 小窓を足した直後に主を取り上げられても同じに扱う() {
        val phone = working().settled()
        phone.wish(front.copy(live = true))
        phone.run(300)
        phone.lose(BACK)
        assertTrue(phone.plan.openMain && !phone.plan.openPip)
        assertEquals(1, phone.store.profile?.failures)
    }

    @Test
    fun 両方取り上げられたら主だけにし60秒たって映っていれば戻す() {
        val phone = working().settled()
        phone.wish(front.copy(live = true))
        phone.run(20_000)
        phone.lose(BACK)
        phone.lose(FRONT)
        assertFalse(phone.plan.openPip)
        phone.run(55_000)
        assertEquals(InsetMode.PHOTO, phone.state.mode)
        phone.run(6_000)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertEquals(0, phone.store.profile?.failures)
    }

    @Test
    fun 長く続いたら失敗の数を戻す() {
        val phone = Phone(MemoryPairStore(works.copy(failures = 1))).settled()
        phone.wish(front.copy(live = true))
        phone.run(61_000)
        assertEquals(0, phone.store.profile?.failures)
    }

    // --- 広い絵・熱 ---

    @Test
    fun 広い絵のあいだは最後のコマの写真にし1倍で動く映像に戻る() {
        val phone = working().settled()
        phone.wish(front.copy(live = true))
        phone.run(5_000)
        phone.wish(front.copy(live = true, wide = true))
        assertEquals(PhotoReason.WIDE, phone.state.reason)
        assertTrue(phone.state.photoAtMs != null && !phone.plan.openPip)
        phone.run(3_000)
        phone.wish(front.copy(live = true))
        assertEquals(InsetMode.MOVING, phone.state.mode)
        phone.run(5_000)
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertEquals(0, phone.store.profile?.failures)
    }

    @Test
    fun 熱くなったら前のコマ数を下げ次に写真にし冷めたら戻す() {
        val phone = Phone(MemoryPairStore(works.copy(rates = mapOf(BACK to PairRate(24, 24))))).settled()
        val live = front.copy(live = true)
        phone.wish(live)
        phone.run(5_000)
        phone.wish(live.copy(thermal = ThermalLevel.WARM))
        assertEquals(24 to 15, phone.plan.mainFps to phone.plan.pipFps)
        phone.wish(live.copy(thermal = ThermalLevel.HOT))
        assertEquals(InsetMode.PHOTO to PhotoReason.HEAT, phone.state.mode to phone.state.reason)
        phone.run(5_000)
        phone.wish(live.copy(thermal = ThermalLevel.WARM))
        assertEquals(InsetMode.MOVING, phone.state.mode)
        assertEquals(1, phone.opened[BACK])
    }

    @Test
    fun 戻すと主が止まる端末では冷めても勝手に戻さない() {
        val phone = Phone(MemoryPairStore(works.copy(joins = false))).settled()
        val live = front.copy(live = true)
        phone.wish(live)
        phone.run(5_000)
        phone.wish(live.copy(thermal = ThermalLevel.HOT))
        phone.wish(live)
        assertEquals(PhotoReason.COOLED, phone.state.reason)
        phone.run(30_000)
        assertEquals(InsetMode.PHOTO, phone.state.mode)
        phone.refresh()
        assertEquals(InsetMode.MOVING, phone.state.mode)
    }

    @Test
    fun 熱すぎるあいだは撮らない() {
        val phone = Phone(MemoryPairStore(alternates)).settled()
        val hot = front.copy(live = true, thermal = ThermalLevel.CRITICAL)
        phone.wish(hot)
        assertEquals(InsetMode.PHOTO, phone.state.mode)
        phone.refresh()
        assertEquals(InsetMode.PHOTO, phone.state.mode)
        assertTrue(phone.plan.openMain)
    }

    @Test
    fun 小窓を外したら主だけになる() {
        val phone = working().settled()
        phone.wish(front)
        phone.run(3_000)
        phone.wish(InsetWish())
        assertEquals(InsetPlan(), phone.plan)
        assertNull(phone.plan.mainFps)
    }
}
