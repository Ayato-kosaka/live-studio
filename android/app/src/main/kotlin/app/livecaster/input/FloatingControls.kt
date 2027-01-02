package app.livecaster.input

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.provider.Settings
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextUtils
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.isVisible
import app.livecaster.MainActivity
import kotlin.math.abs

/**
 * ほかのアプリの上に浮かべる小さな操作部品（F-20）。画面を配信していて、このアプリが後ろにあるあいだだけ出す。
 * 主スレッドだけで使う。
 */
class FloatingControls(private val context: Context, private val onMute: () -> Unit, private val onHide: () -> Unit) {
    data class Shown(val muted: Boolean, val hidden: Boolean, val comments: List<Comment> = emptyList())

    /** 浮かべるコメント1件。 */
    data class Comment(val author: String, val text: String, val support: Boolean)

    private val windows = context.getSystemService(WindowManager::class.java)
    private val density = context.resources.displayMetrics.density
    private var view: Bar? = null
    private var comments: Comments? = null

    /** null で片づける。許可が無ければ何も出ない。 */
    fun show(state: Shown?) {
        val current = view
        if (state == null || !allowed(context)) {
            comments?.let(::remove)
            comments = null
            if (current != null) remove(current)
            view = null
            return
        }
        val bar = current ?: Bar().takeIf { add(it, it.layout) }?.also { view = it } ?: return
        bar.update(state)
        showComments(bar, state.comments)
    }

    private fun showComments(bar: Bar, list: List<Comment>) {
        if (list.isEmpty()) {
            comments?.let(::remove)
            comments = null
            return
        }
        // 出す前に場所を決める。出した直後はまだ付いていないので、場所の変更が届かず、操作ボタンに重なる。
        val shown = comments ?: Comments()
        shown.update(list)
        shown.follow(bar)
        if (comments == null && add(shown, shown.layout)) comments = shown
    }

    private fun add(view: View, layout: WindowManager.LayoutParams): Boolean = try {
        windows.addView(view, layout)
        true
    } catch (e: WindowManager.BadTokenException) {
        // 出す直前に許可を外された。
        Log.w(TAG, "操作部品を出せない", e)
        false
    }

    private fun remove(bar: View) {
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

        override fun onConfigurationChanged(newConfig: Configuration) {
            super.onConfigurationChanged(newConfig)
            comments?.follow(this)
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
            if (event.actionMasked == MotionEvent.ACTION_MOVE && isVisible) {
                layout.x = startX + Math.round(event.rawX - downX)
                layout.y = startY + Math.round(event.rawY - downY)
                if (isAttachedToWindow) windows.updateViewLayout(this, layout)
                comments?.follow(this)
            }
            return true
        }
    }

    /**
     * 新しいコメント。触るのは受けず、下のゲームへそのまま通す。
     * Android 12 からは、濃い窓を通した操作を OS が捨てるので、許される濃さ（0.8）までにする。
     */
    @SuppressLint("ViewConstructor")
    private inner class Comments : LinearLayout(context) {
        val layout = WindowManager.LayoutParams(
            dp(COMMENTS_WIDTH),
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            alpha = PASS_THROUGH_ALPHA
        }
        private var shown: List<Comment> = emptyList()

        init {
            orientation = VERTICAL
            background = GradientDrawable().apply {
                setColor(BACKGROUND)
                cornerRadius = dp(14).toFloat()
            }
            setPadding(dp(10), dp(6), dp(10), dp(8))
        }

        fun update(list: List<Comment>) {
            if (list == shown) return
            shown = list
            removeAllViews()
            addView(line("YouTube のコメント", size = 11f, lines = 1).apply { setTextColor(MUTED) })
            list.forEach { comment ->
                val words = SpannableStringBuilder(comment.author).apply {
                    setSpan(StyleSpan(Typeface.BOLD), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    setSpan(ForegroundColorSpan(if (comment.support) ALERT else NAME), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    append("  ").append(comment.text)
                }
                addView(line(words, size = 14f, lines = 2))
            }
        }

        /** 操作ボタンのすぐ下。下に入りきらなければ、すぐ上。 */
        fun follow(bar: Bar) {
            measure(
                MeasureSpec.makeMeasureSpec(layout.width, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
            )
            // OS は窓を画面の中へ寄せて出すが、値は渡したままになる。横向きのゲームに替わると、実際の場所とずれる。
            val screen = context.resources.displayMetrics
            val barHeight = maxOf(bar.height, dp(48))
            val barY = bar.layout.y.coerceIn(0, maxOf(0, screen.heightPixels - barHeight))
            val below = barY + barHeight + dp(6)
            val above = barY - measuredHeight - dp(6)
            layout.x = bar.layout.x.coerceIn(0, maxOf(0, screen.widthPixels - layout.width))
            layout.y = if (below + measuredHeight > screen.heightPixels && above >= 0) above else below
            if (isAttachedToWindow) windows.updateViewLayout(this, layout)
        }

        private fun line(words: CharSequence, size: Float, lines: Int) = TextView(context).apply {
            text = words
            textSize = size
            setTextColor(TEXT)
            maxLines = lines
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, dp(2), 0, 0)
        }
    }

    companion object {
        private const val TAG = "FloatingControls"
        private const val BACKGROUND = 0xE6101418.toInt()
        private const val TEXT = 0xFFFFFFFF.toInt()
        private const val ALERT = 0xFFFFC36B.toInt()
        private const val NAME = 0xFF8FD3FF.toInt()
        private const val MUTED = 0xFFB9C2C9.toInt()
        private const val COMMENTS_WIDTH = 260
        private const val PASS_THROUGH_ALPHA = 0.8f

        /** ゲームを隠しすぎない件数。 */
        const val MAX_COMMENTS = 4

        fun allowed(context: Context): Boolean = Settings.canDrawOverlays(context)

        fun permissionIntent(context: Context) =
            Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.fromParts("package", context.packageName, null))
    }
}
