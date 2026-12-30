package app.livecaster.input

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import app.livecaster.MainActivity
import kotlin.math.abs

/**
 * ほかのアプリの上に浮かべる小さな操作部品（F-20）。画面を配信していて、このアプリが後ろにあるあいだだけ出す。
 * 主スレッドだけで使う。
 */
class FloatingControls(private val context: Context, private val onMute: () -> Unit, private val onHide: () -> Unit) {
    data class Shown(val muted: Boolean, val hidden: Boolean)

    private val windows = context.getSystemService(WindowManager::class.java)
    private val density = context.resources.displayMetrics.density
    private var view: Bar? = null

    /** null で片づける。許可が無ければ何も出ない。 */
    fun show(state: Shown?) {
        val current = view
        if (state == null || !allowed(context)) {
            if (current != null) remove(current)
            return
        }
        (current ?: add() ?: return).update(state)
    }

    private fun add(): Bar? {
        val bar = Bar()
        return try {
            windows.addView(bar, bar.layout)
            bar.also { view = it }
        } catch (e: WindowManager.BadTokenException) {
            // 出す直前に許可を外された。
            Log.w(TAG, "操作部品を出せない", e)
            null
        }
    }

    private fun remove(bar: Bar) {
        view = null
        try {
            windows.removeViewImmediate(bar)
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "操作部品はもう無い", e)
        }
    }

    private fun dp(value: Int) = Math.round(value * density)

    private fun openApp() = context.startActivity(
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
    )

    @SuppressLint("ViewConstructor")
    private inner class Bar : LinearLayout(context) {
        val layout = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            y = dp(120)
        }
        private val mute = button { onMute() }
        private val hide = button { onHide() }
        private val open = button { openApp() }.apply { text = "開く" }
        private val slop = ViewConfiguration.get(context).scaledTouchSlop
        private var downX = 0f
        private var downY = 0f
        private var startX = 0
        private var startY = 0

        init {
            background = GradientDrawable().apply {
                setColor(BACKGROUND)
                cornerRadius = dp(24).toFloat()
            }
            setPadding(dp(4), 0, dp(4), 0)
            addView(mute)
            addView(hide)
            addView(open)
        }

        fun update(state: Shown) {
            mute.text = if (state.muted) "声を入れる" else "消音"
            mute.setTextColor(if (state.muted) ALERT else TEXT)
            hide.text = if (state.hidden) "画面を出す" else "画面を隠す"
            hide.setTextColor(if (state.hidden) ALERT else TEXT)
        }

        private fun button(onPress: () -> Unit) = TextView(context).apply {
            textSize = 14f
            setTextColor(TEXT)
            gravity = Gravity.CENTER
            minHeight = dp(48)
            minWidth = dp(56)
            setPadding(dp(12), 0, dp(12), 0)
            isClickable = true
            isFocusable = true
            setOnClickListener { onPress() }
        }

        // 押すのと動かすのを、指が動いた長さで分ける。
        override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX
                    downY = event.rawY
                    startX = layout.x
                    startY = layout.y
                }
                MotionEvent.ACTION_MOVE -> return abs(event.rawX - downX) > slop || abs(event.rawY - downY) > slop
            }
            return false
        }

        @SuppressLint("ClickableViewAccessibility") // 動かすだけ。押すのは中のボタン。
        override fun onTouchEvent(event: MotionEvent): Boolean {
            if (event.actionMasked == MotionEvent.ACTION_MOVE && visibility == View.VISIBLE) {
                layout.x = startX + Math.round(event.rawX - downX)
                layout.y = startY + Math.round(event.rawY - downY)
                if (isAttachedToWindow) windows.updateViewLayout(this, layout)
            }
            return true
        }
    }

    companion object {
        private const val TAG = "FloatingControls"
        private const val BACKGROUND = 0xE6101418.toInt()
        private const val TEXT = 0xFFFFFFFF.toInt()
        private const val ALERT = 0xFFFFC36B.toInt()

        fun allowed(context: Context): Boolean = Settings.canDrawOverlays(context)

        fun permissionIntent(context: Context) =
            Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.fromParts("package", context.packageName, null))
    }
}
