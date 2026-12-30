package app.livecaster.core

import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.ChatHubConfig
import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.metrics.LogRecord
import app.livecaster.core.metrics.MetricSample
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.FilterChoice
import app.livecaster.core.scene.Makeup
import app.livecaster.core.scene.SkinCare
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.Secret
import kotlinx.serialization.json.Json
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/** 型に書いた約束のうち、型そのものが守っているもの。 */
class ContractsTest {
    @Test
    fun 既定の画質は仕様どおり() {
        val config = QualityConfig()
        assertEquals(QualityTarget(Resolution.P1080, 30, 6_000), config.target)
        assertEquals(6_000, config.startBitrateKbps)
        assertEquals(60_000, config.recoveryStableMs)
        assertFailsWith<IllegalArgumentException> { QualityConfig(recoveryStableMs = 59_999) }
        assertFailsWith<IllegalArgumentException> { QualityConfig(startBitrateKbps = 6_001) }
    }

    @Test
    fun コメントの既定は仕様どおり() {
        assertEquals(2_000, ChatHubConfig().retainedEvents)
        assertFailsWith<IllegalArgumentException> { ChatHubConfig(displayIntervalMs = 249) }
    }

    @Test
    fun 連打のギフトと削除は_元のIDと別のものとして扱う() {
        val author = ChatAuthor("UC-test", "見本")
        val gift = ChatEvent.Gift("g", 0, author, name = "花", jewels = 1)
        assertNotEquals(gift.dedupeKey, gift.copy(comboCount = 2).dedupeKey)
        assertEquals(gift.dedupeKey, gift.copy(publishedAtMs = 9).dedupeKey)
        assertNotEquals(ChatEvent.Text("a", 0, author, "x").dedupeKey, ChatEvent.Deleted("a", 0).dedupeKey)
    }

    @Test
    fun 秘密は文字にしても出ない() {
        assertEquals("***", "${Secret("abcd-1234")}")
    }

    @Test
    fun 題の長さはYouTubeの決まり() {
        NewBroadcast("題".repeat(100), Privacy.UNLISTED, madeForKids = false)
        assertFailsWith<IllegalArgumentException> { NewBroadcast("題".repeat(101), Privacy.UNLISTED, madeForKids = false) }
        assertFailsWith<IllegalArgumentException> { NewBroadcast(" ", Privacy.UNLISTED, madeForKids = false) }
    }

    @Test
    fun 何もしない効果が見分けられる() {
        assertTrue(EffectSettings().isNeutral)
        assertFalse(EffectSettings(warmth = -0.1f).isNeutral)
        assertFailsWith<IllegalArgumentException> { EffectSettings(smoothing = 1.1f) }
        assertFalse(EffectSettings(filter = FilterChoice("film")).needsFace)
        assertTrue(EffectSettings(shape = FaceShape(chin = -0.1f)).needsFace)
        assertTrue(EffectSettings(makeup = Makeup("rose", amount = 0f)).isNeutral)
        assertFailsWith<IllegalArgumentException> { FaceShape(slim = -0.1f) }
        assertFailsWith<IllegalArgumentException> { SkinCare(tone = 1.1f) }
    }

    @Test
    fun 前の版で保存した補正をそのまま読める() {
        val json = Json { ignoreUnknownKeys = true }
        val old = json.decodeFromString(EffectSettings.serializer(), """{"smoothing":0.3,"warmth":0.2,"preset":"あたたかく"}""")
        assertEquals(EffectSettings(smoothing = 0.3f, warmth = 0.2f, preset = "あたたかく"), old)
        val all = old.copy(shape = FaceShape(slim = 0.6f), makeup = Makeup("rose", lip = 1.5f), filter = FilterChoice("film"), accessory = "cat")
        assertEquals(all, json.decodeFromString(EffectSettings.serializer(), json.encodeToString(EffectSettings.serializer(), all)))
    }

    @Test
    fun 音のフレームは単独で復号できる印が要る() {
        assertFailsWith<IllegalArgumentException> {
            EncodedFrame(EncodedFrame.Kind.AUDIO, byteArrayOf(1), 0, isKeyFrame = false)
        }
    }

    @Test
    fun 計測の1行は_取れない値を0と書かない() {
        val sample: LogRecord = MetricSample(
            atMs = 1_000,
            quality = QualityState(ThermalLevel.NORMAL, Resolution.P1080, 30, 6_000, 15, BeautyCap.FULL, PreviewMode.FULL),
            encodedFps = 30f,
            sentKbps = 6_100,
            queuedMs = 40,
            droppedByEncoder = 0,
            droppedByNetwork = 0,
            connected = true,
        )
        val line = LiveCasterJson.encodeToString(LogRecord.serializer(), sample)
        assertTrue(line.startsWith("""{"type":"sample","""))
        assertFalse("batteryC" in line)
        assertFalse('\n' in line)
        assertEquals(sample, LiveCasterJson.decodeFromString(LogRecord.serializer(), line))
    }
}
