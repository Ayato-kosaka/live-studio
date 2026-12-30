package app.livecaster.media.face

import app.livecaster.core.LiveCasterJson
import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.FilterChoice
import app.livecaster.core.scene.Makeup
import app.livecaster.core.scene.SkinCare
import app.livecaster.core.testdata.TestData
import app.livecaster.media.EffectCatalog
import app.livecaster.media.EffectPresets
import app.livecaster.media.gl.ColorAdjust
import app.livecaster.media.gl.JvmGl
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.floatOrNull
import org.junit.Test
import java.io.File
import java.util.Locale
import javax.imageio.ImageIO
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.test.assertEquals

/**
 * 顔の補正の計算の結果を `testdata/face/` と突き合わせる。iPhone の試験も同じファイルを読むので、片方だけ値が変わると、どちらかが落ちる。
 * 直し方は `testdata/README.md`。
 */
class FaceNumbersTest {
    private val names = listOf("front", "turned")

    /** 本物のモデルが、作り物の顔の絵に答えた点。切り抜きの画素のまま使う。 */
    private val points: Map<String, FloatArray> = names.associateWith { name ->
        FloatArray(FaceMesh.POINTS * 3).also { out ->
            val nets = FaceTape.open(name)
            repeat(20) { nets.landmarks(java.nio.ByteBuffer.allocate(0), out) }
        }
    }

    // region 見本を書く道具

    private fun number(v: Float, digits: Int = 5): JsonPrimitive =
        String.format(Locale.ROOT, "%.${digits}f", v).trimEnd('0').trimEnd('.').let { JsonPrimitive(if (it == "-0" || it.isEmpty()) 0.0 else it.toDouble()) }

    private fun row(vararg v: Float, digits: Int = 5) = JsonArray(v.map { number(it, digits) })

    private fun hex(rgb: Int) = JsonPrimitive("#%06X".format(rgb))

    private fun same(a: JsonElement, b: JsonElement, at: String, tolerance: Float): String? = when {
        a is JsonObject && b is JsonObject -> if (a.keys != b.keys) "$at: 欄が違う" else a.keys.firstNotNullOfOrNull { same(a.getValue(it), b.getValue(it), "$at.$it", tolerance) }
        a is JsonArray && b is JsonArray -> if (a.size != b.size) "$at: 数が違う" else a.indices.firstNotNullOfOrNull { same(a[it], b[it], "$at[$it]", tolerance) }
        a is JsonPrimitive && b is JsonPrimitive -> {
            val x = a.takeIf { !it.isString }?.floatOrNull
            val y = b.takeIf { !it.isString }?.floatOrNull
            val ok = if (x != null && y != null) abs(x - y) <= maxOf(tolerance, 1e-4f * abs(x)) else a == b
            if (ok) null else "$at: いま $a、見本 $b"
        }
        else -> "$at: 形が違う"
    }

    private fun check(file: String, actual: JsonObject, tolerance: Float = 1e-4f) {
        val out = File("build/face").apply { mkdirs() }.resolve(file)
        out.writeText(TestData.strictJson.encodeToString(JsonObject.serializer(), actual) + "\n")
        val path = TestData.root.resolve("face/$file")
        val wrong = if (path.exists()) same(actual, TestData.strictJson.parseToJsonElement(path.readText()), file, tolerance) else "$file が無い"
        assertEquals(null, wrong, "いまの結果は ${out.absolutePath}")
    }

    private fun scene(name: String, vararg fields: Pair<String, JsonElement>) = JsonObject(mapOf("name" to JsonPrimitive(name)) + fields)

    private fun roi(r: Roi) = row(r.cx, r.cy, r.size, r.angle)

    // endregion

