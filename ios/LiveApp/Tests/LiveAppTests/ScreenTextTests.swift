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

    @Test func aClosedNoticeComesBackWhenItGetsWorse() {
        var device = online
        device.batteryPercent = 18
        let say = { (seen: SeenNotices) in liveNotices(status: onAir { $0.camera.off = true }, device: device, chat: nil, seen: seen).map(\.icon) }
        #expect(say(SeenNotices()) == [.cameraOff, .battery])
        #expect(say(SeenNotices(battery: 20, camera: true)).isEmpty)
        device.batteryPercent = 10
        #expect(say(SeenNotices(battery: 20, camera: true)) == [.battery])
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
