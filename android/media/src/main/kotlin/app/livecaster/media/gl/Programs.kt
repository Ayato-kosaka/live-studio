package app.livecaster.media.gl

internal class Program(val id: Int, private val uniforms: Map<String, Int>) {
    operator fun get(name: String): Int = uniforms.getValue(name)
}

/** 使ったことのある部品だけを作って持つ。 */
internal class Programs(private val gl: GlApi) : AutoCloseable {
    private val made = HashMap<ProgramKey, Program>()

    fun use(key: ProgramKey): Program {
        val program = made.getOrPut(key) {
            val id = gl.createProgram(Shaders.vertex(key), Shaders.fragment(key))
            // 無い名前の場所は -1 で、値を入れても無視される。
            Program(id, UNIFORMS.associateWith { gl.uniformLocation(id, it) })
        }
        gl.useProgram(program.id)
        return program
    }

    override fun close() {
        made.values.forEach { gl.deleteProgram(it.id) }
        made.clear()
    }

    private companion object {
        val UNIFORMS = listOf(
            "uMvp", "uTex", "uSource", "uOpacity", "uColor", "uLift", "uCube", "uCubeAmount", "uSize", "uRadius",
            "uStepX", "uStepY", "uBox", "uRegion0", "uRegion1", "uRegion2", "uRegion3", "uInside", "uMask", "uReach",
            "uOther0", "uOther1", "uTile", "uSoft", "uMapSkin", "uMapLight", "uMapLip", "uMapEye", "uSkinTone", "uStrength",
            "uCare", "uLines", "uForm", "uLip", "uLipLook", "uCheek", "uBrow", "uShadow", "uDeep", "uLiner", "uEyeLook",
            "uLight",
        )
    }
}
