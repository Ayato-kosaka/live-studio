import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("場面")
struct SceneTests {
    private let label = Layer.text(.init(id: "t", frame: Frame(x: 0.1, y: 0.2, width: 0.4, height: 0.2), text: "見本"))
    private let image = Layer.image(.init(id: "i", frame: Frame(x: 0.5, y: 0.5, width: 0.2, height: 0.2), assetId: "a.png"))

    private var scene: Scene {
        get throws { try Scene(id: "s", name: "場面").addingLayer(label).addingLayer(image) }
    }

    private static func dumped(_ value: some Any) -> String {
        var text = "\(value) \(String(reflecting: value)) "
        dump(value, to: &text)
        return text
    }

    // ---- 保存の形 ----

    @Test func 正しい場面は_読んで書いて読み直しても同じ() throws {
        for file in try TestData.files("scene/valid") {
            let first = try SceneCodec.decode(Data(contentsOf: file))
            #expect(try SceneCodec.decode(SceneCodec.encode(first)) == first)
        }
    }

    @Test func 見本には全部の種類の貼り付けが入っている() throws {
        let file = TestData.root.appendingPathComponent("scene/valid/all-layers.json")
        let kinds = try SceneCodec.decode(Data(contentsOf: file)).scenes.flatMap(\.layers).map { layer in
            switch layer {
            case .camera: 0
            case .cameraPip: 1
            case .image: 2
            case .text: 3
            case .clock: 4
            case .pinnedComment: 5
            case .alert: 6
            case .widget: 7
            case .feed: 8
            case .playlist: 9
            case .qr: 10
            case .comments: 11
            case .captions: 12
            case .drawing: 13
            }
        }
        #expect(Set(kinds) == Set(0...13))
    }

    @Test func 壊れた場面は断り_失敗の文にURLを出さない() throws {
        for file in try TestData.files("scene/invalid") {
            let error = #expect(throws: SceneFormatError.self, "\(file.lastPathComponent)") { try SceneCodec.decode(Data(contentsOf: file)) }
            #expect(!Self.dumped(error as Any).contains("do-not-leak"))
        }
    }

    @Test func JSONとして読めないものも_同じ失敗で断る() {
        for text in ["", "[]", "{", #"{"version":"x"}"#, #"{"version":1}"#, #"{"scenes":[]}"#] {
            #expect(throws: SceneFormatError.self, "\(text)") { try SceneCodec.decode(Data(text.utf8)) }
        }
        let broken = #"{"version":1,"activeSceneId":"a","scenes":[{"id":"a","name":"n","layers":[{"type":"widget","url":"https://x.invalid/?key=do-not-leak"}]}]}"#
        let error = #expect(throws: SceneFormatError.self) { try SceneCodec.decode(Data(broken.utf8)) }
        #expect(!Self.dumped(error as Any).contains("do-not-leak"))
    }

    @Test func 知らない欄は読み飛ばす() throws {
        let text = #"{"version":1,"activeSceneId":"a","future":1,"scenes":[{"id":"a","name":"n","layers":[]}]}"#
        #expect(try SceneCodec.decode(Data(text.utf8)).activeSceneId == "a")
    }

    @Test func ウィジェットは文字にしてもURLを出さず_保存には残る() throws {
        let widget = Layer.widget(.init(id: "w", frame: .full, url: "https://x.invalid/?key=do-not-leak"))
        let collection = SceneCollection(activeSceneId: "a", scenes: [Scene(id: "a", name: "n", layers: [widget])])
        #expect(!Self.dumped(collection).contains("do-not-leak"))
        #expect(String(decoding: try SceneCodec.encode(collection), as: UTF8.self).contains("do-not-leak"))
    }

    @Test func 決まりを破った場面は保存もしない() {
        let twoCameras = Scene(id: "a", name: "n", layers: [.camera(.init(id: "c")), .camera(.init(id: "d"))])
        #expect(throws: SceneFormatError.self) { try SceneCodec.encode(SceneCollection(activeSceneId: "a", scenes: [twoCameras])) }
    }

    /// 既定は黒い縁取りなので、「無し」を書かずに保存すると、読み直したときに縁が付いて戻る。
    @Test func 縁取り無しは_保存しても無しのまま() throws {
        var plain = TextStyle()
        plain.outlineColor = nil
        let text = Layer.text(.init(id: "t", frame: .full, text: "字", style: plain))
        let collection = SceneCollection(activeSceneId: "a", scenes: [Scene(id: "a", name: "n", layers: [text])])
        #expect(try SceneCodec.decode(SceneCodec.encode(collection)) == collection)
    }

