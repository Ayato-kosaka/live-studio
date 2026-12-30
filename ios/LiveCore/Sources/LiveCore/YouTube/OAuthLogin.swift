import Foundation

/// ログイン1回ぶん。`url` を `ASWebAuthenticationSession` で開き、戻ってきた URL を `GoogleTokenEndpoint.exchange` に渡す。
/// 途中で合言葉を盗まれても使えないように、毎回作る使い捨ての値（PKCE）を付ける。
public struct OAuthLogin: Sendable {
    /// 例 `com.googleusercontent.apps.<番号>:/oauth2redirect`。Google Cloud の iOS 用クライアントの逆順の名前。
    public let redirectURI: String
    /// 開く先。
    public let url: URL

    let verifier: Secret
    private let state: String

    /// `clientId` は Google Cloud の iOS 用クライアント。`redirectURI` とそろっていないと Google が断る。
    public init(clientId: String, redirectURI: String, origin: String = "https://accounts.google.com") throws {
        try self.init(
            clientId: clientId, redirectURI: redirectURI, origin: origin,
            verifier: Self.random(bytes: 32), state: Self.random(bytes: 16)
        )
    }

    init(clientId: String, redirectURI: String, origin: String, verifier: String, state: String) throws {
        self.redirectURI = redirectURI
        self.verifier = Secret(verifier)
        self.state = state
        let query = [
            ("client_id", clientId),
            ("redirect_uri", redirectURI),
            ("response_type", "code"),
            ("scope", YouTubeScopes.manage),
            ("code_challenge", Self.base64URL(SHA256.digest(Array(verifier.utf8)))),
            ("code_challenge_method", "S256"),
            ("state", state),
        ].map { "\($0.0)=\(formEncoded($0.1))" }.joined(separator: "&")
        guard let url = URL(string: "\(origin)/o/oauth2/v2/auth?\(query)") else { throw ContractError("ログインの URL を作れない") }
        self.url = url
    }

    /// 戻ってきた URL から合言葉を取り出す。利用者がやめたとき・別のログインの結果のときは `unauthorized`。
    func code(from callback: URL) throws -> Secret {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        guard value("state") == state else { throw LiveApiError(.unauthorized, reason: "stateMismatch") }
        guard let code = value("code"), !code.isEmpty else {
            throw LiveApiError(.unauthorized, reason: value("error") == "access_denied" ? "accessDenied" : "noCode")
        }
        return Secret(code)
    }

    private static func random(bytes count: Int) -> String {
        // SystemRandomNumberGenerator は、どちらの OS でも暗号に使える乱数。
        var generator = SystemRandomNumberGenerator()
        return base64URL((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    static func base64URL(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
