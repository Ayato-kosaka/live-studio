import Foundation
import LiveCore
import LiveMediaCore
import LiveStream
import Testing
@testable import LiveApp

struct NoticeTests {
    private func onAir(_ change: (inout LiveStatus) -> Void = { _ in }) -> LiveStatus {
        var status = LiveStatus()
        status.stage = .live
        status.engine = .running(startedAtMs: 0)
        status.publish = .live(sinceMs: 0, reconnects: 0)
        change(&status)
        return status
    }

    private var online: DeviceState {
        var device = DeviceState()
        device.online = true
        return device
    }

    @Test func aHealthyStreamSaysNothing() {
        #expect(liveNotices(status: onAir(), device: online, chat: .live).isEmpty)
        #expect(dimLines(onAir()).isEmpty)
    }

    @Test func theLostLineComesFirstAndTwoAtMost() {
        var device = online
        device.batteryPercent = 5
        let status = onAir {
            $0.publish = .reconnecting(lostAtMs: 7, attempt: 1, nextAttemptAtMs: nil, cause: .network)
            $0.apiProblem = true
            $0.bgmFailed = true
        }
        let notices = liveNotices(status: status, device: device, chat: .quotaExhausted)
        #expect(notices.count == 2)
        #expect(notices[0].text == "YouTube につなぎ直しています")
        #expect(notices[0].sinceMs == 7)
        #expect(liveNotices(status: status, device: DeviceState(), chat: nil)[0].text == "圏外です。戻ったら自動でつなぎます")
        #expect(dimLines(status) == ["つなぎ直しています"])
    }

    @Test func aCallIsNotReportedWhenAlreadyMuted() {
        let muted = onAir {
            $0.mutedByCall = true
            $0.micMuted = true
        }
        #expect(liveNotices(status: muted, device: online, chat: nil).isEmpty)
        #expect(liveNotices(status: onAir { $0.mutedByCall = true }, device: online, chat: nil).map(\.icon) == [.call])
    }

    @Test func anEndedBroadcastOffersToEnd() {
        let status = onAir { $0.broadcast = Broadcast(id: "b", title: "題", privacy: .public, status: .complete) }
        #expect(liveNotices(status: status, device: online, chat: nil).first?.action == .end)
    }

    @Test func preparingTellsTheFirstThingToFix() {
        let settings = AppSettings()
        var status = LiveStatus()
        #expect(prepareNotice(status: status, device: online, settings: settings, suggestion: nil) == nil)
        #expect(prepareNotice(status: status, device: DeviceState(), settings: settings, suggestion: nil)?.icon == .signalOff)
        status.engine = .failed(.cameraBusy)
        #expect(prepareNotice(status: status, device: DeviceState(), settings: settings, suggestion: nil)?.action == .retryPreview)
    }
}

struct ScreenTextTests {
    @Test func numbers() {
        #expect([0.5, 1, 1.26, 4].map(zoomText) == ["0.5x", "1x", "1.3x", "4x"])
        #expect([-0.5, 0.004, 0.25].map(signedText) == ["-50", "0", "+25"])
        #expect([-0.3, 0.02, 1.5].map(exposureText) == ["-0.3", "0", "+1.5"])
        #expect(shutterText(1.0 / 120) == "1/120")
        #expect(shutterText(2) == "2秒")
        #expect(zoomSteps(CameraCapabilities(facing: .back, minZoom: 0.5, maxZoom: 3)) == [0.5, 1, 2])
        #expect(zoomSteps(CameraCapabilities(facing: .front)).isEmpty)
    }

    @Test func clock() {
        let date = Date(timeIntervalSince1970: 1_782_864_000)
        let looks = clockPatterns.map { clockPreview(Layer.Clock(id: "c", frame: .full, pattern: $0, timeZone: "Asia/Tokyo"), at: date) }
        #expect(looks == ["09:00", "09:00:00", "7/1 09:00", "2026/7/1 (水) 09:00"])
        #expect(clockPreview(Layer.Clock(id: "c", frame: .full, timeZone: "nowhere")) == "--:--")
    }

    @Test func money() {
        #expect(moneyText(MoneyTotal(currency: "JPY", micros: 12_300_000_000, count: 3)).hasSuffix("12,300"))
        #expect(moneyText(MoneyTotal(currency: "USD", micros: 4_990_000, count: 1)).contains("4.99"))
        var totals = SupportTotals()
        #expect(supportText(totals) == nil)
        totals.money = [MoneyTotal(currency: "JPY", micros: 1_500_000_000, count: 2)]
        (totals.newMembers, totals.giftedMembers) = (1, 5)
        #expect(supportText(totals)?.hasSuffix("1,500・新しいメンバー 1人・贈られたメンバーシップ 5人") == true)
    }

