/// 要求に付ける認可。
public enum ApiCredential: Sendable {
    /// ログインした利用者として呼ぶ。
    case user(any AuthSession)

    /// ログインなしで、公開の情報だけを読む。鍵はこのアプリに割り当てられたものを使う（利用者に鍵を入れさせない。YouTube の開発者規約）。
    ///
    /// `headers` は、鍵をアプリに限定したときに要るもの（iOS は `X-Ios-Bundle-Identifier`）。
    case key(Secret, headers: [String: String] = [:])

    var isKey: Bool {
        if case .key = self { true } else { false }
    }

    /// 鍵は URL に書かず見出しで送る。URL は、途中の機器や失敗の文に残りやすいため。
    func authorize() async throws -> Authorization {
        switch self {
        case .user(let session):
            let token = try await session.accessToken()
            return Authorization(headers: ["Authorization": "Bearer \(token.value)"]) { session.invalidate(token) }
        case .key(let key, let headers):
            return Authorization(headers: headers.merging(["X-Goog-Api-Key": key.value]) { $1 }) {}
        }
    }
}

/// 認可の見出しと、401 で拒まれたときに知らせる先。
struct Authorization: Sendable {
    let headers: [String: String]
    let rejected: @Sendable () -> Void
}
