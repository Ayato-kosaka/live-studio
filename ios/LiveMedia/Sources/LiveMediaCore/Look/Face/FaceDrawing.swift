import Foundation
import LiveCore

/// 顔の補正を描くために GPU に渡すもの全部。1つの顔につき、
/// 1. 顔のまわりを小さく写す（`tile`）
/// 2. 顔の網で「どこに何を効かせるか」を描く（`map`、4枚へ1度に）
/// 3. 肌の上だけの広いぼかしを作る（`soft`、横と縦）
/// 4. 顔のまわりの格子を、元のカメラの絵の上へ1度だけ描く
/// 形だけなら 1〜3 は要らず、4 だけになる。顔の外の画素には何の費用も掛からない。
public struct FaceDrawing: Sendable {
    public static let tile = 384
    public static let map = 512
    public static let soft = 192

    public var faces: [Face] = []
    public let hasSkin: Bool
    public let hasMakeup: Bool
    public let accessory: Accessory?
    /// 小窓など、枠からはみ出させられない所では、角の丸み・透け・傾きを、顔まで描き終えたこの大きさの1枚に掛ける。
    public let window: Size?

    public var needsTiles: Bool { hasSkin || hasMakeup }

    public struct Size: Equatable, Sendable {
        public let width, height: Int
    }

    public struct Face: Sendable {
        /// 格子を描くか。形が動かず、肌もメイクも無ければ、描いても変わらない。
        public let hasPatch: Bool
        /// 格子の点ごとの、元の絵のどこを見るかのずれ（顔の中の長さ）。
        public let offsets: [SIMD2<Float>]
        /// 網の点の、顔の中の位置（xy）と、こちらを向いている割合（z）。
        public let mesh: [SIMD4<Float>]
        /// 口の内側も描くか。閉じた口の内側は線ほどの細さで、描くと唇の色が途切れる。
        public let opensMouth: Bool
        /// 飾りの点。並びは `mesh` と同じ。
        public let wear: [SIMD4<Float>]
        /// 顔の中 → 画面の位置、顔の中 → 絵の中の位置。
        public let position, uv: Affine
        /// 顔のまわりの四角の中の位置（左上が原点）→ 絵の中の位置。
        public let tileUv: Affine
        public let uniforms: FaceUniforms
    }

    /// `item` は顔が映っているカメラ。`shape` は、その絵の形（見せる向き）。
    init(_ look: FaceLook, _ views: [FaceView], on item: DrawItem, shape: SourceShape, mesh: FaceMesh, canvasW: Int, canvasH: Int) {
        hasSkin = look.hasSkin
        hasMakeup = look.makeup != nil
        accessory = look.accessory
        let fills = item.position.isNear(.fullscreen) && item.opacity >= 1 && item.cornerRadius <= 0
        window = fills ? nil : Size(width: min(max(Int(item.width), 16), canvasW), height: min(max(Int(item.height), 16), canvasH))

        let space = ViewSpace(shape)
        let fields = Self.shapes(look.shape, views, space)
        // 立てた元の絵 → 画面の位置
        let toScreen = (window == nil ? item.position : .fullscreen).after(item.uv.inverse).after(space.toImage)
        let box = Affine(ax: FaceUniforms.box.z, bx: 0, cx: FaceUniforms.box.x, ay: 0, by: FaceUniforms.box.w, cy: FaceUniforms.box.y)
        for (i, view) in views.enumerated() {
            let field = fields[i]
            let toImage = space.toImage.after(view.place)
            faces.append(Face(
                hasPatch: field.shape != nil || hasSkin || hasMakeup, offsets: field.offsets,
                mesh: needsTiles ? Self.place(view, mesh) : [],
                opensMouth: view.points[14].y - view.points[13].y > 0.014,
                wear: look.accessory.map { Self.wear($0, view, field.shape) } ?? [],
                position: toScreen.after(view.place), uv: toImage, tileUv: toImage.after(box),
                uniforms: FaceUniforms(look, view, others: views.indices.filter { $0 != i }.map { views[$0] })
            ))
        }
    }

    // MARK: - 形

    typealias Shaped = (shape: ShapeField?, offsets: [SIMD2<Float>])

    static func shapes(_ shape: FaceShape, _ views: [FaceView], _ space: ViewSpace) -> [Shaped] {
        var out: [Shaped] = views.enumerated().map { i, view in
            let others = views.enumerated().filter { $0.offset != i }.map { _, other in
                ShapeField.Other(center: view.local(other.center), scale: view.size / other.size, strength: other.strength)
            }
            var offsets = [SIMD2<Float>](repeating: .zero, count: ShapeGrid.places.count)
            let field = ShapeField(shape, view.points, view.pose, others: others, offsets: &offsets)
            // 混ぜる前に弱める。片方だけ現れかけ・消えかけのときも、境目で両方の値がそろう。
            if view.strength < 1 { for n in offsets.indices { offsets[n] *= view.strength } }
            return (field, offsets)
        }
        keepApart(&out, views)
        for i in out.indices where out[i].shape != nil { keepInside(&out[i].offsets, views[i], space) }
        return out
    }