    @Test
    fun 用意してある見た目が見本と同じ() {
        val colors = listOf(floatArrayOf(0f, 0f, 0f), floatArrayOf(1f, 1f, 1f), floatArrayOf(0.85f, 0.65f, 0.55f), floatArrayOf(0.2f, 0.5f, 0.9f), floatArrayOf(0.35f, 0.24f, 0.18f))
        val adjusts = listOf(
            EffectSettings(brightness = 0.4f, contrast = -0.3f, saturation = 0.7f, warmth = 0.5f), EffectSettings(saturation = -1f),
        )
        check(
            "looks.json",
            scene(
                "組み合わせ・メイク・フィルター・飾りの一覧と、色の計算の結果が同じ",
                "colors" to JsonArray(colors.map { row(*it) }),
                "presets" to JsonArray(
                    EffectPresets.all.map { p ->
                        buildJsonObject {
                            put("id", JsonPrimitive(p.id))
                            put("label", JsonPrimitive(p.label))
                            put("settings", LiveCasterJson.encodeToJsonElement(p.settings))
                        }
                    },
                ),
                "makeup" to JsonArray(
                    MakeupLooks.all.map { m ->
                        buildJsonObject {
                            put("id", JsonPrimitive(m.id))
                            put("label", JsonPrimitive(m.label))
                            put("colors", JsonArray(listOf(m.lip, m.cheek, m.brow, m.shadow, m.deep, m.liner).map(::hex)))
                            put(
                                "amounts",
                                row(m.lipAmount, m.lipBlur, m.lipShine, m.cheekAmount, m.browAmount, m.shadowAmount, m.deepAmount, m.shimmer, m.linerAmount, m.tearBag),
                            )
                        }
                    },
                ),
                "filters" to JsonArray(
                    ColorFilters.all.zip(EffectCatalog.filters).map { (f, choice) ->
                        buildJsonObject {
                            put("id", JsonPrimitive(f.id))
                            put("label", JsonPrimitive(f.label))
                            put("tint", hex(checkNotNull(choice.tint)))
                            put("results", JsonArray(colors.map { row(*f.apply(it[0], it[1], it[2])) }))
                        }
                    },
                ),
                "accessories" to JsonArray(
                    Accessories.all.map { a ->
                        buildJsonObject {
                            put("id", JsonPrimitive(a.id))
                            put("label", JsonPrimitive(a.label))
                            put("places", JsonArray(a.parts.map { part -> JsonArray(listOf(0f to 0f, 0.3f to 0.7f, 1f to 1f).map { (u, v) -> row(*part.at(u, v), part.shown(u)) }) }))
                        }
                    },
                ),
                "adjusts" to JsonArray(
                    adjusts.map { e ->
                        buildJsonObject {
                            put("settings", LiveCasterJson.encodeToJsonElement(e))
                            put("results", JsonArray(colors.map { row(*checkNotNull(ColorAdjust.of(e)).apply(it[0], it[1], it[2])) }))
                        }
                    },
                ),
            ),
        )
    }

    /** 見本に書いた桁の点。両 OS が同じ数から始める。 */
    private fun rounded(name: String) = FloatArray(FaceMesh.POINTS * 3) { number(points.getValue(name)[it], 2).content.toFloat() }

    @Test
    fun 頭の向きと切り抜く場所が見本と同じ() = check(
        "faces.json",
        scene(
            "顔の点（478個の x・y・z）から、頭の向き・大きさと、次に切り抜く場所を同じに求める",
            "faces" to JsonArray(
                names.map { name ->
                    val p = rounded(name)
                    val pose = HeadPose.fit(p)
                    buildJsonObject {
                        put("id", JsonPrimitive(name))
                        put("points", row(*p, digits = 2))
                        put("angles", row(pose.yawDeg, pose.pitchDeg, pose.rollDeg, digits = 3))
                        put("scale", number(pose.scale))
                        put("shift", row(pose.tx, pose.ty, pose.tz, digits = 3))
                        put("roi", roi(Roi.around(p)))
                    }
                },
            ),
        ),
    )

    private val shapes = listOf(
        FaceShape(slim = 1f),
        FaceShape(slim = 0.75f, chin = -0.15f, jaw = 0.6f, cheekbone = 0.3f, eyeSize = 0.5f, eyeTilt = 0.35f, noseBridge = 0.6f, noseWing = 0.4f),
        FaceShape(chin = 1f, forehead = 1f, eyeDistance = 1f, mouthSize = 1f, mouthCorner = 1f),
        FaceShape(1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f),
    )

    @Test
    fun 形の場が見本と同じ() = check(
        "shapes.json",
        scene(
            "同じ顔に同じ形の補正をかけると、格子の点のずれと、点の行き先が同じ",
            "cases" to buildJsonArray {
                for (name in names) for ((n, shape) in shapes.withIndex()) {
                    val tracker = FaceTracker()
                    tracker.accept(FaceReport(0, listOf(FaceSample(-1, rounded(name), 1f, COLORS)), null, ""))
                    val face = tracker.frame(0).single()
                    val others = if (n == 1) listOf(floatArrayOf(1.3f, 0.1f, 1.2f, 0.8f)) else emptyList()
                    val offsets = FloatArray(ShapeField.Grid.POINTS * 2)
                    val field = ShapeField()
                    field.compute(shape, face.points, face.pose, offsets, others)
                    add(
                        buildJsonObject {
                            put("face", JsonPrimitive(name))
                            put("shape", LiveCasterJson.encodeToJsonElement(shape))
                            put("others", JsonArray(others.map { row(*it) }))
                            // 格子の点の、41個ごと。
                            put("offsets", JsonArray((0 until ShapeField.Grid.POINTS step STEP).map { row(offsets[it * 2], offsets[it * 2 + 1]) }))
                            put(
                                "forward",
                                JsonArray(
                                    LANDMARKS.map { i ->
                                        row(*FloatArray(2).also { field.forward(face.points[i * 3], face.points[i * 3 + 1], it) })
                                    },
                                ),
                            )
                        },
                    )
                }
            },
        ),
    )

