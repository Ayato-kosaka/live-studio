package app.livecaster.live

import app.livecaster.core.control.DefaultQualityController
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalInput
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Makeup
import app.livecaster.core.scene.Scene
import app.livecaster.input.withCaptions
import app.livecaster.core.scene.Orientation
import app.livecaster.media.InsetMode
import app.livecaster.media.InsetState
import app.livecaster.media.PhotoReason
import app.livecaster.ui.heatText
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** 熱の知らせが、実際に落としたものと、利用者が使っているものだけを言うこと。 */
class HeatCutsTest {
    private val target = QualityTarget(Resolution.P1080, 30, 6_000)
    private val camera = Scene("a", "場面", Orientation.PORTRAIT, layers = listOf(Layer.Camera("camera")))
    private val all = EffectSettings(smoothing = 0.5f, shape = FaceShape(slim = 0.5f), makeup = Makeup("rose"), accessory = "glasses")

    /** 本物の自動制御に、[status] を [seconds] 秒続けて渡す。 */
    private fun quality(status: ThermalStatus, seconds: Int = 0, target: QualityTarget = this.target): QualityState {
        val control = DefaultQualityController(QualityConfig(target))
        for (s in 0..seconds step 10) control.accept(ThermalInput(s * 1_000L, status, null, 30f))
        return control.state
    }

    private fun text(quality: QualityState, effects: EffectSettings = EffectSettings(), scene: Scene = camera, inset: InsetState = InsetState(), target: QualityTarget = this.target) =
        LiveStatus(quality = quality, heat = heatCuts(quality, target, effects, scene, inset)).heatText()

    @Test
    fun 何も落としていなければ出さない() {
        for (status in listOf(ThermalStatus.NONE, ThermalStatus.LIGHT)) assertNull(text(quality(status, 300), all))
        // 60秒続くと、飾りとメイクだけを消す。使っていない人には何も起きていない。
        val warm = quality(ThermalStatus.MODERATE, 300)
        assertNull(text(warm))
        assertNull(text(warm, EffectSettings(smoothing = 0.5f, shape = FaceShape(slim = 0.5f))))
        assertNull(text(warm, all.copy(makeup = Makeup("rose", amount = 0f), accessory = null)))
        assertEquals("本体が温まってきたので、飾り・メイクを止めています。", text(warm, all))
    }

    @Test
    fun 使っているものだけを書く() {
        val hot = quality(ThermalStatus.SEVERE)
        assertEquals("本体が熱いので、24コマに下げています。", text(hot))
        assertEquals("本体が熱いので、24コマに下げています。", text(hot, EffectSettings(shape = FaceShape(slim = 0.5f), warmth = 0.3f)), "顔の形はまだ残る")
        assertEquals("本体が熱いので、24コマに下げ、飾り・メイク・肌の補正を止めています。", text(hot, all))
        assertEquals("本体が熱いので、24コマに下げています。", text(hot, all, camera.copy(layers = emptyList())), "カメラを隠している")
        val photo = InsetState(InsetMode.PHOTO, PhotoReason.HEAT)
        assertEquals("本体が熱いので、24コマに下げ、字幕を止め、小窓を写真にしています。", text(hot, scene = camera.withCaptions(true), inset = photo))
        assertEquals("本体が熱いので、24コマに下げています。", text(hot, inset = photo.copy(reason = PhotoReason.WIDE)), "写真なのは熱のせいではない")
        assertEquals("本体が熱いので、720p・24コマに下げています。", text(quality(ThermalStatus.SEVERE, 120)))
        assertEquals("本体が熱いので、480p・15コマに下げ、顔の補正を止めています。", text(quality(ThermalStatus.CRITICAL), all))
        assertEquals("本体が熱いので、480p・15コマに下げ、顔の形の補正を止めています。", text(quality(ThermalStatus.CRITICAL), EffectSettings(shape = FaceShape(slim = 0.5f))))
    }

    @Test
    fun もともと小さい画質なら下げたとは言わない() {
        val small = QualityTarget(Resolution.P480, 15, 1_000)
        assertNull(text(quality(ThermalStatus.CRITICAL, target = small), target = small))
    }

    @Test
    fun 回線で下がったコマ数を熱のせいにしない() {
        val control = DefaultQualityController(QualityConfig(target))
        control.accept(ThermalInput(0, ThermalStatus.LIGHT, null, 30f))
        for (s in 1..120) control.accept(NetworkInput(s * 1_000L, connected = true, queuedMs = 5_000, queuedBytes = 1_000_000, sentKbps = 100))
        assertEquals(15, control.state.fps)
        assertNull(text(control.state))
    }
}
