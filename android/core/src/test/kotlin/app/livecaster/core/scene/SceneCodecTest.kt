package app.livecaster.core.scene

import app.livecaster.core.testdata.TestData
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.Test

class SceneCodecTest {
    @Test
    fun 正しい場面は_読んで書いて読み直しても同じ() {
        for (file in TestData.files("scene/valid")) {
            val first = SceneCodec.decode(file.readText())
            assertEquals(first, SceneCodec.decode(SceneCodec.encode(first)), file.name)
        }
    }

    @Test
    fun 文字のふちを無しにしたら_保存しても無しのまま() {
        val saved = SceneCodec.decode(TestData.text("scene/valid/no-outline.json"))
        val text = SceneCodec.decode(SceneCodec.encode(saved)).active.layers.last() as Layer.Text
        assertEquals(null, text.style.outlineColor)
    }

    @Test
    fun 見本には全部の種類の貼り付けが入っている() {
        val nested = Layer::class.java.declaredClasses.filter { Layer::class.java.isAssignableFrom(it) }.toSet()
        val used = SceneCodec.decode(TestData.text("scene/valid/all-layers.json"))
            .scenes.flatMap { it.layers }.map { it::class.java }.toSet()
        assertEquals(nested, used.toSet<Class<*>>())
    }

    @Test
    fun 壊れた場面は断り_失敗の文にURLを出さない() {
        for (file in TestData.files("scene/invalid")) {
            val error = assertFailsWith<SceneFormatException>(file.name) { SceneCodec.decode(file.readText()) }
            assertFalse("do-not-leak" in error.stackTraceToString(), file.name)
        }
    }

    @Test
    fun JSONとして読めないものも_同じ例外で断る() {
        for (text in listOf("", "[]", "{", """{"version":"x"}""", """{"version":1}""", """{"scenes":[]}""")) {
            assertFailsWith<SceneFormatException>(text) { SceneCodec.decode(text) }
        }
        val broken = """{"version":1,"activeSceneId":"a","scenes":[{"id":"a","name":"n",""" +
            """"layers":[{"type":"widget","url":"https://x.invalid/?key=do-not-leak"}]}]}"""
        val error = assertFailsWith<SceneFormatException> { SceneCodec.decode(broken) }
        assertFalse("do-not-leak" in error.stackTraceToString())
    }

    @Test
    fun 知らない欄は読み飛ばす() {
        val json = """{"version":1,"activeSceneId":"a","future":1,"scenes":[{"id":"a","name":"n","layers":[]}]}"""
        assertEquals("a", SceneCodec.decode(json).active.id)
    }

    @Test
    fun ウィジェットは文字にしてもURLを出さない() {
        val widget = Layer.Widget(id = "w", frame = Frame.FULL, url = "https://x.invalid/?key=do-not-leak")
        val scene = Scene(id = "a", name = "n", layers = listOf(widget))
        assertFalse("do-not-leak" in scene.toString())
        assertTrue("do-not-leak" in SceneCodec.encode(SceneCollection(activeSceneId = "a", scenes = listOf(scene))))
    }

    @Test
    fun 決まりを破った場面は保存もしない() {
        val scene = Scene(id = "a", name = "n", layers = listOf(Layer.Camera("c"), Layer.Camera("d")))
        assertFailsWith<SceneFormatException> {
            SceneCodec.encode(SceneCollection(activeSceneId = "a", scenes = listOf(scene)))
        }
    }

    @Test
    fun ウィジェットのURLだけを_別の字に替えて書き_戻して読める() {
        val scenes = SceneCodec.decode(TestData.text("scene/valid/all-layers.json"))
        val urls = HashMap<String, String>()
        val keep = { scene: Scene, widget: Layer.Widget -> "${scene.id}/${widget.id}".also { urls[it] = widget.url } }
        val text = SceneCodec.encode(scenes, keep)
        assertTrue(urls.isNotEmpty())
        urls.values.forEach { assertFalse(it in text) }
        assertEquals(scenes, SceneCodec.decode(text, urls::getValue))
        for (scene in scenes.scenes) {
            val layers = SceneCodec.encodeLayers(scene, keep)
            urls.values.forEach { assertFalse(it in layers) }
            assertEquals(scene, SceneCodec.decodeLayers(scene.copy(layers = emptyList()), layers, urls::getValue))
        }
    }
}
