import Foundation
import Synchronization

public enum YouTubeScopes {
    /// 配信枠・コメントの読み書きの両方。これ1つで足りるので、ほかは求めない。
    public static let manage = "https://www.googleapis.com/auth/youtube.force-ssl"
}

/// ログイン画面で利用者が許可した結果。
public struct OAuthGrant: Equatable, Sendable {
    public var accessToken: Secret
    /// 切れる時刻（壁時計のミリ秒）。分からなければ nil にし、401 が返るまで使う。
    public var expiresAtMs: Int64?
    /// 更新用。
    public var refreshToken: Secret?
    /// 実際に許可された範囲。利用者は一部だけ外せる。分からなければ空。
    public var scopes: Set<String>

    public init(accessToken: Secret, expiresAtMs: Int64? = nil, refreshToken: Secret? = nil, scopes: Set<String> = []) {
        self.accessToken = accessToken
        self.expiresAtMs = expiresAtMs
        self.refreshToken = refreshToken
        self.scopes = scopes
    }
}

/// 許可の保管。実装は Keychain で暗号化する（`AuthSession` の約束）。読めない・壊れているなら nil を返す。
public protocol GrantStore: Sendable {
    func load() -> OAuthGrant?

    func save(_ grant: OAuthGrant)

    func clear()
}

/// 許可の更新と取り消し。
public protocol OAuthProvider: Sendable {
    /// 新しい認可を返す。`rejected` が true なら、`previous` は期限の前に拒まれている。
    /// 利用者の操作がもう一度要るなら `unauthorized`、回線などの一時的な失敗なら `transient` の `LiveApiError` を投げる。
    func refresh(_ previous: OAuthGrant, rejected: Bool) async throws -> OAuthGrant

    func revoke(_ grant: OAuthGrant) async throws
}

/// `AuthSession` の実装。ログイン画面が終わったら、App が `onGranted` に結果を渡す。
public final class OAuthSession: AuthSession {
    /// 期限のこれだけ前に取り直す。長い要求の途中で切れないように。
    private static let refreshBeforeMs: Int64 = 5 * 60_000
    private static let signedOut = LiveApiError(.unauthorized, reason: "signedOut")

    private struct Store {
        var grant: OAuthGrant?
        var rejected = false

        /// ログイン・ログアウトのたびに増える。更新を待つ間に利用者がログアウトしたとき、届いた結果を捨てるため。
        var generation = 0

        /// いま走っている更新。同時に呼ばれた分は、これを一緒に待つ。
        var refreshing: Task<Secret, any Error>?
    }

    private let provider: any OAuthProvider
    private let store: any GrantStore
    private let clock: any LiveClock
    private let current: Mutex<Store>
    private let source: StateSource<AuthState>

    public var state: StateValue<AuthState> { source.state }

    /// 試験で、時刻と実行の順を決めるため。アプリでは nil（OS に任せる）。
    private let executor: (any TaskExecutor)?

    public convenience init(provider: any OAuthProvider, store: any GrantStore, clock: any LiveClock) {
        self.init(provider: provider, store: store, clock: clock, executor: nil)
    }

    package init(provider: any OAuthProvider, store: any GrantStore, clock: any LiveClock, executor: (any TaskExecutor)?) {
        self.executor = executor
        self.provider = provider
        self.store = store
        self.clock = clock
        let grant = store.load()
        current = Mutex(Store(grant: grant))
        source = StateSource(grant == nil ? .signedOut : .signedIn)
    }

    /// 配信に要る範囲が外されていたら、受け取らずに `forbidden` を投げる（画面で、許可がもう一度要ることを伝える）。
    public func onGranted(_ result: OAuthGrant) throws {
        if !result.scopes.isEmpty && !result.scopes.contains(YouTubeScopes.manage) {
            throw LiveApiError(.forbidden, reason: "insufficientScope")
        }
        current.withLock { current in
            current.generation += 1
            current.refreshing = nil
            keep(result, &current)
        }
    }

    public func accessToken() async throws -> Secret {
        let (ready, work) = try current.withLock { current -> (Secret?, Task<Secret, any Error>?) in
            guard let grant = current.grant else { throw Self.signedOut }
            if !current.rejected && msLeft(grant) > Self.refreshBeforeMs { return (grant.accessToken, nil) }
            if let refreshing = current.refreshing { return (nil, refreshing) }
            let (rejected, generation) = (current.rejected, current.generation)
            // 呼んだ1つが取り消されても、一緒に待っているほかの呼び出しのために最後まで続ける。
            let task = Task(executorPreference: executor) { try await self.refresh(grant, rejected, generation) }
            current.refreshing = task
            return (nil, task)
        }
        if let ready { return ready }
        guard let token = try await work?.value else { throw Self.signedOut }
        try Task.checkCancellation()
        return token
    }

    private func refresh(_ before: OAuthGrant, _ wasRejected: Bool, _ startedAt: Int) async throws -> Secret {
        do {
            var renewed = try await provider.refresh(before, rejected: wasRejected)
            // Google は、更新のときに更新用の認可を返し直さないことがある。
            renewed.refreshToken = renewed.refreshToken ?? before.refreshToken
            return try current.withLock { [renewed] current in
                guard current.generation == startedAt else {
                    guard let grant = current.grant else { throw Self.signedOut }
                    return grant.accessToken
                }
                current.refreshing = nil
                keep(renewed, &current)
                return renewed.accessToken
            }
        } catch {
            let refused = (error as? LiveApiError)?.kind == .unauthorized
            return try current.withLock { current in
                if current.generation == startedAt {
                    current.refreshing = nil
                    if refused { forget(.expired, &current) }
                }
                // 早めの更新に失敗しただけなら、まだ使える今の認可で続ける。
                if !refused && !wasRejected && msLeft(before) > 0 { return before.accessToken }
                throw error
            }
        }
    }

    public func invalidate(_ token: Secret) {
        current.withLock { current in
            if current.grant?.accessToken == token { current.rejected = true }
        }
    }

    public func signOut() async {
        let old = current.withLock { current -> OAuthGrant? in
            defer { forget(.signedOut, &current) }
            return current.grant
        }
        // 取り消しに失敗しても、端末の分は消えている。Google 側に残っても、利用者は自分のアカウントの画面から消せる。
        if let old { try? await provider.revoke(old) }
    }

    private func msLeft(_ grant: OAuthGrant) -> Int64 {
        grant.expiresAtMs.map { $0 - clock.epochMs() } ?? .max
    }

    private func keep(_ grant: OAuthGrant, _ current: inout Store) {
        current.grant = grant
        current.rejected = false
        store.save(grant)
        source.send(.signedIn)
    }

    private func forget(_ next: AuthState, _ current: inout Store) {
        current.generation += 1
        current.grant = nil
        current.rejected = false
        current.refreshing = nil
        store.clear()
        source.send(next)
    }
}
