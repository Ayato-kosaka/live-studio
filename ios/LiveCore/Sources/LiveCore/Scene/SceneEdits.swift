// 場面の編集（F-06）。どれも元を変えずに新しい場面を返すので、「元に戻す」は前の値を持っておくだけでよい。
//
// - 無い ID を渡したら、元のまま返す（指の操作と削除が重なっても落とさない）
// - 決まり（枚数の上限・ID の重なりなど）を破る操作は `SceneFormatError`
// - 固定（locked）したものは、指の操作（`movingLayer`・`scalingLayer`・`rotatingLayer`）では動かない。設定の画面からの `updatingLayer` は効く

/// 触れなくなる大きさ・画面の何十倍にもなる大きさを防ぐ。
private let sizeRange: ClosedRange<Float> = 0.02...5

extension Scene {
    public func layer(_ id: String) -> Layer? { layers.first { $0.id == id } }

    /// いちばん手前に足す。
    public func addingLayer(_ layer: Layer) throws -> Scene {
        try with(layers: layers + [layer]).validated()
    }

    public func removingLayer(_ id: String) -> Scene {
        with(layers: layers.filter { $0.id != id })
    }

    /// 中身や見た目を変える。ID と種類は変えられない。
    public func updatingLayer(_ id: String, _ change: (inout Layer) throws -> Void) throws -> Scene {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return self }
        var layer = layers[index]
        try change(&layer)
        guard layer.id == id, layer.kindIndex == layers[index].kindIndex else {
            throw SceneFormatError("貼り付けの ID と種類は変えられない")
        }
        var scene = self
        scene.layers[index] = layer
        return try scene.validated()
    }

    /// すぐ手前に写しを置く。少しずらすので、重なって見えなくなることは無い。
    public func duplicatingLayer(_ id: String, newId: String) throws -> Scene {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return self }
        var copy = layers[index].renamed(newId)
        copy.frame.x += 0.03
        copy.frame.y += 0.03
        var scene = self
        scene.layers.insert(copy, at: index + 1)
        return try scene.validated()
    }

    /// ずらす。単位は画面の幅・高さに対する割合。
    /// 中心が画面の外へ出ないところで止める（見えなくなって、二度と選べなくなるのを防ぐ）。
    public func movingLayer(_ id: String, dx: Float, dy: Float) -> Scene {
        reframing(id) { frame in
            frame.x = clamp(frame.x + dx, -frame.width / 2, 1 - frame.width / 2)
            frame.y = clamp(frame.y + dy, -frame.height / 2, 1 - frame.height / 2)
        }
    }

    /// 中心を動かさずに `factor` 倍する。縦横比は保つ。
    public func scalingLayer(_ id: String, by factor: Float) -> Scene {
        reframing(id) { frame in
            guard factor.isFinite, factor > 0 else { return }
            // 片方だけが限度に当たって縦横比が崩れないように、倍率の方を収める。
            let least = sizeRange.lowerBound / min(frame.width, frame.height)
            let most = sizeRange.upperBound / max(frame.width, frame.height)
            let f = factor < 1 ? max(factor, min(least, 1)) : min(factor, max(most, 1))
            let width = frame.width * f
            let height = frame.height * f
            frame.x += (frame.width - width) / 2
            frame.y += (frame.height - height) / 2
            frame.width = width
            frame.height = height
        }
    }

    /// 中心を軸に回す。角度は 0 以上 360 未満にそろえる。
    public func rotatingLayer(_ id: String, by degrees: Float) -> Scene {
        reframing(id) { frame in
            let left = (frame.rotationDeg + degrees).truncatingRemainder(dividingBy: 360)
            let turned = left < 0 ? left + 360 : left
            // ごく小さい負の数の余りは、丸めで 360 ちょうどになる。
            frame.rotationDeg = turned >= 360 ? 0 : turned
        }
    }

    /// 重なり順を変える。`index` は奥から数えて何番目か。範囲の外は端に寄せる。
    public func movingLayer(_ id: String, to index: Int) -> Scene {
        guard let layer = layer(id) else { return self }
        var rest = layers.filter { $0.id != id }
        rest.insert(layer, at: min(max(index, 0), rest.count))
        return with(layers: rest)
    }

    public func bringingForward(_ id: String) -> Scene { movingLayer(id, to: index(of: id) + 1) }

    public func sendingBackward(_ id: String) -> Scene { movingLayer(id, to: index(of: id) - 1) }

    public func bringingToFront(_ id: String) -> Scene { movingLayer(id, to: layers.count - 1) }

    public func sendingToBack(_ id: String) -> Scene { movingLayer(id, to: 0) }

    /// 濃さは 0〜1 に収める。数でない値なら変えない。
    public func settingOpacity(_ id: String, _ opacity: Float) throws -> Scene {
        try updatingLayer(id) { if opacity.isFinite { $0.opacity = clamp(opacity, 0, 1) } }
    }

    public func settingVisible(_ id: String, _ visible: Bool) throws -> Scene {
        try updatingLayer(id) { $0.visible = visible }
    }

    public func settingLocked(_ id: String, _ locked: Bool) throws -> Scene {
        try updatingLayer(id) { $0.locked = locked }
    }

    private func index(of id: String) -> Int { layers.firstIndex { $0.id == id } ?? 0 }

    private func with(layers: [Layer]) -> Scene {
        var scene = self
        scene.layers = layers
        return scene
    }

    private func validated() throws -> Scene {
        try SceneCodec.validate(self)
        return self
    }

    private func reframing(_ id: String, _ change: (inout Frame) -> Void) -> Scene {
        guard let index = layers.firstIndex(where: { $0.id == id }), !layers[index].locked else { return self }
        var frame = layers[index].frame
        change(&frame)
        // 指の動きの計算が数でない値を出しても、場面を壊さない。
        guard [frame.x, frame.y, frame.width, frame.height, frame.rotationDeg].allSatisfy(\.isFinite) else { return self }
        var scene = self
        scene.layers[index].frame = frame
        return scene
    }
}

