package app.livecaster.core.scene

import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

class SceneEditsTest {
    private val text = Layer.Text("t", Frame(0.1f, 0.2f, 0.4f, 0.2f), text = "見本")
    private val image = Layer.Image("i", Frame(0.5f, 0.5f, 0.2f, 0.2f), assetId = "a.png")
    private val scene = Scene("s", "場面").addLayer(text).addLayer(image)

    private fun Scene.order() = layers.map { it.id }

    @Test
    fun 足したものはいちばん手前_重なり順を変えられる() {
        assertEquals(listOf("camera", "t", "i"), scene.order())
        assertEquals(listOf("camera", "i", "t"), scene.bringForward("t").order())
        assertEquals(listOf("camera", "i", "t"), scene.sendBackward("i").order())
        assertEquals(listOf("i", "camera", "t"), scene.sendToBack("i").order())
        assertEquals(listOf("camera", "i", "t"), scene.bringToFront("t").order())
        assertEquals(scene.order(), scene.bringForward("i").order())
        assertEquals(scene.order(), scene.sendBackward("camera").order())
    }

    @Test
    fun 拡大しても中心が動かず_縦横比が変わらない() {
        val f = scene.scaleLayer("t", 2f).layer("t")!!.frame
        assertEquals(Frame(-0.1f, 0.1f, 0.8f, 0.4f), f.copy(x = -0.1f, y = 0.1f))
        assertEquals(0.3f, f.x + f.width / 2, 1e-5f)
        assertEquals(0.3f, f.y + f.height / 2, 1e-5f)
    }

    @Test
    fun どう動かしても_見失う大きさ_場所にならない() {
        repeat(300) { seed ->
            val r = Random(seed)
            var s = scene
            repeat(60) {
                val wild = listOf(0f, 0.001f, 0.5f, 1.01f, 3f, 1e9f, -2f, Float.NaN, Float.POSITIVE_INFINITY)
                s = when (r.nextInt(3)) {
                    0 -> s.moveLayer("t", wild.random(r), wild.random(r))
                    1 -> s.scaleLayer("t", wild.random(r))
                    else -> s.rotateLayer("t", wild.random(r) * 100)
                }
            }
            SceneCodec.validate(s)
            val f = s.layer("t")!!.frame
            assertTrue(f.width in 0.0199f..5.01f && f.height in 0.0099f..5.01f, "seed=$seed $f")
            assertTrue(f.x + f.width / 2 in -0.01f..1.01f && f.y + f.height / 2 in -0.01f..1.01f, "seed=$seed $f")
            assertTrue(f.rotationDeg >= 0f && f.rotationDeg < 360f, "seed=$seed $f")
        }
    }

    @Test
    fun 固定したものは指で動かず_設定からは変えられる() {
        val locked = scene.setLayerLocked("t", true)
        assertSame(locked, locked.moveLayer("t", 0.1f, 0f))
        assertSame(locked, locked.scaleLayer("t", 2f))
        assertSame(locked, locked.rotateLayer("t", 10f))
        val changed = locked.updateLayer("t") { (it as Layer.Text).copy(text = "新しい字") }
        assertEquals("新しい字", (changed.layer("t") as Layer.Text).text)
        assertEquals(false, locked.setLayerLocked("t", false).layer("t")!!.locked)
    }

    @Test
    fun 無いものを触っても_元のまま() {
        assertSame(scene, scene.moveLayer("x", 1f, 1f))
        assertSame(scene, scene.moveLayerTo("x", 0))
        assertSame(scene, scene.duplicateLayer("x", "y"))
        assertEquals(scene, scene.removeLayer("x"))
        assertEquals(scene, scene.setLayerVisible("x", false))
    }

    @Test
    fun 決まりを破る操作は断る() {
        assertFailsWith<SceneFormatException> { scene.addLayer(text) }
        assertFailsWith<SceneFormatException> { scene.addLayer(Layer.Camera("camera2")) }
        assertFailsWith<SceneFormatException> { scene.duplicateLayer("camera", "camera2") }
        assertFailsWith<SceneFormatException> { scene.updateLayer("t") { image } }
        val widgets = (1..SceneCodec.MAX_WIDGETS).fold(scene) { s, n ->
            s.addLayer(Layer.Widget("w$n", Frame.FULL, url = "https://x.invalid/"))
        }
        assertFailsWith<SceneFormatException> { widgets.duplicateLayer("w1", "w9") }
    }

    @Test
    fun 写しはすぐ手前に_少しずれて置かれる() {
        val s = scene.duplicateLayer("t", "t2")
        assertEquals(listOf("camera", "t", "t2", "i"), s.order())
        assertTrue(s.layer("t2")!!.frame != s.layer("t")!!.frame)
        assertEquals("見本", (s.layer("t2") as Layer.Text).text)
    }

    @Test
    fun 濃さと表示を変えられる() {
        assertEquals(1f, scene.setLayerOpacity("t", 7f).layer("t")!!.opacity)
        assertEquals(0.4f, scene.setLayerOpacity("t", 0.4f).layer("t")!!.opacity)
        assertEquals(1f, scene.setLayerOpacity("t", Float.NaN).layer("t")!!.opacity)
        assertEquals(false, scene.setLayerVisible("t", false).layer("t")!!.visible)
    }

    @Test
    fun 場面を切り替え_写し_並べ替え_消せる() {
        val one = SceneCollection(activeSceneId = "s", scenes = listOf(scene))
        val two = one.duplicateScene("s", "s2", "写し").switchTo("s2")
        assertEquals("写し", two.active.name)
        assertEquals(scene.layers, two.active.layers)
        assertEquals("s2", two.switchTo("無い").activeSceneId)
        assertEquals(listOf("s2", "s"), two.moveScene("s2", 0).scenes.map { it.id })
        assertEquals("s", two.removeScene("s2").activeSceneId)
        assertEquals("s2", two.removeScene("s").activeSceneId)
        assertSame(one, one.removeScene("s"))
        val withOpening = two.copy(opening = Opening("s2"))
        assertNull(withOpening.removeScene("s2").opening, "オープニングに使っていた場面を消したら、オープニングも外す")
        assertEquals("s2", withOpening.removeScene("s").opening?.sceneId)
        assertFailsWith<SceneFormatException> { two.duplicateScene("s", "s2", "重なる") }
        assertEquals("夜", two.updateScene("s") { it.copy(name = "夜") }.scenes[0].name)
        assertFailsWith<SceneFormatException> { two.updateScene("s") { it.copy(id = "z") } }
    }

    @Test
    fun 使っている素材が分かる() {
        val alert = Layer.Alert("a", Frame.FULL, imageAssetId = "pig.png", soundAssetId = "coin.ogg")
        val collection = SceneCollection(activeSceneId = "s", scenes = listOf(scene.addLayer(alert)))
        assertEquals(setOf("a.png", "pig.png", "coin.ogg"), collection.usedAssetIds())
        val videos = collection.scenes[0].addLayer(Layer.Playlist("v", assetIds = listOf("a.mp4", "b.mp4")))
        assertTrue(collection.copy(scenes = listOf(videos)).usedAssetIds().containsAll(listOf("a.mp4", "b.mp4")), "流す動画を、使っていない素材として消さない")
    }
}
