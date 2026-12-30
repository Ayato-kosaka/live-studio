package app.livecaster.live

import android.content.Context
import android.content.pm.PackageManager
import java.security.MessageDigest

/**
 * このアプリからの要求だと示す見出し。API キーを「このアプリだけ」に限定すると、これが無い要求は断られる
 * （`docs/store/google-cloud-setup.md`）。署名は、配布元（Play か手元）によって変わるので、入っているアプリから読む。
 */
fun appSignatureHeaders(context: Context): Map<String, String> {
    val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
    val signature = info.signingInfo?.apkContentsSigners?.firstOrNull()
    return buildMap {
        put("X-Android-Package", context.packageName)
        if (signature != null) put("X-Android-Cert", sha1(signature.toByteArray()))
    }
}

private fun sha1(bytes: ByteArray): String = MessageDigest.getInstance("SHA-1").digest(bytes).joinToString("") { "%02X".format(it) }
