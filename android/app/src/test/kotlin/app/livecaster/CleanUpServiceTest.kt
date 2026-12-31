package app.livecaster

import android.Manifest
import android.app.job.JobScheduler
import android.content.pm.PackageManager
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** 期限の消去を、アプリを開かなくても1日1回起こしてもらう（仕様8章）。 */
@RunWith(AndroidJUnit4::class)
class CleanUpServiceTest {
    private val app = ApplicationProvider.getApplicationContext<LiveCasterApp>()
    private val scheduler = app.getSystemService(JobScheduler::class.java)

    @Test
    fun asksOnceADayAndSurvivesARestart() {
        scheduler.cancelAll()
        CleanUpService.schedule(app)
        val job = scheduler.allPendingJobs.single()
        assertEquals(24 * 60 * 60_000L, job.intervalMillis)
        assertTrue(job.isPersisted)
        assertEquals(CleanUpService::class.java.name, job.service.className)
        // 再起動のあとも残すには、この権限が要る。無いと、端末では頼んだところで落ちる。
        val asked = app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_PERMISSIONS).requestedPermissions.orEmpty()
        assertTrue(Manifest.permission.RECEIVE_BOOT_COMPLETED in asked)
        CleanUpService.schedule(app)
        assertEquals(1, scheduler.allPendingJobs.size, "開くたびに頼み直して、数え始めに戻さない")
    }
}