    @Test
    fun 顔を追う動きが見本と同じ() {
        val tracker = FaceTracker()
        val steps = buildJsonArray {
            for (i in 0 until 60) {
                val atMs = START_MS + i * 33L
                // 2コマに1度の検出が、3コマ遅れて届く。35〜47コマ目は顔が隠れ、同じ所に戻る。
                val seen = (i - 3).takeIf { it >= 0 && it % 2 == 0 }
                add(
                    buildJsonObject {
                        put("atMs", JsonPrimitive(atMs))
                        if (seen != null) {
                            val t = seen * 0.033f
                            val move = row(300 + 220 * sin(t * 3f), 500 + 60 * cos(t * 2f), 2.2f + 0.3f * sin(t), 0.5f * sin(t * 2.5f), digits = 4)
                            val hidden = seen in 35..47
                            val lip = if (seen in 14..22) row(0.45f, 0.42f, 0.40f) else row(0.72f, 0.38f, 0.37f)
                            put(
                                "report",
                                buildJsonObject {
                                    put("atMs", JsonPrimitive(START_MS + seen * 33L))
                                    put("face", JsonPrimitive("front"))
                                    put("move", move)
                                    put("presence", number(if (hidden) 0.1f else 0.98f))
                                    put("lip", lip)
                                },
                            )
                            val m = move.map { it.toString().toFloat() }
                            val id = tracker.requests(1).firstOrNull()?.first ?: -1
                            val colors = FaceColors(COLORS.skin, lip.map { it.toString().toFloat() }.toFloatArray(), 0.2f, 1f, 0.6f)
                            tracker.accept(FaceReport((START_MS + seen * 33L) * 1_000_000, listOf(FaceSample(id, moved(rounded("front"), m), if (hidden) 0.1f else 0.98f, colors)), null, ""))
                        }
                        put(
                            "faces",
                            JsonArray(
                                tracker.frame(atMs * 1_000_000).map { f ->
                                    buildJsonObject {
                                        put("id", JsonPrimitive(f.id))
                                        put("center", row(f.cx, f.cy, digits = 3))
                                        put("size", number(f.size, 3))
                                        put("roll", number(f.roll))
                                        put("strength", number(f.strength))
                                        put("lipVisible", number(f.lipVisible))
                                        put("nose", row(f.points[4 * 3], f.points[4 * 3 + 1], f.points[4 * 3 + 2]))
                                        put("yaw", number(f.pose.yawDeg, 3))
                                    }
                                },
                            ),
                        )
                        put("hurried", JsonPrimitive(tracker.hurried))
                    },
                )
            }
        }
        check("tracking.json", scene("動く顔・隠れた顔・口を覆った手を、同じ時刻に同じ位置と強さで描く", "steps" to steps))
    }

    /** 点のまとまりの中心のまわりに回して広げ、動かす。[m] は (x, y, 倍率, 傾き)。 */
    private fun moved(p: FloatArray, m: List<Float>) = FloatArray(p.size).also { out ->
        val c = cos(m[3]) * m[2]
        val s = sin(m[3]) * m[2]
        for (i in p.indices step 3) {
            val x = p[i] - 128
            val y = p[i + 1] - 128
            out[i] = m[0] + x * c - y * s
            out[i + 1] = m[1] + x * s + y * c
            out[i + 2] = p[i + 2] * m[2]
        }
    }

