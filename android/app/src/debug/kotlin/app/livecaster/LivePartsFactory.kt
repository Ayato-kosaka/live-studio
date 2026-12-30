package app.livecaster

import android.content.Context
import android.os.SystemClock
import app.livecaster.auth.SignInSession
import app.livecaster.core.Clock
import app.livecaster.fake.FakeLiveParts
import app.livecaster.live.LiveParts
import app.livecaster.store.AssetStore
import kotlinx.coroutines.CoroutineScope

@Suppress("UNUSED_PARAMETER")
fun createLiveParts(context: Context, auth: SignInSession?, assets: AssetStore, scope: CoroutineScope): LiveParts =
    FakeLiveParts(
        clock = object : Clock {
            override fun monotonicMs() = SystemClock.elapsedRealtime()

            override fun epochMs() = System.currentTimeMillis()
        },
        scope = scope,
    )
