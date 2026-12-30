import Foundation
import LiveCore
import Testing
@testable import LiveMediaCore

private let author = ChatAuthor(channelId: "UC1", displayName: "たび好き")
private let frame = Frame(x: 0.1, y: 0.1, width: 0.8, height: 0.2)
private let canvas = DesignCanvas(.portrait)

private func superChat(_ tier: Int, id: String? = nil) -> ChatEvent {
    .superChat(.init(
        id: id ?? "s\(tier)", publishedAtMs: 0, author: author, amount: ChatAmount(micros: 1_000_000_000, currency: "JPY", display: "¥1,000"), tier: tier,
        text: "おめでとう"
    ))
}

private func support(_ event: ChatEvent) -> SupportEvent { SupportEvent(event)! }

private func plan(_ layer: Layer, _ content: OverlayContent = OverlayContent(), moving: Bool = true) -> Artwork? {
    OverlayPlanner.artwork(layer, content: content, clockText: { _ in "12:34" }, canvas: canvas, moving: moving)
}

private func art(_ artwork: Artwork?) -> TextArt? { if case .text(let art) = artwork { art } else { nil } }

struct OverlayTests {
    @Test func 動かす_回す_濃さを変えるだけなら絵を作り直さない() {
        let layer = Layer.text(.init(id: "t", frame: frame, text: "こんにちは"))
        var moved = layer
        moved.frame = Frame(x: 0.3, y: 0.5, width: 0.8, height: 0.2, rotationDeg: 20)
        moved.opacity = 0.4
        #expect(plan(layer) == plan(moved))
        #expect(plan(layer) != plan(.text(.init(id: "t", frame: frame, text: "さようなら"))))
        var narrow = layer
        narrow.frame.width = 0.5
        #expect(plan(layer) != plan(narrow))
    }

    @Test func 字幕は話しているあいだだけ出す() {
        let layer = Layer.captions(.init(id: "c", frame: frame))
        #expect(plan(layer) == nil)
        #expect(art(plan(layer, OverlayContent(caption: "こんにちは")))?.lines.body == "こんにちは")
    }

    @Test func 固定も通知も無いあいだと空の文字は描かない() {
        #expect(plan(.pinnedComment(.init(id: "p", frame: frame))) == nil)
        #expect(plan(.alert(.init(id: "a", frame: frame))) == nil)
        #expect(plan(.text(.init(id: "t", frame: frame, text: "  "))) == nil)
    }

    @Test func 流す文字は1行にし熱で止めたら折り返して全部を見せる() {
        let layer = Layer.text(.init(id: "t", frame: frame, text: "一行目\n二行目", motion: .scroll))
        #expect(art(plan(layer))?.singleLine == true)
        #expect(art(plan(layer))?.lines.body == "一行目 二行目")
        #expect(art(plan(layer, moving: false))?.singleLine == false)
        #expect(art(plan(layer, moving: false))?.lines.body == "一行目\n二行目")
    }

    @Test func 投げ銭の通知は段とメンバーの設定に従う() {
        let layer = Layer.Alert(id: "a", frame: frame, minTier: 3, showMembers: false)
        #expect(!OverlayPlanner.shows(layer, support(superChat(2))))
        #expect(OverlayPlanner.shows(layer, support(superChat(3))))
        #expect(!OverlayPlanner.shows(layer, support(.newMember(.init(id: "m", publishedAtMs: 0, author: author)))))
        let all = Layer.Alert(id: "a", frame: frame)
        #expect(OverlayPlanner.alertLayer(Scene(id: "s", name: "s", layers: [.alert(all)]), support(superChat(1)))?.id == "a")
        #expect(OverlayPlanner.alertLayer(Scene(id: "s", name: "s", layers: [.alert(layer)]), support(superChat(1))) == nil)
    }

    @Test func 名前を出さない設定なら固定したコメントのどこにも名前が出ない() {
        let events: [ChatEvent] = [
            .text(.init(id: "t", publishedAtMs: 0, author: author, text: "やっほー")),
            superChat(1),
            .superSticker(.init(
                id: "ss", publishedAtMs: 0, author: author, amount: ChatAmount(micros: 1, currency: "JPY", display: "¥1"), tier: 1, stickerId: "id", altText: "ねこ"
            )),
            .memberMilestone(.init(id: "mm", publishedAtMs: 0, author: author, months: 6, text: "これからも")),
        ]
        for event in events {
            let hidden = ChatWords.pinned(event, showAuthor: false)
            #expect(!"\(hidden.heading ?? "")\(hidden.body)".contains(author.displayName))
            #expect(ChatWords.pinned(event, showAuthor: true).heading?.contains(author.displayName) == true)
        }
    }

    @Test func 通知は新しいものだけ鳴らし決めた長さで消える() throws {
        var timeline = AlertTimeline()
        let (one, two) = (support(superChat(1)), support(superChat(2)))
        let first = timeline.update(one, nowMs: 1_000)
        let again = timeline.update(one, nowMs: 1_500)
        #expect(first && !again)
        #expect(try #require(timeline.look(durationMs: 8_000, nowMs: 1_050)).opacity < 1)
        #expect(timeline.look(durationMs: 8_000, nowMs: 4_000) == .init(opacity: 1, scale: 1))
        #expect(try #require(timeline.look(durationMs: 8_000, nowMs: 8_900)).opacity < 0.5)
        #expect(timeline.look(durationMs: 8_000, nowMs: 9_000) == nil)
        let next = timeline.update(two, nowMs: 9_100)
        let none = timeline.update(nil, nowMs: 9_200)
        #expect(next && !none)
        #expect(timeline.look(durationMs: 8_000, nowMs: 9_300) == nil)
    }

