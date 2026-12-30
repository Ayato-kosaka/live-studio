import Foundation

/// Google の認可の口を直接呼ぶ `OAuthProvider`。
/// スマートフォンのアプリは秘密を持てないので、client secret は使わない（Google の「installed app」の流れ + PKCE）。
/// 出所: https://developers.google.com/identity/protocols/oauth2/native-app （2026-12-30 確認）
public struct GoogleTokenEndpoint: OAuthProvider {
    private let transport: any HTTPTransport
    private let clientId: String
    private let clock: any LiveClock
    private let origin: String

    public init(
        transport: any HTTPTransport,
        clientId: String,
        clock: any LiveClock,
        origin: String = "https://oauth2.googleapis.com"
    ) {
        self.transport = transport
        self.clientId = clientId
        self.clock = clock
        self.origin = origin
    }

    /// ログイン画面から戻った合言葉を、認可に替える。結果を `OAuthSession.onGranted` に渡す。
    public func exchange(_ login: OAuthLogin, callback: URL) async throws -> OAuthGrant {
        let code = try login.code(from: callback)
        return try await token(
            [
                ("grant_type", "authorization_code"), ("client_id", clientId), ("code", code.value),
                ("code_verifier", login.verifier.value), ("redirect_uri", login.redirectURI),
            ],
            knownScopes: []
        )
    }

    public func refresh(_ previous: OAuthGrant, rejected: Bool) async throws -> OAuthGrant {
        guard let refreshToken = previous.refreshToken else { throw LiveApiError(.unauthorized, reason: "noRefreshToken") }
        return try await token(
            [("grant_type", "refresh_token"), ("client_id", clientId), ("refresh_token", refreshToken.value)],
            knownScopes: previous.scopes
        )
    }

    public func revoke(_ grant: OAuthGrant) async throws {
        _ = try await post("/revoke", [("token", (grant.refreshToken ?? grant.accessToken).value)])
    }

    private func token(_ form: [(String, String)], knownScopes: Set<String>) async throws -> OAuthGrant {
        let askedAt = clock.epochMs()
        let reply = JSONValue.parse(try await post("/token", form)) ?? .null
        guard let token = reply["access_token"].text else { throw YouTubeHTTP.malformed }
        return OAuthGrant(
            accessToken: Secret(token),
            expiresAtMs: reply["expires_in"].int64.map { askedAt + $0 * 1_000 },
            refreshToken: reply["refresh_token"].text.map(Secret.init),
            scopes: reply["scope"].text.map { Set($0.split(separator: " ").map(String.init)) } ?? knownScopes
        )
    }

    private func post(_ path: String, _ form: [(String, String)]) async throws -> Data {
        let body = form.map { "\($0.0)=\(formEncoded($0.1))" }.joined(separator: "&")
        let request = HTTPRequest(
            method: .post, url: origin + path, body: Data(body.utf8), contentType: "application/x-www-form-urlencoded"
        )
        let response: HTTPResponse
        let data: Data
        do {
            response = try await transport.open(request)
            data = try await response.data()
        } catch is HTTPFailure {
            throw LiveApiError(.transient, reason: "network")
        }
        if (200...299).contains(response.status) { return data }
        let failure = ApiFailure.parse(status: response.status, body: data)
        // `invalid_grant` は、利用者が許可を取り消した・期限が切れたとき。もう一度ログインするしかない。
        let refused = ["invalid_grant", "unauthorized_client"].contains(failure.reason)
        throw LiveApiError(refused ? .unauthorized : failure.kind, reason: failure.reason ?? "http\(response.status)")
    }
}
