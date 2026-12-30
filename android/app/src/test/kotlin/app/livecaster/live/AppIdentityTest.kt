package app.livecaster.live

import android.content.Context
import android.content.pm.Signature
import android.content.pm.SigningInfo
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import kotlin.test.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf

@RunWith(AndroidJUnit4::class)
class AppIdentityTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()

    private fun sign(vararg certificates: ByteArray) {
        val info = SigningInfo()
        shadowOf(info).setSignatures(certificates.map(::Signature).toTypedArray())
        shadowOf(context.packageManager).getInternalMutablePackageInfo(context.packageName).signingInfo = info
    }

    @Test
    fun aKeyRequestNamesThePackageAndTheSigningCertificate() {
        sign("abc".encodeToByteArray())
        assertEquals(
            // "abc" の SHA-1。区切りの無い40桁。
            mapOf("X-Android-Package" to "app.livecaster", "X-Android-Cert" to "a9993e364706816aba3e25717850c26c9cd0d89d"),
            context.apiKeyHeaders(),
        )
    }
}
