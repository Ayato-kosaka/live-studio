package app.livecaster

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** 1日に1回、期限の来た YouTube のデータを消す（仕様8章）。アプリを開かない人の端末にも、30日を超えて残さないため。通信はしない。 */
class CleanUpService : JobService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + safetyNet("CleanUp"))
    private var running: Job? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val app = application as? LiveCasterApp ?: return false
        running = scope.launch {
            try {
                app.forgetExpired()
            } finally {
                jobFinished(params, false)
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        running?.cancel()
        return true
    }

    companion object {
        private const val ID = 1
        private const val EVERY_MS = 24 * 60 * 60_000L

        /** もう頼んであれば、何もしない（頼み直すと、数え始めに戻る）。 */
        fun schedule(context: Context) {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            if (scheduler.getPendingJob(ID) != null) return
            scheduler.schedule(
                JobInfo.Builder(ID, ComponentName(context, CleanUpService::class.java)).setPeriodic(EVERY_MS).setPersisted(true).build(),
            )
        }
    }
}
