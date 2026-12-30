import Foundation
import LiveCore
import Testing
@testable import LiveApp

/// 規約への同意・操作する名義・隠す人（審査に要るところ）。
@MainActor
struct PolicyTests {
    /// 同意するまで、カメラもチャンネルも読まない。
    @Test func nothingRunsBeforeTheConsent() async {
        let app = await ModelApp(signIn: true, consented: false)
        let model = app.model
        app.login.source.send(.signedIn)
        await app.until("ログインが届かない") { model.auth == .signedIn }
        model.onVisible(true, camera: true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!model.hasConsented)
        #expect(app.parts.fakeEngine.told.withLock(\.prepared).isEmpty)
        #expect(model.account == AccountState())
        #expect(model.actingText() == "ログインしているチャンネルとして操作します。名前は読めていません")

        model.open(.legal(.terms))
        model.consent()
        #expect(model.hasConsented && model.path.isEmpty)
        await app.until("残らない") { model.services.settings.value.consentVersion == ModelApp.legal.version }
        await app.until("チャンネルを読まない") { model.account.channel != nil }
        model.openPreview()
        await app.until("カメラが開かない") { !app.parts.fakeEngine.told.withLock(\.prepared).isEmpty }
        await app.end()
    }

    /// 版が上がったら、取り直す。
    @Test func aNewVersionAsksAgain() async {
        let app = await ModelApp(consented: false)
        app.model.change { $0.consentVersion = ModelApp.legal.version - 1 }
        #expect(!app.model.hasConsented)
        app.model.change { $0.consentVersion = ModelApp.legal.version }
        #expect(app.model.hasConsented)
        await app.end()
    }

    /// 配信の題と、自分のチャンネルの名前を出す。
    @Test func theActingChannelIsNamed() async throws {
        let app = await ModelApp(signIn: true)
        app.login.source.send(.signedIn)
        await app.until("チャンネルを読まない") { app.model.account.channel != nil }
        let name = try #require(app.model.account.channel?.title)
        #expect(app.model.actingText(on: "散歩") == "配信「散歩」を、「\(name)」として操作します")
        #expect(app.model.actingText(on: " ") == "「\(name)」として操作します")
        #expect(OfficialPages.channel("UC-a_1").absoluteString == "https://www.youtube.com/channel/UC-a_1")
        await app.end()
    }

    /// 隠した人は、配信が終わるまで見えない。終わったら忘れる。
    @Test func hiddenPeopleAreForgottenWhenTheStreamEnds() async {
        let app = await ModelApp(signIn: true)
        let model = app.model
        #expect(await model.saveStreamKey("abcd-efgh-1234"))
        #expect(model.start(), "配信キーを入れると、配信先も配信キーになる")
        await app.until("始まらない") { model.status.stage == .live }
        let author = ChatAuthor(channelId: "c1", displayName: "視聴者A")
        model.hide(author)
        await app.until("隠れない") { model.hidden == [author] }
        model.show(author)
        await app.until("戻らない") { model.hidden.isEmpty }
        model.hide(author)
        await app.until("隠れない") { model.hidden == [author] }
        model.end(completeBroadcast: true)
        await app.until("忘れない") { model.status.stage == .preparing && model.hidden.isEmpty }
        await app.end()
    }

    /// 同意の画面に要るものが、本文に入っている。
    @Test func theTextsAreComplete() {
        for document in LegalDocument.allCases {
            let blocks = ModelApp.legal.blocks(document)
            let links = blocks.flatMap(\.spans).compactMap(\.url)
            #expect(blocks.first?.kind == .title && blocks.count > 20)
            #expect(links.allSatisfy { URL(string: $0)?.scheme == "https" }, "\(links)")
        }
    }
}
