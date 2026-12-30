import Foundation
import LiveCoreTesting
import Synchronization
import Testing

@testable import LiveCore

/// この端末の中の本物の HTTP で確かめる。時刻も実時間。
@Suite("HTTP の口")
struct URLSessionTransportTests {
    private let transport = URLSessionTransport()

    private func get(_ url: String, readMs: Int64 = 30_000, totalMs: Int64 = 60_000) -> HTTPRequest {
        HTTPRequest(method: .get, url: url, headers: ["X-Test": "1"], readTimeoutMs: readMs, totalTimeoutMs: totalMs)
    }

    @Test func 要求の中身がそのまま届き_失敗の番号も応答として返る() async throws {
        let seen = Box<[LoopbackServer.Request]>([])
        let server = try LoopbackServer { request, response in
            seen.value.withLock { $0.append(request) }
            try response.reply(request.method == "GET" ? 200 : 403, #"{"ok":1}"#, headers: ["Retry-After": "7"])
        }
        let ok = try await transport.open(get(apiURL(origin: server.origin, path: "a", query: [("q", "あ&b=+"), ("none", nil)])))
        #expect(ok.status == 200)
        #expect(try await ok.data() == Data(#"{"ok":1}"#.utf8))
        let refused = try await transport.open(HTTPRequest(method: .post, url: "\(server.origin)/b", body: Data("本文".utf8)))
        #expect(refused.status == 403)
        #expect(refused.header("retry-AFTER") == "7")
        _ = try await refused.data()
        let requests = seen.value.withLock { $0 }
        try #require(requests.count == 2)
        #expect(requests[0].path == "/youtube/v3/a")
        #expect(requests[0].query == ["q": "あ&b=+"])
        #expect(requests[0].headers["x-test"] == "1")
        #expect(requests[1].body == Data("本文".utf8))
        #expect(requests[1].headers["content-type"] == "application/json; charset=utf-8")
    }

    @Test func 届いた分から順に渡し_最後まで溜めない() async throws {
        let release = DispatchSemaphore(value: 0)
        let server = try LoopbackServer { _, response in
            try response.head(200)
            try response.send(Data(String(repeating: "a", count: 2_000).utf8))
            // 1つ目が読まれるまで、次を送らない。溜めてから渡す実装なら、ここで止まって時間切れになる。
            _ = release.wait(timeout: .now() + 40)
            try response.send(Data("b".utf8))
            try response.end()
        }
        var text = ""
        for try await chunk in try await transport.open(get(server.origin)).body {
            text += String(decoding: chunk, as: UTF8.self)
            if text.count >= 2_000 { release.signal() }
        }
        #expect(text.count == 2_001)
    }

    @Test func 黙ったら時間切れ_届き続けても全体の上限で切る() async throws {
        let server = try LoopbackServer { request, response in
            if request.path == "/silent" { Thread.sleep(forTimeInterval: 3) }
            try response.head(200)
            for _ in 0..<60 {
                try response.send(Data("x".utf8))
                Thread.sleep(forTimeInterval: request.path == "/drip" ? 0.05 : 3)
            }
        }
        for (path, readMs, totalMs) in [("/silent", Int64(200), Int64(9_000)), ("/stop", 200, 9_000), ("/drip", 2_000, 400)] {
            let started = ContinuousClock.now
            await #expect(throws: HTTPFailure.timedOut, "\(path)") {
                try await self.transport.open(self.get(server.origin + path, readMs: readMs, totalMs: totalMs)).data()
            }
            #expect(ContinuousClock.now - started < .seconds(6), "\(path)")
        }
    }

    @Test func 途中で切れた応答を_最後まで届いたとみなさない() async throws {
        let server = try LoopbackServer { _, response in
            try response.head(200)
            try response.send(Data("{".utf8))
        }
        await #expect(throws: HTTPFailure.connection) { try await self.transport.open(self.get(server.origin)).data() }
        server.stop()
        await #expect(throws: HTTPFailure.connection) { try await self.transport.open(self.get(server.origin)) }
        await #expect(throws: HTTPFailure.connection) { try await self.transport.open(self.get("")) }
    }

    @Test func リダイレクトを追わない() async throws {
        let paths = Box<[String]>([])
        let server = try LoopbackServer { request, response in
            paths.value.withLock { $0.append(request.path) }
            try response.reply(302, "", headers: ["Location": "/login"])
        }
        let response = try await transport.open(get("\(server.origin)/api"))
        #expect(response.status == 302)
        #expect(paths.value.withLock { $0 } == ["/api"])
    }

    @Test func 取り消したら_接続を閉じる() async throws {
        let closed = Counter()
        let opened = Counter()
        let server = try LoopbackServer { _, response in
            try response.head(200)
            try response.send(Data(String(repeating: "x", count: 1_000).utf8))
            opened.add()
            for _ in 0..<2_000 where !response.isClosedByPeer { Thread.sleep(forTimeInterval: 0.01) }
            if response.isClosedByPeer { closed.add() }
        }
        let transport = transport
        let request = get(server.origin, readMs: 60_000, totalMs: 60_000)
        let reading = Task { try await transport.open(request).data() }
        while opened.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
        // 読むのをやめて手放したときも閉じる。
        for try await _ in try await transport.open(request).body { break }
        let deadline = ContinuousClock.now + .seconds(20)
        while closed.count < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(closed.count == 2)
    }

    @Test func 大きすぎる応答は_読むのをやめる() async throws {
        let server = try LoopbackServer { _, response in try response.reply(200, String(repeating: "x", count: 100_000)) }
        await #expect(throws: HTTPFailure.tooLarge) { try await self.transport.open(self.get(server.origin)).data(maxBytes: 50_000) }
    }

    @Test func 要求は文字にしても_認可と問い合わせを出さない() {
        let request = HTTPRequest(
            method: .get, url: "https://x.invalid/a?id=do-not-leak", headers: ["Authorization": "Bearer do-not-leak"], body: Data("do-not-leak".utf8)
        )
        var dumped = ""
        dump(request, to: &dumped)
        #expect("\(request)" == "GET https://x.invalid/a")
        #expect(!dumped.contains("do-not-leak"))
    }
}
