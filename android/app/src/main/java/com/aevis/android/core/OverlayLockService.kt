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
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.TextView
import android.widget.Toast
import kotlin.math.hypot

/**
 * 悬浮球 / 悬浮聊天窗（2026-12-05，1.1.118）。
 *
 * ## 是什么
 * 一个**可拖动的小悬浮球**（球上写「聊」）：
 *   · **点一下** → 展开 [FloatingChatPanel]（屏宽 80% × 屏高 40% 的小聊天窗）
 *   · **长按**   → 锁屏
 * 开着的时候通知栏也常驻一条 —— 用户随时知道「Aevis 现在挂在屏幕上」，不是偷偷摸摸的后台服务。
 *
 * ## 权限
 * - `SYSTEM_ALERT_WINDOW`（悬浮窗）：必须用户在系统里手动允许，`Settings.ACTION_MANAGE_OVERLAY_PERMISSION`。
 * - 锁屏走 [PhoneLocker]：设备管理器 `lockNow()` 优先，无障碍全局动作兜底。
 * - 聊天窗只是普通 View，**不需要无障碍**；接口走现有登录态。
 *
 * ## 关闭
 * 从通知栏点「关闭悬浮球」，或设置页把开关关掉。
 */
class OverlayLockService : Service() {

    private var wm: WindowManager? = null
    private var ball: View? = null
    private var params: WindowManager.LayoutParams? = null
    private val main = Handler(Looper.getMainLooper())

    /** 悬浮聊天窗（2026-12-05 追加）：点球展开，收起后置 null。*/
    private var chatPanel: FloatingChatPanel? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        // 悬浮窗要在「App 没被打开过」的情况下也能用（开机自启 / 进程被回收后重启），
        // 这时 Api / ChatPrefs 可能还没 init 过 —— 补一次，否则读会话会 NPE。
        runCatching { com.aevis.android.data.Api.appCtx }.onFailure {
            runCatching { com.aevis.android.data.Api.init(this) }
            runCatching { ChatPrefs.init(this) }
            runCatching { LocalPersonaStore.init(this) }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        // 前台服务：先挂通知（14+ 必须在 5 秒内 startForeground，否则崩）
        runCatching { startForeground(NOTIF_ID, buildNotification()) }
        showBall()
        return START_STICKY
    }

