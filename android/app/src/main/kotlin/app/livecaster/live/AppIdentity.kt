package app.livecaster.live

import android.content.Context
import android.content.pm.PackageManager
import java.security.MessageDigest

/**
 * アプリに限定した API キーの要求に付ける見出し（パッケージ名と、署名の証明書の SHA-1）。無いと、正しいキーでも断られる。
 * 値を書いておかず動いている APK から読むので、署名を変えても登録と食い違ったままにならない。
 */
internal fun Context.apiKeyHeaders(): Map<String, String> {
    val signing = packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES).signingInfo
    val certificate = signing?.apkContentsSigners?.firstOrNull() ?: return mapOf(PACKAGE to packageName)
    val sha1 = MessageDigest.getInstance("SHA-1").digest(certificate.toByteArray())
    return mapOf(PACKAGE to packageName, CERTIFICATE to sha1.toHexString())
}

private const val PACKAGE = "X-Android-Package"
private const val CERTIFICATE = "X-Android-Cert"