    @Test func widgetAddresses() {
        #expect(isWidgetURL("https://example.com/a"))
        #expect(!isWidgetURL("http://example.com/a"))
        #expect(!isWidgetURL("https://a"))
        #expect(!isWidgetURL("https://exam ple.com"))
    }

    @Test func bitratesFitTheResolution() throws {
        #expect(AppSettings.bitrateChoices(for: try QualityTarget(resolution: .p480, fps: 30, videoBitrateKbps: 2_000)) == [2_000, 3_000, 4_000])
        #expect(AppSettings.bitrateChoices(for: try QualityTarget(resolution: .p1440, fps: 60, videoBitrateKbps: 18_000)).last == 24_000)
    }
}

struct DayTextTests {
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    /// 2026/7/1 (水) 09:00
    private let start: Int64 = 1_782_864_000_000

    @Test func dates() {
        #expect(dateText(epochMs: start, zone: tokyo) == "7月1日（水）")
        #expect(dayText(Date(timeIntervalSince1970: 1_782_864_000), zone: tokyo) == "1（水）")
        #expect(hourOf(epochMs: start + 30 * 60_000, zone: tokyo) == 9.5)
    }

    @Test func untilTheStart() {
        let minute: Int64 = 60_000
        #expect(
            [0, 59, 60, 95, 1_440, 4_319, 4_320].map { untilText(ms: $0 * minute) }
                == ["予定の時刻を過ぎました", "あと59分", "あと1時間", "あと1時間35分", "あと1日と0時間", "あと2日と23時間", "あと3日"]
        )
    }

    @Test func barsAreGroupedSoTheyStayWide() {
        let points = (0..<100).map { InsightPoint(atMs: Int64($0) * 60_000, value: 1) }
        let bars = grouped(points, stepMs: 60_000)
        #expect(bars.count == 34)
        #expect(bars.reduce(0) { $0 + $1.value } == 100)
        #expect(bars.first == DayBar(fromMs: 0, toMs: 180_000, value: 3))
        #expect(grouped([], stepMs: 60_000).isEmpty)
        // 間の空いた所は、棒を作らずに空けておく。
        #expect(dayBars([InsightPoint(atMs: 0, value: 2), InsightPoint(atMs: 120_000, value: 3)], stepMs: 60_000).map(\.fromMs) == [0, 120_000])
    }

    @Test func ticksLandOnRoundTimes() {
        let long = dayTicks(startedAtMs: start + 20 * 60_000, lengthMs: 3 * 3_600_000, zone: tokyo)
        #expect(long.map(\.text) == ["10時", "11時", "12時"])
        #expect(long.first.map { $0.atMs } == Int64(2_400_000))
        let short = dayTicks(startedAtMs: start, lengthMs: 12 * 60_000, zone: tokyo)
        #expect(short.map(\.text) == ["9:00", "9:05", "9:10"])
    }
}

struct SceneStartTests {
    @Test func everyStartMakesASceneThatCanBeSaved() throws {
        for start in SceneStart.allCases {
            for side in [Orientation.portrait, .landscape] {
                let scene = start.scene(name: "場面", side, pictureId: "a.png")
                #expect(throws: Never.self) { try SceneCodec.validate(scene) }
            }
        }
        let contents = SceneStart.allCases.map { $0.scene(name: "", .portrait, pictureId: "a.png").contents }
        #expect(contents == ["後ろのカメラ", "後ろのカメラと小窓・時計", "前のカメラ", "1枚の絵と文字", "1枚の絵と文字", "1枚の絵と文字"])
        #expect(SceneStart.walk.scene(name: "", .portrait, pip: false).contents == "後ろのカメラと時計")
    }

    @Test func onlyOneFrameStaysInFront() throws {
        let frames: Set = ["paper.png", "town.png"]
        let picture = SceneStart.rest.scene(name: "", .portrait, pictureId: "rest.png")
        let paper = try picture.framed(with: "paper.png", frames: frames)
        let town = try paper.framed(with: "town.png", frames: frames)
        #expect(town.layers.count == picture.layers.count + 1)
        #expect(town.layers.last?.isWholePicture == true)
        // 枠と、固定した全面の絵は、触っても選ばれない。
        #expect(town.layerId(atX: 0.5, y: 0.8, aspect: 9 / 16) == nil)
        #expect(try town.framed(with: nil, frames: frames) == picture)
    }
}
