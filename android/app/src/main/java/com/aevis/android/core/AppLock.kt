package com.aevis.android.core

import android.content.Context
import android.os.PowerManager
import android.provider.Settings
import com.aevis.android.data.Api
import org.json.JSONArray
import org.json.JSONObject

/**
 * 锁 App（2026-12-19；build289 重做）：被锁的应用名单 + 每个 App 专属 AI 接管台词。
 *
 * 与 iOS/竞品同一套意思：选了「要锁的 App」，由某个角色「接管」；
 * 打开被锁 App → 无障碍服务看到前台包名 → 退回桌面 + 弹接管悬浮窗。
 * 名单和每个 App 的台词都存本机 prefs（台词生成一次就固定落盘，可单独重写）。
 */
object AppLock {

    private const val P = "aevis_app_lock"
    private const val K = "apps"

    data class Locked(
        val pkg: String,
        val pid: String = "",
        /** 被锁 App 自己的名称（不是角色名）。*/
        val name: String = "",
        /** 备用图标路径（优先实时读 packageManager 的 App 图标）。*/
        val avatar: String = "",
        /** AI 为该 App 单独写好的一句接管台词。*/
        val line: String = ""
    )

    private fun prefs(ctx: Context) =
        ctx.applicationContext.getSharedPreferences(P, Context.MODE_PRIVATE)

    fun all(ctx: Context): List<Locked> = runCatching {
        val arr = JSONArray(prefs(ctx).getString(K, "[]"))
        (0 until arr.length()).mapNotNull { i ->
            val o = arr.optJSONObject(i) ?: return@mapNotNull null
            Locked(
                o.optString("pkg"), o.optString("pid"),
                o.optString("name"), o.optString("avatar"),
                o.optString("line")
            )
        }
    }.getOrDefault(emptyList())

    fun isLocked(ctx: Context, pkg: String): Locked? =
        all(ctx).firstOrNull { it.pkg == pkg }

    fun lineOf(ctx: Context, pkg: String): String =
        isLocked(ctx, pkg)?.line.orEmpty()

    fun lock(ctx: Context, l: Locked) = save(ctx, all(ctx).filter { it.pkg != l.pkg } + l)

    fun unlock(ctx: Context, pkg: String) = save(ctx, all(ctx).filter { it.pkg != pkg })

    fun unlockAll(ctx: Context) = save(ctx, emptyList())

    /** 只改某个 App 的接管台词，不动其它字段；兼容没有 line 的旧数据。*/
    fun setLine(ctx: Context, pkg: String, line: String) {
        val list = all(ctx)
        val hit = list.firstOrNull { it.pkg == pkg } ?: return
        save(ctx, list.map { if (it.pkg == pkg) it.copy(line = line) else it })
    }

    /**
     * 保证该 App 有一句 AI 单独写好的台词。
     * - 已缓存且 `!force`：直接返回，不重复调用模型、不重复扣墨点。
     * - 否则后台调 `Api.chat(..., allowTools = false)` 现写一句并落盘；失败用兜底文案也落盘。
     * 调用方请放在 IO 线程（Api.chat 是阻塞调用）。
     */
    fun ensureLine(ctx: Context, locked: Locked, force: Boolean = false): String {
        if (locked.line.isNotBlank() && !force) return locked.line
        val appName = locked.name.ifBlank { locked.pkg.ifBlank { "这个 App" } }
        val fallback = "先回去，我还没让你打开$appName。"
        val sys = "你是接管了用户手机的 AI。用户刚想打开「$appName」这个 App，被你拦住了。" +
            "用一句针对「$appName」写的中文台词，带点小得意、半开玩笑地让他先回去；" +
            "不超过 30 字，只写一句，不解释、不加引号、不用 markdown、不列条目。"
        val generated = runCatching {
            Api.chat(
                ModelPrefs.current(),
                listOf(Api.Msg("user", "我又想打开「$appName」了，你不是锁了吗？")),
                sys,
                allowTools = false,
                ctxLimit = 12
            )
        }.getOrNull()
        val clean = generated.orEmpty().lineSequence().firstOrNull { it.isNotBlank() }
            .orEmpty().trim()
            .trim('"', '“', '”', '\'', '「', '」', '*', '`', '#')
            .replace(Regex("\\s+"), " ")
            .take(60)
        val line = clean.ifBlank { fallback }
        if (isLocked(ctx, locked.pkg) == null) {
            lock(ctx, locked.copy(line = line))
        } else {
            setLine(ctx, locked.pkg, line)
        }
        return line
    }

    private fun save(ctx: Context, list: List<Locked>) {
        val arr = JSONArray()
        list.forEach { l ->
            arr.put(
                JSONObject().put("pkg", l.pkg).put("pid", l.pid)
                    .put("name", l.name).put("avatar", l.avatar)
                    .put("line", l.line)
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
