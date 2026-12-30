package app.livecaster

import android.util.Log
import kotlinx.coroutines.CoroutineExceptionHandler

/**
 * 思わぬ失敗をした仕事だけを止め、配信（ほかの仕事とプロセス）は続ける。何時間もの配信を、1つの誤りで終わらせないため。
 *
 * 例外の文には URL やトークンが入りうるので、種類と起きた場所だけを残す。
 */
fun safetyNet(tag: String) = CoroutineExceptionHandler { _, e ->
    Log.e(tag, e.stackTrace.take(12).joinToString("\n  at ", prefix = "止まった仕事: ${e.javaClass.name}\n  at "))
}
