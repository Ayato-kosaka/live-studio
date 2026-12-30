package app.livecaster.media.gl

import app.livecaster.core.scene.Frame
import kotlin.math.cos
import kotlin.math.sin

/** 貼り付けの中の範囲。左上が (0, 0)、右下が (1, 1)。 */
internal data class ContentRect(val x: Float, val y: Float, val width: Float, val height: Float) {
    companion object {
        val FULL = ContentRect(0f, 0f, 1f, 1f)

        /** 中身の縦横比を保って [frame] に収めた置き場所。中心と回転は変わらない。 */
        fun fittedFrame(contentW: Int, contentH: Int, frame: Frame, canvasW: Int, canvasH: Int): Frame {
            val inner = fitInside(contentW, contentH, frame, canvasW, canvasH)
            return frame.copy(
                x = frame.x + inner.x * frame.width,
                y = frame.y + inner.y * frame.height,
                width = inner.width * frame.width,
                height = inner.height * frame.height,
            )
        }

        /** 縦横比を保って [frame] に収める（はみ出さない）。 */
        fun fitInside(contentW: Int, contentH: Int, frame: Frame, canvasW: Int, canvasH: Int): ContentRect {
            val frameAspect = frame.width * canvasW / (frame.height * canvasH)
            val aspect = contentW.toFloat() / contentH
            return if (aspect > frameAspect) {
                val h = frameAspect / aspect
                ContentRect(0f, (1 - h) / 2, 1f, h)
            } else {
                val w = aspect / frameAspect
                ContentRect((1 - w) / 2, 0f, w, 1f)
            }
        }
    }
}

/** 描画の行列。座標は GL の流儀（左下が原点）。端末の回転は反時計回りの角度（Surface.ROTATION_* と同じ数え方）。 */
internal object Geometry {
    val IDENTITY = floatArrayOf(1f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 1f)

    /** 四角いっぱい（左下 (0,0)〜右上 (1,1) → 画面全体）。 */
    val FULLSCREEN = affine(2f, 0f, -1f, 0f, 2f, -1f)

    /** Bitmap は上の行から並ぶので、上下を返して貼る。 */
    val FLIP_Y = affine(1f, 0f, 0f, 0f, -1f, 1f)

    /** x' = a·x + b·y + c、y' = d·x + e·y + f を列優先の 4x4 にする。 */
    fun affine(a: Float, b: Float, c: Float, d: Float, e: Float, f: Float): FloatArray =
        floatArrayOf(a, d, 0f, 0f, b, e, 0f, 0f, 0f, 0f, 1f, 0f, c, f, 0f, 1f)

    fun multiply(l: FloatArray, r: FloatArray): FloatArray = FloatArray(16) { i ->
        val row = i % 4
        val col = i / 4
        (0..3).sumOf { (l[it * 4 + row] * r[col * 4 + it]).toDouble() }.toFloat()
    }

    /** 平面の写し方（[affine]）の逆。 */
    fun invert(m: FloatArray): FloatArray {
        val det = m[0] * m[5] - m[4] * m[1]
        val a = m[5] / det
        val b = -m[4] / det
        val d = -m[1] / det
        val e = m[0] / det
        return affine(a, b, -(a * m[12] + b * m[13]), d, e, -(d * m[12] + e * m[13]))
    }

    /** 点 (x, y) を写す。 */
    fun map(m: FloatArray, x: Float, y: Float): Pair<Float, Float> =
        (m[0] * x + m[4] * y + m[12]) to (m[1] * x + m[5] * y + m[13])

    /**
     * 貼り付けを画面のどこに描くか。入力は貼り付けの中の位置（左下が原点）、出力は GL の座標。
     * 回転は、[content] ではなく [frame] の中心を軸に時計回り。画素の上で回すので、縦長の画面でも形がゆがまない。
     */
    fun placement(
        frame: Frame,
        canvasW: Int,
        canvasH: Int,
        content: ContentRect = ContentRect.FULL,
        scale: Float = 1f,
    ): FloatArray {
        val fw = frame.width * canvasW
        val fh = frame.height * canvasH
        val cx = frame.x * canvasW + fw / 2
        val cy = frame.y * canvasH + fh / 2
        val rad = Math.toRadians(frame.rotationDeg.toDouble())
        val cosA = (cos(rad) * scale).toFloat()
        val sinA = (sin(rad) * scale).toFloat()
        // 中心からの位置（画素・下向き）: lx = lx0 + u·cw、ly = ly0 − v·ch
        val lx0 = (content.x - 0.5f) * fw
        val ly0 = (content.y + content.height - 0.5f) * fh
        val cw = content.width * fw
        val ch = content.height * fh
        // X = cx + lx·cos − ly·sin、Y = cy + lx·sin + ly·cos
        return affine(
            a = 2f / canvasW * cosA * cw,
            b = 2f / canvasW * sinA * ch,
            c = 2f / canvasW * (cx + lx0 * cosA - ly0 * sinA) - 1f,
            d = -2f / canvasH * sinA * cw,
            e = 2f / canvasH * cosA * ch,
            f = 1f - 2f / canvasH * (cy + lx0 * sinA + ly0 * cosA),
        )
    }

