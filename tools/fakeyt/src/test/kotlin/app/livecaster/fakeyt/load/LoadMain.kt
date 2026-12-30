package app.livecaster.fakeyt.load

import app.livecaster.core.testdata.TestData
import java.io.File
import kotlin.system.exitProcess

/** 引数の形（`testdata/load/` のファイル名）を順に流し、数字を [LoadReport] の形で標準出力とファイルに出す。1つでも不合格なら 1 で終わる。 */
object LoadMain {
    @JvmStatic
    fun main(args: Array<String>) {
        val out = File(args[0]).apply { mkdirs() }
        var failed = false
        for (name in args.drop(1)) {
            val loadBefore = File("/proc/loadavg").takeIf { it.exists() }?.readText()?.trim().orEmpty()
            val result = LoadRun(File(TestData.root, "load/$name"), sampleEverySeconds = if ("burst" in name) 10 else 30).run()
            File(out, name).writeText(LoadReport.json.encodeToString(LoadResult.serializer(), result))
            println("# 始めたときの loadavg: $loadBefore")
            println(LoadReport.markdown(result))
            result.failures().forEach {
                failed = true
                println("不合格: $it")
            }
        }
        exitProcess(if (failed) 1 else 0)
    }
}
