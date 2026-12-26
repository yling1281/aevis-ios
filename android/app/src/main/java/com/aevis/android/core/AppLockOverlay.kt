package com.aevis.android.core

import android.accessibilityservice.AccessibilityService
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.aevis.android.call.CallManager
import java.io.File
import java.net.URL
import java.util.concurrent.Executors

/**
 * 锁 App 的「接管」悬浮窗（2026-12-24 重做：纯色全屏 + AI 头像/名字/独立台词 + 回到桌面）。
 *
 * 用 TYPE_ACCESSIBILITY_OVERLAY（无障碍服务自带，不需要额外悬浮窗权限）。
 * 文案：AI 每次现写（AevisAccessibilityService 里调 /v1/ai/chat 后 setMessage）。
 */
object AppLockOverlay {

    @Volatile
    var lastShownAt: Long = 0L

    private var root: FrameLayout? = null
    private var wm: WindowManager? = null
    private var msgView: TextView? = null
    private val main = Handler(Looper.getMainLooper())
    private val pool = Executors.newSingleThreadExecutor()

    fun show(service: AccessibilityService, l: AppLock.Locked) {
        val now = System.currentTimeMillis()
        if (now - lastShownAt < 900L) return
        lastShownAt = now
        hide()
        val d = service.resources.displayMetrics.density
        val win = service.getSystemService(WindowManager::class.java) ?: return

        val aiName = CallManager.personaName.ifBlank { "Aevis" }
        val aiAvatar = CallManager.personaAvatar

        // 纯色全屏背景（墨靛蓝），不再是白卡片
        val scrim = FrameLayout(service).apply {
            setBackgroundColor(Color.parseColor("#1E2D45"))
            setOnClickListener { /* 必须点按钮回桌面 */ }
        }
        val col = LinearLayout(service).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding((30 * d).toInt(), 0, (30 * d).toInt(), (40 * d).toInt())
        }

        // AI 头像：能加载（本地 local:// 或 http）就显示图片，否则显示首字
        val avatarView = ImageView(service).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#5E7E5E"))
            }
            clipToOutline = true
        }
        val lpAvatar = LinearLayout.LayoutParams((96 * d).toInt(), (96 * d).toInt())
        col.addView(avatarView, lpAvatar)
        loadAvatar(service, avatarView, aiAvatar, aiName)

        col.addView(TextView(service).apply {
            text = aiName
            textSize = 16f
            setTextColor(Color.parseColor("#FFFFFF"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            setPadding(0, (14 * d).toInt(), 0, 0)
        })

        val msg = TextView(service).apply {
            text = "先回去，我还没让你打开这个。"
            textSize = 17f
            setTextColor(Color.parseColor("#E6E9F2"))
            gravity = Gravity.CENTER
            setLineSpacing(0f, 1.35f)
            setPadding(0, (22 * d).toInt(), 0, (30 * d).toInt())
        }
        col.addView(msg)
        msgView = msg

        val back = TextView(service).apply {
            text = "回到桌面"
            textSize = 15f
            setTextColor(Color.parseColor("#1E2D45"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F7F6F3"))
                cornerRadius = 14 * d
            }
            setOnClickListener {
                hide()
                runCatching { service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME) }
            }
        }
        col.addView(back, LinearLayout.LayoutParams((200 * d).toInt(), (48 * d).toInt()))

        scrim.addView(
            col,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT
            ).apply { gravity = Gravity.CENTER }
        )

        val lp = WindowManager.LayoutParams().apply {
            type = WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
            flags = WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_FULLSCREEN
            format = PixelFormat.TRANSLUCENT
            gravity = Gravity.CENTER
            width = WindowManager.LayoutParams.MATCH_PARENT
            height = WindowManager.LayoutParams.MATCH_PARENT
        }
        runCatching {
            win.addView(scrim, lp)
            root = scrim
            wm = win
        }
    }

    private fun loadAvatar(service: AccessibilityService, iv: ImageView, avatar: String, name: String) {
        val a = avatar.trim()
        if (a.isEmpty()) {
            iv.background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#5E7E5E"))
            }
            return
        }
        pool.execute {
            val bmp: Bitmap? = runCatching {
                when {
                    a.startsWith("local://") -> {
                        val f = File(service.filesDir, "personas/" + a.removePrefix("local://") + ".jpg")
                        if (f.exists()) BitmapFactory.decodeFile(f.absolutePath) else null
                    }
                    a.startsWith("http") -> {
                        val bytes = URL(a).openStream().use { it.readBytes() }
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                    }
                    a.startsWith("file://") -> BitmapFactory.decodeFile(Uri.parse(a).path)
                    else -> {
                        val f = File(a)
                        if (f.exists()) BitmapFactory.decodeFile(f.absolutePath) else null
                    }
                }
            }.getOrNull()
            if (bmp != null) {
                main.post {
                    iv.background = GradientDrawable().apply { shape = GradientDrawable.OVAL }
                    iv.setImageBitmap(bmp)
                }
            }
        }
    }

    fun hide() {
        runCatching { root?.let { wm?.removeView(it) } }
        root = null
        wm = null
        msgView = null
    }

    /** AI 现写好的台词回来之后替换占位文案（主线程更新）。*/
    fun setMessage(text: String) {
        val v = msgView ?: return
        runCatching { v.post { v.text = text } }
    }
}
