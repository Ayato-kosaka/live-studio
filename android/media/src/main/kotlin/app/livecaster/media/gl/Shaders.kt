package app.livecaster.media.gl

/** 描く部品1つの組み合わせ。使わない機能は計算ごと消えるので、切った効果の費用は 0 になる。 */
internal sealed interface ProgramKey {
    val vertex: String get() = "quad.vert"
    val fragment: String

    /** 元の絵が外部テクスチャ（SurfaceTexture）か。 */
    val external: Boolean
    val defines: Map<String, Int> get() = emptyMap()

    data class Camera(
        override val external: Boolean,
        val color: Boolean,
        val lut: Boolean,
        val rounded: Boolean,
    ) : ProgramKey {
        override val fragment get() = "camera.frag"
        override val defines get() = mapOf("COLOR" to color.toInt(), "LUT" to lut.toInt(), "ROUNDED" to rounded.toInt())
    }

    data class Picture(override val external: Boolean) : ProgramKey {
        override val fragment get() = "picture.frag"
    }

    /** 顔のまわりを小さく写す。 */
    data class FaceCopy(override val external: Boolean) : ProgramKey {
        override val fragment get() = "face_copy.frag"
    }

    data object FaceMap : ProgramKey {
        override val vertex get() = "face_map.vert"
        override val fragment get() = "face_map.frag"
        override val external get() = false
    }

    data object FaceBlur : ProgramKey {
        override val fragment get() = "face_blur.frag"
        override val external get() = false
    }

    data class FacePatch(
        override val external: Boolean,
        val skin: Boolean,
        val makeup: Boolean,
        val color: Boolean,
        val lut: Boolean,
    ) : ProgramKey {
        override val vertex get() = "face_patch.vert"
        override val fragment get() = "face_patch.frag"
        override val defines
            get() = mapOf("SKIN" to skin.toInt(), "MAKEUP" to makeup.toInt(), "COLOR" to color.toInt(), "LUT" to lut.toInt())
    }

    data class FaceWear(val color: Boolean, val lut: Boolean) : ProgramKey {
        override val vertex get() = "face_wear.vert"
        override val fragment get() = "face_wear.frag"
        override val external get() = false
        override val defines get() = mapOf("COLOR" to color.toInt(), "LUT" to lut.toInt())
    }
}

private fun Boolean.toInt() = if (this) 1 else 0

internal object Shaders {
    fun vertex(key: ProgramKey): String = assemble(read(key.vertex), external = false, emptyMap())

    fun fragment(key: ProgramKey): String = assemble(read(key.fragment), key.external, key.defines)

    /** 使いうる組み合わせの全部。試験で1つずつ文法を確かめる。 */
    fun allKeys(external: Boolean): List<ProgramKey> = buildList {
        for (color in BOOLEANS) for (lut in BOOLEANS) {
            for (rounded in BOOLEANS) add(ProgramKey.Camera(external, color, lut, rounded))
            for (skin in BOOLEANS) for (makeup in BOOLEANS) add(ProgramKey.FacePatch(external, skin, makeup, color, lut))
            add(ProgramKey.FaceWear(color, lut))
        }
        add(ProgramKey.Picture(external = true))
        add(ProgramKey.Picture(external = false))
        add(ProgramKey.FaceCopy(external))
        add(ProgramKey.FaceMap)
        add(ProgramKey.FaceBlur)
    }

    private fun assemble(body: String, external: Boolean, defines: Map<String, Int>): String = buildString {
        append("#version 300 es\n")
        if (external) append("#extension GL_OES_EGL_image_external_essl3 : require\n")
        defines.forEach { (name, value) -> append("#define $name $value\n") }
        // 読む絵の種類は `#if` で切り替えず、文字のまま差し替える。エミュレーターの GPU ドライバーは `#if` を見ずに
        // samplerExternalOES を探すので、ふつうの絵を読むシェーダーに書いてあるだけで、カメラの絵を読んでしまう。
        append(if (external) body.replace(SOURCE_2D, SOURCE_EXTERNAL) else body)
    }

    private fun read(name: String): String =
        checkNotNull(Shaders::class.java.getResourceAsStream("/app/livecaster/media/shaders/$name")) { "シェーダーが無い: $name" }
            .use { it.readBytes().decodeToString() }
            .replace(INCLUDE) { read(it.groupValues[1]) }

    private const val SOURCE_2D = "uniform sampler2D uSource;"
    private const val SOURCE_EXTERNAL = "uniform samplerExternalOES uSource;"
    private val INCLUDE = Regex("#include \"([a-z.]+)\"")
    private val BOOLEANS = listOf(false, true)
}
