package app.livecaster.stream.e2e

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrame.Kind
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import org.junit.Assume.assumeTrue
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.ConnectException
import java.net.Socket
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals

/** ffmpeg と ffprobe を試験から使う口。 */
object Ffmpeg {
    /** 手元に無ければ飛ばす。CI では、飛ばしたまま緑になるのを防ぐため必ず要る。 */
    fun requireInstalled() {
        val found = System.getenv("PATH").split(File.pathSeparator).any { File(it, "ffmpeg").canExecute() }
        check(found || System.getenv("CI") == null) { "CI に ffmpeg が入っていない" }
        assumeTrue("ffmpeg が無いので飛ばす", found)
    }

    fun run(vararg arguments: String): String {
        val errors = File.createTempFile("ffmpeg", ".log")
        try {
            val process = ProcessBuilder(*arguments).redirectError(errors).start()
            process.outputStream.close()
            val output = process.inputStream.bufferedReader().readText()
            assertEquals(0, process.waitFor(), errors.readText())
            return output
        } finally {
            errors.delete()
        }
    }

    /** 復号して出た苦情。参照の切れた絵があると、ここに出る。 */
    fun decodeErrors(file: File): String {
        val process = ProcessBuilder("ffmpeg", "-v", "error", "-i", file.path, "-fps_mode", "passthrough", "-enc_time_base:v", "1:1000", "-f", "null", "-")
            .redirectErrorStream(true).start()
        process.outputStream.close()
        return process.inputStream.bufferedReader().readText().also { process.waitFor() }
    }

    /** 復号の設定（SPS・PPS の入れ物）の指紋。 */
    fun videoConfiguration(file: File): String = run(
        "ffprobe", "-v", "error", "-select_streams", "v", "-show_streams", "-show_data_hash", "md5",
        "-show_entries", "stream=extradata_size,extradata_hash", "-of", "csv=p=0", file.path,
    ).trim()

    fun probe(file: File): Probe {
        val streams = run(
            "ffprobe", "-v", "error", "-show_entries",
            "stream=codec_name,width,height,sample_rate,channels", "-of", "compact=p=0:nk=1", file.path,
        ).lines().filter(String::isNotBlank)
        val packets = run(
            "ffprobe", "-v", "error", "-show_packets", "-show_data_hash", "md5", "-show_entries",
            "packet=codec_type,pts_time,dts_time,flags,data_hash", "-of", "compact=p=0", file.path,
        ).lines().filter { "codec_type=" in it }.map { line ->
            val fields = line.split('|').associate { it.substringBefore('=') to it.substringAfter('=') }
            Packet(
                kind = if (fields["codec_type"] == "video") Kind.VIDEO else Kind.AUDIO,
                ptsMs = Math.round(fields.getValue("pts_time").toDouble() * 1_000),
                dtsMs = Math.round(fields.getValue("dts_time").toDouble() * 1_000),
                isKey = 'K' in fields.getValue("flags"),
                hash = fields.getValue("data_hash"),
            )
        }
        return Probe(streams, packets)
    }
}

data class Packet(val kind: Kind, val ptsMs: Long, val dtsMs: Long, val isKey: Boolean, val hash: String)

class Probe(val streams: List<String>, val packets: List<Packet>) {
    fun of(kind: Kind) = packets.filter { it.kind == kind }

    /** 最初の映像より前の音を除いたもの。 */
    fun fromFirstVideo() = Probe(streams, packets.dropWhile { it.kind == Kind.AUDIO })
}

/** 本物の符号化器（x264・x265・ffmpeg の AAC）で作った素材。送る前の姿と、受けた姿を比べるために使う。 */
class Clip(val file: File, val video: VideoFormat, val audio: AudioFormat, val frames: List<EncodedFrame>) {
    val durationMs = frames.maxOf { it.ptsUs } / 1_000 + 34

    /** 時刻をずらしたもの。ミリ秒の端数が出ないように、元の素材と同じミリ秒でずらす。 */
    fun shifted(byMs: Long) = frames.map { EncodedFrame(it.kind, it.data, it.ptsUs + byMs * 1_000, it.isKeyFrame) }

    companion object {
        fun make(directory: File, codec: VideoCodec, size: String, seconds: Int, kbps: Int): Clip {
            val file = File(directory, "$codec-$size.flv")
            val encoder = when (codec) {
                VideoCodec.H264 -> arrayOf(
                    "-c:v", "libx264", "-profile:v", "high", "-preset", "veryfast",
                    "-x264-params", "nal-hrd=cbr:force-cfr=1",
                )
                VideoCodec.HEVC -> arrayOf("-c:v", "libx265", "-preset", "ultrafast", "-x265-params", "bframes=0:log-level=error")
            }
            Ffmpeg.run(
                "ffmpeg", "-y", "-v", "error",
                "-f", "lavfi", "-i", "testsrc2=size=$size:rate=30",
                "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000",
                "-t", "$seconds", *encoder, "-threads", "2", "-pix_fmt", "yuv420p", "-bf", "0", "-g", "30",
                "-b:v", "${kbps}k", "-minrate", "${kbps}k", "-maxrate", "${kbps}k", "-bufsize", "${kbps}k",
                "-c:a", "aac", "-b:a", "128k", "-ac", "2", file.path,
            )
            val (width, height) = size.split('x').map(String::toInt)
            return FlvFile(file.readBytes()).read(file, codec, width, height, kbps)
        }
    }
}

/** 素材の FLV から、符号化済みのフレームを取り出す（Annex B に戻す）。 */
private class FlvFile(private val data: ByteArray) {
    private fun int(at: Int, bytes: Int) = (0 until bytes).fold(0) { sum, i -> (sum shl 8) or (data[at + i].toInt() and 0xFF) }

