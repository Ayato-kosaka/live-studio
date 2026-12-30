package app.livecaster.core.scene

/*
 * 場面の編集（F-06）。どれも元を変えずに新しい場面を返すので、「元に戻す」は前の値を持っておくだけでよい。
 *
 * - 無い ID を渡したら、元のまま返す（指の操作と削除が重なっても落とさない）
 * - 決まり（枚数の上限・ID の重なりなど）を破る操作は [SceneFormatException]
 * - 固定（locked）したものは、指の操作（[moveLayer]・[scaleLayer]・[rotateLayer]）では動かない。設定の画面からの [updateLayer] は効く
 */

/** 触れなくなる大きさ・画面の何十倍にもなる大きさを防ぐ。 */
private val SIZE_RANGE = 0.02f..5f

fun Scene.layer(id: String): Layer? = layers.firstOrNull { it.id == id }

/** いちばん手前に足す。 */
fun Scene.addLayer(layer: Layer): Scene = copy(layers = layers + layer).validated()

fun Scene.removeLayer(id: String): Scene = copy(layers = layers.filterNot { it.id == id })

/** 中身や見た目を変える。ID と種類は変えられない。 */
fun Scene.updateLayer(id: String, change: (Layer) -> Layer): Scene = copy(
    layers = layers.map { old ->
        if (old.id != id) {
            old
        } else {
            change(old).also {
                if (it.id != id || it::class != old::class) throw SceneFormatException("貼り付けの ID と種類は変えられない")
            }
        }
    },
).validated()

/** すぐ手前に写しを置く。少しずらすので、重なって見えなくなることは無い。 */
fun Scene.duplicateLayer(id: String, newId: String): Scene {
    val index = layers.indexOfFirst { it.id == id }
    if (index < 0) return this
    val source = layers[index]
    val moved = source.frame.copy(x = source.frame.x + 0.03f, y = source.frame.y + 0.03f)
    val copy = source.with(id = newId, frame = moved)
    return copy(layers = layers.toMutableList().apply { add(index + 1, copy) }).validated()
}

/**
 * ずらす。単位は画面の幅・高さに対する割合。
 * 中心が画面の外へ出ないところで止める（見えなくなって、二度と選べなくなるのを防ぐ）。
 */
fun Scene.moveLayer(id: String, dx: Float, dy: Float): Scene = reframe(id) { frame ->
    frame.copy(
        x = (frame.x + dx).coerceIn(-frame.width / 2, 1 - frame.width / 2),
        y = (frame.y + dy).coerceIn(-frame.height / 2, 1 - frame.height / 2),
    )
}

/** 中心を動かさずに [factor] 倍する。縦横比は保つ。 */
fun Scene.scaleLayer(id: String, factor: Float): Scene = reframe(id) { frame ->
    if (!factor.isFinite() || factor <= 0f) return@reframe frame
    // 片方だけが限度に当たって縦横比が崩れないように、倍率の方を収める。
    val least = SIZE_RANGE.start / minOf(frame.width, frame.height)
    val most = SIZE_RANGE.endInclusive / maxOf(frame.width, frame.height)
    val f = if (factor < 1f) maxOf(factor, minOf(least, 1f)) else minOf(factor, maxOf(most, 1f))
    val width = frame.width * f
    val height = frame.height * f
    frame.copy(
        x = frame.x + (frame.width - width) / 2,
        y = frame.y + (frame.height - height) / 2,
        width = width,
        height = height,
    )
}

/** 中心を軸に回す。角度は 0 以上 360 未満にそろえる。 */
fun Scene.rotateLayer(id: String, degrees: Float): Scene = reframe(id) { frame ->
    val turned = (frame.rotationDeg + degrees).mod(360f)
    // ごく小さい負の数の余りは、丸めで 360 ちょうどになる。
    frame.copy(rotationDeg = if (turned >= 360f) 0f else turned)
}

/** 重なり順を変える。[index] は奥から数えて何番目か。範囲の外は端に寄せる。 */
fun Scene.moveLayerTo(id: String, index: Int): Scene {
    val layer = layer(id) ?: return this
    val rest = layers.filterNot { it.id == id }.toMutableList()
    rest.add(index.coerceIn(0, rest.size), layer)
    return copy(layers = rest)
}

fun Scene.bringForward(id: String): Scene = moveLayerTo(id, layers.indexOfFirst { it.id == id } + 1)

fun Scene.sendBackward(id: String): Scene = moveLayerTo(id, layers.indexOfFirst { it.id == id } - 1)

