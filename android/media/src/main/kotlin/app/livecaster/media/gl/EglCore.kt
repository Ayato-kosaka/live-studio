package app.livecaster.media.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.view.Surface

/** EGL の用意と片づけ。GL のスレッドだけから使う。 */
internal class EglCore : AutoCloseable {
    private val display: EGLDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
    private val config: EGLConfig
    private val context: EGLContext

    /** 出し先が1つも無くてもテクスチャを扱えるように持つ、1画素の面。 */
    private val offscreen: EGLSurface

    init {
        if (display == EGL14.EGL_NO_DISPLAY) fail("eglGetDisplay")
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) fail("eglInitialize")
        val attributes = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGLExt.EGL_OPENGL_ES3_BIT_KHR,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT,
            // 符号化器の入力に描ける設定だけを選ぶ。
            EGLExt.EGL_RECORDABLE_ANDROID, 1,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        if (!EGL14.eglChooseConfig(display, attributes, 0, configs, 0, 1, count, 0) || count[0] == 0) {
            fail("eglChooseConfig")
        }
        config = checkNotNull(configs[0])
        context = EGL14.eglCreateContext(
            display,
            config,
            EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE),
            0,
        )
        if (context == EGL14.EGL_NO_CONTEXT) fail("eglCreateContext")
        offscreen = EGL14.eglCreatePbufferSurface(
            display,
            config,
            intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE),
            0,
        )
        if (offscreen == EGL14.EGL_NO_SURFACE) fail("eglCreatePbufferSurface")
        makeOffscreenCurrent()
    }

    fun createWindow(surface: Surface, width: Int, height: Int): Window {
        val egl = try {
            EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0)
        } catch (e: IllegalArgumentException) {
            // 確かめてから開くまでのあいだに、画面の側が面を片づけた。
            throw GlException("eglCreateWindowSurface", e)
        }
        if (egl == null || egl == EGL14.EGL_NO_SURFACE) fail("eglCreateWindowSurface")
        return Window(egl, width, height)
    }

    fun makeOffscreenCurrent() {
        if (!EGL14.eglMakeCurrent(display, offscreen, offscreen, context)) fail("eglMakeCurrent")
    }

    /** 描き出し先の1つ（符号化器・プレビュー）。 */
    inner class Window(private val surface: EGLSurface, val width: Int, val height: Int) : AutoCloseable {
        fun makeCurrent() {
            if (!EGL14.eglMakeCurrent(display, surface, surface, context)) fail("eglMakeCurrent")
        }

        /** 画面の書き換えを待たない。待つと、プレビューが合成と符号化を止めてしまう。 */
        fun doNotWaitForDisplay() {
            makeCurrent()
            EGL14.eglSwapInterval(display, 0)
        }

        fun setTimestamp(ns: Long) {
            EGLExt.eglPresentationTimeANDROID(display, surface, ns)
        }

        fun swap() {
            if (!EGL14.eglSwapBuffers(display, surface)) fail("eglSwapBuffers")
        }

        override fun close() {
            try {
                makeOffscreenCurrent()
            } finally {
                EGL14.eglDestroySurface(display, surface)
            }
        }
    }

    override fun close() {
        EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        EGL14.eglDestroySurface(display, offscreen)
        EGL14.eglDestroyContext(display, context)
        EGL14.eglReleaseThread()
        // eglTerminate はしない。画面側（Compose）と同じ display を共有しているため。
    }

    private fun fail(step: String): Nothing = throw GlException("$step: 0x${EGL14.eglGetError().toString(16)}")
}
