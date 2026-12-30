package com.aevis.android.core

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.aevis.android.MainActivity
import com.aevis.android.R

/**
 * 聊天回复的系统通知（2026-12-31，build 294 / 2.0.10）。
 *
 * 用户原话：「iOS 如果回复消息是在前端的话，也要调用系统通知，安卓也要。」
 *
 * 以前安卓端的普通聊天回复**完全不碰系统通知**：
 *   · 在别的页面/后台 → 只有 App 内横幅 `MessageBanner`（退到后台就看不见）；
 *   · 正停在这个会话页 → 什么都不响。
 * 现在无论前台后台，每条回复整段落库后都发一条系统通知（同一会话复用一个通知 id，
 * 新回复覆盖旧回复，不会刷屏堆一列）；点击通知经 `MainActivity` → `PendingNav` 打开对应会话。
 *
 * 和 `ProactiveService` 的关系：
 *   · 主动消息的通知用 `pid.hashCode()` 和频道 `aevis_proactive`；
 *   · 这里用频道 `aevis_reply` + id `REPLY_ID_BASE + pid.hashCode()`，两份通知互不覆盖；
 *   · 本类不自己建前台服务、不申请权限 —— 没有通知权限时 `notify` 静默失败（系统行为），
 *     权限状态由「连接器 → 通知」等地方如实显示并引导去开。
 */
object ReplyNotifier {
    const val CH_REPLY = "aevis_reply"
    /** 通知 id 偏移：和 `ProactiveService` 的 `pid.hashCode()` 错开，避免互相覆盖。*/
    private const val REPLY_ID_BASE = 0x4A000000

    /** 通知里带的任务：Android 12+ 用 Trampoline 兜底，保证点通知能经过 MainActivity。*/
    const val ACTION_OPEN_CHAT = "com.aevis.android.action.OPEN_CHAT"
    /** 从通知点进来要打开的角色 id（与 ProactiveService.EXTRA_PID 同义，但只给本类用）。*/
    const val EXTRA_PID = "reply_pid"

    private fun ensureChannel(ctx: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (nm.getNotificationChannel(CH_REPLY) != null) return
            val ch = NotificationChannel(
                CH_REPLY,
                "聊天回复",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "AI 回复到达时提醒（前台、后台都会通知）"
                enableLights(false)
                setShowBadge(true)
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                // 提示音走系统的默认通知音；用户关掉 App 里的「系统通知」或在系统里关频道即静音。
            }
            nm.createNotificationChannel(ch)
        }
    }

    /** 通知权限是否已开（API 33+ 还要看 POST_NOTIFICATIONS；更早看总开关）。*/
    fun enabled(ctx: Context): Boolean {
        if (Build.VERSION.SDK_INT >= 33) {
            val granted = ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
            if (!granted) return false
        }
        return runCatching { NotificationManagerCompat.from(ctx).areNotificationsEnabled() }.getOrDefault(false)
    }

    /**
     * AI 回复整条落库后调用（整条只调一次，不要每个气泡都调）。
     * @param pid 角色 id，用来复用同一会话的通知和点击后跳回该会话
     * @param name 通知标题（角色名）
     * @param text 回复正文（已去掉状态标记；过长由 BigTextStyle 展开）
     */
    fun notifyReply(ctx: Context, pid: String, name: String, text: String) {
        if (!enabled(ctx)) return
        ensureChannel(ctx)
        val nm = NotificationManagerCompat.from(ctx)
        val appCtx = ctx.applicationContext

        // 点击后：MainActivity（singleTask，onNewIntent 会重走 handleIntent）读取 extra → PendingNav → Shell 进会话。
        val open = Intent(appCtx, MainActivity::class.java).apply {
            action = ACTION_OPEN_CHAT
            putExtra(ProactiveService.EXTRA_PID, pid)
            putExtra(EXTRA_PID, pid)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val pi = PendingIntent.getActivity(
            appCtx,
            REPLY_ID_BASE + pid.hashCode(),
            open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val title = name.ifBlank { "Aevis" }
        val n = NotificationCompat.Builder(appCtx, CH_REPLY)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setAutoCancel(true)
            .setOnlyAlertOnce(false)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setColor(0xFF7C6BEA.toInt())
            .setContentIntent(pi)
            .build()
        runCatching { nm.notify(REPLY_ID_BASE + pid.hashCode(), n) }
    }

    /** 用户进入该会话后，把这条回复通知从通知栏摘掉（不撤回同角色更早的主动消息）。*/
    fun clear(ctx: Context, pid: String) {
        runCatching {
            NotificationManagerCompat.from(ctx).cancel(REPLY_ID_BASE + pid.hashCode())
        }
    }
}
