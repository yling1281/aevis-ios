package com.aevis.android.call

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.aevis.android.core.LocalPersonaStore
import java.util.Calendar
import java.util.Random
import java.util.TimeZone

/**
 * 不定时打电话（2026-12-19，Android 版）。
 *
 * 服务端 `/v1/push/autocall/self` 存的是账号级配置（给 iOS 发 VoIP 推送用）；
 * Android 没有 APNs，这里在**本机**用 AlarmManager 排期：
 *   · 开关开 → 在 [minMinutes, maxMinutes] 里随机挑下一通；
 *   · 只在 [windowStart, windowEnd)（北京时间）里打；
 *   · 到点弹「XX 来电」全屏通知 → 接听取 CallActivity。
 *
 * 设置保存时同时写本机 + 上报服务端（多端配置一致）。
 */
object AutoCallScheduler {

    private const val P = "aevis_autocall"
    const val ACTION_FIRE = "com.aevis.android.call.AUTOCALL_FIRE"
    const val ACTION_ONESHOT = "com.aevis.android.call.CALL_ONESHOT"
    const val EXTRA_PID = "pid"
    const val EXTRA_NAME = "name"
    const val EXTRA_AVATAR = "avatar"

    data class Config(
        val enabled: Boolean = false,
        val minMinutes: Int = 60,
        val maxMinutes: Int = 240,
        val windowStart: Int = 9,
        val windowEnd: Int = 22,
        val nextAt: Long = 0L
    )

    private fun prefs(ctx: Context) =
        ctx.applicationContext.getSharedPreferences(P, Context.MODE_PRIVATE)

    fun load(ctx: Context): Config {
        val p = prefs(ctx)
        return Config(
            enabled = p.getBoolean("enabled", false),
            minMinutes = p.getInt("min", 60),
            maxMinutes = p.getInt("max", 240),
            windowStart = p.getInt("ws", 9),
            windowEnd = p.getInt("we", 22),
            nextAt = p.getLong("next", 0L)
        )
    }

    fun save(ctx: Context, c: Config) {
        prefs(ctx).edit()
            .putBoolean("enabled", c.enabled)
            .putInt("min", c.minMinutes)
            .putInt("max", c.maxMinutes)
            .putInt("ws", c.windowStart)
            .putInt("we", c.windowEnd)
            .putLong("next", c.nextAt)
            .apply()
    }

    private fun alarmManager(ctx: Context): AlarmManager? =
        runCatching { ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager }.getOrNull()