    // ---- 編集 ----

    @Test func 足したものはいちばん手前_重なり順を変えられる() throws {
        let scene = try scene
        func order(_ scene: Scene) -> [String] { scene.layers.map(\.id) }
        #expect(order(scene) == ["camera", "t", "i"])
        #expect(order(scene.bringingForward("t")) == ["camera", "i", "t"])
        #expect(order(scene.sendingBackward("i")) == ["camera", "i", "t"])
        #expect(order(scene.sendingToBack("i")) == ["i", "camera", "t"])
        #expect(order(scene.bringingToFront("t")) == ["camera", "i", "t"])
        #expect(scene.bringingForward("i") == scene)
        #expect(scene.sendingBackward("camera") == scene)
    }

    @Test func 拡大しても中心が動かず_縦横比が変わらない() throws {
        let frame = try #require(try scene.scalingLayer("t", by: 2).layer("t")).frame
        #expect((frame.width, frame.height) == (0.8, 0.4))
        #expect(abs(frame.x + frame.width / 2 - 0.3) < 1e-5)
        #expect(abs(frame.y + frame.height / 2 - 0.3) < 1e-5)
    }

    @Test func どう動かしても_見失う大きさ_場所にならない() throws {
        let wild: [Float] = [0, 0.001, 0.5, 1.01, 3, 1e9, -2, .nan, .infinity]
        for seed in 0..<300 {
            var random = SeededRandom(seed)
            var scene = try scene
            for _ in 0..<60 {
                let (a, b) = (wild.randomElement(using: &random) ?? 0, wild.randomElement(using: &random) ?? 0)
                switch Int.random(in: 0..<3, using: &random) {
                case 0: scene = scene.movingLayer("t", dx: a, dy: b)
                case 1: scene = scene.scalingLayer("t", by: a)
                default: scene = scene.rotatingLayer("t", by: a * 100)
                }
            }
            _ = try SceneCodec.encode(SceneCollection(activeSceneId: "s", scenes: [scene]))
            let f = try #require(scene.layer("t")).frame
            #expect((0.0199...5.01).contains(f.width) && (0.0099...5.01).contains(f.height), "seed=\(seed) \(f)")
            #expect((-0.01...1.01).contains(f.x + f.width / 2) && (-0.01...1.01).contains(f.y + f.height / 2), "seed=\(seed) \(f)")
            #expect((0..<360).contains(f.rotationDeg), "seed=\(seed) \(f)")
        }
    }

