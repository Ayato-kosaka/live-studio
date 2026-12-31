import LiveCore
import LiveMediaCore
import Testing
@testable import LiveApp

/// 熱の知らせが、実際に落としたものと、利用者が使っているものだけを言うこと。文は Android（`HeatCutsTest.kt`）と同じ。
struct HeatCutsTests {
    private let target = try! QualityTarget(resolution: .p1080, fps: 30, videoBitrateKbps: 6_000)
    private let camera = Scene(id: "a", name: "場面", layers: [.camera(.init(id: "camera"))])
    private let slim = with(EffectSettings()) { $0.shape = FaceShape { $0.slim = 0.5 } }
    private let all = with(EffectSettings()) {
        $0.smoothing = 0.5
        $0.shape = FaceShape { $0.slim = 0.5 }
        $0.makeup = Makeup("rose")
        $0.accessory = "glasses"
    }

    private static func with<T>(_ value: T, _ change: (inout T) -> Void) -> T {
        var next = value
        change(&next)
        return next
    }

    /// 本物の自動制御に、`status` を `seconds` 秒続けて渡す。
    private func quality(_ status: ThermalStatus, seconds: Int64 = 0, target: QualityTarget? = nil) throws -> QualityState {
        var control = DefaultQualityController(config: try QualityConfig(target: target ?? self.target))
        for s in stride(from: 0, through: seconds, by: 10) { _ = control.accept(.thermal(ThermalInput(atMs: s * 1_000, status: status))) }
        return control.state
    }

    private func onAir(
        _ quality: QualityState, _ effects: EffectSettings = EffectSettings(), scene: Scene? = nil, inset: HeldInset? = nil, target: QualityTarget? = nil
    ) -> LiveStatus {
        var status = LiveStatus()
        status.stage = .live
        status.engine = .running(startedAtMs: 0)
        status.publish = .live(sinceMs: 0, reconnects: 0)
        status.quality = quality
        status.heat = heatCuts(quality, target: target ?? self.target, effects: effects, scene: scene ?? camera, inset: inset)
        return status
    }

    @Test func saysNothingWhenNothingChanged() throws {
        for status in [ThermalStatus.none, .light] { #expect(onAir(try quality(status, seconds: 30), all).heatText == nil) }
        // 60秒続くと、飾りとメイクだけを消す。使っていない人には何も起きていない。
        let warm = try quality(.moderate, seconds: 300)
        #expect(warm.limits.contains(.thermal))
        let idle = onAir(warm)
        #expect(idle.heatText == nil && dimLines(idle).isEmpty)
        var device = DeviceState()
        device.online = true
        #expect(liveNotices(status: idle, device: device, chat: nil).isEmpty)
        #expect(onAir(warm, slim).heatText == nil)
        #expect(onAir(warm, all).heatText == "本体が温まってきたので、飾り・メイクを止めています。")
    }

    @Test func namesOnlyWhatIsUsed() throws {
        let hot = try quality(.severe)
        #expect(onAir(hot).heatText == "本体が熱いので、24コマに下げています。")
        #expect(onAir(hot, slim).heatText == "本体が熱いので、24コマに下げています。", "顔の形はまだ残る")
        #expect(onAir(hot, all).heatText == "本体が熱いので、24コマに下げ、飾り・メイク・肌の補正を止めています。")
        #expect(onAir(hot, all, scene: Scene(id: "b", name: "b", layers: [])).heatText == "本体が熱いので、24コマに下げています。", "カメラを置いていない")
        let captioned = try camera.addingLayer(.captions(.init(id: "c", frame: Frame(x: 0, y: 0, width: 1, height: 0.2))))
        #expect(onAir(hot, scene: captioned, inset: .photo).heatText == "本体が熱いので、24コマに下げ、字幕を止め、小窓を写真にしています。")
        #expect(onAir(hot, inset: .missing).heatText == "本体が熱いので、24コマに下げ、小窓を止めています。")
        #expect(onAir(try quality(.severe, seconds: 120)).heatText == "本体が熱いので、720p・24コマに下げています。")
        #expect(onAir(try quality(.critical), all).heatText == "本体が熱いので、480p・15コマに下げ、顔の補正を止めています。")
        #expect(onAir(try quality(.critical), slim).heatText == "本体が熱いので、480p・15コマに下げ、顔の形の補正を止めています。")
    }

    @Test func aSmallPictureIsNotCalledLowered() throws {
        let small = try QualityTarget(resolution: .p480, fps: 15, videoBitrateKbps: 1_000)
        #expect(onAir(try quality(.critical, target: small), target: small).heatText == nil)
    }

    @Test func theNetworkIsNotBlamedOnHeat() throws {
        var control = DefaultQualityController(config: try QualityConfig(target: target))
        _ = control.accept(.thermal(ThermalInput(atMs: 0, status: .light)))
        for s in Int64(1)...120 {
            _ = control.accept(.network(NetworkInput(atMs: s * 1_000, connected: true, queuedMs: 5_000, queuedBytes: 1_000_000, sentKbps: 100)))
        }
        let status = onAir(control.state)
        #expect(control.state.fps == 15 && status.heatText == nil)
        #expect(liveNotices(status: status, device: DeviceState(), chat: nil).map(\.text) == ["回線が細いので、画質を下げています。"])
    }

    @Test func aStalledChatIsToldOnlyWhileSending() throws {
        var status = onAir(try quality(.none))
        status.chatStalled = true
        #expect(liveNotices(status: status, device: DeviceState(), chat: .retrying).map(\.text) == ["コメントを読み直しています。配信は続いています。"])
        status.publish = .connecting
        #expect(liveNotices(status: status, device: DeviceState(), chat: .retrying).count == 1, "つなぎ直しの知らせだけ")
        #expect(status.chatStalledText == "コメントを読み直しています。")
    }
}