    /**
     * カメラの絵のどこを使うか。貼り付けの中の位置（左下が原点）→ 元の絵の座標（SurfaceTexture の行列を掛ける前）。
     *
     * [source] の絵は、端末を自然な向きに持ったときに正しく立つ形で届く。前のカメラは OS が鏡のように反転して渡すので、
     * 視聴者から見て文字が読める向きに戻す。貼り付けの枠を満たすように、はみ出す側を切り落とす。
     */
    fun cameraCrop(source: SourceShape, deviceRotation: Int, layerW: Float, layerH: Float): FloatArray {
        val rotation = if (source.followsDevice) Math.floorMod(deviceRotation, 360) else 0
        val turned = rotation == 90 || rotation == 270
        val srcAspect = if (turned) source.height.toFloat() / source.width else source.width.toFloat() / source.height
        val layerAspect = layerW / layerH
        val sx = minOf(1f, layerAspect / srcAspect) * if (source.mirrored) -1 else 1
        val sy = minOf(1f, srcAspect / layerAspect)
        // 出力の中心からの位置 (x, y) を、端末の自然な向きの位置へ。
        val turn = when (rotation) {
            90 -> floatArrayOf(0f, sy, -sx, 0f)
            180 -> floatArrayOf(-sx, 0f, 0f, -sy)
            270 -> floatArrayOf(0f, -sy, sx, 0f)
            else -> floatArrayOf(sx, 0f, 0f, sy)
        }
        val (a, b, d, e) = turn
        return affine(a, b, 0.5f - (a + b) / 2, d, e, 0.5f - (d + e) / 2)
    }

    /**
     * 出来上がりの画の1点 ([x], [y]) に映っているのが、カメラの絵のどこか。どちらも左上が (0, 0)、右下が (1, 1)。
     * 貼り付けの外なら、いちばん近い端。
     */
    fun sourcePoint(
        source: SourceShape,
        deviceRotation: Int,
        frame: Frame,
        canvasW: Int,
        canvasH: Int,
        x: Float,
        y: Float,
    ): Pair<Float, Float> {
        val w = frame.width * canvasW
        val h = frame.height * canvasH
        val dx = x * canvasW - (frame.x * canvasW + w / 2)
        val dy = y * canvasH - (frame.y * canvasH + h / 2)
        val rad = Math.toRadians(frame.rotationDeg.toDouble())
        val across = (dx * cos(rad) + dy * sin(rad)).toFloat() / w + 0.5f
        val down = (dy * cos(rad) - dx * sin(rad)).toFloat() / h + 0.5f
        val (u, v) = map(cameraCrop(source, deviceRotation, w, h), across.coerceIn(0f, 1f), 1 - down.coerceIn(0f, 1f))
        return u to 1 - v
    }
}

/**
 * 顔の補正が使う座標「立てた元の絵」。視聴者から見て正しい向きに立てた、切り落とす前のカメラの絵で、
 * 単位はその画素、左上が原点。切り抜きや拡大を変えても、顔の位置の意味が変わらない。
 */
internal class ViewSpace(source: SourceShape, deviceRotation: Int, surfaceMatrix: FloatArray) {
    private val turned = source.followsDevice && Math.floorMod(deviceRotation, 180) == 90
    val width = if (turned) source.height else source.width
    val height = if (turned) source.width else source.height
    private val whole = Geometry.cameraCrop(source, deviceRotation, width.toFloat(), height.toFloat())
    private val toUnit = Geometry.affine(1f / width, 0f, 0f, 0f, -1f / height, 1f)

    /** 立てた元の絵 → テクスチャの座標。 */
    val toTexture: FloatArray = Geometry.multiply(surfaceMatrix, Geometry.multiply(whole, toUnit))

    /** 立てた元の絵 → 貼り付けの中の位置（左下が原点）。 */
    fun toLayer(source: SourceShape, deviceRotation: Int, layerW: Float, layerH: Float): FloatArray {
        val crop = Geometry.cameraCrop(source, deviceRotation, layerW, layerH)
        return Geometry.multiply(Geometry.invert(crop), Geometry.multiply(whole, toUnit))
    }
}

/** 届く絵の形。[width]・[height] は、立てたあとの大きさ。 */
data class SourceShape(
    val width: Int,
    val height: Int,
    /** OS が鏡のように反転して渡す（前のカメラ）。描くときに元に戻す。 */
    val mirrored: Boolean = false,
    /** 端末の向きに合わせて回す必要があるか。ファイルや生成した絵は、はじめから立っているので false。 */
    val followsDevice: Boolean = true,
) {
    init {
        require(width > 0 && height > 0)
    }
}

/** 配信の向き（途中で変えない）と画面の回転から、カメラの絵を何度回すかを決める。 */
internal object OutputRotation {
    /**
     * [displayRotation] が配信の向きと合っていればそれを使う。合わないとき（画面だけ縦に固定した・一瞬回った）は、
     * 直前の値を保つ。端末を回しただけで配信の絵が横倒しにならないように。
     */
    fun resolve(landscape: Boolean, naturalLandscape: Boolean, displayRotation: Int, previous: Int?): Int {
        val turned = displayRotation == 90 || displayRotation == 270
        val needsTurn = landscape != naturalLandscape
        return when {
            turned == needsTurn -> displayRotation
            previous != null -> previous
            else -> if (needsTurn) 90 else 0
        }
    }
}
