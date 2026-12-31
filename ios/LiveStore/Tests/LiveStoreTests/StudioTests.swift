import Foundation
import LiveCore
import Testing
@testable import LiveStore

struct StudioTests {
    private let room = Room()
    private let vault = MemoryVault()
    private let secret = "https://widget.example/alert?token=mihon-no-kagi"

    private func open() -> Studio { Studio(directory: room.directory, assets: room.file("assets"), vault: vault, nowMs: start) }

    private func scenes(url: String? = nil, image: String? = nil) -> SceneCollection {
        var layers = Scene.defaultLayers
        let frame = Frame(x: 0, y: 0, width: 0.5, height: 0.5)
        if let url { layers.append(.widget(Layer.Widget(id: "w", frame: frame, url: url))) }
        if let image { layers.append(.image(Layer.Image(id: "i", frame: frame, assetId: image))) }
        return SceneCollection(activeSceneId: "a", scenes: [Scene(id: "a", name: "街歩き", layers: layers), Scene(id: "b", name: "始まり")], opening: Opening(sceneId: "b"))
    }

    /// 前の版の保存を取り込み、URL を字のまま残したファイルを、置き場のどこにも残さない。
    @Test func importsTheOldFilesOnceAndSealsTheURLs() throws {
        let old = scenes(url: secret, image: "a.png")
        try room.write(String(decoding: SceneCodec.encode(old), as: UTF8.self), to: "scenes.json")
        try room.write("{\"layers\":[{\"url\":\"\(secret)\",\"id\":\"x\"},{\"url\" : \"\(secret)", to: "scenes.json.unreadable-1")
        try room.write("絵", to: "assets/a.png")
        try room.write("絵", to: "assets/b.gif")
        try room.write(#"[{"id":"b.gif","name":"動く絵","kind":"ANIMATION","addedAtEpochMs":2},{"id":"a.png","name":"ロゴ","kind":"IMAGE","addedAtEpochMs":2},{"id":"gone.png","name":"無い","kind":"IMAGE","addedAtEpochMs":1}]"#, to: "assets/index.json")
        let studio = open()
        #expect(studio.scenes() == old)
        #expect(studio.assets().map(\.name) == ["動く絵", "ロゴ"])
        #expect(!room.has("assets/index.json"))
        #expect(try !room.contains("mihon-no-kagi"))
        #expect(try room.contains("\"id\":\"x\""))
        // 使っている素材は消せない。
        #expect(!studio.remove(asset: "a.png"))
        #expect(studio.remove(asset: "b.gif"))
        studio.close()
        #expect(open().assets().map(\.id) == ["a.png"])
    }

    @Test func aBrokenDatabaseComesBackFromTheCopy() throws {
        try room.write("絵", to: "assets/a.png")
        try room.write("音", to: "assets/b.m4a")
        let saved = scenes(url: secret, image: "a.png")
        let first = open()
        #expect(first.save(saved, nowMs: start))
        first.close()
        try room.write("こわれている", to: "studio.db")
        let studio = open()
        #expect(studio.condition == .startedOver)
        #expect(studio.scenes() == saved)
        #expect(Set(studio.assets().map(\.kind)) == [.image, .audio])
        #expect(!studio.remove(asset: "a.png"))
    }

    @Test func aSceneThatCannotBeReadIsKeptAside() throws {
        let first = open()
        #expect(first.save(scenes(), nowMs: start))
        #expect(first.attempt { try $0.run("UPDATE scene SET layers_json = '[{\"type\":\"未来の部品\"}]' WHERE scene_id = 'a'") } == 1)
        #expect(first.scenes() == nil)
        #expect(room.has("scenes.json.unreadable-1"))
        #expect(first.save(scenes(), nowMs: start))
        #expect(first.scenes() == scenes())
    }

    @Test func anUnreadableCopyIsKeptWithoutURLs() throws {
        try room.write("{\"version\":99,\"scenes\":[{\"url\":\"\(secret)\"}]}", to: "scenes.json")
        #expect(open().scenes() == nil)
        #expect(room.has("scenes.json.unreadable-1"))
        #expect(try !room.contains("mihon-no-kagi"))
    }

    /// 前に退避したものに重ねない。決まりに合わない変更は、前の保存を残して断る。
    @Test func whatWasKeptAsideIsNotOverwritten() throws {
        for number in 1...2 {
            try room.write("こわれた\(number)", to: "scenes.json")
            open().close()
            #expect(try String(contentsOf: room.file("scenes.json.unreadable-\(number)"), encoding: .utf8) == "こわれた\(number)")
        }
        let studio = open()
        #expect(studio.scenes() == nil)
        #expect(studio.save(scenes(), nowMs: start))
        var broken = scenes()
        broken.activeSceneId = "無い"
        #expect(!studio.save(broken, nowMs: start))
        #expect(studio.scenes() == scenes())
    }

    /// 一時的に読めないだけのときに「まだ無い」と答えると、カメラだけの場面から始まり、次の保存で両方を失う。
    @Test func scenesThatCannotBeReadComeFromTheCopy() throws {
        let studio = open()
        #expect(studio.save(scenes(), nowMs: start))
        #expect(studio.attempt { try $0.execute("ALTER TABLE studio_state RENAME TO gone") } != nil)
        #expect(studio.scenes() == scenes())
    }

    /// 秘密の保管に書けなければ、平文で残すより、保存しない。
    @Test func withoutTheVaultNothingIsSaved() throws {
        let studio = open()
        #expect(studio.save(scenes(), nowMs: start))
        vault.refuses.change { $0 = true }
        #expect(!studio.save(scenes(url: secret), nowMs: start))
        #expect(studio.scenes() == scenes())
        #expect(try !room.contains("mihon-no-kagi"))
    }

    @Test func theVaultHoldsOnlyWhatIsUsed() throws {
        let studio = open()
        func held() throws -> [String: String] { try vault.read("widget-urls").map { try LiveCasterJSON.decode([String: String].self, from: $0) } ?? [:] }
        #expect(studio.save(scenes(url: secret), nowMs: start))
        let number = try #require(try held().first?.key)
        #expect(studio.save(scenes(url: secret, image: "x.png"), nowMs: start))
        #expect(try held() == [number: secret])
        #expect(studio.save(scenes(url: "https://widget.example/other"), nowMs: start))
        #expect(try Array(held().values) == ["https://widget.example/other"])
        #expect(studio.save(scenes(), nowMs: start))
        #expect(try held().isEmpty)
    }

    /// 端末を移したときなど、番号の先が無いとき。置き場所は残り、保存しても番号は変わらない。
    @Test func aLostURLKeepsItsPlace() throws {
        let studio = open()
        #expect(studio.save(scenes(url: secret), nowMs: start))
        let kept = vault.read("widget-urls")
        vault.delete("widget-urls")
        let lost = try #require(studio.scenes())
        guard case .widget(let widget) = lost.scenes[0].layers[1] else { throw CancellationError() }
        #expect(widget.url.hasPrefix("https://widget.invalid/"))
        #expect(studio.save(lost, nowMs: start))
        if let kept { _ = vault.write(kept, name: "widget-urls") }
        #expect(studio.scenes() == scenes(url: secret))
    }

    @Test func onlyChangedScenesAreStamped() throws {
        let studio = open()
        #expect(studio.save(scenes(), nowMs: start))
        var next = scenes()
        next.scenes[1].name = "変えた"
        next.opening = nil
        #expect(studio.save(next, nowMs: start + 5))
        #expect(try #require(studio.attempt { try $0.query("SELECT updated_at_ms FROM scene ORDER BY position") { $0[0].int } }) == [start, start + 5])
        next.scenes.removeFirst()
        next.activeSceneId = "b"
        #expect(studio.save(next, nowMs: start + 9))
        #expect(studio.scenes() == next)
    }

    @Test func assetsUsedOutsideScenesAreHeld() throws {
        let studio = open()
        for (index, id) in ["a.png", "b.m4a"].enumerated() {
            #expect(studio.add(Asset(id: id, name: id, kind: index == 0 ? .image : .audio, addedAtEpochMs: Int64(index)), bytes: 1))
        }
        #expect(studio.use([.standby: ["a.png"], .bgm: ["b.m4a", "gone.m4a", "b.m4a"]]))
        #expect(!studio.remove(asset: "a.png"))
        #expect(studio.use([.bgm: ["b.m4a"]]))
        #expect(studio.remove(asset: "a.png"))
        #expect(studio.rename(asset: "b.m4a", to: "曲"))
        #expect(studio.assets().map(\.name) == ["曲"])
    }
}
