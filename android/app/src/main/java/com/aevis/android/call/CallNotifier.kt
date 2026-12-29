package com.aevis.android.call

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import androidx.core.app.NotificationCompat
import com.aevis.android.R
import com.aevis.android.core.LiveUpdate
import com.aevis.android.ui.CallActivity

/**
 * 来电 / 通话通知（2026-12-19；2026-12-30 接 LiveUpdate.start/stop）。
 *
 * Android 没有 iOS CallKit：用「高优先级通知 + 全屏 intent」尽量还原系统来电界面
 * （Android 14+ 若用户没给全屏 intent 权限，会退化成横幅通知，点开同样能接听）。
 *
 * 只有**通话进行中**用 Android 16 Live Updates（灵动岛胶囊）：
 *  - Android 16 且系统允许提升通知时 → `LiveUpdate.start/stop`；
 *  - 低版本 / 用户关闭胶囊 → 普通进行中通知（点通知回到通话页）。
 * 音乐不走这里（由主线程单独处理）。
 */
object CallNotifier {

    private const val CH = "aevis_call_incoming"
    const val NOTIF_INCOMING = 0x0ca11
    const val NOTIF_ONGOING = 0x0ca12

    fun ensureChannel(ctx: Context) {
        runCatching {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CH) == null) {
                val ch = NotificationChannel(
                    CH, "AI 来电", NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "AI 打电话给你"
                    enableVibration(true)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                nm.createNotificationChannel(ch)
            }
        }
    }

    /** 来电（全屏 intent）：弹出「XX 来电」界面，可接听/挂断。 */
    fun showIncoming(ctx: Context, pid: String, name: String, avatar: String) {
        ensureChannel(ctx)
        val intent = CallActivity.incomingIntent(ctx, pid, name, avatar)
        val pi = PendingIntent.getActivity(
            ctx, 2001, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val displayName = name.ifBlank { "AI" }
        val n = NotificationCompat.Builder(ctx, CH)
            .setSmallIcon(R.drawable.ic_call_phone)
            .setContentTitle(displayName + " 来电")
            .setContentText("AI 正在给你打电话…")
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setFullScreenIntent(pi, true)
            .setContentIntent(pi)
            .setAutoCancel(true)
            .setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .build()
        runCatching {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIF_INCOMING, n)
        }
    }

    /** 通话进行中（最小化后）：Android 16 胶囊优先，否则普通进行中通知。 */
    fun showOngoing(ctx: Context, name: String) {
        ensureChannel(ctx)
        val displayName = name.ifBlank { "AI" }
        val title = "正在通话 · $displayName"
        if (LiveUpdate.supported(ctx)) {
            val ok = runCatching {
                LiveUpdate.start(ctx, title, "通话中", -1, R.drawable.ic_call_phone)
            }.getOrDefault(false)
            if (ok) {
                runCatching {
                    val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    nm.cancel(NOTIF_ONGOING)
                }
                return
            }
        }
        val intent = CallActivity.callIntent(ctx)
        val pi = PendingIntent.getActivity(
            ctx, 2002, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val n = NotificationCompat.Builder(ctx, CH)
            .setSmallIcon(R.drawable.ic_call_phone)
            .setContentTitle(title)
            .setContentText("点击回到通话")
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setContentIntent(pi)
            .setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .build()
        runCatching {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIF_ONGOING, n)
        }
    }

    fun onCallStarting(ctx: Context, name: String) {
        cancel(ctx, NOTIF_INCOMING)
        showOngoing(ctx, name)
    }

    fun onCallEnded(ctx: Context) {
        cancel(ctx, NOTIF_INCOMING)
        cancel(ctx, NOTIF_ONGOING)
        runCatching { LiveUpdate.stop(ctx) }
    }

    private fun cancel(ctx: Context, id: Int) {
        runCatching {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(id)
        }
    }
}
