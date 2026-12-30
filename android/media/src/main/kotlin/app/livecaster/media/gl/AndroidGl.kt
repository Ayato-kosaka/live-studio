package app.livecaster.media.gl

import android.graphics.Bitmap
import android.opengl.GLES11Ext
import android.opengl.GLES30
import android.opengl.GLUtils
import java.nio.ByteBuffer
import java.nio.FloatBuffer
import java.nio.ShortBuffer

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

    override fun uniform(location: Int, x: Float, y: Float, z: Float, w: Float) = GLES30.glUniform4f(location, x, y, z, w)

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

    override fun upload(texture: Int, width: Int, height: Int, rgba: ByteBuffer, mipmap: Boolean) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA8, width, height, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, rgba,
        )
        if (mipmap) {
            GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR_MIPMAP_LINEAR)
        }
        checkError("絵を送る")
    }

    override fun createCube(size: Int, rgba: ByteBuffer): Int {
        val id = IntArray(1)
        GLES30.glGenTextures(1, id, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_3D, id[0])
        for (name in intArrayOf(GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_TEXTURE_MAG_FILTER)) {
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, name, GLES30.GL_LINEAR)
        }
        for (name in intArrayOf(GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_TEXTURE_WRAP_R)) {
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, name, GLES30.GL_CLAMP_TO_EDGE)
        }
        GLES30.glTexImage3D(
            GLES30.GL_TEXTURE_3D, 0, GLES30.GL_RGBA8, size, size, size, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, rgba,
        )
        checkError("色の表を送る")
        return id[0]
    }

    override fun bindCube(unit: Int, id: Int) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_3D, id)
    }

    override fun createTarget(width: Int, height: Int, colors: Int): RenderTarget {
        val textures = IntArray(colors) {
            createTexture(external = false).also {
                GLES30.glTexStorage2D(GLES30.GL_TEXTURE_2D, 1, GLES30.GL_RGBA8, width, height)
            }
        }
        val fb = IntArray(1)
        GLES30.glGenFramebuffers(1, fb, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, fb[0])
        val places = IntArray(colors) { GLES30.GL_COLOR_ATTACHMENT0 + it }
        for (i in 0 until colors) {
            GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, places[i], GLES30.GL_TEXTURE_2D, textures[i], 0)
        }
        GLES30.glDrawBuffers(colors, places, 0)
        val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        val target = RenderTarget(fb[0], textures, width, height)
        if (status != GLES30.GL_FRAMEBUFFER_COMPLETE) {
            deleteTarget(target)
            throw GlException("描き先を作れない: 0x${status.toString(16)} ${width}x$height")
        }
        checkError("描き先を作る")
        return target
    }

    override fun deleteTarget(target: RenderTarget) {
        GLES30.glDeleteFramebuffers(1, intArrayOf(target.framebuffer), 0)
        target.textures.forEach(::deleteTexture)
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

    override fun createMesh(movingSize: Int, fixedSize: Int, fixed: FloatArray, indices: ShortArray): Mesh {
        val array = IntArray(1)
        GLES30.glGenVertexArrays(1, array, 0)
        val buffers = IntArray(3)
        GLES30.glGenBuffers(3, buffers, 0)
        val vertices = fixed.size / fixedSize
        GLES30.glBindVertexArray(array[0])
        attribute(0, buffers[0], movingSize)
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, vertices * movingSize * 4, null, GLES30.GL_DYNAMIC_DRAW)
        attribute(1, buffers[1], fixedSize)
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, fixed.size * 4, FloatBuffer.wrap(fixed), GLES30.GL_STATIC_DRAW)
        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, buffers[2])
        GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, indices.size * 2, ShortBuffer.wrap(indices), GLES30.GL_STATIC_DRAW)
        GLES30.glBindVertexArray(0)
        checkError("網を作る")
        return Mesh(array[0], buffers[0], buffers[1], buffers[2], vertices, movingSize, indices.size)
    }

    private fun attribute(index: Int, buffer: Int, size: Int) {
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, buffer)
        GLES30.glEnableVertexAttribArray(index)
        GLES30.glVertexAttribPointer(index, size, GLES30.GL_FLOAT, false, 0, 0)
    }

    override fun deleteMesh(mesh: Mesh) {
        GLES30.glDeleteVertexArrays(1, intArrayOf(mesh.array), 0)
        GLES30.glDeleteBuffers(3, intArrayOf(mesh.movingBuffer, mesh.fixedBuffer, mesh.indexBuffer), 0)
    }

    override fun updateMesh(mesh: Mesh, moving: FloatArray) {
        val bytes = mesh.vertices * mesh.movingSize * 4
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, mesh.movingBuffer)
        // 前のコマの描画が読み終わるのを待たないよう、入れ物ごと新しくする。
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, bytes, FloatBuffer.wrap(moving), GLES30.GL_DYNAMIC_DRAW)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, 0)
    }

    override fun drawMesh(mesh: Mesh, first: Int, count: Int) {
        GLES30.glBindVertexArray(mesh.array)
        GLES30.glDrawElements(GLES30.GL_TRIANGLES, count, GLES30.GL_UNSIGNED_SHORT, first * 2)
        GLES30.glBindVertexArray(0)
    }

    override fun clearTransparent() {
        GLES30.glClearColor(0f, 0f, 0f, 0f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
    }

    override fun startRead(target: RenderTarget, height: Int): PendingRead {
        val bytes = target.width * height * 4
        val buffer = IntArray(1)
        GLES30.glGenBuffers(1, buffer, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, buffer[0])
        GLES30.glBufferData(GLES30.GL_PIXEL_PACK_BUFFER, bytes, null, GLES30.GL_STREAM_READ)
        GLES30.glReadPixels(0, 0, target.width, height, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, 0)
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
        val fence = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
        GLES30.glFlush()
        checkError("読み始め")
        return PendingRead(buffer[0], fence, bytes)
    }

    override fun finishRead(read: PendingRead, into: ByteBuffer): Boolean {
        val state = GLES30.glClientWaitSync(read.fence, 0, 0)
        if (state == GLES30.GL_TIMEOUT_EXPIRED) return false
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, read.buffer)
        val mapped = GLES30.glMapBufferRange(GLES30.GL_PIXEL_PACK_BUFFER, 0, read.bytes, GLES30.GL_MAP_READ_BIT) as ByteBuffer?
        if (mapped != null) {
            into.clear()
            mapped.limit(read.bytes)
            into.put(mapped).flip()
            GLES30.glUnmapBuffer(GLES30.GL_PIXEL_PACK_BUFFER)
        }
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
        cancelRead(read)
        checkError("読み終わり")
        return mapped != null
    }

    override fun cancelRead(read: PendingRead) {
        GLES30.glDeleteSync(read.fence)
        GLES30.glDeleteBuffers(1, intArrayOf(read.buffer), 0)
    }

    override fun checkError(where: String) {
        val error = GLES30.glGetError()
        if (error != GLES30.GL_NO_ERROR) throw GlException("$where: 0x${error.toString(16)}")
    }

    private fun target(external: Boolean) =
        if (external) GLES11Ext.GL_TEXTURE_EXTERNAL_OES else GLES30.GL_TEXTURE_2D
}
