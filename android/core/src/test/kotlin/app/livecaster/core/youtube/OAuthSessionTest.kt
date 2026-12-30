package app.livecaster.core.youtube

import app.livecaster.core.chat.START_EPOCH_MS
import app.livecaster.core.chat.VirtualClock
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull

@OptIn(ExperimentalCoroutinesApi::class)
class OAuthSessionTest {
    private class MemoryStore(var grant: OAuthGrant? = null) : GrantStore {
        override fun load() = grant
        override fun save(grant: OAuthGrant) {
            this.grant = grant
        }
        override fun clear() {
            grant = null
        }
    }

    private class Provider : OAuthProvider {
        var refreshes = 0
        val rejectedFlags = ArrayList<Boolean>()
        var failure: LiveApiException? = null
        var revoked: OAuthGrant? = null

        override suspend fun refresh(previous: OAuthGrant, rejected: Boolean): OAuthGrant {
            refreshes++
            rejectedFlags += rejected
            delay(100)
            failure?.let { throw it }
            return OAuthGrant(Secret("new-$refreshes"), previous.expiresAtMs?.plus(3_600_000))
        }

        override suspend fun revoke(grant: OAuthGrant) {
            revoked = grant
            failure?.let { throw it }
        }
    }

    private fun grant(token: String, expiresInMs: Long? = 3_600_000) =
        OAuthGrant(Secret(token), expiresInMs?.let { START_EPOCH_MS + it }, Secret("refresh"))

    private fun TestScope.session(provider: Provider, store: MemoryStore) = OAuthSession(provider, store, VirtualClock(this))

    @Test
    fun 期限の前に更新し_同時に呼ばれても要求は1つ() = runTest {
        val provider = Provider()
        val store = MemoryStore(grant("old", 60_000))
        val session = session(provider, store)
        val tokens = List(10) { async { session.accessToken().value } }.awaitAll()
        assertEquals(setOf("new-1"), tokens.toSet())
        assertEquals(1, provider.refreshes)
        assertEquals("refresh", store.grant?.refreshToken?.value, "返されなかった更新用の認可は、前のものを残す")
    }

    @Test
    fun 早めの更新に失敗しても_切れるまでは今の認可で続ける() = runTest {
        val provider = Provider().apply { failure = LiveApiException(LiveApiError.TRANSIENT) }
        val session = session(provider, MemoryStore(grant("old", 60_000)))
        assertEquals("old", session.accessToken().value)
        advanceTimeBy(61_000)
        val errors = List(5) { async { runCatching { session.accessToken() }.exceptionOrNull() } }.awaitAll()
        assertEquals(List(5) { LiveApiError.TRANSIENT }, errors.map { (it as LiveApiException).error })
        assertEquals(2, provider.refreshes)
        assertEquals(AuthState.SIGNED_IN, session.state.value)
    }

    @Test
    fun 拒まれた認可は取り直す_古い値で呼ばれても何もしない() = runTest {
        val provider = Provider()
        val session = session(provider, MemoryStore(grant("old", null)))
        val old = session.accessToken()
        session.invalidate(old)
        assertEquals("new-1", session.accessToken().value)
        session.invalidate(old)
        assertEquals("new-1", session.accessToken().value)
        assertEquals(listOf(true), provider.rejectedFlags)
    }

    @Test
    fun 更新を拒まれたら_端末の認可を消してログインし直してもらう() = runTest {
        val provider = Provider().apply { failure = LiveApiException(LiveApiError.UNAUTHORIZED, "invalid_grant") }
        val store = MemoryStore(grant("old", 0))
        val session = session(provider, store)
        assertEquals(LiveApiError.UNAUTHORIZED, assertFailsWith<LiveApiException> { session.accessToken() }.error)
        assertEquals(AuthState.EXPIRED, session.state.value)
        assertNull(store.grant)
        session.onGranted(grant("again"))
        assertEquals("again", session.accessToken().value)
        assertEquals(AuthState.SIGNED_IN, session.state.value)
    }

    @Test
    fun 取り消しの通信に失敗しても端末の分は消える_更新中のログアウトも効く() = runTest {
        val provider = Provider()
        val store = MemoryStore(grant("old", 0))
        val session = session(provider, store)
        val waiting = async { runCatching { session.accessToken() } }
        runCurrent()
        provider.failure = null
        launch { session.signOut() }
        assertEquals(LiveApiError.UNAUTHORIZED, (waiting.await().exceptionOrNull() as LiveApiException).error)
        assertNull(store.grant)
        assertEquals("old", provider.revoked?.accessToken?.value)

        session.onGranted(grant("b"))
        provider.failure = LiveApiException(LiveApiError.TRANSIENT)
        session.signOut()
        assertNull(store.grant)
        assertEquals(AuthState.SIGNED_OUT, session.state.value)
    }

    @Test
    fun 配信に要る範囲が外されていたら受け取らない() = runTest {
        val session = session(Provider(), MemoryStore())
        val partial = grant("x").copy(scopes = setOf("openid"))
        assertEquals("insufficientScope", assertFailsWith<LiveApiException> { session.onGranted(partial) }.reason)
        assertEquals(AuthState.SIGNED_OUT, session.state.value)
        session.onGranted(partial.copy(scopes = setOf("openid", YouTubeScopes.MANAGE)))
        assertEquals(AuthState.SIGNED_IN, session.state.value)
        assertFalse("x" in session.accessToken().toString())
    }
}