    @Test func 固定したものは指で動かず_設定からは変えられる() throws {
        let locked = try scene.settingLocked("t", true)
        #expect(locked.movingLayer("t", dx: 0.1, dy: 0) == locked)
        #expect(locked.scalingLayer("t", by: 2) == locked)
        #expect(locked.rotatingLayer("t", by: 10) == locked)
        let changed = try locked.updatingLayer("t") { layer in
            guard case .text(var text) = layer else { return }
            text.text = "新しい字"
            layer = .text(text)
        }
        guard case .text(let text) = changed.layer("t") else { return #expect(Bool(false)) }
        #expect(text.text == "新しい字")
        #expect(try locked.settingLocked("t", false).layer("t")?.locked == false)
    }

    @Test func 無いものを触っても_元のまま() throws {
        let scene = try scene
        #expect(scene.movingLayer("x", dx: 1, dy: 1) == scene)
        #expect(scene.movingLayer("x", to: 0) == scene)
        #expect(try scene.duplicatingLayer("x", newId: "y") == scene)
        #expect(scene.removingLayer("x") == scene)
        #expect(try scene.settingVisible("x", false) == scene)
    }

    @Test func 決まりを破る操作は断る() throws {
        let scene = try scene
        #expect(throws: SceneFormatError.self) { try scene.addingLayer(label) }
        #expect(throws: SceneFormatError.self) { try scene.addingLayer(.camera(.init(id: "camera2"))) }
        #expect(throws: SceneFormatError.self) { try scene.duplicatingLayer("camera", newId: "camera2") }
        #expect(throws: SceneFormatError.self) { try scene.updatingLayer("t") { $0 = image } }
        let widgets = try (1...SceneCodec.maxWidgets).reduce(scene) {
            try $0.addingLayer(.widget(.init(id: "w\($1)", frame: .full, url: "https://x.invalid/")))
        }
        #expect(throws: SceneFormatError.self) { try widgets.duplicatingLayer("w1", newId: "w9") }
    }

    @Test func 写しはすぐ手前に_少しずれて置かれる() throws {
        let copied = try scene.duplicatingLayer("t", newId: "t2")
        #expect(copied.layers.map(\.id) == ["camera", "t", "t2", "i"])
        #expect(copied.layer("t2")?.frame != copied.layer("t")?.frame)
    }

    @Test func 濃さと表示を変えられる() throws {
        let scene = try scene
        #expect(try scene.settingOpacity("t", 7).layer("t")?.opacity == 1)
        #expect(try scene.settingOpacity("t", 0.4).layer("t")?.opacity == 0.4)
        #expect(try scene.settingOpacity("t", .nan).layer("t")?.opacity == 1)
        #expect(try scene.settingVisible("t", false).layer("t")?.visible == false)
    }

    @Test func 場面を切り替え_写し_並べ替え_消せる() throws {
        let one = SceneCollection(activeSceneId: "s", scenes: [try scene])
        let two = try one.duplicatingScene("s", newId: "s2", newName: "写し").switching(to: "s2")
        #expect(two.active?.name == "写し")
        #expect(two.active?.layers == one.active?.layers)
        #expect(two.switching(to: "無い").activeSceneId == "s2")
        #expect(two.movingScene("s2", to: 0).scenes.map(\.id) == ["s2", "s"])
        #expect(two.removingScene("s2").activeSceneId == "s")
        #expect(two.removingScene("s").activeSceneId == "s2")
        #expect(one.removingScene("s") == one, "最後の1つは消さない")
        var withOpening = two
        withOpening.opening = Opening(sceneId: "s2")
        #expect(withOpening.removingScene("s2").opening == nil, "オープニングに使っていた場面を消したら、オープニングも外す")
        #expect(withOpening.removingScene("s").opening?.sceneId == "s2")
        #expect(throws: SceneFormatError.self) { try two.duplicatingScene("s", newId: "s2", newName: "重なる") }
        let renamed = try two.updatingScene("s") { $0.name = "夜" }
        #expect(renamed.scenes.first?.name == "夜")
    }

    @Test func 使っている素材が分かる() throws {
        let alert = Layer.alert(.init(id: "a", frame: .full, imageAssetId: "pig.png", soundAssetId: "coin.ogg"))
        let collection = SceneCollection(activeSceneId: "s", scenes: [try scene.addingLayer(alert)])
        #expect(collection.usedAssetIds == ["a.png", "pig.png", "coin.ogg"])
        let videos = try scene.addingLayer(.playlist(.init(id: "v", assetIds: ["a.mp4", "b.mp4"])))
        #expect(SceneCollection(activeSceneId: "s", scenes: [videos]).usedAssetIds.isSuperset(of: ["a.mp4", "b.mp4"]), "流す動画を、使っていない素材として消さない")
    }

    // ---- 保存 ----

    @Test func まだ無ければ_カメラだけの場面が1つ() async throws {
        let folder = try TemporaryFolder()
        let first = await FileSceneStore(file: folder.url.appendingPathComponent("scenes.json")).load()
        #expect(first.scenes.map(\.layers) == [[.camera(.init(id: "camera"))]])
        #expect(try folder.names().isEmpty)
    }

    @Test func 読めない保存は別名で残し_重なっても上書きしない() async throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appendingPathComponent("scenes.json")
        let sample = try FileSceneStore.defaultScenes().addingScene(Scene(id: "b", name: "二つ目"))
        for (i, text) in ["こわれた", #"{"version":2,"activeSceneId":"a","scenes":[]}"#].enumerated() {
            try Data(text.utf8).write(to: file)
            let store = FileSceneStore(file: file)
            #expect(await store.load() == FileSceneStore.defaultScenes())
            try await store.save(sample)
            let aside = folder.url.appendingPathComponent("scenes.json.unreadable-\(i + 1)")
            #expect(try String(contentsOf: aside, encoding: .utf8) == text)
            #expect(await store.load() == sample)
        }
    }

    @Test func 書けないときは知らせ_前の保存が残る() async throws {
        let folder = try TemporaryFolder()
        let store = FileSceneStore(file: folder.url.appendingPathComponent("scenes.json"))
        let sample = FileSceneStore.defaultScenes(name: "前の保存")
        try await store.save(sample)
        var broken = sample
        broken.activeSceneId = "無い"
        let unsaveable = broken
        await #expect(throws: SceneFormatError.self) { try await store.save(unsaveable) }
        // 途中のファイルと同じ名前のフォルダーがあると、書き始められない。
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("scenes.json.tmp/x"), withIntermediateDirectories: true)
        await #expect(throws: (any Error).self) { try await store.save(FileSceneStore.defaultScenes()) }
        #expect(await store.load() == sample)
    }
}
