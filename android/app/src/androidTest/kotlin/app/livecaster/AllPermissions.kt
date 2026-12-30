package app.livecaster

import android.os.Build
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.rules.TestRule
import org.junit.runner.Description
import org.junit.runners.model.Statement

/** 画面が開く前に許可しておく。通知の許可は、Android 13 より前には無い。 */
object AllPermissions : TestRule {
    override fun apply(base: Statement, description: Description) = object : Statement() {
        override fun evaluate() {
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            val packageName = instrumentation.targetContext.packageName
            buildList {
                add("android.permission.CAMERA")
                add("android.permission.RECORD_AUDIO")
                if (Build.VERSION.SDK_INT >= 33) add("android.permission.POST_NOTIFICATIONS")
            }.forEach { instrumentation.uiAutomation.grantRuntimePermission(packageName, it) }
            base.evaluate()
        }
    }
}
