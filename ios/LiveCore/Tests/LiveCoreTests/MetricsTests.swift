import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("計測の記録")
struct MetricsTests {
    private let folder: TemporaryFolder

    init() throws { folder = try TemporaryFolder() }

    private var directory: SessionLogDirectory { SessionLogDirectory(directory: folder.url) }
    private var file: URL { folder.url.appendingPathComponent("s-1.jsonl") }
    private var out: URL { folder.url.appendingPathComponent("out.json") }

    private func header(_ id: String = "s-1", at: Int64 = 1_798_452_000_000) -> SessionHeader {
        SessionHeader(sessionId: id, startedAtEpochMs: at, deviceModel: "test", osVersion: "0", appVersion: "1.0.0")
    }

    private func exported(_ export: (URL) async throws -> Void) async throws -> JSONValue {
        try await export(out)
        return try #require(JSONValue.parse(Data(contentsOf: out)))
    }

    @Test func 書いた行が読め_書き出しは1つのJSONになる() async throws {
        let log = try directory.create(header())
        log.mark(SessionMark(atMs: 0, kind: .streamStarted))
        for n in 1...100 { log.append(metricSample(n)) }
        let summary = await log.finish()
        #expect(summary.sampleCount == 100)
        #expect(try await directory.summary(sessionId: "s-1") == summary)
        let json = try await exported { try await log.export(to: $0) }
        #expect(json.object?.keys.sorted() == ["header", "records", "summary"])
        #expect(json["records"].array.count == 101)
        #expect(try await exported { try await self.directory.export(sessionId: "s-1", to: $0) } == json)
        #expect(log.isHealthy)
        #expect(try folder.names() == ["out.json", "s-1.jsonl"])
    }

    @Test func 配信中でも書き出せ_閉じたあとの行は無視する() async throws {
        let log = try directory.create(header())
        for n in 1...50 { log.append(metricSample(n)) }
        #expect(try await exported { try await log.export(to: $0) }["records"].array.count == 50)
        log.append(metricSample(51))
        let first = await log.finish()
        #expect(first.sampleCount == 51)
        log.append(metricSample(52))
        log.mark(SessionMark(atMs: 3_000, kind: .error))
        #expect(await log.finish() == first)
        #expect(log.isHealthy)
    }

    @Test func 途中で切れた最後の行だけを捨てる() async throws {
        let log = try directory.create(header())
        for n in 1...10 { log.append(metricSample(n)) }
        _ = await log.finish()
        try Data(contentsOf: file).dropLast(40).write(to: file)
        #expect(try await directory.summary(sessionId: "s-1").sampleCount == 9)
        #expect(try await exported { try await self.directory.export(sessionId: "s-1", to: $0) }["records"].array.count == 9)
    }

    @Test func 書けなくても投げず_まとめの数は最後まで正しい() async throws {
        let blocked = folder.url.appendingPathComponent("not-a-directory")
        try Data().write(to: blocked)
        let log = try SessionLogDirectory(directory: blocked).create(header())
        for n in 1...20 { log.append(metricSample(n)) }
        #expect(await log.finish().sampleCount == 20)
        #expect(!log.isHealthy)
        #expect(try await exported { try await log.export(to: $0) }["records"].array == [])
    }

    @Test func 同じ番号の前の記録を_上書きしない() async throws {
        for healthy in [true, false] {
            let log = try directory.create(header())
            log.append(metricSample(1))
            _ = await log.finish()
            #expect(log.isHealthy == healthy)
        }
        #expect(try await directory.summary(sessionId: "s-1").sampleCount == 1)
    }

