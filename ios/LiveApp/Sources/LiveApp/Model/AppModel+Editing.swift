import Foundation
import LiveCore

extension AppModel {
    // MARK: コメント

    public func pin(_ event: ChatEvent) {
        guard let chat = services.parts.chat else { return }
        guard chat.pin(eventId: event.id) else { return say("このコメントは固定できません") }
        // 置き場所の無い場面では映像に出ない。その場で足して、固定したのに出ない状態を作らない。
        if scenes.active?.pinnedComment?.visible != true { changeScenes { try $0.changingActive { try $0.withPinnedComment() } } }
    }

    public func unpin() { services.parts.chat?.unpin() }

    /// 送れたら true。送れなかったときは、画面は書いた字を残す。
    public func send(_ text: String) async -> Bool {
        await moderate("送れませんでした") { await $0.send(text, to: $1) }
    }

    public func deleteComment(_ event: ChatEvent) {
        Task {
            if await moderate("非表示にできませんでした", { moderation, _ in await moderation.delete(event) }) {
                order { await $0.notSpam(event.id) }
            }
        }
    }

    /// `durationSec` が nil なら、解除するまで。
    public func restrict(_ author: ChatAuthor, durationSec: Int64?) {
        Task { await moderate("変えられませんでした") { await $0.restrict(author, in: $1, durationSec: durationSec) } }
    }

    public func release(_ restriction: Restriction) {
        Task { await moderate("解除できませんでした") { moderation, _ in await moderation.release(restriction) } }
    }

    public func notSpam(_ event: ChatEvent) { order { await $0.notSpam(event.id) } }

    @discardableResult
    private func moderate(_ failure: String, _ action: @Sendable (Moderation, String) async -> Bool) async -> Bool {
        guard let moderation, let chatId = status.broadcast?.liveChatId else { return false }
        let done = await action(moderation, chatId)
        if !done { say(failure) }
        return done
    }

    // MARK: 場面

    public func changeScenes(_ change: @escaping @Sendable (SceneCollection) throws -> SceneCollection) {
        Task {
            switch await services.scenes.update(change) {
            case .done: break
            case .rejected: say("これ以上は置けません")
            case .notSaved: say("保存できませんでした。空き容量を確かめてください")
            }
        }
    }

    public func selectScene(_ id: String) { changeScenes { $0.switching(to: id) } }

    public func addScene(name: String, orientation: Orientation) {
        let scene = Scene(id: newId(), name: String(name.prefix(maxSceneName)), orientation: orientation)
        Task {
            guard case .rejected = await services.scenes.update({ $0.withScene(scene) }) else { return edit(scene) }
            say("これ以上は置けません")
        }
    }

    public func renameScene(_ id: String, to name: String) {
        changeScenes { all in try all.updatingScene(id) { $0.name = String(name.prefix(maxSceneName)) } }
    }

    public func duplicateScene(_ scene: Scene) {
        changeScenes { try $0.duplicatingScene(scene.id, newId: newId(), newName: String("\(scene.name) のコピー".prefix(maxSceneName))) }
    }

    public func deleteScene(_ id: String) {
        // 使っていた場面を消したとき、いまの配信の向きの場面が残るようにする。
        changeScenes { all in
            var next = all.removingScene(id).active(for: all.active?.orientation ?? .portrait)
            if next.opening?.sceneId == id { next.opening = nil }
            return next
        }
    }

    /// オープニング（F-22）に使う場面と長さ。nil でやめる。
    public func setOpening(_ opening: Opening?) {
        changeScenes { all in
            var next = all
            next.opening = opening
            return next
        }
    }

    public func edit(_ scene: Scene) {
        draft = SceneDraft(scene)
        open(.sceneEditor)
    }

    public func saveDraft() {
        guard let scene = draft?.scene else { return }
        changeScenes { $0.withScene(scene) }
        closeEditor()
    }

    public func closeEditor() {
        draft = nil
        if path.last == .sceneEditor { back() }
    }

    /// 描いた線をいまの場面に足す（F-23）。描く場所が無ければ作る。
    /// `stroke` の点は、映像の全体に対する割合。
    public func draw(_ stroke: Stroke) {
        changeScenes { try $0.changingActive { scene in
            let frame = scene.drawing?.frame ?? .full
            let placed = Stroke(points: stroke.points.enumerated().map { index, value in
                index % 2 == 0 ? (value - frame.x) / frame.width : (value - frame.y) / frame.height
            }, color: stroke.color, width: stroke.width)
            guard let drawing = scene.drawing else {
                guard case .drawing(var layer) = NewLayers.drawing() else { return scene }
                layer.strokes = [placed]
                return try scene.addingLayer(.drawing(layer))
            }
            return try scene.updatingLayer(drawing.id) { layer in
                guard case .drawing(var drawing) = layer else { return }
                // 上限を超えたら、古い線から消える。
                drawing.strokes.append(placed)
                while drawing.strokes.count > SceneCodec.maxStrokes || drawing.strokes.reduce(0, { $0 + $1.points.count / 2 }) > SceneCodec.maxStrokePoints {
                    drawing.strokes.removeFirst()
                }
                drawing.visible = true
                layer = .drawing(drawing)
            }
        } }
    }

