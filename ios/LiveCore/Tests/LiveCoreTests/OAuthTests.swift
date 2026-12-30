import Foundation
import LiveCoreTesting
import Synchronization
import Testing

@testable import LiveCore

/// 呼ばれるたびに決めた結果を返す。
private final class FakeProvider: OAuthProvider {
    private let time: VirtualTime
    private let results: Mutex<[Result<OAuthGrant, LiveApiError>]>
    let refreshes = Counter()
    let revoked = Counter()
    let delayMs: Int64

    init(time: VirtualTime, delayMs: Int64 = 0, _ results: Result<OAuthGrant, LiveApiError>...) {
        self.time = time
        self.delayMs = delayMs
        self.results = Mutex(results)
    }

    func refresh(_ previous: OAuthGrant, rejected: Bool) async throws -> OAuthGrant {
        refreshes.add()
        try await time.sleep(ms: delayMs)
        return try results.withLock { $0.removeFirst() }.get()
    }

    func revoke(_ grant: OAuthGrant) async throws {
        revoked.add()
        throw LiveApiError(.transient)
    }
}

private final class MemoryGrants: GrantStore {
    let grant: Mutex<OAuthGrant?>
    init(_ grant: OAuthGrant? = nil) { self.grant = Mutex(grant) }
    func load() -> OAuthGrant? { grant.withLock { $0 } }
    func save(_ new: OAuthGrant) { grant.withLock { $0 = new } }
    func clear() { grant.withLock { $0 = nil } }
}

@Suite("ログイン")
struct OAuthTests {
    private let time = VirtualTime()

    private func grant(_ token: String, inMs: Int64? = 3_600_000, refresh: String? = "r") -> OAuthGrant {
        OAuthGrant(accessToken: Secret(token), expiresAtMs: inMs.map { time.epochMs() + $0 }, refreshToken: refresh.map(Secret.init))
    }

    @Test func 期限の5分前までは_そのまま使う() throws {
        let provider = FakeProvider(time: time, .success(grant("b", inMs: 7_200_000, refresh: nil)))
        let store = MemoryGrants(grant("a"))
        let session = OAuthSession(provider: provider, store: store, clock: time, executor: time)
        #expect(session.state.value == .signedIn)
        time.advance(ms: 54 * 60_000)
        #expect(try time.run { try await session.accessToken() } == Secret("a"))
        time.advance(ms: 60_000)
        #expect(try time.run { try await session.accessToken() } == Secret("b"))
        #expect(store.load()?.refreshToken == Secret("r"), "返ってこなかった更新用の認可は、前のものを残す")
        #expect(provider.refreshes.count == 1)
    }

    @Test func 同時に呼ばれても_更新は1回() throws {
        let provider = FakeProvider(time: time, delayMs: 500, .success(grant("b")))
        let session = OAuthSession(provider: provider, store: MemoryGrants(grant("a", inMs: 0)), clock: time, executor: time)
        let got = Box<[String]>([])
        let first = time.launch {
            let token = try? await session.accessToken()
            got.value.withLock { $0.append(token?.value ?? "取り消し") }
        }
        for _ in 0..<4 {
            time.launch {
                let token = try? await session.accessToken()
                got.value.withLock { $0.append(token?.value ?? "失敗") }
            }
        }
        time.advance(ms: 100)
        // 最初に呼んだものが取り消されても、ほかの呼び出しの更新は続く。
        first.cancel()
        time.advance(ms: 1_000)
        #expect(provider.refreshes.count == 1)
        #expect(got.value.withLock { $0.sorted() } == ["b", "b", "b", "b", "取り消し"])
    }

    @Test func 拒まれた認可は取り直し_古い知らせは無視する() throws {
        let provider = FakeProvider(time: time, .success(grant("b")))
        let session = OAuthSession(provider: provider, store: MemoryGrants(grant("a")), clock: time, executor: time)
        session.invalidate(Secret("a"))
        #expect(try time.run { try await session.accessToken() } == Secret("b"))
        session.invalidate(Secret("a"))
        #expect(try time.run { try await session.accessToken() } == Secret("b"))
        #expect(provider.refreshes.count == 1)
    }