    @Test func 数でない値と_URLを残さない() async throws {
        let log = try directory.create(header())
        var sample = metricSample(1)
        (sample.headroom, sample.encodedFps, sample.cpuPercent) = (.nan, .nan, .infinity)
        log.append(sample)
        log.mark(SessionMark(atMs: 1_000, kind: .error, detail: "失敗 https://x.invalid/?key=do-not-leak " + String(repeating: "長", count: 500)))
        _ = await log.finish()
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(log.isHealthy)
        for word in ["do-not-leak", "headroom", "NaN", "nan"] { #expect(!text.contains(word)) }
        #expect(text.count < 1_500)
    }

    @Test func 書き出し先が壊れていたら_呼んだ側に知らせる() async throws {
        let log = try directory.create(header())
        _ = await log.finish()
        await #expect(throws: (any Error).self) { try await log.export(to: self.folder.url.appendingPathComponent("s-1.jsonl/out.json")) }
    }

    @Test func 記録は新しい順に並び_古いものから片づく() async throws {
        for n in 1...5 { _ = await (try directory.create(header("s-\(n)", at: Int64(n)))).finish() }
        try Data("x".utf8).write(to: folder.url.appendingPathComponent("broken.jsonl"))
        func ids() async -> [String] { await directory.list().map(\.sessionId) }
        #expect(await ids() == ["s-5", "s-4", "s-3", "s-2", "s-1"])
        await directory.prune(maxSessions: 3)
        #expect(await ids() == ["s-5", "s-4", "s-3"])
        await directory.prune(maxBytes: 1)
        #expect(await ids() == ["s-5"])
        try await directory.delete(sessionId: "s-5")
        #expect(await ids() == [])
    }

    @Test func 古い回からYouTubeの数だけを消し_熱と回線の計測は残す() async throws {
        for (id, at) in [("old", Int64(1)), ("new", 100)] {
            let log = try directory.create(header(id, at: at))
            var sample = metricSample(1)
            sample.viewers = 120
            sample.chatReceived = 7
            sample.batteryC = 38
            log.append(sample)
            log.mark(SessionMark(atMs: 1_500, kind: .featureOn, detail: "WIDGET"))
            _ = await log.finish()
        }
        await directory.forgetYouTube(startedBeforeEpochMs: 100)
        let old = try await directory.summary(sessionId: "old")
        #expect(old.peakViewers == nil && old.chatReceived == 0 && old.maxBatteryC == 38 && old.sampleCount == 1)
        let file = folder.url.appendingPathComponent("old.jsonl")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("viewers") && text.contains("WIDGET") && text.contains("withoutYouTube"))
        #expect(try await directory.summary(sessionId: "new").peakViewers == 120)
        await directory.forgetYouTube(startedBeforeEpochMs: .max)
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
        #expect(try await directory.summary(sessionId: "new").peakViewers == nil)
        #expect(try folder.names() == ["new.jsonl", "old.jsonl"])
    }