    @Test
    fun モデルの出力の読み方が見本と同じ() {
        val from = Roi(400f, 700f, 900f, 0.2f)
        // 近い2つは1つの顔、離れた1つは別の顔、弱い1つは捨てる。
        val raw = listOf(300 to 3.5f, 301 to 2.1f, 700 to 1.2f, 500 to -0.5f)
        val boxes = FloatArray(FaceNets.BOXES * FaceNets.BOX_VALUES)
        val scores = FloatArray(FaceNets.BOXES) { -50f }
        val found = raw.map { (i, score) ->
            val v = FloatArray(FaceNets.BOX_VALUES) { k -> listOf(2.5f, -1.5f, 30f, 34f, -7f, -6f, 8f, -4.5f)[k % 8] + i % 7 * 0.25f }
            v.copyInto(boxes, i * FaceNets.BOX_VALUES)
            scores[i] = score
            buildJsonObject {
                put("index", JsonPrimitive(i))
                put("score", number(score))
                put("values", row(*v))
            }
        }
        val expect = FaceBoxes.decode(boxes, scores, from, 3).map { row(it.roi.cx, it.roi.cy, it.roi.size, it.roi.angle, it.score, digits = 4) }
        check(
            "boxes.json",
            scene("顔を探すモデルの生の出力から、同じ切り抜きの場所を求める", "from" to roi(from), "raw" to JsonArray(found), "expect" to JsonArray(expect)),
        )
    }

    /** 顔の中に、肌・唇・目の暗さの違いがある作り物の絵。式を `testdata/README.md` に書いてある。 */
    private fun shade(x: Int, y: Int, k: Int): Int = (intArrayOf(205, 160, 140)[k] + (x * 7 + y * 13) % 23 - y / 8 - if ((x / 9 + y / 11) % 5 == 0) 60 else 0)

    @Test
    fun 肌と唇の色の測り方が見本と同じ() {
        val nets = object : FaceNets {
            var name = ""

            override fun detect(rgb: java.nio.ByteBuffer, boxes: FloatArray, scores: FloatArray) = scores.fill(-50f)

            override fun landmarks(rgb: java.nio.ByteBuffer, points: FloatArray): Float = 1f.also { rounded(name).copyInto(points) }

            override fun close() = Unit
        }
        val side = FaceNets.MESH_SIZE
        val pixels = java.nio.ByteBuffer.allocateDirect(side * side * 4)
        for (y in 0 until side) for (x in 0 until side) for (k in 0..3) pixels.put((if (k == 3) 255 else shade(x, y, k)).toByte())
        pixels.flip()
        val roi = Roi(360f, 640f, 500f, 0.3f)
        val cases = names.map { name ->
            nets.name = name
            val sample = FaceReader(nets).read(FaceSheet(0, listOf(-1 to roi), null, ""), pixels).samples.single()
            buildJsonObject {
                put("face", JsonPrimitive(name))
                put("nose", row(sample.points[12], sample.points[13], sample.points[14], digits = 3))
                put("skin", row(*sample.colors.skin))
                put("lip", row(*sample.colors.lip))
                put("mouthLine", number(sample.colors.mouthLine))
                put("eyesSeen", row(sample.colors.leftEyeSeen, sample.colors.rightEyeSeen))
            }
        }
        check("colors.json", scene("同じ絵から、同じ肌と唇の色・隠れ具合を測る", "roi" to roi(roi), "cases" to JsonArray(cases)))
    }

    @Test
    fun 熱と設定からの強さが見本と同じ() {
        val all = EffectSettings(
            smoothing = 0.8f, shape = FaceShape(slim = 0.6f), skin = SkinCare(gloss = 0.5f), makeup = Makeup("rose", 0.9f, lip = 1.2f),
            filter = FilterChoice("film"), accessory = "cat",
        )
        val changes = mapOf(
            0 to (ThermalLevel.NORMAL to BeautyCap.FULL), 3 to (ThermalLevel.HOT to BeautyCap.LIGHT), 14 to (ThermalLevel.HOT to BeautyCap.OFF),
            26 to (ThermalLevel.CRITICAL to BeautyCap.OFF), 38 to (ThermalLevel.NORMAL to BeautyCap.FULL),
        )
        val budget = FaceBudget()
        var now = changes.getValue(0)
        val steps = buildJsonArray {
            for (i in 0 until 60) {
                now = changes[i] ?: now
                val settings = if (i in 50..52) EffectSettings(filter = FilterChoice("film")) else all
                val look = budget.next(settings, FaceLab.quality(now.first, now.second), i * 300L)
                add(
                    buildJsonObject {
                        put("atMs", JsonPrimitive(i * 300L))
                        put("thermal", JsonPrimitive(now.first.name))
                        put("beauty", JsonPrimitive(now.second.name))
                        put("on", JsonPrimitive(settings === all))
                        look?.let {
                            val lip = if (it.makeup == null) 0f else it.makeupAmounts[0]
                            val accessory = if (it.accessory == null) 0f else it.accessoryOpacity
                            put("look", row(it.shape.slim, it.smoothing, it.skin.gloss, lip, accessory, it.lookupsPerSec.toFloat()))
                        }
                    },
                )
            }
        }
        check("heat.json", scene("熱くなると飾り・メイク・肌・形の順に消え、冷えると逆に戻る", "settings" to LiveCasterJson.encodeToJsonElement(all), "steps" to steps))
    }