    @Test func 早めの更新に失敗しても_まだ使えるうちは続ける() throws {
        let provider = FakeProvider(time: time, .failure(LiveApiError(.transient)), .failure(LiveApiError(.transient)))
        let session = OAuthSession(provider: provider, store: MemoryGrants(grant("a", inMs: 60_000)), clock: time, executor: time)
        #expect(try time.run { try await session.accessToken() } == Secret("a"))
        time.advance(ms: 60_000)
        #expect(#expect(throws: LiveApiError.self) { try time.run { try await session.accessToken() } }?.kind == .transient)
        #expect(session.state.value == .signedIn, "回線のせいでログアウトさせない")
    }

    @Test func 更新を断られたら期限切れにし_端末の分を消す() {
        let provider = FakeProvider(time: time, .failure(LiveApiError(.unauthorized)))
        let store = MemoryGrants(grant("a", inMs: 60_000))
        let session = OAuthSession(provider: provider, store: store, clock: time, executor: time)
        #expect(#expect(throws: LiveApiError.self) { try time.run { try await session.accessToken() } }?.kind == .unauthorized)
        #expect(session.state.value == .expired)
        #expect(store.load() == nil)
    }

    @Test func 取り消しの通信に失敗しても_端末の分は消える() throws {
        let provider = FakeProvider(time: time)
        let store = MemoryGrants(grant("a"))
        let session = OAuthSession(provider: provider, store: store, clock: time, executor: time)
        try time.run { await session.signOut() }
        #expect(provider.revoked.count == 1)
        #expect(store.load() == nil)
        #expect(session.state.value == .signedOut)
        #expect(throws: LiveApiError(.unauthorized, reason: "signedOut")) { try time.run { try await session.accessToken() } }
    }

    @Test func 更新を待つ間にログアウトしたら_届いた認可を捨てる() throws {
        let provider = FakeProvider(time: time, delayMs: 500, .success(grant("b")))
        let store = MemoryGrants(grant("a", inMs: 0))
        let session = OAuthSession(provider: provider, store: store, clock: time, executor: time)
        let failed = Counter()
        time.launch { do { _ = try await session.accessToken() } catch { failed.add() } }
        time.runCurrent()
        try time.run { await session.signOut() }
        time.advance(ms: 1_000)
        #expect(failed.count == 1)
        #expect(store.load() == nil)
        #expect(session.state.value == .signedOut)
    }

    @Test func 配信の許可が外されていたら受け取らない() {
        let session = OAuthSession(provider: FakeProvider(time: time), store: MemoryGrants(), clock: time, executor: time)
        var partial = grant("a")
        partial.scopes = ["openid"]
        #expect(throws: LiveApiError(.forbidden, reason: "insufficientScope")) { try session.onGranted(partial) }
        #expect(session.state.value == .signedOut)
        partial.scopes.insert(YouTubeScopes.manage)
        #expect(throws: Never.self) { try session.onGranted(partial) }
        #expect(session.state.value == .signedIn)
    }

    // ---- ログイン画面と、認可の口 ----

