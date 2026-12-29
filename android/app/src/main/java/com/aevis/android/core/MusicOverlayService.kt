package com.aevis.android.core

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.IBinder
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import com.aevis.android.MainActivity
import kotlin.math.abs

/**
 * 真实播放控制桥：悬浮窗与通知的播放/暂停按钮调到音乐页的 MediaPlayer，
 * 不自己翻静态状态，避免「按钮点了但声音没变」的假交互。
 */
object MusicTransport {
    @Volatile var toggle: (() -> Unit)? = null
    fun requestToggle() { toggle?.invoke() }
}

/**
 * 音乐悬浮窗（2026-12-30）：可拖动的迷你播放条，播放时悬浮在其它 App 之上。
 *
 * - 只走**普通通知**（`CH = "aevis_music_normal"`），不用 Android 16 Live Updates 灵动岛，
 *   那是通话专属；音乐的通知 logo 没优化完，先做普通通知。
 * - 悬浮窗需要 `SYSTEM_ALERT_WINDOW`，未授权时如实提示并引导去系统设置打开。
 * - 点击播放条回 App 音乐页；右侧按钮可暂停/继续与关闭悬浮窗。
 */
class MusicOverlayService : Service() {

    private var wm: WindowManager? = null
    private var root: View? = null
    private var params: WindowManager.LayoutParams? = null
    private var titleView: TextView? = null
    private var subView: TextView? = null
    private var playBtn: ImageButton? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> { stopSelf(); return START_NOT_STICKY }
            ACTION_TOGGLE -> {
                MusicTransport.requestToggle()
                return START_STICKY
            }
        }
        intent?.getStringExtra(EXTRA_TITLE)?.let { title = it }
        intent?.getStringExtra(EXTRA_ARTIST)?.let { artist = it }
        if (intent?.hasExtra(EXTRA_PLAYING) == true) {
            playing = intent.getBooleanExtra(EXTRA_PLAYING, false)
        }
        runCatching { startForeground(NOTIF_ID, buildNotification()) }
        show()
        return START_STICKY
    }

    override fun onDestroy() {
        runCatching { root?.let { wm?.removeView(it) } }
        root = null
        instance = null
        super.onDestroy()
    }

    private fun show() {
        if (!Settings.canDrawOverlays(this)) {
            Toast.makeText(this, "先去系统设置允许「显示在其他应用上层」", Toast.LENGTH_SHORT).show()
            enabled = false
            stopSelf()
            return
        }
        if (root != null) { render(); return }
        val w = windowManager() ?: return
        val d = resources.displayMetrics.density
        val barW = (248 * d).toInt()
        val barH = (56 * d).toInt()
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding((12 * d).toInt(), (6 * d).toInt(), (6 * d).toInt(), (6 * d).toInt())
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = 18 * d
                setColor(0xF5FFFFFF.toInt())          // 厚实白玻璃
                setStroke((1 * d).toInt(), 0x26C9C4D6)
            }
            elevation = 8 * d
        }
        val info = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
            setPadding((4 * d).toInt(), 0, (6 * d).toInt(), 0)
        }
        val t = TextView(this).apply {
            text = title.ifBlank { "Aevis 音乐" }
            textSize = 13f
            setTextColor(0xFF1C2231.toInt())
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
        }
        val s = TextView(this).apply {
            text = artist.ifBlank { "正在播放" }
            textSize = 10.5f
            setTextColor(0xFF6B7183.toInt())
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
        }
        info.addView(t)
        info.addView(s)
        container.addView(info)

        val pb = ImageButton(this).apply {
            setImageResource(if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
            background = null
            setColorFilter(0xFF2F3A56.toInt())
            scaleType = android.widget.ImageView.ScaleType.CENTER_INSIDE
            layoutParams = LinearLayout.LayoutParams((36 * d).toInt(), (36 * d).toInt())
            contentDescription = "播放或暂停"
            setOnClickListener { MusicTransport.requestToggle() }
        }
        container.addView(pb)

        val close = ImageButton(this).apply {
            setImageResource(android.R.drawable.ic_menu_close_clear_cancel)
            background = null
            setColorFilter(0xFF6B7183.toInt())
            scaleType = android.widget.ImageView.ScaleType.CENTER_INSIDE
            layoutParams = LinearLayout.LayoutParams((32 * d).toInt(), (32 * d).toInt())
            contentDescription = "关闭悬浮窗"
            setOnClickListener { enabled = false; stopSelf() }
        }
        container.addView(close)

        titleView = t; subView = s; playBtn = pb
        val lp = WindowManager.LayoutParams(
            barW, barH,
            if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else WindowManager.LayoutParams.TYPE_PHONE,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = (16 * d).toInt()
            y = (96 * d).toInt()
        }
        var downX = 0f; var downY = 0f; var startX = 0; var startY = 0
        var moved = false
        container.setOnTouchListener { v, ev ->
            when (ev.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = ev.x; downY = ev.y
                    startX = lp.x; startY = lp.y
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = ev.x - downX; val dy = ev.y - downY
                    if (abs(dx) > 6 * d || abs(dy) > 6 * d) moved = true
                    if (moved) {
                        lp.x = startX + dx.toInt()
                        lp.y = startY + dy.toInt()
                        runCatching { w.updateViewLayout(v, lp) }
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!moved) {
                        // 点播放条本体 → 回 App 音乐页
                        val i = Intent(this, MainActivity::class.java).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                            putExtra("open_music_full", true)
                        }
                        runCatching { startActivity(i) }
                    }
                    false
                }
                else -> false
            }
        }
        w.addView(container, lp)
        wm = w; root = container; params = lp
        render()
    }

    private fun render() {
        titleView?.text = title.ifBlank { "Aevis 音乐" }
        subView?.text = listOf(artist.ifBlank { "正在播放" }, if (playing) "播放中" else "已暂停")
            .filter { it.isNotBlank() }.joinToString(" · ")
        playBtn?.setImageResource(if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
    }

    private fun buildNotification(): Notification {
        ensureChannel()
        val open = PendingIntent.getActivity(
            this, 1,
            Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra("open_music_full", true)
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val toggle = PendingIntent.getService(
            this, 3, Intent(this, MusicOverlayService::class.java).setAction(ACTION_TOGGLE),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stop = PendingIntent.getService(
            this, 2, Intent(this, MusicOverlayService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val b = Notification.Builder(this, CH)
            .setSmallIcon(if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
            .setContentTitle(listOf(title, artist).filter { it.isNotBlank() }.joinToString(" - ").ifBlank { "Aevis 音乐" })
            .setContentText(if (playing) "播放中 · 点击回到音乐页" else "已暂停 · 点击继续")
            .setContentIntent(open)
            .setOngoing(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .addAction(
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (playing) "暂停" else "播放", toggle
            )
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "关闭", stop)
        return b.build()
    }

    private fun notifyState() {
        runCatching {
            val nm = getSystemService(NotificationManager::class.java) ?: return
            nm.notify(NOTIF_ID, buildNotification())
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CH) != null) return
        nm.createNotificationChannel(NotificationChannel(
            CH, "音乐悬浮窗", NotificationManager.IMPORTANCE_LOW
        ).apply { setShowBadge(false); enableVibration(false); setSound(null, null) })
    }

    private fun windowManager(): WindowManager? = getSystemService(WindowManager::class.java)

    companion object {
        private const val CH = "aevis_music_normal"
        private const val NOTIF_ID = 0xAE71C
        const val ACTION_STOP = "com.aevis.android.music_overlay.STOP"
        const val ACTION_TOGGLE = "com.aevis.android.music_overlay.TOGGLE"
        const val EXTRA_TITLE = "title"
        const val EXTRA_ARTIST = "artist"
        const val EXTRA_PLAYING = "playing"

        var instance: MusicOverlayService? = null
        @Volatile var enabled: Boolean = false
        @Volatile var title: String = ""
        @Volatile var artist: String = ""
        @Volatile var playing: Boolean = false

        fun canDraw(ctx: Context): Boolean = Settings.canDrawOverlays(ctx)

        fun start(ctx: Context, t: String = title, a: String = artist, isPlaying: Boolean = playing): Boolean {
            if (!canDraw(ctx)) return false
            title = t; artist = a; playing = isPlaying; enabled = true
            // 常驻真播控：即便音乐页不在组合树里，悬浮窗/通知按钮也能操作 MediaPlayer
            MusicTransport.toggle = { MusicEngine.toggle(ctx) }
            val i = Intent(ctx, MusicOverlayService::class.java).apply {
                putExtra(EXTRA_TITLE, t)
                putExtra(EXTRA_ARTIST, a)
                putExtra(EXTRA_PLAYING, isPlaying)
            }
            runCatching {
                if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i)
                else ctx.startService(i)
            }
            return true
        }

        fun update(ctx: Context, t: String, a: String, isPlaying: Boolean) {
            title = t; artist = a; playing = isPlaying
            if (!enabled || instance == null) return
            val i = Intent(ctx, MusicOverlayService::class.java).apply {
                putExtra(EXTRA_TITLE, t)
                putExtra(EXTRA_ARTIST, a)
                putExtra(EXTRA_PLAYING, isPlaying)
            }
            runCatching { ctx.startService(i) }
        }

        fun stop(ctx: Context) {
            enabled = false
            runCatching { ctx.stopService(Intent(ctx, MusicOverlayService::class.java)) }
        }
    }
}
