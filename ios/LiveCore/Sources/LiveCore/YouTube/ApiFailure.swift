import Foundation

/// Google の API が返した失敗。サーバーの文は使わず、理由の名前だけを持つ（文に何が入るかは、こちらで決められないため）。
struct ApiFailure: Equatable, Sendable {
    let status: Int
    let reason: String?
    var retryAfterMs: Int64?

    /// 失敗の応答を読む。形は `{"error":{"code":403,"errors":[{"reason":"quotaExceeded"}]}}`。
    /// streamList は全体を配列に包んで返すことがあるので、`[{"error":…}]` も読む。読めなければ状態の番号だけにする。
    static func parse(status: Int, body: Data, retryAfter: String? = nil) -> ApiFailure {
        let root = JSONValue.parse(body) ?? .null
        return ApiFailure(root.array.first ?? root, status: status, retryAfter: retryAfter)
    }

    init(_ root: JSONValue, status: Int, retryAfter: String? = nil) {
        let error = root["error"]
        let detail = error["details"].array.lazy.compactMap { $0["reason"].text }.first
        let listed = error["errors"].array.lazy.compactMap { $0["reason"].text }.first
        // 鍵が違うときは errors が "badRequest" としか言わず、details に本当の理由が入る。認可の口だけは error が文字。
        let reason = detail == "API_KEY_INVALID" ? detail : listed ?? detail ?? error.text
        self.status = error["code"].int64.flatMap { Int(exactly: $0) } ?? status
        self.reason = reason.flatMap { Self.isName($0) ? $0 : nil }
        retryAfterMs = retryAfter
            .flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
            .flatMap { (0...86_400).contains($0) ? $0 * 1_000 : nil }
    }

    /// 理由の名前は https://developers.google.com/youtube/v3/live/docs/errors （2026-12-30 確認）。
    var kind: LiveApiError.Kind {
        switch reason {
        case "quotaExceeded", "dailyLimitExceeded":
            return .quotaExceeded
        case "rateLimitExceeded", "userRateLimitExceeded", "userRequestsExceedRateLimit":
            return .rateLimited
        case "liveStreamingNotEnabled", "livePermissionBlocked":
            return .liveNotEnabled
        case "API_KEY_INVALID":
            return .unauthorized
        case "errorStreamInactive", "invalidTransition", "redundantTransition", "modificationNotAllowed",
             "liveBroadcastBindingNotAllowed", "MODIFICATION_NOT_ALLOWED", "broadcastNotStreaming",
             "liveBroadcastDeletionNotAllowed",
             // 理由の分類は「回数の上限」だが、待っても変わらない。ほかの配信を終えないと始められない。
             "concurrentBroadcastsExceedLimit", "sharedIngestionBroadcastsExceedLimit":
            return .invalidTransition
        default:
            break
        }
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404, 410: return .notFound
        case 429: return .rateLimited
        case 408: return .transient
        case 501: return .invalidRequest
        // 3xx は API が返さない。公衆 Wi-Fi のログイン画面へ送られているときで、つながり直せば直る。
        case 300...399, 500...599: return .transient
        default: return .invalidRequest
        }
    }

    var asLiveApiError: LiveApiError { LiveApiError(kind, reason: reason ?? "http\(status)") }

    private static func isName(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: "."): true
            default: false
            }
        }
    }
}
