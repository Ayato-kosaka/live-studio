package app.livecaster.media.face

import org.tensorflow.lite.Interpreter
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/**
 * LiteRT（Apache-2.0）の CPU（XNNPACK）で動かす。GPU は合成が使っているので取り合わせない。
 * ネットワークを使う部品は入れていない（MediaPipe の Tasks は利用の記録を送るため使わない。`docs/beauty.md`）。
 */
internal class LiteRtNets : FaceNets {
    private val detector = open("face_detector.tflite")
    private val mesh = open("face_landmarks_detector.tflite")
    private val boxOut = floats(FaceNets.BOXES * FaceNets.BOX_VALUES)
    private val scoreOut = floats(FaceNets.BOXES)
    private val pointOut = floats(FaceMesh.POINTS * 3)
    private val presenceOut = floats(1)

    // 名前で選ぶ。並びは版で変わりうる。
    private val boxIndex = output(detector) { it.shape().last() == FaceNets.BOX_VALUES }
    private val scoreIndex = output(detector) { it.shape().last() == 1 }
    private val pointIndex = output(mesh) { it.numElements() == FaceMesh.POINTS * 3 }
    private val presenceIndex = output(mesh) { it.name() == "Identity_1" }

    override fun detect(rgb: ByteBuffer, boxes: FloatArray, scores: FloatArray) {
        detector.runForMultipleInputsOutputs(arrayOf(rgb), mapOf(boxIndex to boxOut.rewind(), scoreIndex to scoreOut.rewind()))
        boxOut.floats().get(boxes)
        scoreOut.floats().get(scores)
    }

    override fun landmarks(rgb: ByteBuffer, points: FloatArray): Float {
        mesh.runForMultipleInputsOutputs(arrayOf(rgb), mapOf(pointIndex to pointOut.rewind(), presenceIndex to presenceOut.rewind()))
        pointOut.floats().get(points)
        return presenceOut.getFloat(0)
    }

    override fun close() {
        detector.close()
        mesh.close()
    }

    private fun ByteBuffer.floats(): FloatBuffer {
        rewind()
        return asFloatBuffer()
    }

    private companion object {
        fun floats(count: Int): ByteBuffer = ByteBuffer.allocateDirect(count * 4).order(ByteOrder.nativeOrder())

        fun output(net: Interpreter, wanted: (org.tensorflow.lite.Tensor) -> Boolean): Int =
            (0 until net.outputTensorCount).first { wanted(net.getOutputTensor(it)) }

        fun open(name: String): Interpreter {
            val bytes = checkNotNull(LiteRtNets::class.java.getResourceAsStream("/app/livecaster/media/face/$name")) { "モデルが無い: $name" }
                .use { it.readBytes() }
            val buffer = ByteBuffer.allocateDirect(bytes.size).order(ByteOrder.nativeOrder()).put(bytes)
            buffer.rewind()
            return Interpreter(buffer, Interpreter.Options().setNumThreads(2))
        }
    }
}
