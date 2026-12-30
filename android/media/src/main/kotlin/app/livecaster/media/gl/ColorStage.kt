package app.livecaster.media.gl

import app.livecaster.core.scene.FilterChoice
import app.livecaster.media.face.ColorFilter
import app.livecaster.media.face.ColorFilters

/** 画面全体の色。つまみの分（行列）とフィルター（立体の表）。使わない方は null。 */
internal class ColorStage(val adjust: ColorAdjust?, val filter: FilterChoice?)

/** 選んでいるフィルター1つぶんの表を持つ。 */
internal class ColorPass(private val gl: GlApi) : AutoCloseable {
    private var cube = 0
    private var cubeId: String? = null

    /** 知らない ID（新しい版で足したものなど）は、何も掛けない。 */
    fun usable(stage: ColorStage?): FilterChoice? =
        stage?.filter?.takeIf { it.amount > 0f && ColorFilters.find(it.id) != null }

    fun bind(program: Program, stage: ColorStage?) {
        stage?.adjust?.let {
            gl.uniformMatrix(program["uColor"], it.matrix)
            gl.uniform(program["uLift"], it.lift)
        }
        val choice = usable(stage) ?: return
        if (cubeId != choice.id) {
            drop()
            cube = gl.createCube(ColorFilter.SIZE, checkNotNull(ColorFilters.find(choice.id)).cube())
            cubeId = choice.id
        }
        gl.bindCube(CUBE_UNIT, cube)
        gl.uniform(program["uCube"], CUBE_UNIT)
        gl.uniform(program["uCubeAmount"], choice.amount)
    }

    private fun drop() {
        if (cubeId != null) gl.deleteTexture(cube)
        cubeId = null
    }

    override fun close() = drop()

    private companion object {
        const val CUBE_UNIT = 7
    }
}