    private fun fireIntent(ctx: Context): PendingIntent = PendingIntent.getBroadcast(
        ctx, 4101,
        Intent(ctx, AutoCallReceiver::class.java).setAction(ACTION_FIRE),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    fun cancel(ctx: Context) {
        runCatching {
            alarmManager(ctx)?.cancel(fireIntent(ctx))
        }
        prefs(ctx).edit().putLong("next", 0L).apply()
    }

    /** 按配置排下一通（内部用 now + 随机；调用方负责先算好 nextAt）。*/
    fun scheduleNext(ctx: Context, c: Config) {
        val next = if (c.nextAt > System.currentTimeMillis()) c.nextAt else {
            val lo = c.minMinutes.coerceAtLeast(1) * 60_000L
            val hi = c.maxMinutes.coerceAtLeast(c.minMinutes).coerceAtLeast(1) * 60_000L
            System.currentTimeMillis() + lo + (Random().nextDouble() * (hi - lo)).toLong()
        }
        save(ctx, c.copy(nextAt = next))
        scheduleAt(ctx, next)
    }

    fun scheduleAt(ctx: Context, atMillis: Long) {
        val am = alarmManager(ctx) ?: return
        val whenMs = atMillis.coerceAtLeast(System.currentTimeMillis() + 1000)
        // 优先精确闹钟（SCHEDULE_EXACT_ALARM 没给时退回不精确，仍会响只是可能晚几分钟）
        runCatching {
            am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, whenMs, fireIntent(ctx))
        }.onFailure {
            runCatching {
                am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, whenMs, fireIntent(ctx))
            }
        }
    }

    /** App 启动 / 开机后：有本地配置就按本地配置续上排期。 */
    fun resumeIfEnabled(ctx: Context) {
        val c = load(ctx)
        if (c.enabled) scheduleNext(ctx, c)
    }

    /** 立即（延迟 delayMs 后）打一通——「让 AI 打电话给我」。 */
    fun scheduleOneShot(ctx: Context, delayMs: Long, pid: String, name: String, avatar: String) {
        val am = alarmManager(ctx) ?: return
        val pi = PendingIntent.getBroadcast(
            ctx, 4102,
            Intent(ctx, AutoCallReceiver::class.java).setAction(ACTION_ONESHOT)
                .putExtra(EXTRA_PID, pid)
                .putExtra(EXTRA_NAME, name)
                .putExtra(EXTRA_AVATAR, avatar),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val at = System.currentTimeMillis() + delayMs.coerceAtLeast(1000)
        runCatching {
            am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
        }.onFailure {
            runCatching { am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi) }
        }
    }

    /** 当前是否在时间段内（北京时间，含小时+分钟小数）。 */
    fun inWindow(c: Config, now: Long): Boolean {
        val cal = Calendar.getInstance(TimeZone.getTimeZone("Asia/Shanghai"))
        cal.timeInMillis = now
        val h = cal.get(Calendar.HOUR_OF_DAY) + cal.get(Calendar.MINUTE) / 60f
        val ws = c.windowStart.coerceIn(0, 23).toFloat()
        val we = c.windowEnd.coerceIn(0, 24).toFloat()
        return if (ws <= we) h >= ws && h < we else h >= ws || h < we
    }

    /** 下一次进入时间段的时间点（毫秒）：用于「不在时间段」时排到窗口开始。*/
    fun nextWindowStart(c: Config, now: Long): Long {
        val cal = Calendar.getInstance(TimeZone.getTimeZone("Asia/Shanghai"))
        cal.timeInMillis = now
        cal.set(Calendar.HOUR_OF_DAY, c.windowStart.coerceIn(0, 23))
        cal.set(Calendar.MINUTE, 0)
        cal.set(Calendar.SECOND, 0)
        cal.set(Calendar.MILLISECOND, 0)
        if (cal.timeInMillis <= now) cal.add(Calendar.DAY_OF_YEAR, 1)
        return cal.timeInMillis
    }
}

/** AlarmManager 到点回调：弹来电通知并重排下一通。 */
class AutoCallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val ctx = context.applicationContext
        if (intent?.action == AutoCallScheduler.ACTION_ONESHOT) {
            CallNotifier.showIncoming(
                ctx,
                intent.getStringExtra(AutoCallScheduler.EXTRA_PID).orEmpty(),
                intent.getStringExtra(AutoCallScheduler.EXTRA_NAME).orEmpty().ifBlank { "AI" },
                intent.getStringExtra(AutoCallScheduler.EXTRA_AVATAR).orEmpty()
            )
            return
        }
        val c = AutoCallScheduler.load(ctx)
        if (!c.enabled) return
        val now = System.currentTimeMillis()
        if (!AutoCallScheduler.inWindow(c, now)) {
            AutoCallScheduler.scheduleAt(ctx, AutoCallScheduler.nextWindowStart(c, now))
            return
        }
        val persona = runCatching { LocalPersonaStore.all().firstOrNull() }.getOrNull()
        CallNotifier.showIncoming(
            ctx,
            persona?.id.orEmpty(),
            persona?.name?.ifBlank { "AI" } ?: "AI",
            persona?.avatar.orEmpty()
        )
        AutoCallScheduler.scheduleNext(ctx, c.copy(nextAt = 0L))
    }
}

/** 开机后恢复不定时来电排期。 */
class AutoCallBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == Intent.ACTION_BOOT_COMPLETED) {
            AutoCallScheduler.resumeIfEnabled(context.applicationContext)
        }
    }
}
