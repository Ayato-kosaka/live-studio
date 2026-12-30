package app.livecaster.live

import android.content.Context
import android.content.pm.Signature
import android.content.pm.SigningInfo
import androidx.test.core.app.ApplicationProvider
import org.junit.Test
import kotlin.test.assertEquals
import org.junit.runner.RunWith
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.robolectric.Shadows.shadowOf

@RunWith(AndroidJUnit4::class)
class AppSignatureTest {
    @Test
    fun tellsWhichAppAndWhichSignature() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val installed = shadowOf(context.packageManager).getInternalMutablePackageInfo(context.packageName)
        installed.signingInfo = SigningInfo().also { shadowOf(it).setSignatures(arrayOf(Signature("abc".toByteArray()))) }
        // SHA-1 の公開されている例（"abc"）。
        assertEquals(
            mapOf("X-Android-Package" to context.packageName, "X-Android-Cert" to "A9993E364706816ABA3E25717850C26C9CD0D89D"),
            appSignatureHeaders(context),
        )
    }
}
