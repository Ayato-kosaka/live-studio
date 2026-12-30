package app.livecaster.media

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.media.face.FaceBoxes
import app.livecaster.media.face.FaceMesh
import app.livecaster.media.face.FaceNets
import app.livecaster.media.face.LiteRtNets
import app.livecaster.media.face.Roi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** 端末の推論の部品で、CG の顔が見つかり、点が取れること。1回の時間も記録に出す。 */
@RunWith(AndroidJUnit4::class)
class FaceNetsTest {
    private fun input(image: Bitmap, roi: Roi, size: Int, scale: Float, offset: Float): ByteBuffer {
        val out = ByteBuffer.allocateDirect(size * size * 12).order(ByteOrder.nativeOrder())
        for (y in 0 until size) for (x in 0 until size) {
            val u = (x + 0.5f) / size
            val v = (y + 0.5f) / size
            val sx = roi.x(u, v).toInt()
            val sy = roi.y(u, v).toInt()
            val c = if (sx in 0 until image.width && sy in 0 until image.height) image.getPixel(sx, sy) else 0
            for (shift in intArrayOf(16, 8, 0)) out.putFloat((c shr shift and 255) / 255f * scale + offset)
        }
        out.rewind()
        return out
    }

    @Test
    fun findsFaceAndPoints() {
        val image = checkNotNull(javaClass.getResourceAsStream("/face/front.jpg")).use { BitmapFactory.decodeStream(it) }
        LiteRtNets().use { nets ->
            val boxes = FloatArray(FaceNets.BOXES * FaceNets.BOX_VALUES)
            val scores = FloatArray(FaceNets.BOXES)
            val whole = Roi.whole(image.width, image.height)
            nets.detect(input(image, whole, FaceNets.DETECT_SIZE, 2f, -1f), boxes, scores)
            val face = FaceBoxes.decode(boxes, scores, whole, 3).single()
            assertEquals(360f, face.roi.cx, 60f)

            val points = FloatArray(FaceMesh.POINTS * 3)
            val crop = input(image, face.roi, FaceNets.MESH_SIZE, 1f, 0f)
            assertTrue(nets.landmarks(crop, points) > 0.9f)
            // 切り抜きの中で、右目は左、左目は右、口はその下。
            assertTrue(points[33 * 3] < points[263 * 3] && points[14 * 3 + 1] > points[33 * 3 + 1] + 30)

            val times = List(30) {
                crop.rewind()
                val from = System.nanoTime()
                nets.landmarks(crop, points)
                (System.nanoTime() - from) / 1e6
            }.sorted()
            Log.i("FaceNetsTest", "点を取る1回: 中央値 %.1f ミリ秒・最大 %.1f ミリ秒".format(times[15], times.last()))
        }
    }
}