    private fun showBall() {
        if (!Settings.canDrawOverlays(this)) {
            toast("先去设置里允许「显示在其他应用上层」")
            stopSelf()
            return
        }
        if (ball != null) return
        val w = windowManager() ?: return
        val size = (52 * resources.displayMetrics.density).toInt()

        val tv = TextView(this).apply {
            // 点一下是「聊天」，所以球上写「聊」而不是「锁」
            text = "聊"
            setTextColor(Color.WHITE)
            textSize = 15f
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xE62B2B33.toInt())          // 近黑，白天黑夜都压得住
                setStroke((1.5f * resources.displayMetrics.density).toInt(), 0x66FFFFFF)
            }
            // 悬浮球本身要有「这是 Aevis」的辨识度，不写 logo 图省一次资源打包
            alpha = 0.94f
        }

        val lp = WindowManager.LayoutParams(
            size, size,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = resources.displayMetrics.widthPixels - size - dp(12)
            y = resources.displayMetrics.heightPixels / 2
        }

        attachTouch(tv, lp, size)

        runCatching { w.addView(tv, lp) }.onFailure {
            toast("悬浮球加不上，检查悬浮窗权限")
            stopSelf()
            return
        }
        ball = tv
        params = lp
    }

    /**
     * 拖动 + 点击 + 长按。
     *
     * 三个手势要能共存，所以不用 `setOnLongClickListener`（它会和拖动抢事件），
     * 全部在 `onTouch` 里按位移和时长自己判：
     *   · 位移 > 8dp → 拖动
     *   · 抬手时位移很小 → **点一下：开/关聊天窗**（2026-12-05 追加需求）
     *   · 按住超过 650ms 且没怎么动 → **长按：锁屏**
     *
     * 关掉悬浮球不再靠长按（长按让给锁屏了），改从通知栏「关闭悬浮球」。
     */
    private fun attachTouch(v: View, lp: WindowManager.LayoutParams, size: Int) {
        val slop = dp(8)
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var downAt = 0L
        var dragging = false
        var longFired = false

        val longPress = Runnable {
            longFired = true
            doLock()
        }

        v.setOnTouchListener { _, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY
                    startX = lp.x; startY = lp.y
                    downAt = System.currentTimeMillis()
                    dragging = false
                    longFired = false
                    main.postDelayed(longPress, 650L)
                    true
                }

                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (!dragging && hypot(dx, dy) > slop) {
                        dragging = true
                        main.removeCallbacks(longPress)
                    }
                    if (dragging) {
                        lp.x = startX + dx.toInt()
                        lp.y = startY + dy.toInt()
                        runCatching { windowManager()?.updateViewLayout(v, lp) }
                    }
                    true
                }

                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    main.removeCallbacks(longPress)
                    val moved = hypot(e.rawX - downX, e.rawY - downY)
                    val held = System.currentTimeMillis() - downAt
                    if (!longFired && !dragging && moved < slop && held < 650L) {
                        toggleChat()
                    }
                    // 拖到屏幕外时拉回来（不然用户找不到了）
                    if (dragging) clamp(lp, size)
                    true
                }

                else -> false
            }
        }
    }

    /** 点悬浮球：展开 / 收起聊天窗。*/
    private fun toggleChat() {
        val w = windowManager() ?: return
        val panel = chatPanel ?: FloatingChatPanel(this, w) {
            // 面板自己关掉时把引用清掉，下次点球重新建
            chatPanel = null
        }.also { chatPanel = it }
        if (panel.isShowing) panel.hide() else panel.show()
    }

    private fun clamp(lp: WindowManager.LayoutParams, size: Int) {
        val dm = resources.displayMetrics
        lp.x = lp.x.coerceIn(-size / 2, dm.widthPixels - size / 2)
        lp.y = lp.y.coerceIn(0, dm.heightPixels - size)
        ball?.let { runCatching { windowManager()?.updateViewLayout(it, lp) } }
    }

    private fun doLock() {
        if (PhoneLocker.lock(this)) {
            // 锁屏成功后系统会把 App 压到后台，这里不用做别的
            return
        }
        // 两条通道都不通：告诉用户缺哪一步，别假装锁上了
        if (!PhoneLocker.adminActive(this)) {
            toast("长按悬浮球锁屏需要锁屏权限，正在为你打开授权页")
            PhoneLocker.requestAdmin(this)
        } else {
            toast("锁屏没成功，试试重新打开无障碍服务")
        }
    }

    private fun windowManager(): WindowManager? =
        (getSystemService(Context.WINDOW_SERVICE) as? WindowManager)

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun toast(s: String) {
        runCatching { Toast.makeText(this, s, Toast.LENGTH_SHORT).show() }
    }

    override fun onDestroy() {
        runCatching { chatPanel?.destroy() }
        chatPanel = null
        runCatching { ball?.let { windowManager()?.removeView(it) } }
        ball = null
        runCatching { stopForeground(true) }
        instance = null
        super.onDestroy()
    }

    private fun buildNotification(): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (nm.getNotificationChannel(CH) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(CH, "悬浮锁屏", NotificationManager.IMPORTANCE_LOW)
                        .apply {
                            setShowBadge(false)
                            enableVibration(false)
                        }
                )
            }
        }
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, Class.forName("com.aevis.android.MainActivity"))
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stop = PendingIntent.getService(
            this, 1,
            Intent(this, OverlayLockService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, CH) else @Suppress("DEPRECATION") Notification.Builder(this)
        return b.setContentTitle("悬浮球已开启")
            .setContentText("点一下和 TA 聊天，长按锁屏")
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .addAction(0, "关闭悬浮球", stop)
            .build()
    }

    companion object {
        private const val CH = "aevis_overlay_lock"
        private const val NOTIF_ID = 20261205
        const val ACTION_STOP = "com.aevis.android.overlay.STOP"

        @Volatile
        private var instance: OverlayLockService? = null

        fun running(): Boolean = instance != null

        /** 有没有悬浮窗权限（只读判断，授权动作由设置页负责）。*/
        fun canOverlay(ctx: Context): Boolean = Settings.canDrawOverlays(ctx)

        fun start(ctx: Context) {
            if (!canOverlay(ctx)) return
            runCatching {
                ctx.startForegroundService(Intent(ctx, OverlayLockService::class.java))
            }.onFailure {
                runCatching { ctx.startService(Intent(ctx, OverlayLockService::class.java)) }
            }
        }

        fun stop(ctx: Context) {
            runCatching { ctx.stopService(Intent(ctx, OverlayLockService::class.java)) }
            runCatching { instance?.stopSelf() }
            runCatching {
                (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                    .cancel(NOTIF_ID)
            }
        }

        /** 启动时对一次账：开关开着但服务没跑 → 拉起来；开关关着但服务在跑 → 停掉。*/
        fun sync(ctx: Context) {
            if (ChatPrefs.overlayLock && canOverlay(ctx)) {
                if (!running()) start(ctx)
            } else if (running()) {
                stop(ctx)
            }
        }
    }
}
