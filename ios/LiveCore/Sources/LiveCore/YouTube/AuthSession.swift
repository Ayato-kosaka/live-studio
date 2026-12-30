/// 秘密の文字列。ログや例外の文に出ないように、文字にしても中身を見せない。
public struct Secret: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let value: String

    public init(_ value: String) {
        self.value = value
    }

    public var description: String { "***" }
    public var debugDescription: String { "***" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public enum AuthState: String, Sendable {
    case signedOut = "SIGNED_OUT"
    case signedIn = "SIGNED_IN"
    case expired = "EXPIRED"
}

/// ログインの状態と、API に付ける認可。ログイン画面を開くのは App の側（`ASWebAuthenticationSession`。埋め込みのブラウザは禁止）。
///
/// 実装が守ること:
/// - 更新用の認可は OS の鍵の置き場（Keychain）で暗号化して持つ。平文で書かない
/// - 期限の前に自動で更新する。同時に何度呼ばれても、更新の要求は1つにまとめる
/// - ログインしていなくても、配信キーを入れれば配信できる（F-02）。ここが動かなくても送信を止めない
public protocol AuthSession: Sendable {
    var state: StateValue<AuthState> { get }

    /// 使える認可を返す。必要なら更新する。ログインしていない・更新を拒まれたら `LiveApiError`（`unauthorized`）。
    func accessToken() async throws -> Secret

    /// `token` が 401 で拒まれたときに呼ぶ。次の `accessToken()` で取り直す。古い値で呼ばれたら何もしない。
    func invalidate(_ token: Secret)

    /// 端末の認可を消し、Google 側の許可も取り消す。取り消しの通信に失敗しても、端末の分は必ず消す。
    func signOut() async
}
