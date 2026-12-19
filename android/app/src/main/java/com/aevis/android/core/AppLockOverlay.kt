package com.aevis.android.core

import android.accessibilityservice.AccessibilityService
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/**
 * 锁 App 的「接管」悬浮窗（2026-12-19）。
 *
 * 打开被锁 App 时无障碍服务先 `performGlobalAction(HOME)` 退回桌面，再在这里弹一张卡：
 * 头像首字 + 「XX 接管了」+「敢背着🐶乱跑？老实待着等🐶过去收拾你。」+「回到桌面」。
 * 用 `TYPE_ACCESSIBILITY_OVERLAY`（无障碍服务自带能力，不需要额外的悬浮窗授权）。
 */
object AppLockOverlay {

    @Volatile
    var lastShownAt: Long = 0L

    private var root: FrameLayout? = null
    private var wm: WindowManager? = null
    private var serviceRef: AccessibilityService? = null
    private var msgView: TextView? = null

    fun show(service: AccessibilityService, l: AppLock.Locked) {
        val now = System.currentTimeMillis()
        if (now - lastShownAt < 900L) return
        lastShownAt = now
        hide()
        val d = service.resources.displayMetrics.density
        val win = service.getSystemService(WindowManager::class.java) ?: return

        val scrim = FrameLayout(service).apply {
            setBackgroundColor(Color.parseColor("#CC0F1420"))
            setOnClickListener { /* 不点空白关闭：必须点按钮回桌面 */ }
        }
        val card = LinearLayout(service).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding((26 * d).toInt(), (26 * d).toInt(), (26 * d).toInt(), (20 * d).toInt())
            background = GradientDrawable().apply {
                setColor(Color.WHITE)
                cornerRadius = 24 * d
            }
        }
        val avatar = TextView(service).apply {
            text = (l.name.ifBlank { "A" }).take(1)
            textSize = 22f
            setTextColor(Color.parseColor("#2F3A56"))
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#EAEDF4"))
            }
        }
        card.addView(avatar, LinearLayout.LayoutParams((64 * d).toInt(), (64 * d).toInt()))

        val name = TextView(service).apply {
            text = l.name.ifBlank { "TA" }
            textSize = 14f
            setTextColor(Color.parseColor("#E8913F"))
            typeface = Typeface.DEFAULT_BOLD
            setPadding(0, (8 * d).toInt(), 0, 0)
        }
        card.addView(name)

        val title = TextView(service).apply {
            text = "${l.name.ifBlank { "TA" }} 接管了"
            textSize = 18f
            setTextColor(Color.parseColor("#1C2231"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            setPadding(0, (10 * d).toInt(), 0, 0)
        }
        card.addView(title)

        val msg = TextView(service).apply {
            // 默认占位；真实的「接管」台词由 AI 每次现写（见 AevisAccessibilityService）
            text = "先回去，我还没让你打开这个。"
            textSize = 13f
            setTextColor(Color.parseColor("#6B7183"))
            gravity = Gravity.CENTER
            setPadding(0, (8 * d).toInt(), 0, (18 * d).toInt())
        }
        card.addView(msg)
        msgView = msg

        val back = TextView(service).apply {
            text = "回到桌面"
            textSize = 15f
            setTextColor(Color.parseColor("#1C2231"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F5F6FA"))
                cornerRadius = 12 * d
            }
            setOnClickListener {
                hide()
                runCatching { service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME) }
            }
        }
        card.addView(back, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, (48 * d).toInt()))

        scrim.addView(
            card,
            FrameLayout.LayoutParams(
                (FrameLayout.LayoutParams.MATCH_PARENT),
                FrameLayout.LayoutParams.WRAP_CONTENT
            ).apply { gravity = Gravity.CENTER }
        )

        val lp = WindowManager.LayoutParams().apply {
            type = WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
            flags = WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
            format = PixelFormat.TRANSLUCENT
            gravity = Gravity.CENTER
            width = WindowManager.LayoutParams.MATCH_PARENT
            height = WindowManager.LayoutParams.MATCH_PARENT
        }
        runCatching {
            win.addView(scrim, lp)
            root = scrim
            wm = win
            serviceRef = service
        }
    }

    fun hide() {
        runCatching { root?.let { wm?.removeView(it) } }
        root = null
        wm = null
        serviceRef = null
        msgView = null
    }

    /** AI 现写好的台词回来之后替换占位文案（主线程更新）。*/
    fun setMessage(text: String) {
        val v = msgView ?: return
        runCatching { v.post { v.text = text } }
    }
}
