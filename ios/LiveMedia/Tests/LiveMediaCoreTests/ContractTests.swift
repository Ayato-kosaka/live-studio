import Foundation
import LiveCore
import Testing
@testable import LiveMediaCore

@Suite struct ContractTests {
    private let quality = QualityState(
        thermalLevel: .normal, resolution: .p1080, fps: 30, videoBitrateKbps: 6_000, widgetFps: 15, beauty: .full, preview: .full
    )

    @Test func 準備の設定は_YouTubeの求める範囲だけ() throws {
        #expect(try EngineConfig(orientation: .portrait, quality: quality).keyFrameIntervalSec == 2)
        #expect(throws: ContractError.self) { try EngineConfig(orientation: .portrait, quality: quality, keyFrameIntervalSec: 4) }
        #expect(throws: ContractError.self) { try EngineConfig(orientation: .portrait, quality: quality, audioBitrateKbps: 8) }
    }

    @Test func 渡す絵は_大きさと中身が合うものだけ() throws {
        #expect(try LayerPicture(width: 2, height: 3, bgra: Data(count: 24)).width == 2)
        #expect(throws: ContractError.self) { try LayerPicture(width: 2, height: 3, bgra: Data(count: 23)) }
        #expect(throws: ContractError.self) { try LayerPicture(width: 4_096, height: 1, bgra: Data(count: 16_384)) }
    }

    @Test func 自動に戻しても_ズームとライトは残る() {
        let manual = CameraControls(zoom: 2, exposureEv: 1, torch: true, focus: FocusPoint(x: 0.2, y: 0.3), iso: 400, shutterSec: 0.01, whiteBalanceK: 5_000)
        #expect(manual.resettingManual() == CameraControls(zoom: 2, torch: true))
    }

    @Test func 音量は範囲に収まる() {
        let audio = AudioControls(micGain: 9, bgm: BgmSettings(tracks: [], volume: 3), feedVolume: [.screen: -1])
        #expect(audio.micGain == 4 && audio.bgm?.volume == 1 && audio.feedVolume[.screen] == 0)
    }
}
