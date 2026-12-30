package app.livecaster.media.gl

import android.graphics.Bitmap
import android.opengl.GLES11Ext
import android.opengl.GLES30
import android.opengl.GLUtils

internal class AndroidGl : GlApi {
    override val external get() = true

    override fun createProgram(vertex: String, fragment: String): Int {
        val vs = compile(GLES30.GL_VERTEX_SHADER, vertex)
        val fs = try {
            compile(GLES30.GL_FRAGMENT_SHADER, fragment)
        } catch (e: GlException) {
            GLES30.glDeleteShader(vs)
            throw e
        }
        val program = GLES30.glCreateProgram()
        GLES30.glAttachShader(program, vs)
        GLES30.glAttachShader(program, fs)
        GLES30.glLinkProgram(program)
        GLES30.glDeleteShader(vs)
        GLES30.glDeleteShader(fs)
        val status = IntArray(1)
        GLES30.glGetProgramiv(program, GLES30.GL_LINK_STATUS, status, 0)
        if (status[0] != GLES30.GL_TRUE) {
            val log = GLES30.glGetProgramInfoLog(program)
            GLES30.glDeleteProgram(program)
            throw GlException("シェーダーをつなげない: $log")
        }
        return program
    }

    private fun compile(type: Int, source: String): Int {
        val shader = GLES30.glCreateShader(type)
        GLES30.glShaderSource(shader, source)
        GLES30.glCompileShader(shader)
        val status = IntArray(1)
        GLES30.glGetShaderiv(shader, GLES30.GL_COMPILE_STATUS, status, 0)
        if (status[0] != GLES30.GL_TRUE) {
            val log = GLES30.glGetShaderInfoLog(shader)
            GLES30.glDeleteShader(shader)
            throw GlException("シェーダーの文法: $log")
        }
        return shader
    }

    override fun deleteProgram(id: Int) = GLES30.glDeleteProgram(id)

    override fun useProgram(id: Int) = GLES30.glUseProgram(id)

    override fun uniformLocation(program: Int, name: String): Int = GLES30.glGetUniformLocation(program, name)

    override fun uniform(location: Int, value: Int) = GLES30.glUniform1i(location, value)

    override fun uniform(location: Int, x: Float) = GLES30.glUniform1f(location, x)

    override fun uniform(location: Int, x: Float, y: Float) = GLES30.glUniform2f(location, x, y)

    override fun uniformMatrix(location: Int, columnMajor: FloatArray) =
        GLES30.glUniformMatrix4fv(location, 1, false, columnMajor, 0)

    override fun createTexture(external: Boolean): Int {
        val id = IntArray(1)
        GLES30.glGenTextures(1, id, 0)
        val target = target(external)
        GLES30.glBindTexture(target, id[0])
        GLES30.glTexParameteri(target, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(target, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(target, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(target, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        checkError("テクスチャを作る")
        return id[0]
    }

    /** 縮めて描いてもちらつかないように、縮小版も作っておく。中身が変わったときだけ呼ぶ。 */
    fun upload(texture: Int, bitmap: Bitmap) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, bitmap, 0)
        GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR_MIPMAP_LINEAR)
        checkError("画像を送る")
    }

    override fun deleteTexture(id: Int) = GLES30.glDeleteTextures(1, intArrayOf(id), 0)

    override fun bindTexture(unit: Int, id: Int, external: Boolean) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(target(external), id)
    }

    override fun createTarget(width: Int, height: Int): RenderTarget {
        val texture = createTexture(external = false)
        GLES30.glTexStorage2D(GLES30.GL_TEXTURE_2D, 1, GLES30.GL_RGBA8, width, height)
        val fb = IntArray(1)
        GLES30.glGenFramebuffers(1, fb, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, fb[0])
        GLES30.glFramebufferTexture2D(
            GLES30.GL_FRAMEBUFFER,
            GLES30.GL_COLOR_ATTACHMENT0,
            GLES30.GL_TEXTURE_2D,
            texture,
            0,
        )
        val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        val target = RenderTarget(fb[0], texture, width, height)
        if (status != GLES30.GL_FRAMEBUFFER_COMPLETE) {
            deleteTarget(target)
            throw GlException("描き先を作れない: 0x${status.toString(16)} ${width}x$height")
        }
        checkError("描き先を作る")
        return target
    }

    override fun deleteTarget(target: RenderTarget) {
        GLES30.glDeleteFramebuffers(1, intArrayOf(target.framebuffer), 0)
        deleteTexture(target.texture)
    }

    override fun bindTarget(target: RenderTarget?, width: Int, height: Int) {
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target?.framebuffer ?: 0)
        GLES30.glViewport(0, 0, width, height)
    }

    override fun clear() {
        GLES30.glClearColor(0f, 0f, 0f, 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
    }

    override fun setBlending(enabled: Boolean) {
        if (enabled) {
            GLES30.glEnable(GLES30.GL_BLEND)
            GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        } else {
            GLES30.glDisable(GLES30.GL_BLEND)
        }
    }

    override fun drawQuad() = GLES30.glDrawArrays(GLES30.GL_TRIANGLE_STRIP, 0, 4)

    override fun checkError(where: String) {
        val error = GLES30.glGetError()
        if (error != GLES30.GL_NO_ERROR) throw GlException("$where: 0x${error.toString(16)}")
    }

    private fun target(external: Boolean) =
        if (external) GLES11Ext.GL_TEXTURE_EXTERNAL_OES else GLES30.GL_TEXTURE_2D
}