    public func undoStroke() { changeDrawing { _ = $0.strokes.popLast() } }

    public func clearDrawing() { changeDrawing { $0.strokes = [] } }

    private func changeDrawing(_ change: @escaping @Sendable (inout Layer.Drawing) -> Void) {
        changeScenes { $0.changingActive { scene in
            scene.changing(scene.drawing?.id) { layer in
                guard case .drawing(var drawing) = layer else { return }
                change(&drawing)
                layer = .drawing(drawing)
            }
        } }
    }

    // MARK: 素材（F-36）

    /// 取り込む。だめなら知らせて nil。
    public func addAsset(file: URL, name: String, kind: AssetKind) async -> Asset? {
        let asset = await services.assets.add(file: file, name: name, kind: kind)
        if asset == nil { say(Self.unusable(kind)) }
        return asset
    }

    public func addAsset(data: Data, name: String, kind: AssetKind, fileExtension: String) async -> Asset? {
        let asset = await services.assets.add(data: data, name: name, kind: kind, fileExtension: fileExtension)
        if asset == nil { say(Self.unusable(kind)) }
        return asset
    }

    public func addMaterial(_ material: Material) async -> Asset? {
        guard let data = await services.remote.material(material) else {
            say("素材を取れませんでした")
            return nil
        }
        let ending = URL(string: material.url)?.pathExtension ?? "png"
        return await addAsset(data: data, name: material.name, kind: .image, fileExtension: ending)
    }

    static func unusable(_ kind: AssetKind) -> String {
        switch kind {
        case .image, .animation: "この画像は使えません"
        case .video: "この動画は使えません"
        case .audio: "この音は使えません"
        }
    }

    public func renameAsset(_ id: String, to name: String) { Task { await services.assets.rename(id, to: name) } }

    /// `id` を使っているところ。消す前に見せる。
    public func users(ofAsset id: String) -> [String] {
        var users = scenes.scenes.filter { SceneCollection(activeSceneId: $0.id, scenes: [$0]).usedAssetIds.contains(id) }.map { "「\($0.name)」" }
        if settings.bgm?.assetIds.contains(id) == true { users.append("BGM") }
        if settings.thumbnailAssetId == id { users.append("サムネイル") }
        if settings.standbyImageId == id { users.append("カメラを隠しているあいだの絵") }
        return users
    }

    public func deleteAsset(_ id: String) {
        Task {
            // 使っているところから先に外す。残すと、開けない素材を探し続ける。
            await save { settings in
                if settings.thumbnailAssetId == id { settings.thumbnailAssetId = nil }
                if settings.standbyImageId == id { settings.standbyImageId = nil }
                settings.bgm?.assetIds.removeAll { $0 == id }
                if settings.bgm?.assetIds.isEmpty == true { settings.bgm = nil }
            }
            await services.scenes.update { all in
                var next = all
                next.scenes = try all.scenes.map { try $0.withoutAsset(id) }
                return next
            }
            await services.assets.remove(id)
        }
    }

    /// 曲を足す。初めてなら流し始める。
    public func addBgm(_ id: String) {
        change { settings in
            var bgm = settings.bgm ?? BgmChoice(assetIds: [])
            if !bgm.assetIds.contains(id) { bgm.assetIds.append(id) }
            settings.bgm = bgm
        }
    }

    public func removeBgm(_ id: String) {
        change { settings in
            settings.bgm?.assetIds.removeAll { $0 == id }
            if settings.bgm?.assetIds.isEmpty == true { settings.bgm = nil }
        }
    }
}

extension Scene {
    /// `id` の素材を使っている貼り付けを外す。
    func withoutAsset(_ id: String) throws -> Scene {
        var scene = self
        for layer in layers {
            switch layer {
            case .image(let image) where image.assetId == id: scene = scene.removingLayer(image.id)
            case .playlist(let playlist) where playlist.assetIds.contains(id):
                let left = playlist.assetIds.filter { $0 != id }
                scene = left.isEmpty ? scene.removingLayer(playlist.id) : try scene.updatingLayer(playlist.id) { layer in
                    guard case .playlist(var playlist) = layer else { return }
                    playlist.assetIds = left
                    layer = .playlist(playlist)
                }
            case .alert(let alert) where alert.imageAssetId == id || alert.soundAssetId == id:
                scene = try scene.updatingLayer(alert.id) { layer in
                    guard case .alert(var alert) = layer else { return }
                    if alert.imageAssetId == id { alert.imageAssetId = nil }
                    if alert.soundAssetId == id { alert.soundAssetId = nil }
                    layer = .alert(alert)
                }
            default: break
            }
        }
        return scene
    }
}
