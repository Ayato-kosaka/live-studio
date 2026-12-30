package app.livecaster.media.gl

import org.junit.Assume
import org.junit.Test
import java.io.File
import java.io.IOException
import kotlin.test.assertEquals

/** 端末で使う形（外部テクスチャ）のシェーダーの全部の組み合わせを、Khronos の検査器で確かめる。 */
class ShadersTest {
    @Test
    fun 全部の組み合わせが文法どおり() {
        val directory = File("build/shaders").apply { mkdirs() }
        val files = Shaders.allKeys(external = true).flatMapIndexed { i, key ->
            listOf(
                File(directory, "$i-${key.fragment}").apply { writeText(Shaders.fragment(key)) },
                File(directory, "$i-${key.vertex}").apply { writeText(Shaders.vertex(key)) },
            )
        }
        val process = try {
            ProcessBuilder(listOf("glslangValidator") + files.map { it.path }).redirectErrorStream(true).start()
        } catch (e: IOException) {
            if (System.getenv("LIVECASTER_REQUIRE_GL") == "1") throw e
            Assume.assumeNoException("glslangValidator（glslang-tools）が無い", e)
            throw e
        }
        val output = process.inputStream.bufferedReader().readText()
        assertEquals(0, process.waitFor(), output)
    }
}
