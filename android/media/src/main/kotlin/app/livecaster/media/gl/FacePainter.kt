package app.livecaster.media.gl

import app.livecaster.media.face.Accessory
import app.livecaster.media.face.FaceMesh
import app.livecaster.media.face.FaceView
import app.livecaster.media.face.Roi
import app.livecaster.media.face.ShapeField
import app.livecaster.media.face.smoothStep
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tanh

/**
 * 顔の補正を描く。1つの顔につき、
 * 1. 顔のまわりを小さく写す（[TILE]）
 * 2. 顔の網で「どこに何を効かせるか」を描く（[MAP]、4枚へ1度に）
 * 3. 肌の上だけの広いぼかしを作る（[SOFT]、横と縦）
 * 4. 顔のまわりの格子を、元のカメラの絵の上へ1度だけ描く（[draw]）
 *
 * 形だけなら 1〜3 は要らず、4 だけになる。顔の外の画素には何の費用も掛からない。
 */
internal class FacePainter(
    private val gl: GlApi,
    private val programs: Programs,
    private val colors: ColorPass,
) : AutoCloseable {
    /** 顔1つぶんの置き場。 */
    private inner class Slot {
        val field = ShapeField()
        val offsets = FloatArray(ShapeField.Grid.POINTS * 2)
        val patch = gl.createMesh(2, 2, gridPlaces, ShapeField.Grid.triangles())
        var moved = false
        var tiles: Tiles? = null
        lateinit var face: FaceView

        fun tiles(): Tiles = tiles ?: Tiles().also { tiles = it }

        fun close() {
            gl.deleteMesh(patch)
            tiles?.close()
        }
    }

    private inner class Tiles {
        val color = gl.createTarget(TILE, TILE)
        val across = gl.createTarget(SOFT, SOFT)
        val soft = gl.createTarget(SOFT, SOFT)
        val maps = gl.createTarget(MAP, MAP, colors = 4)

        fun close() = listOf(color, across, soft, maps).forEach(gl::deleteTarget)
    }

    private val gridPlaces = FloatArray(ShapeField.Grid.POINTS * 2) {
        if (it % 2 == 0) ShapeField.Grid.x(it / 2) else ShapeField.Grid.y(it / 2)
    }
    private val slots = ArrayList<Slot>()
    private var active = 0
    private lateinit var space: ViewSpace
    private var regions: IntArray? = null
    private var faceMesh: Mesh? = null
    private val mesh = FaceMesh.shared
    private val meshPoints = FloatArray(mesh.uv.size / 2 * 3)
    private val normals = FloatArray(FaceMesh.MESH_POINTS * 3)

    private var wearing: Accessory? = null
    private var wearTexture = 0
    private var wearMesh: Mesh? = null
    private var wearPoints = FloatArray(0)

    /** 合成の描き先に入る前に呼ぶ。 */
    fun prepare(item: DrawItem.Camera, pass: FacePass) {
        space = ViewSpace(item.source, item.deviceRotation, item.surfaceMatrix)
        val look = pass.look
        active = pass.faces.size
        while (slots.size < active) slots += Slot()
        gl.setBlending(false)
        for ((i, face) in pass.faces.withIndex()) {
            val slot = slots[i]
            slot.face = face
            val others = pass.faces.filter { it !== face }.map { floatArrayOf(face.localX(it.cx, it.cy), face.localY(it.cx, it.cy), face.size / it.size, it.strength) }
            slot.moved = slot.field.compute(look.shape, face.points, face.pose, slot.offsets, others)
            // 混ぜる前に弱める。片方だけ現れかけ・消えかけのときも、境目で両方の値がそろう。
            if (face.strength < 1f) for (n in slot.offsets.indices) slot.offsets[n] *= face.strength
        }
        if (active > 1) keepApart()
        for (i in 0 until active) {
            val slot = slots[i]
            if (slot.moved) keepInside(slot)
            gl.updateMesh(slot.patch, slot.offsets)
            if (look.hasSkin || look.makeup != null) drawTiles(item, slot)
        }
        if (look.accessory != null) loadWear(look.accessory) else dropWear()
    }

    /** 顔が寄っているとき、となりの顔の輪郭まで動かさない。境目で両方のずれが同じ値になるように混ぜる。 */
    private fun keepApart() {
        val plain = (0 until active).map { slots[it].offsets.copyOf() }
        for (a in 0 until active) for (b in 0 until active) {
            if (a == b) continue
            val fa = slots[a].face
            val fb = slots[b].face
            if (hypot(fa.cx - fb.cx, fa.cy - fb.cy) > 2.2f * (fa.size + fb.size) / 2 + max(fa.size, fb.size)) continue
            val out = slots[a].offsets
            for (n in 0 until ShapeField.Grid.POINTS) {
                val x = ShapeField.Grid.x(n)
                val y = ShapeField.Grid.y(n)
                val vx = fa.viewX(x, y)
                val vy = fa.viewY(x, y)
                val ox = fb.localX(vx, vy)
                val oy = fb.localY(vx, vy)
                val own = hypot(x, y)
                val other = hypot(ox, oy)
                // 自分の側で 1、境目で半分、相手の側で 0。
                val mine = smoothStep(-0.35f, 0.35f, other - own)
                if (mine >= 1f) continue
                val there = sample(plain[b], ox, oy)
                val turn = fb.roll - fa.roll
                val scale = fb.size / fa.size
                val dx = (there.first * cos(turn) - there.second * sin(turn)) * scale
                val dy = (there.first * sin(turn) + there.second * cos(turn)) * scale
                out[n * 2] = out[n * 2] * mine + dx * (1 - mine)
                out[n * 2 + 1] = out[n * 2 + 1] * mine + dy * (1 - mine)
            }
        }
    }

    /**
     * 顔が画面の端にあるとき、絵の外を引き込まない。外には、端の色が延びた筋か、切り落とす前の要らない画素しか無い。
     * 端までの残りの半分を超えさせない。残りいっぱいまで許すと、端の数画素が筋のように延びる。
     */
    private fun keepInside(slot: Slot) {
        val face = slot.face
        val reach = 1.7f * face.size
        if (face.cx > reach && face.cy > reach && face.cx < space.width - reach && face.cy < space.height - reach) return
        val c = cos(face.roll) * face.size
        val s = sin(face.roll) * face.size
        fun held(at: Float, by: Float, end: Float): Float {
            val left = (if (by < 0) at else end - at).coerceAtLeast(0f) / 2
            return if (by == 0f || left == 0f) 0f else left * tanh(by / left)
        }
        for (n in 0 until ShapeField.Grid.POINTS) {
            val ox = slot.offsets[n * 2]
            val oy = slot.offsets[n * 2 + 1]
            if (ox == 0f && oy == 0f) continue
            val x = ShapeField.Grid.x(n)
            val y = ShapeField.Grid.y(n)
            val dx = held(face.viewX(x, y), ox * c - oy * s, space.width.toFloat())
            val dy = held(face.viewY(x, y), ox * s + oy * c, space.height.toFloat())
            slot.offsets[n * 2] = (dx * c + dy * s) / (face.size * face.size)
            slot.offsets[n * 2 + 1] = (-dx * s + dy * c) / (face.size * face.size)
        }
    }

    /** 格子の間の値。 */
    private fun sample(offsets: FloatArray, x: Float, y: Float): Pair<Float, Float> {
        val grid = ShapeField.Grid
        if (x <= grid.LEFT || x >= grid.RIGHT || y <= grid.TOP || y >= grid.BOTTOM) return 0f to 0f
        val c = grid.columnOf(x)
        val r = grid.rowOf(y)
        val c0 = c.toInt().coerceAtMost(grid.COLUMNS - 2)
        val r0 = r.toInt().coerceAtMost(grid.ROWS - 2)
        val fx = c - c0
        val fy = r - r0
        fun at(k: Int): Float {
            fun v(cc: Int, rr: Int) = offsets[(rr * grid.COLUMNS + cc) * 2 + k]
            return (v(c0, r0) * (1 - fx) + v(c0 + 1, r0) * fx) * (1 - fy) + (v(c0, r0 + 1) * (1 - fx) + v(c0 + 1, r0 + 1) * fx) * fy
        }
        return at(0) to at(1)
    }

    /** 顔の中の座標 → 立てた元の絵。 */
    private fun placeOf(face: FaceView): FloatArray {
        val c = cos(face.roll) * face.size
        val s = sin(face.roll) * face.size
        return Geometry.affine(c, -s, face.cx, s, c, face.cy)
    }

    private fun drawTiles(item: DrawItem.Camera, slot: Slot) {
        val tiles = slot.tiles()
        val face = slot.face

        // 四角の中の位置（左下が原点）→ 顔の中 → 元の絵
        val box = Geometry.affine(BOX_W, 0f, BOX_X, 0f, -BOX_H, BOX_Y + BOX_H)
        val tex = Geometry.multiply(Geometry.multiply(space.toTexture, placeOf(face)), box)
        gl.bindTarget(tiles.color, TILE, TILE)
        gl.clear()
        val copy = programs.use(ProgramKey.FaceCopy(gl.external))
        copyFrom(copy, item.texture, tex, TILE, Geometry.FULLSCREEN)
        gl.drawQuad()

        gl.bindTarget(tiles.maps, MAP, MAP)
        gl.clearTransparent()
        val map = programs.use(ProgramKey.FaceMap)
        val textures = regions ?: loadRegions()
        for (i in textures.indices) {
            gl.bindTexture(i, textures[i], external = false)
            gl.uniform(map["uRegion$i"], i)
        }
        gl.uniform(map["uBox"], BOX_X, BOX_Y, BOX_W, BOX_H)
        placeMesh(face)
        val net = faceMesh ?: gl.createMesh(3, 2, mesh.uv, mesh.skin + mesh.eyes + mesh.mouth).also { faceMesh = it }
        gl.updateMesh(net, meshPoints)
        gl.uniform(map["uInside"], 0f)
        gl.drawMesh(net, 0, mesh.skin.size)
        gl.uniform(map["uInside"], 1f)
        // 閉じた口の内側は線ほどの細さで、描くと唇の色が途切れる。
        val gap = face.points[14 * 3 + 1] - face.points[13 * 3 + 1]
        gl.drawMesh(net, mesh.skin.size, mesh.eyes.size + if (gap > CLOSED_MOUTH) mesh.mouth.size else 0)

        val blur = programs.use(ProgramKey.FaceBlur)
        gl.uniform(blur["uSource"], 0)
        gl.uniform(blur["uMask"], 1)
        gl.uniformMatrix(blur["uTex"], Geometry.IDENTITY)
        gl.uniformMatrix(blur["uMvp"], Geometry.FULLSCREEN)
        gl.uniform(blur["uReach"], 4.2f / max(0.12f, luma(face.skin)))
        gl.bindTexture(1, tiles.maps.textures[0], external = false)
        for ((from, to, step) in listOf(
            Triple(tiles.color, tiles.across, floatArrayOf(SPREAD, 0f)),
            Triple(tiles.across, tiles.soft, floatArrayOf(0f, SPREAD)),
        )) {
            gl.bindTarget(to, SOFT, SOFT)
            gl.clear()
            gl.bindTexture(0, from.texture, external = false)
            gl.uniform(blur["uStepX"], step[0], step[1])
            gl.drawQuad()
        }
    }

    /** 網の点の、顔の中の位置（xy）と、こちらを向いている割合（z）。 */
    private fun placeMesh(face: FaceView) {
        val p = face.points
        val out = meshPoints
        normals.fill(0f)
        for (t in mesh.skin.indices step 3) {
            val a = mesh.skin[t].toInt()
            val b = mesh.skin[t + 1].toInt()
            val c = mesh.skin[t + 2].toInt()
            if (c >= FaceMesh.MESH_POINTS || b >= FaceMesh.MESH_POINTS) continue
            val ux = p[b * 3] - p[a * 3]
            val uy = p[b * 3 + 1] - p[a * 3 + 1]
            val uz = p[b * 3 + 2] - p[a * 3 + 2]
            val vx = p[c * 3] - p[a * 3]
            val vy = p[c * 3 + 1] - p[a * 3 + 1]
            val vz = p[c * 3 + 2] - p[a * 3 + 2]
            for (i in intArrayOf(a, b, c)) {
                normals[i * 3] += uy * vz - uz * vy
                normals[i * 3 + 1] += uz * vx - ux * vz
                normals[i * 3 + 2] += ux * vy - uy * vx
            }
        }
        for (i in 0 until FaceMesh.MESH_POINTS) {
            out[i * 3] = p[i * 3]
            out[i * 3 + 1] = p[i * 3 + 1]
            val length = sqrt(normals[i * 3] * normals[i * 3] + normals[i * 3 + 1] * normals[i * 3 + 1] + normals[i * 3 + 2] * normals[i * 3 + 2])
            out[i * 3 + 2] = smoothStep(0f, 0.32f, -normals[i * 3 + 2] / max(length, 1e-9f))
        }
        // 口を開けると、唇の内側の縁が細く残りやすい。内側へ少しかぶせる。
        var mx = 0f
        var my = 0f
        for (i in INNER_LIP) {
            mx += out[i * 3] / INNER_LIP.size
            my += out[i * 3 + 1] / INNER_LIP.size
        }
        for (i in INNER_LIP) {
            out[i * 3] += (mx - out[i * 3]) * 0.05f
            out[i * 3 + 1] += (my - out[i * 3 + 1]) * 0.16f
        }
        // 額は、頭の上の向きへひろげる。
        val up = face.pose.rotation
        for (n in mesh.topOf.indices) {
            val from = mesh.topOf[n].toInt()
            val at = FaceMesh.MESH_POINTS + n
            val reach = FOREHEAD * mesh.topReach[n]
            out[at * 3] = out[from * 3] * (1 + 0.12f * mesh.topReach[n]) - up[1] * reach
            out[at * 3 + 1] = out[from * 3 + 1] - up[4] * reach
            out[at * 3 + 2] = out[from * 3 + 2]
        }
    }

    /** 点を探す用に、[roi] を [size] 画素の正方形へ写す。上の行から並ぶよう、上下を返して描く。 */
    fun copy(texture: Int, space: ViewSpace, roi: Roi, size: Int, mvp: FloatArray) {
        val c = cos(roi.angle) * roi.size
        val s = sin(roi.angle) * roi.size
        // (0,0) が左上
        val place = Geometry.affine(c, -s, roi.x(0f, 0f), s, c, roi.y(0f, 0f))
        val program = programs.use(ProgramKey.FaceCopy(gl.external))
        copyFrom(program, texture, Geometry.multiply(space.toTexture, place), size, mvp)
        gl.drawQuad()
    }

    private fun copyFrom(program: Program, texture: Int, tex: FloatArray, size: Int, mvp: FloatArray) {
        gl.bindTexture(0, texture, gl.external)
        gl.uniform(program["uSource"], 0)
        gl.uniformMatrix(program["uTex"], tex)
        gl.uniformMatrix(program["uMvp"], mvp)
        gl.uniform(program["uStepX"], tex[0] / size, tex[1] / size)
        gl.uniform(program["uStepY"], tex[4] / size, tex[5] / size)
    }

    private fun loadRegions(): IntArray {
        val out = IntArray(FaceMesh.REGION_MAPS)
        FaceMesh.readRegions { i, rgba ->
            out[i] = gl.createTexture(external = false)
            gl.upload(out[i], FaceMesh.REGION_SIZE, FaceMesh.REGION_SIZE, rgba, mipmap = true)
        }
        regions = out
        return out
    }

    /** カメラの1枚を描いたすぐあとに、同じ描き先へ。[item] は画面いっぱいの、透けない1枚。 */
    fun draw(item: DrawItem.Camera, pass: FacePass, color: ColorStage?, width: Int, height: Int) {
        val look = pass.look
        val toLayer = space.toLayer(item.source, item.deviceRotation, width.toFloat(), height.toFloat())
        val toScreen = Geometry.multiply(Geometry.FULLSCREEN, toLayer)
        val lut = colors.usable(color) != null
        gl.setBlending(false)
        for (i in 0 until active) {
            val slot = slots[i]
            if (!slot.moved && !look.hasSkin && look.makeup == null) continue
            val key = ProgramKey.FacePatch(gl.external, look.hasSkin, look.makeup != null, color?.adjust != null, lut)
            val program = programs.use(key)
            val place = placeOf(slot.face)
            gl.bindTexture(0, item.texture, gl.external)
            gl.uniform(program["uSource"], 0)
            gl.uniformMatrix(program["uTex"], Geometry.multiply(space.toTexture, place))
            gl.uniformMatrix(program["uMvp"], Geometry.multiply(toScreen, place))
            gl.uniform(program["uBox"], BOX_X, BOX_Y, BOX_W, BOX_H)
            setOthers(program, i)
            if (look.hasSkin || look.makeup != null) setLook(program, slot, pass)
            colors.bind(program, color)
            gl.drawMesh(slot.patch)
        }
        look.accessory?.let { for (i in 0 until active) drawWear(it, slots[i], pass, color, toScreen, lut) }
    }

    private fun setOthers(program: Program, index: Int) {
        val me = slots[index].face
        var n = 0
        for (i in 0 until active) {
            if (i == index || n == 2) continue
            val other = slots[i].face
            gl.uniform(program["uOther$n"], me.localX(other.cx, other.cy), me.localY(other.cx, other.cy), me.size / other.size, 0f)
            n++
        }
        while (n < 2) gl.uniform(program["uOther${n++}"], 0f, 0f, 1_000f, 1f)
    }

    private fun setLook(program: Program, slot: Slot, pass: FacePass) {
        val look = pass.look
        val face = slot.face
        val tiles = checkNotNull(slot.tiles)
        fun bind(unit: Int, name: String, texture: Int) {
            gl.bindTexture(unit, texture, external = false)
            gl.uniform(program[name], unit)
        }
        bind(1, "uTile", tiles.color.texture)
        bind(2, "uSoft", tiles.soft.texture)
        bind(3, "uMapSkin", tiles.maps.textures[0])
        bind(4, "uMapLight", tiles.maps.textures[1])
        // 横顔では、点の位置があいまいなぶん弱める。
        val turned = abs(face.pose.yawDeg)
        gl.uniform(program["uStrength"], face.strength * (1f - smoothStep(55f, 80f, turned)))
        val tone = luma(face.skin).coerceAtLeast(0.05f)
        gl.uniform(program["uSkinTone"], face.skin[0], face.skin[1], face.skin[2], tone)
        if (look.hasSkin) {
            val s = look.skin
            gl.uniform(program["uCare"], look.smoothing, s.brightness, s.tone, s.gloss)
            gl.uniform(program["uLines"], s.darkCircle, s.smileLine, s.teeth, s.eyes)
            val mouthTop = (face.points[4 * 3 + 1] + face.points[13 * 3 + 1]) / 2
            gl.uniform(program["uForm"], s.contour, look.shape.noseBridge * 0.6f, mouthTop, face.lipVisible)
        }
        val m = look.makeup ?: return
        bind(5, "uMapLip", tiles.maps.textures[2])
        bind(6, "uMapEye", tiles.maps.textures[3])
        val k = look.makeupAmounts
        fun color(name: String, rgb: Int, amount: Float) = gl.uniform(
            program[name], (rgb shr 16 and 0xff) / 255f, (rgb shr 8 and 0xff) / 255f, (rgb and 0xff) / 255f, amount.coerceIn(0f, 1f),
        )
        color("uLip", m.lip, m.lipAmount * k[0] * face.lipVisible)
        gl.uniform(program["uLipLook"], m.lipBlur, m.lipShine * minOf(1f, k[0]), luma(face.lip).coerceAtLeast(0.05f), 0f)
        color("uCheek", m.cheek, m.cheekAmount * k[1])
        color("uBrow", m.brow, m.browAmount * k[2])
        color("uShadow", m.shadow, m.shadowAmount * k[3])
        // 目を閉じると、きわに塗った帯がまぶたいっぱいに広がって濃く見える。
        fun open(upper: Int, lower: Int) = smoothStep(0.012f, 0.035f, face.points[lower * 3 + 1] - face.points[upper * 3 + 1])
        val open = (open(159, 145) + open(386, 374)) / 2
        color("uDeep", m.deep, m.deepAmount * k[3] * (0.55f + 0.45f * open))
        color("uLiner", m.liner, m.linerAmount * k[4])
        gl.uniform(program["uEyeLook"], m.shimmer, m.tearBag * k[3], face.eyeVisible[0], face.eyeVisible[1])
    }

    private fun loadWear(accessory: Accessory) {
        if (wearing === accessory) return
        dropWear()
        wearTexture = gl.createTexture(external = false)
        gl.upload(wearTexture, accessory.textureWidth, accessory.textureHeight, accessory.readTexture(), mipmap = true)
        val uv = ArrayList<Float>()
        val indices = ArrayList<Short>()
        for (part in accessory.parts) {
            val base = uv.size / 2
            for (r in 0..part.rows) for (c in 0..part.columns) {
                uv += part.u0 + (part.u1 - part.u0) * c / part.columns
                uv += part.v0 + (part.v1 - part.v0) * r / part.rows
            }
            for (r in 0 until part.rows) for (c in 0 until part.columns) {
                val a = base + r * (part.columns + 1) + c
                val below = a + part.columns + 1
                for (v in intArrayOf(a, below, a + 1, a + 1, below, below + 1)) indices += v.toShort()
            }
        }
        wearMesh = gl.createMesh(3, 2, uv.toFloatArray(), indices.toShortArray())
        wearPoints = FloatArray(uv.size / 2 * 3)
        wearing = accessory
    }

    private fun dropWear() {
        if (wearing == null) return
        gl.deleteTexture(wearTexture)
        wearMesh?.let(gl::deleteMesh)
        wearMesh = null
        wearing = null
    }

    private fun drawWear(
        accessory: Accessory,
        slot: Slot,
        pass: FacePass,
        color: ColorStage?,
        toScreen: FloatArray,
        lut: Boolean,
    ) {
        val face = slot.face
        val pose = face.pose
        val moved = FloatArray(2)
        var n = 0
        for (part in accessory.parts) for (r in 0..part.rows) for (c in 0..part.columns) {
            val u = c.toFloat() / part.columns
            val v = r.toFloat() / part.rows
            val p = part.at(u, v)
            var x = pose.mapX(p[0], p[1], p[2])
            var y = pose.mapY(p[0], p[1], p[2])
            if (slot.moved) {
                slot.field.forward(x, y, moved)
                x += (moved[0] - x) * face.strength
                y += (moved[1] - y) * face.strength
            }
            wearPoints[n++] = x
            wearPoints[n++] = y
            wearPoints[n++] = facing(part, pose.rotation, u, v) * part.shown(u)
        }
        val mesh = checkNotNull(wearMesh)
        gl.updateMesh(mesh, wearPoints)
        val program = programs.use(ProgramKey.FaceWear(color?.adjust != null, lut))
        gl.setBlending(true)
        gl.bindTexture(0, wearTexture, external = false)
        gl.uniform(program["uSource"], 0)
        gl.uniformMatrix(program["uMvp"], Geometry.multiply(toScreen, placeOf(face)))
        // 肌の測った明るさから、その場の光を見積もる。色は半分だけ合わせる。
        val tone = luma(face.skin)
        val light = (0.35f + 0.65f * tone / 0.68f).coerceIn(0.35f, 1.08f)
        val warm = (face.skin[0] / max(0.05f, face.skin[2]) / 1.35f).coerceIn(0.8f, 1.4f)
        gl.uniform(
            program["uLight"], light * (1 + 0.10f * (warm - 1)), light, light * (1 - 0.18f * (warm - 1)),
            pass.look.accessoryOpacity * face.strength,
        )
        colors.bind(program, color)
        gl.drawMesh(mesh)
        gl.setBlending(false)
    }

    /** 面がこちらを向いている割合。裏側と、真横を向いた所は消す。 */
    private fun facing(part: Accessory.Part, r: FloatArray, u: Float, v: Float): Float {
        val e = 0.04f
        val a = part.at((u - e).coerceAtLeast(0f), v)
        val b = part.at((u + e).coerceAtMost(1f), v)
        val c = part.at(u, (v - e).coerceAtLeast(0f))
        val d = part.at(u, (v + e).coerceAtMost(1f))
        val ux = b[0] - a[0]
        val uy = b[1] - a[1]
        val uz = b[2] - a[2]
        val vx = c[0] - d[0]
        val vy = c[1] - d[1]
        val vz = c[2] - d[2]
        val nx = uy * vz - uz * vy
        val ny = uz * vx - ux * vz
        val nz = ux * vy - uy * vx
        val length = sqrt(nx * nx + ny * ny + nz * nz).coerceAtLeast(1e-6f)
        // 絵の手前向き（-z）の成分。標準の顔は y・z が逆向き。
        val toward = -(r[6] * nx - r[7] * ny - r[8] * nz) / length
        return smoothStep(0.02f, 0.22f, toward)
    }

    override fun close() {
        slots.forEach { it.close() }
        slots.clear()
        dropWear()
        faceMesh?.let(gl::deleteMesh)
        faceMesh = null
        regions?.forEach(gl::deleteTexture)
        regions = null
    }

    private fun luma(c: FloatArray) = 0.2126f * c[0] + 0.7152f * c[1] + 0.0722f * c[2]

    private companion object {
        val INNER_LIP = intArrayOf(78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308, 324, 318, 402, 317, 14, 87, 178, 88, 95)
        const val CLOSED_MOUTH = 0.014f
        const val TILE = 384
        const val MAP = 512
        const val SOFT = 192

        // 顔のまわりの四角（顔の幅が 1）。
        const val BOX_X = -0.70f
        const val BOX_Y = -0.74f
        const val BOX_W = 1.40f
        const val BOX_H = 1.48f

        /** 額をひろげる長さ。 */
        const val FOREHEAD = 0.30f

        /** ぼかしの1歩。四角の幅に対する割合。 */
        const val SPREAD = 0.0078f
    }
}
