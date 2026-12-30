package app.livecaster.media.face

import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.sqrt

/**
 * 頭の向き。標準の顔を、回す・大きさを変える・ずらすだけで、取れた点に一番近く重ねたときの答え。
 * 点の座標は x が右、y が下、z が奥。標準の顔も同じ向きに直してから使う。
 */
internal class HeadPose(
    /** 行優先 3x3。標準の顔の向き → 絵の向き。 */
    val rotation: FloatArray,
    val scale: Float,
    val tx: Float,
    val ty: Float,
    val tz: Float,
) {
    /** 左右の向き。0 が正面で、写っている人の左を向くと正。度。 */
    val yawDeg: Float get() = Math.toDegrees(atan2(-rotation[2].toDouble(), rotation[8].toDouble())).toFloat()
    val pitchDeg: Float get() = Math.toDegrees(asin(rotation[5].toDouble().coerceIn(-1.0, 1.0))).toFloat()
    val rollDeg: Float get() = Math.toDegrees(atan2(rotation[3].toDouble(), rotation[4].toDouble())).toFloat()

    /** 標準の顔の中の位置（cm。y は上、z は手前）を絵の上へ。奥行きは捨てる（弱い遠近）。 */
    fun mapX(x: Float, y: Float, z: Float) = tx + scale * (rotation[0] * x - rotation[1] * y - rotation[2] * z)

    fun mapY(x: Float, y: Float, z: Float) = ty + scale * (rotation[3] * x - rotation[4] * y - rotation[5] * z)

    companion object {
        /** [points] は x, y, z の並び。Horn の方法（四元数の固有ベクトル）で解く。 */
        fun fit(points: FloatArray, mesh: FaceMesh = FaceMesh.shared, use: IntArray = FacePoint.RIGID): HeadPose {
            val a = DoubleArray(3)
            val b = DoubleArray(3)
            for (i in use) for (k in 0..2) {
                a[k] += model(mesh, i, k) / use.size
                b[k] += points[i * 3 + k].toDouble() / use.size
            }
            val m = DoubleArray(9)
            var spreadA = 0.0
            var spreadB = 0.0
            for (i in use) for (r in 0..2) {
                val p = model(mesh, i, r) - a[r]
                spreadA += p * p
                val q0 = points[i * 3 + r] - b[r]
                spreadB += q0 * q0
                for (c in 0..2) m[r * 3 + c] += p * (points[i * 3 + c] - b[c])
            }
            val q = largestEigenvector(
                doubleArrayOf(
                    m[0] + m[4] + m[8], m[5] - m[7], m[6] - m[2], m[1] - m[3],
                    m[5] - m[7], m[0] - m[4] - m[8], m[1] + m[3], m[6] + m[2],
                    m[6] - m[2], m[1] + m[3], -m[0] + m[4] - m[8], m[5] + m[7],
                    m[1] - m[3], m[6] + m[2], m[5] + m[7], -m[0] - m[4] + m[8],
                ),
            )
            val (w, x, y, z) = q
            val r = floatArrayOf(
                (w * w + x * x - y * y - z * z).toFloat(), (2 * (x * y - w * z)).toFloat(), (2 * (x * z + w * y)).toFloat(),
                (2 * (x * y + w * z)).toFloat(), (w * w - x * x + y * y - z * z).toFloat(), (2 * (y * z - w * x)).toFloat(),
                (2 * (x * z - w * y)).toFloat(), (2 * (y * z + w * x)).toFloat(), (w * w - x * x - y * y + z * z).toFloat(),
            )
            val scale = sqrt(spreadB / spreadA).toFloat()
            fun shift(row: Int) =
                (b[row] - scale * (r[row * 3] * a[0] + r[row * 3 + 1] * a[1] + r[row * 3 + 2] * a[2])).toFloat()
            return HeadPose(r, scale, shift(0), shift(1), shift(2))
        }

        private fun model(mesh: FaceMesh, i: Int, axis: Int): Double =
            mesh.shape[i * 3 + axis].toDouble() * if (axis == 0) 1 else -1

        /** 対称 4x4 のヤコビ法。 */
        private fun largestEigenvector(s: DoubleArray): DoubleArray {
            val v = DoubleArray(16).also { for (i in 0..3) it[i * 5] = 1.0 }
            repeat(12) {
                for (p in 0..2) for (q in p + 1..3) {
                    val off = s[p * 4 + q]
                    if (abs(off) < 1e-12) continue
                    val theta = (s[q * 5] - s[p * 5]) / (2 * off)
                    val t = (if (theta >= 0) 1.0 else -1.0) / (abs(theta) + sqrt(theta * theta + 1))
                    val c = 1 / sqrt(t * t + 1)
                    val n = t * c
                    for (k in 0..3) {
                        val x = s[k * 4 + p]
                        val y = s[k * 4 + q]
                        s[k * 4 + p] = c * x - n * y
                        s[k * 4 + q] = n * x + c * y
                    }
                    for (k in 0..3) {
                        val x = s[p * 4 + k]
                        val y = s[q * 4 + k]
                        s[p * 4 + k] = c * x - n * y
                        s[q * 4 + k] = n * x + c * y
                        val e = v[k * 4 + p]
                        val f = v[k * 4 + q]
                        v[k * 4 + p] = c * e - n * f
                        v[k * 4 + q] = n * e + c * f
                    }
                }
            }
            val best = (0..3).maxBy { s[it * 5] }
            return DoubleArray(4) { v[it * 4 + best] }
        }
    }
}