    fun read(file: File, codec: VideoCodec, width: Int, height: Int, kbps: Int): Clip {
        lateinit var video: VideoFormat
        lateinit var audio: AudioFormat
        val frames = mutableListOf<EncodedFrame>()
        var at = 13
        while (at + 11 <= data.size) {
            val type = int(at, 1)
            val size = int(at + 1, 3)
            val ptsUs = (int(at + 4, 3) or (int(at + 7, 1) shl 24)) * 1_000L
            val from = at + 11
            val to = from + size
            at = to + 4
            if (type == 8) {
                val body = data.copyOfRange(from + 2, to)
                if (int(from + 1, 1) == 0) audio = AudioFormat(asc = body) else frames += EncodedFrame(Kind.AUDIO, body, ptsUs, true)
            }
            if (type != 9) continue
            // H.264 は昔からの形、HEVC は拡張の形（4文字の方式名）で入っている。
            val packetType = if (codec == VideoCodec.H264) int(from + 1, 1) else int(from, 1) and 0x0F
            when (packetType) {
                0 -> video = if (codec == VideoCodec.H264) avc(from + 5, width, height, kbps) else hevc(from + 5, width, height, kbps)
                1, 3 -> frames += EncodedFrame(
                    Kind.VIDEO,
                    annexB(if (codec == VideoCodec.HEVC && packetType == 1) from + 8 else from + 5, to),
                    ptsUs,
                    (int(from, 1) shr 4) and 7 == 1,
                )
            }
        }
        // 送信はキーフレームから始まり、それより前に届いた音は送らない。比べる側もそこから始める。
        return Clip(file, video, audio, frames.dropWhile { it.kind == Kind.AUDIO })
    }

    private fun avc(at: Int, width: Int, height: Int, kbps: Int): VideoFormat {
        val spsEnd = at + 8 + int(at + 6, 2)
        val sps = data.copyOfRange(at + 8, spsEnd)
        val pps = data.copyOfRange(spsEnd + 3, spsEnd + 3 + int(spsEnd + 1, 2))
        return VideoFormat(width, height, 30, kbps, sps, pps)
    }

    private fun hevc(start: Int, width: Int, height: Int, kbps: Int): VideoFormat {
        var at = start + 23
        val sets = HashMap<Int, ByteArray>()
        repeat(int(start + 22, 1)) {
            val type = int(at, 1) and 0x3F
            val count = int(at + 1, 2)
            at += 3
            repeat(count) {
                val length = int(at, 2)
                sets.putIfAbsent(type, data.copyOfRange(at + 2, at + 2 + length))
                at += 2 + length
            }
        }
        return VideoFormat(width, height, 30, kbps, sets.getValue(33), sets.getValue(34), VideoCodec.HEVC, sets.getValue(32))
    }

    private fun annexB(from: Int, to: Int): ByteArray {
        val out = ByteArrayOutputStream()
        var at = from
        while (at < to) {
            val length = int(at, 4)
            out.write(byteArrayOf(0, 0, 0, 1))
            out.write(data, at + 4, length)
            at += 4 + length
        }
        return out.toByteArray()
    }
}

/**
 * 本物の RTMP 受信サーバー（ffmpeg）。1本受けて、届いたままファイルに書く。
 *
 * [connect] で自分からつなぐ相手は、立ち上がりをそこで待てる。[waits] を false にすると、作るときには待たない。
 */
class Receiver(private val port: Int, val file: File, waits: Boolean = true) : AutoCloseable {
    private val log = File(file.path + ".log")
    private val process = ProcessBuilder(
        "ffmpeg", "-y", "-v", "info", "-copyts", "-listen", "1", "-i", "rtmp://127.0.0.1:$port/live2",
        "-map", "0", "-c", "copy", "-flush_packets", "1", "-f", "flv", file.path,
    ).redirectErrorStream(true).redirectOutput(log).start()

    init {
        if (waits) waitUntil("受信サーバーが立ち上がらない: $log") { isListening() }
    }

    /** 立ち上がるのを待って、つなぐ。受けるのは1本だけなので、返した口がその1本になる。 */
    fun connect(timeoutMs: Long = 60_000): Socket {
        val end = System.nanoTime() + timeoutMs * 1_000_000
        while (true) {
            try {
                return Socket("127.0.0.1", port)
            } catch (e: ConnectException) {
                check(process.isAlive && System.nanoTime() < end) { "受信サーバーが立ち上がらない（$e）: ${log.readText()}" }
                Thread.sleep(20)
            }
        }
    }

    /** 送る側が終わりを告げて、書き終わるのを待つ。 */
    fun awaitEnd(): Probe {
        check(process.waitFor(20, TimeUnit.SECONDS)) { "受信が終わらない: ${log.readText()}" }
        check(file.length() > 0) { "${file.name} に何も書かれていない: ${log.readText()}" }
        return Ffmpeg.probe(file)
    }

    /** 予告なしに落とす。 */
    fun kill() {
        process.destroyForcibly().waitFor()
    }

    override fun close() = kill()

    /** つないで確かめると、その1本を受けて終わってしまうので、OS の一覧で見る。Linux だけ。Mac では [connect] で待つ。 */
    private fun isListening(): Boolean {
        val suffix = ":%04X".format(port)
        return File("/proc/net/tcp").readLines().any { line ->
            val columns = line.trim().split(Regex("\\s+"))
            columns.size > 3 && columns[1].endsWith(suffix) && columns[3] == "0A"
        }
    }
}

fun waitUntil(message: String, timeoutMs: Long = 15_000, condition: () -> Boolean) {
    val end = System.nanoTime() + timeoutMs * 1_000_000
    while (!condition()) {
        check(System.nanoTime() < end) { message }
        Thread.sleep(20)
    }
}
