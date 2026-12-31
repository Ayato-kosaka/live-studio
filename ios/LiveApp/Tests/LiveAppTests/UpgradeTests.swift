import Foundation
import LiveCore
import LiveCoreTesting
import LiveMediaCore
import Testing
@testable import LiveApp

/// 前の版が書いたファイル（`testdata/upgrade/`）に上書きしても、設定・場面・配信キー・記録が残ること。アプリと同じ組み立てで開く。
struct UpgradeTests {
    private static let savedAtEpochMs: Int64 = 1_798_001_000_000

    private struct NoTransport: HTTPTransport {
        func open(_ request: HTTPRequest) async throws -> HTTPResponse { throw URLError(.notConnectedToInternet) }
    }

    private func open(_ place: URL, _ vault: MemoryVault) async -> AppServices {
        let time = VirtualTime()
        time.advance(ms: Self.savedAtEpochMs - time.epochMs())
        return await AppServices.assemble(
            AppConfiguration(), app: AppInfo(version: "1.0.0", build: 1, deviceModel: "iPhone12,3", osVersion: "iOS 18.0"),
            legal: ModelApp.legal, osMajor: 18, directory: place,
            platform: AppPlatform(
                clock: time, transport: NoTransport(), device: FakeDevice(), host: FakeHost(), vault: vault,
                makeEngine: { FakeEngine(clock: $1) }, makePublisher: { FakePublisher(clock: $0, failure: nil, neverConnect: false) },
                consent: { _, _ in nil }
            )
        )
    }

    @Test func everythingChosenIn010IsKept() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("upgrade-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: place) }
        try FileManager.default.copyItem(at: ModelApp.repository.appendingPathComponent("testdata/upgrade/ios-0.1.0"), to: place)
        // キーチェーンの中身は、置き場の外にある。
        let held = place.appendingPathComponent("vault.json")
        let vault = MemoryVault()
        for (name, value) in try JSONDecoder().decode([String: String].self, from: Data(contentsOf: held)) { _ = vault.write(Data(value.utf8), name: name) }
        try FileManager.default.removeItem(at: held)

        let app = await open(place, vault)
        let settings = app.settings.value
        #expect(settings.destination == .streamKey && settings.title == "朝の散歩" && settings.privacy == .public && settings.madeForKids == false)
        #expect(settings.orientation == .landscape && settings.hevc && settings.keyFrameSec == 3 && settings.delaySec == 30)
        #expect(try settings.quality == QualityTarget(resolution: .p720, fps: 30, videoBitrateKbps: 4_000))
        #expect(settings.effects.smoothing == 0.3 && settings.effects.brightness == 0.1 && settings.effects.saturation == 0.05 && settings.effects.preset == "natural")
        #expect(!settings.stabilization && !settings.muteDuringCalls && !settings.showComments)
        #expect(settings.noiseReduction && settings.fillPreview && settings.autoRecord && settings.externalCamera)
        #expect(settings.recordSplitMinutes == 30 && settings.commentScale == 1.25 && settings.dimAfterMinutes == 3 && settings.readNotices == ["notice-1"])
        #expect(settings.mix.alert == 0.7 && settings.setup.description == "きょうの道のり")
        #expect(!settings.leftHanded && !settings.doubleTapFlips && settings.panelLight == .auto, "あとから足した設定は、初めの値になる")
        #expect(settings.consentVersion == 0, "同意は、まだ聞いていない")
        #expect(app.keys.hasKey.value && app.keys.load()?.value == "samp-lest-ream-key0-0001")
        #expect(app.keys.externalCameraKey().value == "samplecamera")

        let assets = app.assets.assets.value
        #expect(Dictionary(uniqueKeysWithValues: assets.map { ($0.name, $0.kind) }) == ["ロゴ": .image, "散歩の曲": .audio])
        let logo = try #require(assets.first { $0.kind == .image }?.id)
        #expect(settings.standbyImageId == logo && settings.bgm?.assetIds == assets.filter { $0.kind == .audio }.map(\.id))
        #expect(settings.bgm?.volume == 0.45 && settings.bgm?.loop == false && settings.bgm?.duckWhileSpeaking == false)
        #expect(app.assets.resolve(logo) != nil)

        let scenes = app.scenes.value
        #expect(scenes.activeSceneId == "walk" && scenes.scenes.map(\.name) == ["街歩き", "雑談"] && scenes.scenes.map(\.orientation) == [.portrait, .landscape])
        #expect(scenes.opening?.sceneId == "talk" && scenes.opening?.durationMs == 15_000)
        #expect(scenes.active?.layers.map(\.id) == ["camera", "pip", "logo", "text", "widget"])
        for layer in scenes.active?.layers ?? [] {
            switch layer {
            case .image(let image): #expect(image.assetId == logo)
            case .text(let text): #expect(text.text == "きょうの散歩")
            case .widget(let widget): #expect(widget.url == "https://widget.example/box?token=SAMPLE-TOKEN")
            default: continue
            }
        }
        let files = try #require(FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        for file in files {
            let content = (try? Data(contentsOf: file)) ?? Data()
            #expect(content.range(of: Data("SAMPLE-TOKEN".utf8)) == nil, "URL を平文で残さない: \(file.lastPathComponent)")
        }

        await app.history.loadInsights("old-1")
        let recap = try #require(app.history.recaps.value.first)
        #expect(app.history.recaps.value.count == 1 && recap.id == "old-1" && recap.title == "きのうの散歩" && recap.recordings == ["live-1.mp4"])
        #expect(recap.watchUrl == "https://www.youtube.com/watch?v=AAAAAAAAAAA" && recap.summary.averageKbps == 5_800 && recap.insights?.likes == 9)
        let interrupted = try #require(await app.controller.interrupted(), "途中の配信を続けられる")
        #expect(interrupted.sessionId == "old-2" && interrupted.broadcastId == "BBBBBBBBBBB" && interrupted.title == "途中の散歩")
        #expect(!files.contains { ["recaps.json", "open-session.json", "index.json"].contains($0.lastPathComponent) })
        await app.history.close()
    }
}