fun Scene.bringToFront(id: String): Scene = moveLayerTo(id, layers.lastIndex)

fun Scene.sendToBack(id: String): Scene = moveLayerTo(id, 0)

fun Scene.setLayerVisible(id: String, visible: Boolean): Scene = updateLayer(id) { it.with(visible = visible) }

fun Scene.setLayerLocked(id: String, locked: Boolean): Scene = updateLayer(id) { it.with(locked = locked) }

fun Scene.setLayerOpacity(id: String, opacity: Float): Scene =
    updateLayer(id) { if (opacity.isFinite()) it.with(opacity = opacity.coerceIn(0f, 1f)) else it }

/** 配信中の場面を切り替える。無い ID なら変えない。 */
fun SceneCollection.switchTo(sceneId: String): SceneCollection =
    if (scenes.any { it.id == sceneId }) copy(activeSceneId = sceneId) else this

fun SceneCollection.addScene(scene: Scene): SceneCollection =
    copy(scenes = scenes + scene).also(SceneCodec::validate)

/** すぐ後ろに写しを置く。中の貼り付けの ID はそのままでよい（場面の中だけで1つならよいため）。 */
fun SceneCollection.duplicateScene(sceneId: String, newId: String, newName: String): SceneCollection {
    val index = scenes.indexOfFirst { it.id == sceneId }
    if (index < 0) return this
    val copy = scenes[index].copy(id = newId, name = newName)
    return copy(scenes = scenes.toMutableList().apply { add(index + 1, copy) }).also(SceneCodec::validate)
}

fun SceneCollection.updateScene(sceneId: String, change: (Scene) -> Scene): SceneCollection = copy(
    scenes = scenes.map { old ->
        if (old.id != sceneId) {
            old
        } else {
            change(old).also { if (it.id != sceneId) throw SceneFormatException("場面の ID は変えられない") }
        }
    },
).also(SceneCodec::validate)

/** 消す。使っている場面を消したら、隣の場面に移る。最後の1つは消さない。 */
fun SceneCollection.removeScene(sceneId: String): SceneCollection {
    val index = scenes.indexOfFirst { it.id == sceneId }
    if (index < 0 || scenes.size == 1) return this
    val rest = scenes.filterNot { it.id == sceneId }
    val active = if (activeSceneId == sceneId) rest[minOf(index, rest.lastIndex)].id else activeSceneId
    return copy(activeSceneId = active, scenes = rest, opening = opening?.takeIf { it.sceneId != sceneId })
}

fun SceneCollection.moveScene(sceneId: String, index: Int): SceneCollection {
    val scene = scenes.firstOrNull { it.id == sceneId } ?: return this
    val rest = scenes.filterNot { it.id == sceneId }.toMutableList()
    rest.add(index.coerceIn(0, rest.size), scene)
    return copy(scenes = rest)
}

/** 素材のうち、どこかの場面で使っているもの。使われていない素材の片づけに使う。 */
fun SceneCollection.usedAssetIds(): Set<String> = scenes.flatMap { it.layers }.flatMap { layer ->
    when (layer) {
        is Layer.Image -> listOf(layer.assetId)
        is Layer.Alert -> listOfNotNull(layer.imageAssetId, layer.soundAssetId)
        is Layer.Playlist -> layer.assetIds
        else -> emptyList()
    }
}.toSet()

private fun Scene.validated(): Scene = also(SceneCodec::validate)

private fun Scene.reframe(id: String, change: (Frame) -> Frame): Scene {
    val layer = layer(id)?.takeUnless { it.locked } ?: return this
    val frame = change(layer.frame)
    // 指の動きの計算が数でない値を出しても、場面を壊さない。
    if (listOf(frame.x, frame.y, frame.width, frame.height, frame.rotationDeg).any { !it.isFinite() }) return this
    return copy(layers = layers.map { if (it.id == id) it.with(frame = frame) else it })
}

private fun Layer.with(
    id: String = this.id,
    frame: Frame = this.frame,
    visible: Boolean = this.visible,
    opacity: Float = this.opacity,
    locked: Boolean = this.locked,
): Layer = when (this) {
    is Layer.Camera -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.CameraPip -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Image -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Text -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Clock -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.PinnedComment -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Alert -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Widget -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Feed -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Playlist -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Qr -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Comments -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Captions -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
    is Layer.Drawing -> copy(id = id, frame = frame, visible = visible, opacity = opacity, locked = locked)
}