    @Test func 固定したコメントは決めた長さで消え_替えたら数え直す() {
        func comment(_ id: Int) -> ChatEvent { .text(.init(id: "c\(id)", publishedAtMs: 0, author: author, text: "こんにちは")) }
        var pins = PinTimeline()
        pins.update(comment(1), nowMs: 1_000)
        pins.update(comment(1), nowMs: 4_000)
        #expect(pins.isShown(hideAfterMs: 5_000, nowMs: 5_999))
        #expect(!pins.isShown(hideAfterMs: 5_000, nowMs: 6_000))
        #expect(pins.isShown(hideAfterMs: nil, nowMs: 1_000_000))
        pins.update(comment(2), nowMs: 7_000)
        #expect(pins.isShown(hideAfterMs: 5_000, nowMs: 11_999))
    }

    @Test func 時計は決めた時間帯で出す() {
        let clock = ClockText()
        let at: Int64 = 1_798_632_000_000 // 2026-12-30T12:00:00Z
        #expect(clock.format(.init(id: "c", frame: frame, timeZone: "Europe/Sofia"), epochMs: at) == "14:00")
        #expect(clock.format(.init(id: "c", frame: frame, pattern: "HH:mm:ss", timeZone: "Asia/Tokyo"), epochMs: at) == "21:00:00")
        #expect(clock.format(.init(id: "c", frame: frame, pattern: "HH:mm:ss", timeZone: "Asia/Tokyo"), epochMs: at + 1_000) == "21:00:01")
    }

    @Test func 流す文字は右から入って左へ出きり枠の外には描かない() throws {
        let frame = Frame(x: 0.1, y: 0.4, width: 0.8, height: 0.1)
        // 枠の2倍の長さの文字。
        let content = ContentRect(x: 0, y: 0.2, width: 2, height: 0.6)
        func at(_ ms: Int64) -> TextMotions.Look? { TextMotions.look(.scroll, frame: frame, content: content, speed: 1, nowMs: ms) }
        #expect(at(0) == nil)
        let entering = try #require(at(250)).content
        #expect(near(entering.x, 0.75, 1e-3) && near(entering.width, 0.25, 1e-3))
        let middle = try #require(at(1_500))
        #expect(near(middle.content.x, 0) && near(middle.content.width, 1))
        // 絵の 0.25〜0.75 が枠いっぱいに出る（左の端は、もう出ていった）。
        #expect(near(middle.uv.map(0, 0.5), 0.25, 0.5, 1e-3) && near(middle.uv.map(1, 0.5), 0.75, 0.5, 1e-3))
        #expect(near(try #require(at(2_900)).content.width, 0.1, 1e-3))
        #expect(near(try #require(at(3_250)).content.x, entering.x, 1e-3))
    }

    @Test func 明滅と揺れは読めなくなるほど動かない() throws {
        for ms in stride(from: Int64(0), through: 5_000, by: 50) {
            let pulse = try #require(TextMotions.look(.pulse, frame: frame, content: .full, speed: 1, nowMs: ms))
            #expect((0.29...1.0001).contains(pulse.opacity))
            let bounce = try #require(TextMotions.look(.bounce, frame: frame, content: .full, speed: 1, nowMs: ms))
            #expect(near(bounce.frame.y, frame.y, 0.01))
        }
    }

    @Test(arguments: ReactionKind.allCases) func 感情の効果は全種類が出て数秒で消える(_ kind: ReactionKind) {
        var stage = ReactionStage()
        stage.update(Reaction(id: 1, kind: kind), allowed: true, nowMs: 1_000)
        let shown = stage.look(nowMs: 1_800)
        #expect(shown.count == 1 && shown[0].particles.isEmpty == false)
        for ms in stride(from: Int64(1_000), to: 1_000 + ReactionStage.durationMs, by: 33) {
            for p in stage.look(nowMs: ms).flatMap(\.particles) {
                #expect((0...1).contains(p.opacity) && p.size > 0 && p.x.isFinite && p.y.isFinite)
            }
        }
        let after = stage.look(nowMs: 1_000 + ReactionStage.durationMs)
        #expect(after.isEmpty)
        // 同じ知らせが何度渡っても、もう一度は出さない。
        stage.update(Reaction(id: 1, kind: kind), allowed: true, nowMs: 9_000)
        let again = stage.look(nowMs: 9_100)
        #expect(again.isEmpty)
    }

    @Test func 連打しても重なりは決めた数までで熱で止めたら残さない() {
        var stage = ReactionStage()
        for i in 0..<20 { stage.update(Reaction(id: Int64(i), kind: .love), allowed: true, nowMs: 100 + Int64(i)) }
        let stacked = stage.look(nowMs: 500)
        #expect(stacked.count == ReactionStage.maxAtOnce)
        stage.update(Reaction(id: 19, kind: .love), allowed: false, nowMs: 600)
        let stopped = stage.look(nowMs: 601)
        #expect(stopped.isEmpty)
        stage.update(Reaction(id: 20, kind: .love), allowed: false, nowMs: 700)
        stage.update(Reaction(id: 20, kind: .love), allowed: true, nowMs: 800)
        let late = stage.look(nowMs: 900)
        #expect(late.isEmpty, "止めているあいだに押したものを、あとから出さない")
    }
}
