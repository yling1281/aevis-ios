package com.aevis.android.core

import android.content.Context
import android.os.PowerManager
import android.provider.Settings
import org.json.JSONArray
import org.json.JSONObject

/**
 * 锁 App（2026-12-19）：被锁的应用名单 + 守护状态检查。
 *
 * 与 iOS/竞品同一套意思：选了「要锁的 App」，由某个角色「接管」；
 * 打开被锁 App → 无障碍服务看到前台包名 → 退回桌面 + 弹接管悬浮窗。
 * 名单存在本机 prefs（不需要联网）。
 */
object AppLock {

    private const val P = "aevis_app_lock"
    private const val K = "apps"

    data class Locked(
        val pkg: String,
        val pid: String = "",
        val name: String = "",
        val avatar: String = ""
    )

    private fun prefs(ctx: Context) =
        ctx.applicationContext.getSharedPreferences(P, Context.MODE_PRIVATE)

    fun all(ctx: Context): List<Locked> = runCatching {
        val arr = JSONArray(prefs(ctx).getString(K, "[]"))
        (0 until arr.length()).mapNotNull { i ->
            val o = arr.optJSONObject(i) ?: return@mapNotNull null
            Locked(
                o.optString("pkg"), o.optString("pid"),
                o.optString("name"), o.optString("avatar")
            )
        }
    }.getOrDefault(emptyList())

    fun isLocked(ctx: Context, pkg: String): Locked? =
        all(ctx).firstOrNull { it.pkg == pkg }

    fun lock(ctx: Context, l: Locked) = save(ctx, all(ctx).filter { it.pkg != l.pkg } + l)

    fun unlock(ctx: Context, pkg: String) = save(ctx, all(ctx).filter { it.pkg != pkg })

    fun unlockAll(ctx: Context) = save(ctx, emptyList())

    private fun save(ctx: Context, list: List<Locked>) {
        val arr = JSONArray()
        list.forEach { l ->
            arr.put(
                JSONObject().put("pkg", l.pkg).put("pid", l.pid)
                    .put("name", l.name).put("avatar", l.avatar)
            )
        }
        prefs(ctx).edit().putString(K, arr.toString()).apply()
    }

    // ---------------- 守护状态 ----------------

    /** 无障碍服务是否已在系统设置里开启（包含本 App 的任意一条服务）。*/
    fun accessibilityOn(ctx: Context): Boolean = runCatching {
        val enabled = Settings.Secure.getString(
            ctx.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        ).orEmpty()
        enabled.split(':').any { it.startsWith(ctx.packageName + "/") }
    }.getOrDefault(false)

    fun batteryIgnored(ctx: Context): Boolean = runCatching {
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        pm.isIgnoringBatteryOptimizations(ctx.packageName)
    }.getOrDefault(false)
}