    /// 顔が寄っているとき、となりの顔の輪郭まで動かさない。境目で両方のずれが同じ値になるように混ぜる。
    private static func keepApart(_ shaped: inout [Shaped], _ views: [FaceView]) {
        let plain = shaped.map(\.offsets)
        for (a, own) in views.enumerated() {
            for (b, other) in views.enumerated() where a != b {
                if length(own.center - other.center) > 1.1 * (own.size + other.size) + max(own.size, other.size) { continue }
                let scale = other.size / own.size
                for (n, p) in ShapeGrid.places.enumerated() {
                    let there = other.local(own.view(p))
                    // 自分の側で 1、境目で半分、相手の側で 0。
                    let mine = smoothStep(-0.35, 0.35, length(there) - length(p))
                    if mine >= 1 { continue }
                    let theirs = ShapeGrid.sample(plain[b], there).turned(other.roll - own.roll) * scale
                    shaped[a].offsets[n] = shaped[a].offsets[n] * mine + theirs * (1 - mine)
                }
            }
        }
    }

    /// 顔が画面の端にあるとき、絵の外を引き込まない。外には、端の色が延びた筋か、切り落とす前の要らない画素しか無い。
    /// 端までの残りの半分を超えさせない。残りいっぱいまで許すと、端の数画素が筋のように延びる。
    private static func keepInside(_ offsets: inout [SIMD2<Float>], _ face: FaceView, _ space: ViewSpace) {
        let end = SIMD2(Float(space.width), Float(space.height))
        let reach = 1.7 * face.size
        if face.center.min() > reach, (end - face.center).min() > reach { return }
        func held(_ at: Float, _ by: Float, _ end: Float) -> Float {
            let left = max(by < 0 ? at : end - at, 0) / 2
            return by == 0 || left == 0 ? 0 : left * tanh(by / left)
        }
        for (n, p) in ShapeGrid.places.enumerated() where offsets[n] != .zero {
            let (at, by) = (face.view(p), offsets[n].turned(face.roll) * face.size)
            offsets[n] = SIMD2(held(at.x, by.x, end.x), held(at.y, by.y, end.y)).turned(-face.roll) / face.size
        }
    }

    // MARK: - 網

    static func place(_ view: FaceView, _ mesh: FaceMesh) -> [SIMD4<Float>] {
        let p = view.points
        var normals = [SIMD3<Float>](repeating: .zero, count: FaceMesh.meshPoints)
        for t in stride(from: 0, to: mesh.skin.count, by: 3) {
            let (a, b, c) = (Int(mesh.skin[t]), Int(mesh.skin[t + 1]), Int(mesh.skin[t + 2]))
            if c >= FaceMesh.meshPoints || b >= FaceMesh.meshPoints || a >= FaceMesh.meshPoints { continue }
            let n = cross(p[b] - p[a], p[c] - p[a])
            for i in [a, b, c] { normals[i] += n }
        }
        var out = (0..<FaceMesh.meshPoints).map { i in
            SIMD4(p[i].x, p[i].y, smoothStep(0, 0.32, -normals[i].z / max(length(normals[i]), 1e-9)), 0)
        }
        // 口を開けると、唇の内側の縁が細く残りやすい。内側へ少しかぶせる。
        let lip = FacePoint.innerLip
        let middle = lip.reduce(SIMD4<Float>.zero) { $0 + out[$1] } / Float(lip.count)
        for i in lip { out[i] += (middle - out[i]) * SIMD4(0.05, 0.16, 0, 0) }
        // 額は、頭の上の向きへひろげる。
        let up = view.pose.axis(1).xy
        for (of, share) in mesh.top {
            let reach = forehead * share
            out.append(SIMD4(out[of].x * (1 + 0.12 * share) - up.x * reach, out[of].y - up.y * reach, out[of].z, 0))
        }
        return out
    }

    /// 額をひろげる長さ。
    private static let forehead: Float = 0.30

    // MARK: - 飾り

    static func wear(_ accessory: Accessory, _ view: FaceView, _ field: ShapeField?) -> [SIMD4<Float>] {
        accessory.parts.flatMap { part in
            part.places.map { place in
                var p = view.pose.map(part.at(place.x, place.y))
                if let field { p += (field.forward(p) - p) * view.strength }
                return SIMD4(p.x, p.y, facing(part, view.pose, place.x, place.y) * part.shown(place.x), 0)
            }
        }
    }