    @Test func 時計が進んでいた回と_書き直す途中で落ちた残りと_頭の壊れた回も消す() async throws {
        for (id, at) in [("ahead", Int64(9_000)), ("now", 500), ("one", 600)] {
            let log = try directory.create(header(id, at: at))
            var sample = metricSample(1)
            sample.viewers = 120
            log.append(sample)
            _ = await log.finish()
        }
        for name in ["now.jsonl.tmp", "broken.jsonl"] { try Data("viewers".utf8).write(to: folder.url.appendingPathComponent(name)) }
        await directory.forgetYouTube(startedBeforeEpochMs: 100, startedAfterEpochMs: 1_000)
        #expect(try await directory.summary(sessionId: "ahead").peakViewers == nil)
        #expect(try await directory.summary(sessionId: "now").peakViewers == 120)
        #expect(try folder.names() == ["ahead.jsonl", "broken.jsonl", "now.jsonl", "one.jsonl"], "頭の壊れた回は、期限の前かもしれない")
        await directory.forgetYouTube(sessionId: "one")
        await directory.forgetYouTube(sessionId: "missing")
        #expect(try await directory.summary(sessionId: "one").peakViewers == nil)
        #expect(try await directory.summary(sessionId: "now").peakViewers == 120)
        let old = Date(timeIntervalSince1970: 0)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.url.appendingPathComponent("broken.jsonl").path)
        await directory.forgetYouTube(startedBeforeEpochMs: 100)
        #expect(try folder.names() == ["ahead.jsonl", "now.jsonl", "one.jsonl"])
    }

    @Test func 置き場の外を指す番号は断る() {
        for id in ["../x", "a/b", "", ".", String(repeating: "a", count: 65)] {
            #expect(throws: ContractError.self, "\(id)") { try directory.create(header(id)) }
        }
    }

    /// 24時間・毎秒1行。
    @Test func 丸1日ぶんの記録でも_全部残りまとめられる() async throws {
        let lane = FileLane("day")
        let log = FileSessionLog(file: file, header: header(), lane: lane)
        for n in 1...86_400 {
            log.append(metricSample(n, kbps: 5_000 + n % 1_000))
            // 実際は1秒に1行。ここでは一気に入れるので、書き終わりをときどき待つ。
            if n % 500 == 0 { await lane.run {} }
        }
        let summary = await log.finish()
        #expect(log.isHealthy)
        #expect(summary.durationMs == 86_400_000 && summary.sampleCount == 86_400)
        #expect(try await directory.summary(sessionId: "s-1") == summary)
    }

    @Test func 列があふれたら_待たずに行をあきらめ_まとめは数え続ける() async throws {
        let gate = DispatchSemaphore(value: 0)
        let lane = FileLane("stuck")
        lane.enqueue { gate.wait() }
        let log = FileSessionLog(file: file, header: header(), lane: lane)
        for n in 1...1_000 { log.append(metricSample(n)) }
        #expect(!log.isHealthy)
        gate.signal()
        #expect(await log.finish().sampleCount == 1_000)
        #expect(try await directory.summary(sessionId: "s-1").sampleCount == 599)
    }

    // ---- 遠隔の停止 ----

    private let context = RemoteContext(platform: .ios, appVersion: "1.4.0", deviceModel: "iPhone17,1", osMajor: 26)

    @Test func JSONでないものが届いても_既定のまま() {
        for text in [nil, "", "<html>ログイン</html>", "{", "null", "3"] {
            #expect(RemoteConfigReader.read(text, context: context) == RemoteDecision(), "\(text ?? "nil")")
        }
    }

    /// 届いた設定のせいで配信を始められない、を起こさない。
    @Test func 途中で壊れた設定でも_おかしな値を返さない() async {
        let whole = Array(
            #"{"version":1,"revision":"r","disable":[{"feature":"BGM","maxAppVersion":"1.4"}],"#
                + #""thermal":{"warmBatteryC":38.5,"hotBatteryC":41,"hysteresisHeadroom":0.1},"widgetFps":10,"quotaPerDevice":20000}"#
        )
        for seed in 0..<5_000 {
            if seed % 100 == 0 { await Task.yield() }
            var r = SeededRandom(seed)
            var chars = whole
            for _ in 0..<Int.random(in: 1..<6, using: &r) { chars[Int.random(in: 0..<chars.count, using: &r)] = r.pick(Array("{}[]\",:09.-eE nul")) }
            let decision = RemoteConfigReader.read(String(chars), context: context)
            #expect((1...15).contains(decision.widgetFps) && decision.thermal.warmBatteryC >= 33, "seed=\(seed)")
            #expect((5_000...100_000).contains(decision.quotaPerDevice), "seed=\(seed)")
        }
    }

    @Test func 版の比べ方() throws {
        #expect(RemoteConfigReader.compareVersions("1.4", "1.4.0") == 0)
        #expect(try #require(RemoteConfigReader.compareVersions("1.10", "1.9.9")) > 0)
        #expect(try #require(RemoteConfigReader.compareVersions("0.9+build7", "1")) < 0)
        for bad in ["", "1.", "a", "1.2.3.4.5", "9999999"] { #expect(RemoteConfigReader.compareVersions(bad, "1.0") == nil, "\(bad)") }
    }
}