extension SceneCollection {
    /// 配信中の場面を切り替える。無い ID なら変えない。
    public func switching(to sceneId: String) -> SceneCollection {
        guard scenes.contains(where: { $0.id == sceneId }) else { return self }
        var next = self
        next.activeSceneId = sceneId
        return next
    }

    public func addingScene(_ scene: Scene) throws -> SceneCollection {
        var next = self
        next.scenes.append(scene)
        return try next.validated()
    }

    /// すぐ後ろに写しを置く。中の貼り付けの ID はそのままでよい（場面の中だけで1つならよいため）。
    public func duplicatingScene(_ sceneId: String, newId: String, newName: String) throws -> SceneCollection {
        guard let index = scenes.firstIndex(where: { $0.id == sceneId }) else { return self }
        var copy = scenes[index]
        copy.id = newId
        copy.name = newName
        var next = self
        next.scenes.insert(copy, at: index + 1)
        return try next.validated()
    }

    public func updatingScene(_ sceneId: String, _ change: (inout Scene) throws -> Void) throws -> SceneCollection {
        guard let index = scenes.firstIndex(where: { $0.id == sceneId }) else { return self }
        var next = self
        try change(&next.scenes[index])
        guard next.scenes[index].id == sceneId else { throw SceneFormatError("場面の ID は変えられない") }
        return try next.validated()
    }

    /// 消す。使っている場面を消したら、隣の場面に移る。最後の1つは消さない。
    public func removingScene(_ sceneId: String) -> SceneCollection {
        guard let index = scenes.firstIndex(where: { $0.id == sceneId }), scenes.count > 1 else { return self }
        var next = self
        next.scenes.remove(at: index)
        if activeSceneId == sceneId { next.activeSceneId = next.scenes[min(index, next.scenes.count - 1)].id }
        return next
    }

    public func movingScene(_ sceneId: String, to index: Int) -> SceneCollection {
        guard let from = scenes.firstIndex(where: { $0.id == sceneId }) else { return self }
        var next = self
        let scene = next.scenes.remove(at: from)
        next.scenes.insert(scene, at: min(max(index, 0), next.scenes.count))
        return next
    }

    /// 素材のうち、どこかの場面で使っているもの。使われていない素材の片づけに使う。
    public var usedAssetIds: Set<String> {
        Set(scenes.flatMap(\.layers).flatMap { layer -> [String] in
            switch layer {
            case .image(let l): [l.assetId]
            case .alert(let l): [l.imageAssetId, l.soundAssetId].compactMap(\.self)
            default: []
            }
        })
    }

    private func validated() throws -> SceneCollection {
        try SceneCodec.validate(self)
        return self
    }
}

private func clamp(_ value: Float, _ low: Float, _ high: Float) -> Float {
    value.isNaN ? value : min(max(value, low), high)
}

extension Layer {
    /// 種類を比べるための番号。
    fileprivate var kindIndex: Int {
        switch self {
        case .camera: 0
        case .cameraPip: 1
        case .image: 2
        case .text: 3
        case .clock: 4
        case .pinnedComment: 5
        case .alert: 6
        case .widget: 7
        }
    }

    /// ID だけを替えた写し。
    fileprivate func renamed(_ id: String) -> Layer {
        switch self {
        case .camera(var l): l.id = id; return .camera(l)
        case .cameraPip(var l): l.id = id; return .cameraPip(l)
        case .image(var l): l.id = id; return .image(l)
        case .text(var l): l.id = id; return .text(l)
        case .clock(var l): l.id = id; return .clock(l)
        case .pinnedComment(var l): l.id = id; return .pinnedComment(l)
        case .alert(var l): l.id = id; return .alert(l)
        case .widget(var l): l.id = id; return .widget(l)
        }
    }
}
