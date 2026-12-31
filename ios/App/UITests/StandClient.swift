import Foundation
import XCTest

/// 端末の外の E2E の相手（`tools/stand`）を動かす口。使い方は `tools/stand` の `LiveStand`。
struct StandClient {
    struct State: Decodable {
        struct Broadcast: Decodable { let status: String }

        let youtube: String
        let accessToken: String
        let receiving: Bool
        /// 配信枠。作った順。
        let broadcasts: [Broadcast]

        var statuses: [String] { broadcasts.map(\.status) }
    }

    struct Report: Decodable {
        struct Part: Decodable {
            let streams: [String]
            let videoFrames, audioFrames, firstMs, lastMs: Int
            let startsWithKeyFrame, timesMoveForward: Bool
            let decodeErrors: String
        }

        let unitsUsed: Int
        let parts: [Part]
    }

    let url: URL

    func state() throws -> State { try call("GET", "state") }
    func report() throws -> Report { try call("GET", "report") }
    func comment(_ author: String, _ text: String) throws { _ = try call("POST", "comment", ["author": author, "text": text]) as Answer }
    func support(_ author: String, _ text: String, yen: Int = 500) throws { _ = try call("POST", "support", ["author": author, "text": text, "yen": "\(yen)"]) as Answer }
    /// 映像の回線を切って、つなげなくする。
    func down() throws { _ = try call("POST", "down") as Answer }
    func up() throws { _ = try call("POST", "up") as Answer }

    private struct Answer: Decodable {}

    /// 返事が届くまで待たせるあいだの置き場。
    private final class Box: @unchecked Sendable { var result: Result<Data, any Error> = .failure(URLError(.unknown)) }

    private func call<Reply: Decodable>(_ method: String, _ path: String, _ query: [String: String] = [:]) throws -> Reply {
        var parts = try XCTUnwrap(URLComponents(url: url.appendingPathComponent(path), resolvingAgainstBaseURL: false))
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        // 映像を調べるのに時間がかかる。
        var request = URLRequest(url: try XCTUnwrap(parts.url), timeoutInterval: 120)
        request.httpMethod = method
        let (box, done) = (Box(), DispatchSemaphore(value: 0))
        URLSession.shared.dataTask(with: request) { data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode
            box.result = code == 200 ? .success(data ?? Data()) : .failure(error ?? NSError(
                domain: "stand \(method) \(path)", code: code ?? 0, userInfo: [NSLocalizedDescriptionKey: data.map { String(decoding: $0, as: UTF8.self) } ?? ""]
            ))
            done.signal()
        }.resume()
        done.wait()
        return try JSONDecoder().decode(Reply.self, from: box.result.get())
    }
}
