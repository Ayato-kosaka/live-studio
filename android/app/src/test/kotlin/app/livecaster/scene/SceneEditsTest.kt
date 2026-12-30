package app.livecaster.scene

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.ui.NewLayers
import app.livecaster.ui.SceneDraft
import app.livecaster.ui.layerAt
import app.livecaster.ui.placed
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

class SceneEditsTest {
    private val camera = Layer.Camera(id = "camera", locked = true)
    private val text = Layer.Text(id = "text", frame = Frame(0.1f, 0.1f, 0.4f, 0.1f), text = "文字")
    private val scene = Scene("s", "縦", Orientation.PORTRAIT, layers = listOf(camera, text))

    @Test
    fun reorderingStopsAtTheEnds() {
        assertEquals(listOf("text", "camera"), scene.reordered("text", -1).layers.map { it.id })
        assertSame(scene, scene.reordered("text", 1))
        assertSame(scene, scene.reordered("missing", 1))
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
    fun zoomingKeepsTheCenterAndTheCenterStaysInside() {
        val zoomed = text.frame.transformed(0f, 0f, 2f, 0f)
        assertEquals(0.8f, zoomed.width, 1e-4f)
        assertEquals(text.frame.x + text.frame.width / 2, zoomed.x + zoomed.width / 2, 1e-4f)
        val away = text.frame.transformed(9f, -9f, 1f, 0f)
        assertEquals(1f, away.x + away.width / 2, 1e-4f)
        assertEquals(0f, away.y + away.height / 2, 1e-4f)
        assertTrue(text.frame.transformed(0f, 0f, 0f, 0f).height > 0.03f)
    }

    @Test
    fun rotationSnapsNearRightAngles() {
        assertEquals(90f, text.frame.copy(rotationDeg = 87f).snapped().rotationDeg)
        assertEquals(0f, text.frame.copy(rotationDeg = 358f).snapped().rotationDeg)
        assertEquals(45f, text.frame.copy(rotationDeg = 45f).snapped().rotationDeg)
    }

    @Test
    fun removingTheActiveSceneMovesToOneOfTheSameOrientation() {
        val other = scene.copy(id = "wide", orientation = Orientation.LANDSCAPE)
        val spare = scene.copy(id = "spare")
        val all = SceneCollection(activeSceneId = "s", scenes = listOf(scene, other, spare))
        assertEquals("spare", all.withoutScene("s").activeSceneId)
        val single = SceneCollection(activeSceneId = "s", scenes = listOf(scene))
        assertSame(single, single.withoutScene("s"))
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
        repeat(20) { draft.change("gesture") { s -> s.withLayer("text") { it.withFrame(it.frame.transformed(0.01f, 0f, 1f, 0f)) } } }
        draft.endGroup()
        draft.change("gesture") { s -> s.withLayer("text") { it.withFrame(it.frame.transformed(0.01f, 0f, 1f, 0f)) } }
        draft.undo()
        assertTrue(draft.canUndo)
        draft.undo()
        assertFalse(draft.isChanged)
        assertFalse(draft.canUndo)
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
        val covered = scene.plus(text.copy(id = "front"))
        assertEquals("front", layerAt(covered, 0.3f, 0.15f, aspect))
        assertEquals("text", layerAt(covered.withLayer("front") { it.withVisible(false) }, 0.3f, 0.15f, aspect))
        // 90度まわすと、触れる場所も回る。
        val turned = scene.withLayer("text") { it.withFrame(it.frame.copy(rotationDeg = 90f)) }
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
}
