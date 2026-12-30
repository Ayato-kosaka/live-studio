import Foundation

public enum YouTubeOrigin {
    /// 本番の接続先。試験では擬似 YouTube の URL に替える。
    public static let api = "https://youtube.googleapis.com"
}

typealias Query = [(name: String, value: String?)]

/// 値が nil の項目は書かない。
func apiURL(origin: String, path: String, query: Query, upload: Bool = false) -> String {
    let items = query.compactMap { item in item.value.map { "\(item.name)=\(formEncoded($0))" } }
    let base = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
    return "\(base)\(upload ? "/upload" : "")/youtube/v3/\(path)?\(items.joined(separator: "&"))"
}

/// `&`・`=`・`+`・日本語なども含めて、値として安全な文字だけにする。
func formEncoded(_ value: String) -> String {
    var out = ""
    for byte in value.utf8 {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
            out.unicodeScalars.append(UnicodeScalar(byte))
        default:
            out += "%" + (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true)
        }
    }
    return out
}

/// 配信枠などの、1回で終わる要求。割り当ての記録・401 のやり直し・失敗の言い換えを、ここにまとめる。
struct YouTubeHTTP: Sendable {
    private static let readRetryMs: [Int64] = [500, 1_500]

    /// 細い回線でも絵を送り切れるだけの上限。
    private static let uploadTimeoutMs: Int64 = 90_000

    /// 200 なのに読めない応答。書く要求なら、書けたかどうかが分からない。
    static let malformed = LiveApiError(.transient, reason: "malformedResponse")

    let transport: any HTTPTransport
    let credential: ApiCredential
    let quota: any QuotaLedger
    let origin: String
    let clock: any LiveClock

    /// 読むだけの要求。一時的な失敗は、間を空けて2回までやり直す。
    func get(_ method: ApiMethod, _ path: String, _ query: Query) async throws -> JSONValue {
        for waitMs in Self.readRetryMs {
            do {
                return try await send(method, .get, path, query, nil)
            } catch let error as LiveApiError where error.kind == .transient {
                try await clock.sleep(ms: waitMs)
            }
        }
        return try await send(method, .get, path, query, nil)
    }

    /// 書く要求。結果が分からない失敗でも送り直さない。応答の本文が無ければ空のオブジェクト。
    func write(_ method: ApiMethod, _ http: HTTPMethod, _ path: String, _ query: Query, body: JSONValue? = nil) async throws -> JSONValue {
        try await send(method, http, path, query, body)
    }

    /// 絵などをそのまま送る。送り直さないのは `write` と同じ。
    func upload(_ method: ApiMethod, _ path: String, _ query: Query, data: Data, contentType: String) async throws {
        _ = try await send(method, url: apiURL(origin: origin, path: path, query: query, upload: true)) { url, headers in
            HTTPRequest(
                method: .post, url: url, headers: headers, body: data, contentType: contentType,
                readTimeoutMs: Self.uploadTimeoutMs, totalTimeoutMs: Self.uploadTimeoutMs
            )
        }
    }

    private func send(_ method: ApiMethod, _ http: HTTPMethod, _ path: String, _ query: Query, _ body: JSONValue?) async throws -> JSONValue {
        let payload = try body?.data()
        return try await send(method, url: apiURL(origin: origin, path: path, query: query)) { url, headers in
            HTTPRequest(method: http, url: url, headers: headers, body: payload)
        }
    }

    private func send(
        _ method: ApiMethod, url: String, _ request: (String, [String: String]) -> HTTPRequest
    ) async throws -> JSONValue {
        var renewed = false
        while true {
            let authorization = try await credential.authorize()
            quota.record(method)
            let response: HTTPResponse
            let data: Data
            do {
                response = try await transport.open(request(url, authorization.headers))
                data = try await response.data()
            } catch is HTTPFailure {
                throw LiveApiError(.transient, reason: "network")
            }
            if (200...299).contains(response.status) { return try Self.parse(data) }

            let failure = ApiFailure.parse(status: response.status, body: data, retryAfter: response.header("Retry-After"))
            switch failure.kind {
            case .unauthorized:
                authorization.rejected()
                // API キーは取り直せないので、やり直しても同じ。
                if renewed || credential.isKey { throw failure.asLiveApiError }
                renewed = true
            case .quotaExceeded:
                quota.markExhausted()
                throw failure.asLiveApiError
            default:
                throw failure.asLiveApiError
            }
        }
    }

    private static func parse(_ data: Data) throws -> JSONValue {
        if data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return .object([:]) }
        guard let root = JSONValue.parse(data), root.object != nil else { throw malformed }
        return root
    }
}