    /// 面がこちらを向いている割合。裏側と、真横を向いた所は消す。
    private static func facing(_ part: Accessory.Part, _ pose: HeadPose, _ u: Float, _ v: Float) -> Float {
        let e: Float = 0.04
        let n = cross(
            part.at(min(u + e, 1), v) - part.at(max(u - e, 0), v), part.at(u, max(v - e, 0)) - part.at(u, min(v + e, 1))
        )
        // 絵の手前向き（-z）の成分。標準の顔は y・z が逆向き。
        let toward = -(pose.rows[2] * SIMD3(n.x, -n.y, -n.z)).sum() / max(length(n), 1e-6)
        return smoothStep(0.02, 0.22, toward)
    }
}

/// 顔のまわりを描く計算に渡す数。並びは `Look.h` の `FaceUniforms` と同じ（4つずつの Float だけなので、詰め物は無い）。
public struct FaceUniforms: Equatable, Sendable {
    /// 顔のまわりの四角（左・上・幅・高さ。顔の幅が 1）。
    static let box = SIMD4<Float>(-0.70, -0.74, 1.40, 1.48)

    public var box = Self.box
    /// ほかの顔の中心（xy）と大きさの比（z）。
    public var other0 = SIMD4<Float>(0, 0, 1_000, 1)
    public var other1 = SIMD4<Float>(0, 0, 1_000, 1)
    public var skinTone: SIMD4<Float>
    public var care = SIMD4<Float>.zero
    public var lines = SIMD4<Float>.zero
    public var form = SIMD4<Float>.zero
    public var lip = SIMD4<Float>.zero
    public var lipLook = SIMD4<Float>.zero
    public var cheek = SIMD4<Float>.zero
    public var brow = SIMD4<Float>.zero
    public var shadow = SIMD4<Float>.zero
    public var deep = SIMD4<Float>.zero
    public var liner = SIMD4<Float>.zero
    public var eyeLook = SIMD4<Float>.zero
    /// 飾りに掛ける光の色と、濃さ。
    public var light: SIMD4<Float>
    /// (効かせる割合, ぼかしで同じ肌とみなす狭さ, -, -)
    public var amount: SIMD4<Float>

    init(_ look: FaceLook, _ face: FaceView, others: [FaceView]) {
        func other(_ i: Int) -> SIMD4<Float>? {
            guard i < others.count else { return nil }
            let at = face.local(others[i].center)
            return SIMD4(at.x, at.y, face.size / others[i].size, 0)
        }
        other0 = other(0) ?? other0
        other1 = other(1) ?? other1
        let measured = luma(face.skin)
        let tone = max(measured, 0.05)
        skinTone = SIMD4(face.skin, tone)
        // 横顔では、点の位置があいまいなぶん弱める。
        amount = SIMD4(face.strength * (1 - smoothStep(55, 80, abs(face.pose.yawDeg))), 4.2 / max(0.12, measured), 0, 0)
        // 肌の測った明るさから、その場の光を見積もる。色は半分だけ合わせる。
        let bright = (0.35 + 0.65 * measured / 0.68).held(0.35, 1.08)
        let warm = (face.skin.x / max(0.05, face.skin.z) / 1.35).held(0.8, 1.4)
        light = SIMD4(bright * (1 + 0.10 * (warm - 1)), bright, bright * (1 - 0.18 * (warm - 1)), look.accessoryOpacity * face.strength)
        if look.hasSkin {
            let s = look.skin
            care = SIMD4(look.smoothing, s.brightness, s.tone, s.gloss)
            lines = SIMD4(s.darkCircle, s.smileLine, s.teeth, s.eyes)
            form = SIMD4(s.contour, look.shape.noseBridge * 0.6, (face.points[FacePoint.noseTip].y + face.points[13].y) / 2, face.lipVisible)
        }
        guard let m = look.makeup else { return }
        let k = look.makeupAmounts
        func paint(_ color: Int, _ amount: Float) -> SIMD4<Float> { SIMD4(rgb(color), amount.held(0, 1)) }
        // 目を閉じると、きわに塗った帯がまぶたいっぱいに広がって濃く見える。
        func open(_ upper: Int, _ lower: Int) -> Float { smoothStep(0.012, 0.035, face.points[lower].y - face.points[upper].y) }
        lip = paint(m.lip, m.lipAmount * k.lip * face.lipVisible)
        lipLook = SIMD4(m.lipBlur, m.lipShine * min(1, k.lip), max(luma(face.lip), 0.05), 0)
        cheek = paint(m.cheek, m.cheekAmount * k.cheek)
        brow = paint(m.brow, m.browAmount * k.brow)
        shadow = paint(m.shadow, m.shadowAmount * k.shadow)
        deep = paint(m.deep, m.deepAmount * k.shadow * (0.55 + 0.45 * (open(159, 145) + open(386, 374)) / 2))
        liner = paint(m.liner, m.linerAmount * k.liner)
        eyeLook = SIMD4(m.shimmer, m.tearBag * k.shadow, face.eyesVisible.x, face.eyesVisible.y)
    }
}