    /** 出来上がりの絵の色。iPhone の試験は同じ絵・同じモデルの答え（`src/test/resources/face`）を Metal で描き、同じ所の色を比べる。 */
    @Test
    fun 描いた顔の色が見本と同じ() {
        val full = EffectSettings(
            smoothing = 0.7f, shape = FaceShape(slim = 0.8f, jaw = 0.4f, eyeSize = 0.7f, noseWing = 0.4f),
            skin = SkinCare(brightness = 0.35f, tone = 0.2f, gloss = 0.4f, darkCircle = 0.7f, smileLine = 0.7f), makeup = Makeup("rose", 0.8f),
        )
        val onFront = EffectPresets.all.map { it.id to it.settings } + listOf(
            "shape" to EffectSettings(shape = FaceShape(1f, 1f, 1f, 1f, 1f, 1f, 0.5f, 1f, 1f, 1f, 0.5f, 1f)),
            "skin" to EffectSettings(smoothing = 1f, skin = SkinCare(1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f)),
        ) + Accessories.all.map { it.id to EffectSettings(accessory = it.id) }
        val gl = JvmGl.openOrSkip()
        val cases = (onFront.map { Triple("front", it.first, it.second) } + listOf("turned", "dark", "two", "small", "edge").map { Triple(it, "full", full) })
            .groupBy { it.first }.flatMap { (name, looks) ->
                val image = checkNotNull(FaceNumbersTest::class.java.getResourceAsStream("/face/$name.jpg")).use(ImageIO::read)
                val lab = FaceLab(gl, FaceTape.open(name))
                val texture = FaceLab.load(gl, image)
                val faces = lab.settle(texture, image.width, image.height)
                val places = faces.flatMap { f ->
                    DRAWN.map { i -> f.viewX(f.points[i * 3], f.points[i * 3 + 1]) to f.viewY(f.points[i * 3], f.points[i * 3 + 1]) } +
                        // 頭の上と、顔の横の背景。
                        listOf(-0.35f to -0.62f, 0.35f to -0.62f, 0f to -0.5f, -0.75f to 0.1f, 0.75f to 0.1f).map { (x, y) -> f.viewX(x, y) to f.viewY(x, y) }
                }.map { (x, y) -> x.roundToInt() to y.roundToInt() }
                    .filter { (x, y) -> x in 2 until image.width - 2 && y in 2 until image.height - 2 }
                looks.map { (_, id, settings) ->
                    val picture = lab.render(texture, image.width, image.height, faces, settings)
                    picture.save("drawn-$name-$id")
                    buildJsonObject {
                        put("image", JsonPrimitive(name))
                        put("look", JsonPrimitive(id))
                        put("settings", LiveCasterJson.encodeToJsonElement(settings))
                        put("faces", JsonArray(faces.map { row(it.cx, it.cy, it.size, digits = 1) }))
                        // 位置（画素）と、まわり 5x5 画素の平均の色（0〜255）。
                        put(
                            "colors",
                            JsonArray(
                                places.map { (x, y) ->
                                    val near = (-2..2).flatMap { dy -> (-2..2).map { dx -> picture.at(x + dx, y + dy) } }
                                    JsonArray(listOf(x, y).map(::JsonPrimitive) + (0..2).map { k -> number(near.map { it[k] }.average().toFloat(), 1) })
                                },
                            ),
                        )
                    }
                }.also {
                    lab.close()
                    gl.deleteTexture(texture)
                }
            }
        gl.close()
        check("drawn.json", scene("作り物の顔に補正をかけた絵の、同じ所の色が同じ", "cases" to JsonArray(cases)), tolerance = 1.5f)
    }

    private companion object {
        const val STEP = 41
        /** 額・眉・まぶた・目・目の下・鼻・頬・唇・あご・輪郭。 */
        val DRAWN = listOf(10, 151, 105, 334, 27, 257, 159, 386, 468, 473, 230, 450, 4, 50, 280, 205, 425, 0, 13, 14, 17, 61, 291, 199, 152, 234, 454, 172, 397)
        const val START_MS = 1_000L
        val LANDMARKS = listOf(4, 10, 33, 61, 152, 159, 234, 291, 454)
        val COLORS = FaceColors(floatArrayOf(0.8f, 0.6f, 0.5f), floatArrayOf(0.7f, 0.4f, 0.4f))
    }
}
