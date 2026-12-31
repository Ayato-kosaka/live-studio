package app.livecaster.media.camera

import android.util.AtomicFile
import android.util.Log
import app.livecaster.core.scene.CameraFacing
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/** 主と小窓のカメラに頼むコマ数。 */
data class PairRate(val main: Int, val pip: Int)

/** 前後のカメラを同時に使えるかを、この端末で実際に確かめた結果。OS の宣言より、こちらを信じる。 */
data class PairProfile(
    /** false なら、前を1枚撮っては後ろに戻す（写真の小窓）。 */
    val together: Boolean,
    /** 後ろを映したまま、前を足せるか。false なら、足すたびに両方を開き直す。 */
    val joins: Boolean = true,
    /** 主がどちらのカメラのときに、どのコマ数で続いたか。まだ確かめていない向きは無い。 */
    val rates: Map<CameraFacing, PairRate> = emptyMap(),
    /** 写真を1枚撮るあいだ、主の映像が止まった時間。撮るたびに書き直す。 */
    val shotMs: Int? = null,
    /** 小窓を足して主の映像が止まった回数。長く続いたら 0 に戻す。 */
    val failures: Int = 0,
) {
    /** 確かめていない向きは、もう片方の向きの結果で代える。 */
    fun rate(main: CameraFacing): PairRate = rates[main] ?: rates.values.firstOrNull() ?: PairRate(30, 15)
}

/** [PairProfile] の置き場。どのスレッドからでも待たずに読み書きできる。 */
interface PairStore {
    var profile: PairProfile?
}

/** 試験と、仮のカメラで使う。 */
internal class MemoryPairStore(@Volatile override var profile: PairProfile? = null) : PairStore

/**
 * ファイル1つに残す。[key] は端末の OS の版で、変わったら（OS の更新のあと）確かめ直す。
 *
 * [file] は `noBackupFilesDir` の下に置く。機種変更で別の端末の結果を引き継ぐと、開けない組を開きにいくため。外へは送らない。
 */
internal class FilePairStore(
    file: File,
    private val key: String,
    private val writer: Executor = Executors.newSingleThreadExecutor { Thread(it, "pair-store").apply { isDaemon = true } },
) : PairStore {
    private val file = AtomicFile(file)

    @Volatile
    private var known: PairProfile? = read()

    override var profile: PairProfile?
        get() = known
        set(value) {
            if (value == known) return
            known = value
            // 描くスレッドから呼ぶので、ディスクを待たせない。
            writer.execute { write(value) }
        }

    private fun read(): PairProfile? = try {
        val saved = JSONObject(file.readFully().decodeToString())
        if (saved.getString("key") != key || saved.getInt("rule") != RULE) {
            null
        } else {
            PairProfile(
                together = saved.getBoolean("together"),
                joins = saved.getBoolean("joins"),
                rates = CameraFacing.entries.mapNotNull { main ->
                    saved.optJSONObject(main.name)?.let { main to PairRate(it.getInt("main"), it.getInt("pip")) }
                }.toMap(),
                shotMs = if (saved.has("shotMs")) saved.getInt("shotMs") else null,
                failures = saved.getInt("failures"),
            )
        }
    } catch (_: IOException) {
        null
    } catch (_: JSONException) {
        null
    }

    private fun write(value: PairProfile?) {
        if (value == null) return file.delete()
        val json = JSONObject()
            .put("key", key)
            .put("rule", RULE)
            .put("together", value.together)
            .put("joins", value.joins)
            .put("shotMs", value.shotMs)
            .put("failures", value.failures)
        for ((main, rate) in value.rates) json.put(main.name, JSONObject().put("main", rate.main).put("pip", rate.pip))
        try {
            val out = file.startWrite()
            try {
                out.write(json.toString().encodeToByteArray())
                file.finishWrite(out)
            } catch (e: IOException) {
                file.failWrite(out)
                throw e
            }
        } catch (e: IOException) {
            // 残せなくても、次に開いたときに確かめ直すだけ。
            Log.w("PairStore", "確かめた結果を残せない", e)
        }
    }

    private companion object {
        /**
         * 確かめ方を変えたら上げる。前の決まりで残した結果を使わない。
         * 2: 小窓だけが途切れた回を数えない（1 では、それで「同時に使えない端末」と残していた）。
         */
        const val RULE = 2
    }
}
