import Foundation
import LiveCore
import LiveMediaCore
import Testing
@testable import LiveApp

struct LiveViewTests {
    @Test func theThreeViewsAreInARow() {
        #expect(LiveView.both.neighbor(draggedRight: true) == .comments)
        #expect(LiveView.both.neighbor(draggedRight: false) == .video)
        #expect(LiveView.comments.neighbor(draggedRight: true) == nil && LiveView.video.neighbor(draggedRight: false) == nil)
    }

    @Test func aDragTurnsWhenFarOrQuick() {
        #expect(!LiveView.turns(moved: 100, width: 375, speed: 0))
        #expect(LiveView.turns(moved: 106, width: 375, speed: 0))
        #expect(LiveView.turns(moved: 30, width: 375, speed: 700))
        #expect(!LiveView.turns(moved: 200, width: 375, speed: -700), "引き戻しながら離したときは、変えない")
    }

    @Test func theZoomWindowGoesByRatio() {
        let window = ZoomWindow(steps: [0.5, 1, 2, 4])
        #expect([0.5, 1, 2, 4].map(window.place) == [0, 1, 2, 3])
        #expect(abs(window.place(of: 1.414) - 1.5) < 0.01)
        #expect(window.place(of: 9) == 3 && window.place(of: 0.1) == 0)
        #expect(window.zoom(at: 1.05) == 1, "並んでいる倍率の近くは、ちょうどに合わせる")
        #expect(abs(window.zoom(at: 1.5) - 1.414) < 0.01)
        #expect(window.zoom(at: 7) == 4 && window.zoom(at: -1) == 0.5)
        #expect(ZoomWindow(steps: []).zoom(at: 2) == 1 && ZoomWindow(steps: []).place(of: 2) == 0)
    }

    @Test func theBatteryIsToldInTwoSteps() {
        var device = DeviceState()
        #expect(batteryAlert(device) == nil)
        device.batteryPercent = 21
        #expect(batteryAlert(device) == nil)
        device.batteryPercent = 20
        #expect(batteryAlert(device) == 20)
        device.batteryPercent = 9
        #expect(batteryAlert(device) == 10)
        device.charging = true
        #expect(batteryAlert(device) == nil)
    }
}

struct GiftsTests {
    private let viewer = ChatAuthor(channelId: "UC-a", displayName: "みなと", isMember: true)

    private func money(_ id: String) -> ChatEvent {
        .superChat(ChatEvent.SuperChat(id: id, publishedAtMs: 0, author: viewer, amount: ChatAmount(micros: 500_000_000, currency: "JPY", display: "￥500"), tier: 2))
    }

    private func combo(_ count: Int) -> ChatEvent {
        .gift(ChatEvent.Gift(id: "g", publishedAtMs: 0, author: viewer, name: "花", jewels: 1, comboCount: count))
    }

    @Test func owedIsOldestFirstAndThankedIsNewestFirst() {
        let gifts = Gifts([money("1"), combo(1), money("2"), combo(3), money("3")], done: ["1", "2"])
        #expect(gifts.owed == [combo(3), money("3")], "連打のギフトは、最後の1つだけ")
        #expect(gifts.thanked == [money("2"), money("1")])
        #expect(gifts.latest == money("3"))
        #expect(Gifts([money("1")], done: ["1"]).latest == nil)
    }

    @Test func onlyTheGiverIsThanked() {
        let received = ChatEvent.membershipGiftReceived(.init(id: "r", publishedAtMs: 0, author: viewer, level: ""))
        #expect(Gifts([received], done: []).owed.isEmpty)
    }

    @Test func membersAreFiltered() {
        let text = { (author: ChatAuthor) in ChatEvent.text(ChatEvent.Text(id: "t", publishedAtMs: 0, author: author, text: "")) }
        #expect(CommentFilter.members.keeps(text(viewer)) && CommentFilter.all.keeps(text(ChatAuthor(channelId: "b", displayName: "b"))))
        #expect(!CommentFilter.members.keeps(text(ChatAuthor(channelId: "b", displayName: "b"))))
    }
}

@MainActor
struct LiveDeskTests {
    private func money(_ app: ModelApp, _ id: String, agoMs: Int64 = 0) -> ChatEvent {
        .superChat(ChatEvent.SuperChat(
            id: id, publishedAtMs: app.parts.clock.epochMs() - agoMs, author: ChatAuthor(channelId: "c", displayName: "みなと"),
            amount: ChatAmount(micros: 500_000_000, currency: "JPY", display: "￥500"), tier: 2
        ))
    }

    private func onAir() async -> ModelApp {
        let app = await ModelApp(signIn: true)
        app.model.signIn()
        await app.model.save {
            $0.title = "朝の散歩"
            $0.madeForKids = false
        }
        await app.until("ログインできない") { app.model.canStart && !app.model.account.loading && app.model.account.channel != nil }
        _ = app.model.start()
        await app.until("配信中にならない") { app.model.status.stage == .live && app.model.status.broadcast?.liveChatId != nil }
        return app
    }

    @Test func thanksAreKeptOnlyForThisBroadcast() async {
        let app = await onAir()
        let (model, first) = (app.model, money(app, "1"))
        app.parts.fakeChat?.receive(first)
        await app.until("お礼まだに入らない") { model.gifts.owed.count == 1 }
        #expect(model.live.fresh == "1" && model.live.unfolded == "1")
        model.thank(first)
        #expect(model.gifts.owed.isEmpty && model.gifts.thanked == [first] && model.live.undoable == first)
        model.undoThanks(first)
        #expect(model.gifts.owed == [first] && model.live.undoable == nil)
        model.thank(first)
        model.show(.comments)
        model.live.filter = .money
        model.end(completeBroadcast: true)
        await app.until("準備に戻らない") { model.status.stage == .preparing }
        await app.until("控えを忘れない") { model.settings.thanked == Thanked() }
        #expect(model.view == .both && model.live.filter == .all && model.live.undoable == nil)
        await app.end()
    }

    @Test func oldGiftsAreNotAnnounced() async {
        let app = await onAir()
        app.parts.fakeChat?.receive(money(app, "old", agoMs: 600_000))
        await app.until("お礼まだに入らない") { app.model.gifts.owed.count == 1 }
        #expect(app.model.live.fresh == nil, "続け直したときに、前の分を新しく届いたことにしない")
        await app.end()
    }

    @Test func theChosenViewStaysForTheNextBroadcast() async {
        let app = await ModelApp()
        let model = app.model
        #expect(model.view == .both)
        model.show(.video)
        #expect(model.view == .video && !model.settings.showComments)
        model.showOwed()
        #expect(model.view == .comments && model.live.filter == .money && !model.settings.showComments, "一覧は、次の配信へは残さない")
        model.show(.both)
        #expect(model.settings.showComments)
        await app.end()
    }
}
