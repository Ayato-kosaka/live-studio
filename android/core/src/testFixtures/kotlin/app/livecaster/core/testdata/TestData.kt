package app.livecaster.core.testdata

import kotlinx.serialization.json.Json
import java.io.File

/** `testdata/` の読み口。場所は Gradle が渡す。 */
object TestData {
    /**
     * 試験データ用の JSON の設定。アプリの設定と違い、知らない欄があれば落とす。
     * 欄の名前を書き間違えた見本が、何も確かめないまま通ってしまわないように。
     */
    val strictJson: Json = Json {
        classDiscriminator = "type"
        encodeDefaults = true
        explicitNulls = false
    }

    val root: File by lazy {
        val path = checkNotNull(System.getProperty("livecaster.testdata")) { "livecaster.testdata が渡されていない" }
        File(path).also { check(it.isDirectory) { "$it が無い" } }
    }

    /** [dir] の下の `*.json` を名前順に返す。1つも無ければ落とす（空のまま通さない）。 */
    fun files(dir: String): List<File> =
        File(root, dir).listFiles { f -> f.extension == "json" }.orEmpty().sortedBy { it.name }
            .also { check(it.isNotEmpty()) { "testdata/$dir に見本が無い" } }

    fun text(path: String): String = File(root, path).readText()
}
