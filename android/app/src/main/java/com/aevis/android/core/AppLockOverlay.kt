package com.aevis.android.core

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Typeface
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
import java.io.File
import java.net.URL
import java.util.concurrent.Executors

/**
 * 锁 App 的「接管」悬浮窗（2026-12-30 build289 重做：显示**被锁 App 自己**的图标、名称与 AI 专属台词）。
 *
 * 用 TYPE_ACCESSIBILITY_OVERLAY（无障碍服务自带，不需要额外悬浮窗权限）。
 * 墨靛蓝纯色全屏背景 + 「回到桌面」按钮 + 900ms 防抖；台词来自 `AppLock.Locked.line`
 * （每个 App 单独生成、单独落盘，为空时显示占位并等 `setMessage` 更新）。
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

        val appName = l.name.ifBlank { l.pkg }
        val line = l.line.ifBlank { "先回去，我还没让你打开$appName。" }

        // 纯色全屏背景（墨靛蓝），不再是白卡片
        val scrim = FrameLayout(service).apply {
            setBackgroundColor(Color.parseColor("#1C2231"))
            setOnClickListener { /* 必须点按钮回桌面 */ }
        }
        val col = LinearLayout(service).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding((30 * d).toInt(), 0, (30 * d).toInt(), (40 * d).toInt())
        }

        // 被锁 App 自己的图标：优先系统已安装的 App 图标，失败再试本地头像路径 / 首字占位
        val iconView = ImageView(service).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = 22 * d
                setColor(Color.parseColor("#2F3A56"))
            }
            clipToOutline = true
        }
        val lpIcon = LinearLayout.LayoutParams((96 * d).toInt(), (96 * d).toInt())
        col.addView(iconView, lpIcon)
        loadIcon(service, iconView, l, appName)

        col.addView(TextView(service).apply {
            text = appName
            textSize = 16f
            setTextColor(Color.parseColor("#FFFFFF"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            setPadding(0, (14 * d).toInt(), 0, 0)
        })

        val msg = TextView(service).apply {
            text = line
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
            setTextColor(Color.parseColor("#1C2231"))
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F7F5F0"))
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

    private fun loadIcon(service: AccessibilityService, iv: ImageView, l: AppLock.Locked, name: String) {
        // ① 被锁 App 自己的启动图标（实时从 PackageManager 取，不依赖角色头像）
        val appIcon = runCatching {
            if (l.pkg.isNotBlank()) service.packageManager.getApplicationIcon(l.pkg) else null
        }.getOrNull()
        if (appIcon != null) {
            iv.setImageDrawable(appIcon)
            return
        }
        // ② 兜底路径（旧数据可能存过图标文件）
        val a = l.avatar.trim()
        if (a.isEmpty()) {
            showInitial(iv, name)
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
            main.post {
                if (bmp != null) iv.setImageBitmap(bmp) else showInitial(iv, name)
            }
        }
    }

    /** 连系统图标都取不到时，用被锁 App 名称首字画一个圆角占位。*/
    private fun showInitial(iv: ImageView, name: String) {
        val size = 192
        val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val bg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = 44f
            setColor(Color.parseColor("#2F3A56"))
        }.apply { setBounds(0, 0, size, size) }
        bg.draw(c)
        val ch = name.trim().take(1).ifBlank { "?" }
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = 84f
            typeface = Typeface.DEFAULT_BOLD
            textAlign = Paint.Align.CENTER
        }
        val fm = paint.fontMetrics
        val y = size / 2f - (fm.ascent + fm.descent) / 2f
        c.drawText(ch, size / 2f, y, paint)
        iv.setImageBitmap(bmp)
    }

    fun hide() {
        runCatching { root?.let { wm?.removeView(it) } }
        root = null
        wm = null
        msgView = null
    }

    /**
     * 台词回来之后替换占位文案（主线程更新），并顺便写回该 App 的落盘台词。
     */
    fun setMessage(ctx: Context, pkg: String, text: String) {
        val clean = text.trim().replace(Regex("\\s+"), " ")
        if (clean.isBlank() || pkg.isBlank()) return
        runCatching { AppLock.setLine(ctx, pkg, clean) }
        val v = msgView ?: return
        runCatching { v.post { v.text = clean } }
    }
}
