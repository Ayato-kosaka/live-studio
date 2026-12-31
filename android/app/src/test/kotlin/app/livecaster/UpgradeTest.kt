package app.livecaster

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.FilterChoice
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.testdata.TestData
import app.livecaster.core.youtube.Privacy
import app.livecaster.fake.FakeClock
import app.livecaster.store.AssetKind
import app.livecaster.store.BgmTrack
import app.livecaster.store.Destination
import app.livecaster.store.SecretKeySource
import app.livecaster.store.SecretStore
import java.io.File
import java.nio.file.Files
import javax.crypto.spec.SecretKeySpec
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith

/** 配った試用版が書いたファイル（`testdata/upgrade/`）に上書きしても、設定・場面・配信キー・記録が残ること。 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
class UpgradeTest {
    private fun TestScope.upgraded(version: String): TestApp {
        val directory = Files.createTempDirectory("upgrade").toFile()
        File(TestData.root, "upgrade/android-$version").copyRecursively(directory, overwrite = true)
        val app = TestApp(backgroundScope, StandardTestDispatcher(testScheduler), signIn = true, directory = directory, keys = KEY)
        app.graph.start()
        runCurrent()
        return app
    }

    @Test
    fun from010() = runTest {
        val app = upgraded("0.1.0")
        checkSettings(app)
        val effects = app.graph.settings.data.first().effects
        assertEquals(listOf(0.3f, 0.1f, 0.05f), listOf(effects.smoothing, effects.brightness, effects.saturation))
        assertEquals("natural", effects.preset)
        checkScenes(app)
        checkHistory(app)
    }

    @Test
    fun from020() = runTest {
        val app = upgraded("0.2.0")
        checkSettings(app)
        val settings = app.graph.settings.data.first()
        assertEquals("きょうの道のり", settings.setup.description)
        assertEquals(listOf(true, 3, 30), listOf(settings.hevc, settings.keyFrameIntervalSec, settings.delaySec))
        assertEquals(1.2f, settings.sound.mic)
        assertEquals(0.7f, settings.sound.alert)
        assertEquals(0.5f, settings.sound.feed(FeedSource.EXTERNAL_CAMERA))
        assertTrue(settings.sound.noiseReduction && settings.fillPreview && settings.externalCamera && !settings.screenAudio)
        val effects = settings.effects
        assertEquals(0.45f, effects.smoothing)
        assertEquals(listOf(0.65f, 0.5f), listOf(effects.shape.slim, effects.shape.eyeSize))
        assertEquals("sakura" to 0.6f, effects.makeup.look to effects.makeup.amount)
        assertEquals(FilterChoice("yozora", 0.7f), effects.filter)
        assertEquals("glasses", effects.accessory)

        val scenes = checkScenes(app)
        assertEquals("start" to 15_000L, scenes.opening?.let { it.sceneId to it.durationMs })
        val asset = app.graph.assets.assets.value.single()
        assertEquals("ロゴ.png", asset.title)
        assertEquals(asset.id, settings.standbyImageId)
        // 待機の絵と場面で使っている素材。
        assertTrue(File(app.directory, "assets/${asset.id}").isFile)

        assertEquals("samplecamera", app.data.secrets.read(SecretStore.CAMERA_KEY))
        assertFalse("samplecamera" in File(app.directory, "settings.json").readText(), "合言葉を平文で残さない")
        checkHistory(app)
        val insights = assertNotNull(app.graph.history.recaps.value.single().insights)
        assertEquals(listOf(10L, 31L), insights.viewers.map { it.value })
        assertEquals(9L, insights.likes)
    }

    private suspend fun checkSettings(app: TestApp) {
        val settings = app.graph.settings.data.first()
        assertEquals(Destination.STREAM_KEY, settings.destination)
        assertEquals("朝の散歩", settings.title)
        assertEquals(Privacy.PUBLIC, settings.privacy)
        assertEquals(false, settings.madeForKids)
        assertEquals(Orientation.LANDSCAPE, settings.orientation)
        assertEquals(QualityTarget(Resolution.P720, 30, 4_000), settings.quality)
        assertFalse(settings.stabilization || settings.muteDuringCalls || settings.showComments)
        assertTrue(settings.autoRecord)
        assertEquals(listOf(30, 3), listOf(settings.recordSplitMinutes, settings.dimAfterMinutes))
        assertEquals(1.25f, settings.commentScale)
        assertEquals(setOf("notice-1"), settings.readNotices)
        assertEquals(listOf(BgmTrack("content://media/external/audio/media/42", "散歩の曲.mp3")), settings.bgm.tracks)
        assertEquals(0.45f, settings.bgm.volume)
        assertFalse(settings.bgm.loop || settings.bgm.duckWhileSpeaking)
        assertEquals(0, settings.consentVersion, "同意は、まだ聞いていない")
        assertTrue(app.graph.keys.hasKey.value)
        assertEquals("samp-lest-ream-key0-0001", app.graph.keys.load()?.value)
    }

    private suspend fun checkScenes(app: TestApp): app.livecaster.core.scene.SceneCollection {
        val scenes = app.data.studio.load()
        assertEquals("walk", scenes.activeSceneId)
        assertEquals(listOf("さんぽ", "雑談"), scenes.scenes.take(2).map { it.name })
        assertEquals(listOf(Orientation.PORTRAIT, Orientation.LANDSCAPE), scenes.scenes.take(2).map { it.orientation })
        val layers = scenes.active.layers
        assertEquals(listOf("camera", "pip", "logo", "title", "clock", "pin", "alert", "widget"), layers.map { it.id }.filterNot { it in ADDED_IN_020 })
        assertEquals("きょうの散歩", layers.filterIsInstance<Layer.Text>().single().text)
        assertEquals(2, layers.filterIsInstance<Layer.Alert>().single().minTier)
        val image = layers.filterIsInstance<Layer.Image>().single().assetId
        assertNotNull(app.graph.assets.file(image), "場面の画像が残る")
        assertEquals(listOf(image to AssetKind.IMAGE), app.graph.assets.assets.value.map { it.id to it.kind })
        assertEquals(WIDGET, layers.filterIsInstance<Layer.Widget>().single().url)
        val token = "SAMPLE-TOKEN"
        val plain = app.directory.walk().filter { it.isFile && token in it.readBytes().toString(Charsets.ISO_8859_1) }.toList()
        assertEquals(emptyList(), plain, "URL を平文で残さない")
        // 保存し直しても、同じ場面に戻る。
        app.data.studio.save(scenes)
        assertEquals(scenes, app.data.studio.load())
        return scenes
    }

    private suspend fun checkHistory(app: TestApp) {
        val recap = app.graph.history.recaps.value.single()
        assertEquals("old-1", recap.summary.header.sessionId)
        assertEquals("きのうの散歩", recap.title)
        assertEquals("https://www.youtube.com/watch?v=AAAAAAAAAAA", recap.watchUrl)
        assertEquals(listOf(3_900L, 1_800_000L), listOf(recap.summary.averageKbps.toLong(), recap.summary.durationMs))
        assertContentEquals(listOf("live-1.mp4"), recap.recordings.map { File(it).name })
        val open = assertNotNull(app.graph.history.interrupted(), "途中の配信を続けられる")
        assertEquals(listOf("old-2", "BBBBBBBBBBB", "途中の散歩"), listOf(open.sessionId, open.broadcastId, open.title))
        for (name in listOf("recaps.json", "open-session.json")) assertFalse(File(app.directory, name).exists(), "$name は取り込んだら消す")
    }

    private companion object {
        const val WIDGET = "https://widget.example/box?token=SAMPLE-TOKEN"
        val ADDED_IN_020 = setOf("comments", "qr")

        /** 見本の配信キーを暗号にした、試験用の鍵。 */
        val KEY = SecretKeySpec(ByteArray(32) { 1 }, "AES").let { key -> SecretKeySource { key } }
    }
}
