package app.livecaster.live

import android.database.sqlite.SQLiteDatabase
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.OptionalLoad
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.control.allows
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.addLayer
import app.livecaster.core.youtube.Privacy
import app.livecaster.scene.pip
import app.livecaster.scene.withPip
import app.livecaster.scene.withScene
import app.livecaster.ui.NewLayers
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith

/** 小窓・補正・投げ銭が、記録（データベース）・遠隔の停止・熱の制御に通しでつながっていること。 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
class RecordedFeaturesTest {
    private val look = EffectSettings(smoothing = 0.5f)

    private suspend fun TestScope.live(remoteJson: String? = null): TestApp {
        val clock = object : Clock {
            override fun monotonicMs() = 1_000_000 + testScheduler.currentTime

            override fun epochMs() = 1_798_000_000_000 + testScheduler.currentTime
        }
        val app = TestApp(backgroundScope, StandardTestDispatcher(testScheduler), signIn = true, remoteJson, clock)
        app.graph.start()
        runCurrent()
        app.change { it.copy(effects = look) }
        app.graph.scenes.update { it.withScene(it.active.withPip(true).addLayer(NewLayers.alert(Orientation.PORTRAIT))) }
        app.graph.controller.openPreview()
        runCurrent()
        app.graph.controller.start(StartRequest.NewBroadcast("朝の散歩", Privacy.UNLISTED, madeForKids = false))
        runCurrent()
        return app
    }

    private fun TestApp.rows(sql: String): List<String?> =
        SQLiteDatabase.openDatabase(File(directory, "history.db").path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.rawQuery(sql, null).use { cursor -> List(cursor.count) { cursor.moveToPosition(it); cursor.getString(0) } }
        }

    @Test
    fun whatWasOnAndHowHotItGotIsInTheDatabase() = runTest {
        val app = live()
        advanceTimeBy(2_000)
        val amount = ChatAmount(500_000_000, "JPY", "￥500")
        app.parts.chat!!.receive(ChatEvent.SuperChat("1", app.clock.epochMs(), ChatAuthor("c1", "視聴者1"), amount, tier = 2))
        advanceTimeBy(60_000)
        app.device.state.value = app.device.state.value.copy(batteryC = 46f, thermal = ThermalStatus.CRITICAL)
        advanceTimeBy(60_000)
        val hot = assertNotNull(app.graph.controller.status.value.quality)
        assertEquals(ThermalLevel.CRITICAL, hot.thermalLevel)
        assertEquals(hot, app.parts.engine.quality, "映像の側が、補正と小窓を止める材料")
        assertEquals(BeautyCap.OFF, hot.beauty)
        assertFalse(hot.thermalLevel.allows(OptionalLoad.SECOND_CAMERA))
        app.graph.controller.end(completeBroadcast = true)
        runCurrent()

        val on = app.rows("SELECT detail FROM session_event WHERE kind = 'FEATURE_ON'")
        assertTrue(on.containsAll(listOf("BEAUTY", "DUAL_CAMERA")), "$on")
        assertTrue(app.rows("SELECT detail FROM session_event WHERE kind = 'QUALITY_CHANGED'").isNotEmpty())
        val levels = app.rows("SELECT thermal_level FROM session_minute ORDER BY minute_index")
        assertEquals("NORMAL" to "CRITICAL", levels.first() to levels.last())
        assertEquals(listOf<String?>("1"), app.rows("SELECT alerted FROM support_event"))
        assertEquals(listOf<String?>("500000000"), app.rows("SELECT SUM(amount_micros) FROM support_event"))
        // 熱で止めたことは、利用者が選んだものを変えない。
        assertEquals(look, app.graph.settings.data.first().effects)
        assertNotNull(app.graph.scenes.collection.value.active.pip)
    }

    @Test
    fun whatWasStoppedFromAfarIsNeitherShownNorRecorded() = runTest {
        val app = live("""{"version":1,"revision":"r1","disable":[{"feature":"BEAUTY"},{"feature":"DUAL_CAMERA"}]}""")
        // つまみを動かしている途中の見た目も、止めたままにする。
        app.graph.controller.showEffects(look)
        advanceTimeBy(2_000)
        assertEquals(EffectSettings(), app.parts.engine.effects)
        assertNull(assertNotNull(app.parts.engine.scene).pip)
        app.graph.controller.end(completeBroadcast = true)
        runCurrent()
        val on = app.rows("SELECT detail FROM session_event WHERE kind = 'FEATURE_ON'")
        assertTrue(on.none { it == "BEAUTY" || it == "DUAL_CAMERA" }, "$on")
        assertEquals(look, app.graph.settings.data.first().effects)
        assertNotNull(app.graph.scenes.collection.value.active.pip)
    }
}
