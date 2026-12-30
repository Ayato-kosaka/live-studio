import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LiveCore
import LiveCoreTesting
import LiveMediaCore
import LiveStream
import LiveStreamTesting
import Synchronization
import Testing
@testable import LiveApp

/// 仕様7章の E2E の道を、画面が押すのと同じ頼みでたどる。相手は `tools/stand`（擬似 YouTube と、本物の RTMP 受信サーバー）。
///
/// 仮のものは、カメラから符号化までだけ（本物の符号化器で作った素材を、実際の速さで流す）。通信・ログイン・配信枠・コメント・
/// 送信・つなぎ直し・記録は、アプリと同じ組み立ての本物。Mac の無い所でも、iPhone の側の流れを端から端まで確かめられる。
/// `tools/e2e-ios.sh` が相手を起こして `LC_STAND` を渡す。渡されなければ飛ばす。
@MainActor
@Suite(.enabled(if: Stand.address != nil), .timeLimit(.minutes(5)))
struct StandTests {
    private let title = "朝の散歩"
    private let comment = "おはようございます"

    @Test func fromTheFirstLaunchToTheRecap() async throws {
        let stand = try Stand(#require(Stand.address.flatMap(URL.init(string:))))
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("stand-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: place) }
        let engine = FakeEngine(clock: SystemLiveClock())
        let player = try Player(engine)
        defer { player.stop() }
        var configuration = AppConfiguration()
        let first = try await stand.state()
        configuration.stand = AppConfiguration.Stand(youtube: first.youtube, accessToken: Secret(first.accessToken))
        let model = await AppModel(AppServices.assemble(
            configuration, app: AppInfo(version: "1.0.0", build: 1, deviceModel: "iPhone12,3", osVersion: "iOS 18.0"), legal: ModelApp.legal, osMajor: 18, directory: place,
            platform: AppPlatform(
                transport: URLSessionTransport(), device: FakeDevice(), host: FakeHost(), vault: MemoryVault(), makeEngine: { _, _ in engine },
                makePublisher: { RtmpStreamPublisher(clock: $0, channels: PosixChannel.Factory()) }, consent: { _, _ in nil }
            )
        ))

        model.consent()
        #expect(!model.canStart, "題と、子ども向けかどうかを決めるまでは始められない")
        model.change { [title] in ($0.title, $0.madeForKids) = (title, false) }
        try await until("ログインが届かない") { model.canStart }
        let startedAt = ContinuousClock.now
        #expect(model.start() == true)
        try await until("始まらない") { model.status.stage == .live }
        try await until("映像が届いて、配信枠が始まらない") { try await stand.state().isLive }

        try await until("コメントを読み始めない") { model.chat.connection == .live }
        try await stand.post("comment", ["author": "視聴者A", "text": comment])
        try await stand.post("support", ["author": "視聴者B", "text": "応援しています"])
        try await until("コメントが届かない") { model.comments.count == 2 }
        let picked = try #require(model.comments.first { $0.body == comment })
        model.pin(picked)
        try await until("固定した中身が映像の側に渡らない") { engine.told.withLock { $0.overlay.pinnedComment?.body == comment } }

        try await Task.sleep(for: .seconds(6))
        try await stand.post("down")
        try await until("切れたと分からない") { if case .reconnecting = model.status.publish { true } else { false } }
        try await until("相手から、切れて見えない") { try await !stand.state().receiving }
        #expect(try await stand.state().statuses == ["live"], "回線が切れても、配信枠は終わらない")
        try await stand.post("comment", ["author": "視聴者C", "text": "映像が止まった"])
        try await until("切れているあいだのコメントが届かない") { model.comments.contains { $0.body == "映像が止まった" } }
        try await stand.post("up")
        try await until("同じ枠につなぎ直さない") { try await stand.state().isLive && model.status.publish.isLive }
        try await Task.sleep(for: .seconds(6))

        model.end(completeBroadcast: true, sendingRest: false)
        try await until("まとめが出ない") { !model.recaps.isEmpty && model.status.stage == .preparing }
        let spent = ContinuousClock.now - startedAt
        #expect(try await stand.state().statuses == ["complete"])
        let recap = try #require(model.recaps.first)
        #expect(recap.title == title && recap.leftOpenBroadcastId == nil)
        #expect(recap.summary.disconnects >= 1 && recap.summary.chatReceived == 3)
        let exported = try await String(decoding: Data(contentsOf: #require(model.exportRecord(recap))), as: UTF8.self)
        #expect(exported.contains("{"))
        for secret in [first.accessToken, "fake-key-", comment, "視聴者A"] { #expect(!exported.contains(secret), "書き出しに \(secret) が入っている") }
        try await check(stand.report(), spent: spent)
        model.close()
        await model.services.controller.close()
    }

    private func check(_ report: Stand.Report, spent: Duration) {
        #expect(report.parts.count >= 2, "切れる前と後で、2回つながる")
        for part in report.parts {
            #expect(part.streams.count == 2 && part.streams.contains("h264|480|848") && part.streams.contains { $0.hasPrefix("aac|48000|") })
            #expect(part.videoFrames > 0 && part.audioFrames > 0 && part.startsWithKeyFrame && part.timesMoveForward, "\(part)")
            #expect(part.decodeErrors == "")
        }
        for (before, next) in zip(report.parts, report.parts.dropFirst()) {
            #expect(next.firstMs > before.lastMs, "つなぎ直しても、時刻は戻らない")
        }
        // 時刻が前へ進むだけでは、実際より速く進んでいても気付けない。
        if let first = report.parts.first, let last = report.parts.last {
            #expect(.milliseconds(last.lastMs - first.firstMs) < spent + .seconds(2), "受けた時刻が、実際の長さより先へ行かない")
        }
    }

    private func until(_ what: Comment, at location: SourceLocation = #_sourceLocation, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<600 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record(what, sourceLocation: location)
        throw CancellationError()
    }
}

/// 撮影の代わり。エンジンが動いているあいだ、素材を実際の速さでくり返し渡す。時刻は戻さない。
private final class Player: Sendable {
    private let task: Task<Void, Never>

    init(_ engine: FakeEngine) throws {
        let clip = try Clip.make(width: 480, height: 848, seconds: 4, kbps: 1_500)
        task = Task.detached {
            var known: [ObjectIdentifier] = []
            let from = engine.clock.monotonicMs()
            for lap in 0... {
                let laterUs = Int64(lap) * 4_000_000
                for frame in clip.frames {
                    let dueMs = (frame.ptsUs + laterUs) / 1_000 - (engine.clock.monotonicMs() - from)
                    if dueMs > 0 { try? await Task.sleep(for: .milliseconds(dueMs)) }
                    if Task.isCancelled { return }
                    let sinks = engine.state.value.isRunning ? engine.told.withLock { $0.sinks } : []
                    // 途中で足された受け手にも、形を先に伝える。
                    for sink in sinks where !known.contains(ObjectIdentifier(sink)) {
                        sink.onVideoFormat(clip.video)
                        sink.onAudioFormat(clip.audio)
                    }
                    known = sinks.map(ObjectIdentifier.init)
                    guard !sinks.isEmpty, let now = try? EncodedFrame(
                        kind: frame.kind, data: frame.data, ptsUs: frame.ptsUs + laterUs, isKeyFrame: frame.isKeyFrame
                    ) else { continue }
                    for sink in sinks { sink.onFrame(now) }
                }
            }
        }
    }

    func stop() { task.cancel() }
}

/// 相手を動かす口。使い方は `tools/stand` の `LiveStand`。
private struct Stand {
    static var address: String? { ProcessInfo.processInfo.environment["LC_STAND"] }

    struct State: Decodable {
        struct Broadcast: Decodable { let status: String }

        let youtube: String
        let accessToken: String
        let receiving: Bool
        let broadcasts: [Broadcast]

        var statuses: [String] { broadcasts.map(\.status) }
        var isLive: Bool { receiving && statuses == ["live"] }
    }

    struct Report: Decodable {
        struct Part: Decodable {
            let streams: [String]
            let videoFrames, audioFrames, firstMs, lastMs: Int
            let startsWithKeyFrame, timesMoveForward: Bool
            let decodeErrors: String
        }

        let parts: [Part]
    }

    let url: URL
    init(_ url: URL) { self.url = url }

    func state() async throws -> State { try await call("GET", "state") }
    func report() async throws -> Report { try await call("GET", "report") }

    func post(_ path: String, _ query: [String: String] = [:]) async throws {
        struct Answer: Decodable {}
        _ = try await call("POST", path, query) as Answer
    }

    private func call<Reply: Decodable>(_ method: String, _ path: String, _ query: [String: String] = [:]) async throws -> Reply {
        var parts = try #require(URLComponents(url: url.appendingPathComponent(path), resolvingAgainstBaseURL: false))
        if !query.isEmpty { parts.queryItems = query.map(URLQueryItem.init) }
        // 映像を調べるのに時間がかかる。
        var request = URLRequest(url: try #require(parts.url), timeoutInterval: 120)
        request.httpMethod = method
        let (body, response) = try await URLSession.shared.data(for: request)
        try #require((response as? HTTPURLResponse)?.statusCode == 200, "\(method) \(path): \(String(decoding: body, as: UTF8.self))")
        return try JSONDecoder().decode(Reply.self, from: body)
    }
}
