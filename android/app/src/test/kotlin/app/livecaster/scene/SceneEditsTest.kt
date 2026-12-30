package app.livecaster.scene

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.addLayer
import app.livecaster.core.scene.moveLayer
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.core.scene.updateLayer
import app.livecaster.ui.NewLayers
import app.livecaster.ui.SceneDraft
import app.livecaster.ui.layerAt
import app.livecaster.ui.placed
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue
import org.junit.Test

class SceneEditsTest {
    private val camera = Layer.Camera(id = "camera", locked = true)
    private val text = Layer.Text(id = "text", frame = Frame(0.1f, 0.1f, 0.4f, 0.1f), text = "文字")
    private val scene = Scene("s", "縦", Orientation.PORTRAIT, layers = listOf(camera, text))

    @Test
    fun 決まりに合わない変え方は_落とさずに元のままにする() {
        val draft = SceneDraft().also { it.open(scene) }
        assertFalse(draft.change { it.updateLayer("text") { l -> (l as Layer.Text).copy(opacity = 2f) } })
        assertSame(scene, draft.scene)
        assertFalse(draft.canUndo)
    }

    @Test
    fun flippingKeepsEverythingElse() {
        val flipped = scene.flippedCamera()
        assertEquals(CameraFacing.FRONT, flipped.camera?.facing)
        assertEquals(scene, flipped.flippedCamera())
    }

    @Test
    fun addingThePipTwiceKeepsOne() {
        val once = scene.withPip(true)
        assertEquals(once, once.withPip(true))
        assertEquals(scene, once.withPip(false))
    }

    @Test
    fun rotationSnapsNearRightAngles() {
        assertEquals(90f, text.frame.copy(rotationDeg = 87f).snapped().rotationDeg)
        assertEquals(0f, text.frame.copy(rotationDeg = 358f).snapped().rotationDeg)
        assertEquals(45f, text.frame.copy(rotationDeg = 45f).snapped().rotationDeg)
    }

    @Test
    fun changingTheOrientationMakesASceneWhenThereIsNone() {
        val all = SceneCollection(activeSceneId = "s", scenes = listOf(scene)).activeFor(Orientation.LANDSCAPE)
        assertEquals(Orientation.LANDSCAPE, all.active.orientation)
        assertEquals("s", all.activeFor(Orientation.PORTRAIT).activeSceneId)
        assertEquals(2, all.activeFor(Orientation.PORTRAIT).activeFor(Orientation.LANDSCAPE).scenes.size)
    }

    @Test
    fun aGestureIsUndoneAtOnce() {
        val draft = SceneDraft().also { it.open(scene) }
        repeat(20) { draft.change("gesture") { s -> s.moveLayer("text", 0.01f, 0f) } }
        draft.endGroup()
        draft.change("gesture") { s -> s.moveLayer("text", 0.01f, 0f) }
        draft.undo()
        assertTrue(draft.canUndo)
        draft.undo()
        assertFalse(draft.isChanged)
        assertFalse(draft.canUndo)
    }

    @Test
    fun refusesMoreThanTheSceneCanHold() {
        val draft = SceneDraft().also { it.open(scene) }
        repeat(SceneCodec.MAX_WIDGETS) { assertTrue(draft.add(NewLayers.widget("https://example.com/$it", Orientation.PORTRAIT))) }
        val before = draft.scene
        assertFalse(draft.add(NewLayers.widget("https://example.com/x", Orientation.PORTRAIT)))
        assertSame(before, draft.scene)
    }

    @Test
    fun undoingAnAdditionClearsTheSelection() {
        val draft = SceneDraft().also { it.open(scene) }
        draft.add(NewLayers.clock(Orientation.PORTRAIT))
        assertTrue(draft.selected is Layer.Clock)
        draft.undo()
        assertNull(draft.selectedId)
    }

    @Test
    fun touchFindsTheFrontmostLayerAndIgnoresTheBackgroundCamera() {
        val aspect = 9f / 16f
        assertEquals("text", layerAt(scene, 0.3f, 0.15f, aspect))
        assertNull(layerAt(scene, 0.8f, 0.8f, aspect))
        val covered = scene.addLayer(text.copy(id = "front"))
        assertEquals("front", layerAt(covered, 0.3f, 0.15f, aspect))
        assertEquals("text", layerAt(covered.setLayerVisible("front", false), 0.3f, 0.15f, aspect))
        // 90度まわすと、触れる場所も回る。
        val turned = scene.updateLayer("text") { it.withFrame(it.frame.copy(rotationDeg = 90f)) }
        assertEquals("text", layerAt(turned, 0.3f, 0.15f + 0.1f, aspect))
        assertNull(layerAt(turned, 0.48f, 0.15f, aspect))
    }

    @Test
    fun placesStayInsideTheVideo() {
        for (x in 0..2) for (y in 0..2) {
            val placed = text.frame.placed(x, y)
            assertTrue(placed.x >= 0f && placed.y >= 0f && placed.x + placed.width <= 1f && placed.y + placed.height <= 1f)
        }
    }

    @Test
    fun removingAnAssetTakesItOutOfEveryScene() {
        val playlist = NewLayers.playlist(listOf("a.video", "b.audio"), Orientation.PORTRAIT)
        val image = NewLayers.image("a.png", 1f, Orientation.PORTRAIT)
        val all = SceneCollection(
            activeSceneId = "s",
            scenes = listOf(scene.addLayer(playlist), Scene("t", "別", layers = listOf(image, NewLayers.alert(Orientation.PORTRAIT).copy(imageAssetId = "a.png")))),
        )
        assertEquals(listOf("別"), all.scenesUsing("a.png"))
        assertEquals(listOf("縦"), all.scenesUsing("b.audio"))
        val without = all.withoutAsset("a.png").withoutAsset("a.video")
        assertEquals(listOf("b.audio"), (without.scenes[0].layers.last() as Layer.Playlist).assetIds)
        assertNull((without.scenes[1].layers.single() as Layer.Alert).imageAssetId)
        assertTrue(without.withoutAsset("b.audio").scenes[0].layers.none { it is Layer.Playlist }, "空の並びは残さない")
        assertTrue(all.scenesUsing("other").isEmpty())
    }
}
