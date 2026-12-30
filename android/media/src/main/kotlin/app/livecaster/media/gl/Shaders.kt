package app.livecaster.media.gl

/** 描く部品1つの組み合わせ。使わない機能は計算ごと消えるので、切った効果の費用は 0 になる。 */
internal sealed interface ProgramKey {
    val fragment: String

    /** 元の絵が外部テクスチャ（SurfaceTexture）か。 */
    val external: Boolean
    val defines: Map<String, Int>

    data class Camera(
        override val external: Boolean,
        val beauty: Boolean,
        val color: Boolean,
        val rounded: Boolean,
    ) : ProgramKey {
        override val fragment get() = "camera.frag"
        override val defines
            get() = mapOf("BEAUTY" to beauty.toInt(), "COLOR" to color.toInt(), "ROUNDED" to rounded.toInt())
    }

    data class Beauty(override val external: Boolean, val taps: Int) : ProgramKey {
        override val fragment get() = "beauty.frag"
        override val defines get() = mapOf("TAPS" to taps)
    }

    data class Picture(override val external: Boolean) : ProgramKey {
        override val fragment get() = "picture.frag"
        override val defines get() = emptyMap<String, Int>()
    }
}

private fun Boolean.toInt() = if (this) 1 else 0

internal object Shaders {
    fun vertex(): String = assemble(read("quad.vert"), external = false, emptyMap())

    fun fragment(key: ProgramKey): String = assemble(read(key.fragment), key.external, key.defines)

    /** 使いうる組み合わせの全部。試験で1つずつ文法を確かめる。 */
    fun allKeys(external: Boolean): List<ProgramKey> = buildList {
        for (beauty in BOOLEANS) for (color in BOOLEANS) for (rounded in BOOLEANS) {
            add(ProgramKey.Camera(external, beauty, color, rounded))
        }
        BeautyPlan.TAPS.forEach { add(ProgramKey.Beauty(external, it)) }
        add(ProgramKey.Picture(external = true))
        add(ProgramKey.Picture(external = false))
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

    private const val SOURCE_2D = "uniform sampler2D uSource;"
    private const val SOURCE_EXTERNAL = "uniform samplerExternalOES uSource;"
    private val BOOLEANS = listOf(false, true)
}