    @Test func ログインのURLに_使い捨ての値の要約を付ける() throws {
        // RFC 7636 付録 B の例。
        let login = try OAuthLogin(
            clientId: "id", redirectURI: "a.b:/cb", origin: "https://accounts.google.com",
            verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "s"
        )
        let items = URLComponents(url: login.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(query == [
            "client_id": "id", "redirect_uri": "a.b:/cb", "response_type": "code", "scope": YouTubeScopes.manage,
            "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "code_challenge_method": "S256", "state": "s",
        ])
        let one = try OAuthLogin(clientId: "id", redirectURI: "a.b:/cb")
        let two = try OAuthLogin(clientId: "id", redirectURI: "a.b:/cb")
        #expect(one.verifier != two.verifier)
        #expect(one.verifier.value.count == 43)
    }

    @Test func 戻ってきたURLを確かめてから_認可に替える() throws {
        let http = FakeHTTP(#"{"access_token":"at","expires_in":3599,"refresh_token":"rt","scope":"openid \#(YouTubeScopes.manage)"}"#)
        let endpoint = GoogleTokenEndpoint(transport: http, clientId: "id", clock: time)
        let login = try OAuthLogin(clientId: "id", redirectURI: "a.b:/cb", origin: "https://x.invalid", verifier: "v", state: "s")
        let failures = [
            ("a.b:/cb?state=other&code=c", "stateMismatch"), ("a.b:/cb?code=c", "stateMismatch"),
            ("a.b:/cb?state=s&error=access_denied", "accessDenied"), ("a.b:/cb?state=s", "noCode"),
        ]
        for (text, reason) in failures {
            let url = try #require(URL(string: text))
            #expect(throws: LiveApiError(.unauthorized, reason: reason)) { try time.run { try await endpoint.exchange(login, callback: url) } }
        }
        #expect(http.requests.isEmpty)

        let url = try #require(URL(string: "a.b:/cb?state=s&code=4%2Fabc"))
        let got = try time.run { try await endpoint.exchange(login, callback: url) }
        #expect(got == OAuthGrant(
            accessToken: Secret("at"), expiresAtMs: time.epochMs() + 3_599_000, refreshToken: Secret("rt"),
            scopes: ["openid", YouTubeScopes.manage]
        ))
        let body = String(decoding: http.requests[0].body ?? Data(), as: UTF8.self)
        #expect(body == "grant_type=authorization_code&client_id=id&code=4%2Fabc&code_verifier=v&redirect_uri=a.b%3A%2Fcb")
        #expect(http.requests[0].contentType == "application/x-www-form-urlencoded")
    }

    @Test func 更新の失敗を_ログインし直しか_待てば直るかに分ける() throws {
        let http = FakeHTTP([
            .json(400, #"{"error":"invalid_grant","error_description":"x"}"#), .json(503, ""), .lost(.timedOut),
            .json(200, #"{"access_token":"at"}"#),
        ])
        let endpoint = GoogleTokenEndpoint(transport: http, clientId: "id", clock: time)
        var old = grant("a")
        old.scopes = ["s"]
        let kinds = (0..<3).map { [old] _ in
            #expect(throws: LiveApiError.self) { try time.run { try await endpoint.refresh(old, rejected: false) } }?.kind
        }
        #expect(kinds == [.unauthorized, .transient, .transient])
        let renewed = try time.run { [old] in try await endpoint.refresh(old, rejected: false) }
        #expect(renewed == OAuthGrant(accessToken: Secret("at"), scopes: ["s"]))
        var bare = old
        bare.refreshToken = nil
        #expect(throws: LiveApiError(.unauthorized, reason: "noRefreshToken")) {
            try time.run { [bare] in try await endpoint.refresh(bare, rejected: false) }
        }
        #expect(http.requests.count == 4)
    }

    @Test(arguments: [
        (0, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        (3, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        (56, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
        (1_000_000, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"),
    ])
    func SHA256は公式の例と同じ(length: Int, expected: String) {
        let message: [UInt8] = switch length {
        case 0: []
        case 3: Array("abc".utf8)
        case 56: Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
        default: Array(repeating: UInt8(ascii: "a"), count: length)
        }
        #expect(SHA256.digest(message).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined() == expected)
    }

    @Test func 秘密は_文字にしても出ない() {
        let grant = grant("abcd-1234", refresh: "efgh-5678")
        for text in ["\(grant)", String(describing: grant), String(reflecting: grant)] {
            #expect(!text.contains("abcd") && !text.contains("efgh"))
        }
        var dumped = ""
        dump(grant, to: &dumped)
        #expect(!dumped.contains("abcd") && !dumped.contains("efgh"))
    }
}

/// 実時間で、条件が成り立つまで待つ（最長20秒）。
func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) {
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition() {
        if ContinuousClock.now > deadline {
            Issue.record("時間切れ", sourceLocation: sourceLocation)
            return
        }
        Thread.sleep(forTimeInterval: 0.001)
    }
}
