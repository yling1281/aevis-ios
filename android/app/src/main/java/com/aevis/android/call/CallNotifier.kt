package com.aevis.android.call

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.graphics.drawable.Icon
import android.os.Build
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.aevis.android.R
import com.aevis.android.ui.CallActivity

/**
 * 来电 / 通话通知（2026-12-19）。
 *
 * Android 没有 iOS CallKit：用「高优先级通知 + 全屏 intent」尽量还原系统来电界面
 * （Android 14+ 若用户没给全屏 intent 权限，会退化成横幅通知，点开同样能接听）。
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

    /** 通话进行中（最小化后）：点通知回到通话页。 */
    fun showOngoing(ctx: Context, name: String) {
        ensureChannel(ctx)
        val intent = CallActivity.callIntent(ctx)
        val pi = PendingIntent.getActivity(
            ctx, 2002, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val title = "正在通话 · " + name.ifBlank { "AI" }
        val n = if (Build.VERSION.SDK_INT >= 36) {
            // Android 16 Live Updates（类灵动岛胶囊）：ProgressStyle + 提升为 ongoing
            runCatching {
                val ps = Notification.ProgressStyle()
                    .setProgressSegments(listOf(
                        Notification.ProgressStyle.Segment(100)
                    ))
                    .setProgress(100)
                    .setStyledByProgress(false)
                    .setProgressTrackerIcon(Icon.createWithResource(ctx, R.drawable.ic_call_phone))
                Notification.Builder(ctx, CH)
                    .setSmallIcon(R.drawable.ic_call_phone)
                    .setContentTitle(title)
                    .setContentText("点击回到通话")
                    .setStyle(ps)
                    .setCategory(Notification.CATEGORY_CALL)
                    .setContentIntent(pi)
                    .setOngoing(true)
                    .build()
            }.getOrElse {
                NotificationCompat.Builder(ctx, CH)
                    .setSmallIcon(R.drawable.ic_call_phone)
                    .setContentTitle(title)
                    .setContentText("点击回到通话")
                    .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                    .setCategory(NotificationCompat.CATEGORY_CALL)
                    .setContentIntent(pi)
                    .setOngoing(true)
                    .build()
            }
        } else {
            NotificationCompat.Builder(ctx, CH)
                .setSmallIcon(R.drawable.ic_call_phone)
                .setContentTitle(title)
                .setContentText("点击回到通话")
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                .setCategory(NotificationCompat.CATEGORY_CALL)
                .setContentIntent(pi)
                .setOngoing(true)
                .build()
        }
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
    }

    private fun cancel(ctx: Context, id: Int) {
        runCatching {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(id)
        }
    }
}
