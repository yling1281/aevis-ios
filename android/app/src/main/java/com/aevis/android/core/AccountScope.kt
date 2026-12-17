package com.aevis.android.core

import android.content.Context
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.webkit.CookieManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.security.MessageDigest
import java.util.Locale

/**
 * 本机数据按登录账号隔离（2026-12-13）。
 *
 * 用户报障：「你没有按照账号隔离，聊天记录那些都没有隔离，还有网易云登录态那些都没有隔离。」
 *
 * 根因：这些东西以前全放在**设备级**的位置 ——
 *   · 聊天记录 `SharedPreferences("aevis")` 的 `conv_<pid>` / `conv_at_<pid>` / `conv_deleted`
 *   · 人设 `SharedPreferences("aevis_local_personas")` 的 `items`
 *   · 群聊 `SharedPreferences("aevis_groups")` 的 `items`
 *   · 日记 `SharedPreferences("aevis_diary")` 的 `rows`、角色状态 `aevis_status` 的 `status_<pid>`
 *   · 网易云登录态 `SharedPreferences("aevis_netease")` 的 `cookie` / `uid` / `name`
 *   · 我的头像昵称 `aevis` 里的 `me_name` / `me_avatar` / `me_mem`
 *
 * 现在统一按 [key] 分：
 *   · 文件 → `filesDir/u-<key>/<name>`
 *   · SharedPreferences 键 → `<base>#<key>`
 *
 * **故意不分（设备级）**：字体 `filesDir/fonts`、背景图 `filesDir/bg`、模型 logo 缓存、
 * 云端配置硬缓存 `aevis_hotcfg*` / `aevis_bootstrap`、表情包与广场公共目录。
 * 换账号不该让字体和线路配置变来变去。
 *
 * 与 iOS `Core/AccountScope.swift` 同一套口径（key 算法、目录名、迁移保险都对齐）。
 */
object AccountScope {

    private const val TAG = "AevisScope"

    /** 未登录时用的标识。*/
    const val ANON = "anon"

    /** 被隔离的文件名（都在账号目录里）。*/
    const val CONVS_FILE = "convs.json"
    const val PERSONAS_FILE = "personas.json"

    // ---- SharedPreferences 文件名（跟各 Store 里的常量保持一致）----
    private const val PREFS_AEVIS = "aevis"
    private const val PREFS_PERSONA = "aevis_local_personas"
    private const val PREFS_GROUP = "aevis_groups"
    private const val PREFS_DIARY = "aevis_diary"
    private const val PREFS_STATUS = "aevis_status"
    private const val PREFS_NETEASE = "aevis_netease"

    private const val K_TOKEN = "token"
    private const val K_EMAIL = "email"
    private const val K_UID = "uid"

    /** 老数据到底属于哪个账号（升级前登录的那个）—— 冷启动时由 [rememberLegacyOwner] 记下。*/
    private const val OWNER_KEY = "aevis_scope_legacy_owner"

    /** 迁移标记（按账号）：`aevis_scope_migrated#<key>`。*/
    private const val MIGRATED = "aevis_scope_migrated"

    /**
     * 账号变化信号（跟 [CloudSync.epoch] 一个用法）。
     *
     * 聊天列表 / 人设列表 / 群 / 日记 / 音乐页把它当 `LaunchedEffect` / `remember` 的 key，
     * 账号一变就**重新从本机读**（不是清空）—— 读到的自然是新账号那一份。
     */
    var epoch by mutableIntStateOf(0)
        private set

    private val main by lazy { Handler(Looper.getMainLooper()) }
    private val dirCache = HashMap<String, File>()
    private val lock = Any()

    /** 内存里的「已经处理过」标记（迁过 / 判定跳过都是结论），省得每读一行聊天都 stat 一遍。*/
    @Volatile
    private var handledFor: String = ""

    @Volatile
    private var cachedSig: String = "\u0000"
    @Volatile
    private var cachedKey: String = ANON

    // ---------------------------------------------------------------- 标识

    /** 当前账号的稳定短标识；未登录 = [ANON]。*/
    fun key(ctx: Context): String {
        val sp = prefs(ctx, PREFS_AEVIS)
        val token = sp.getString(K_TOKEN, "").orEmpty()
        val who = sp.getString(K_EMAIL, "").orEmpty()
            .ifBlank { sp.getString(K_UID, "").orEmpty() }
        val sig = token + "|" + who
        if (sig == cachedSig) return cachedKey
        val k = if (token.isBlank()) ANON else shortKey(who)
        cachedSig = sig
        cachedKey = k
        return k
    }

    /**
     * email（或 uid）→ 短标识：小写去空白后 SHA-1 的前 16 位十六进制；空 = [ANON]。
     *
     * 纯函数 —— 迁移时要对「别的账号」也算一次，不能读当前登录态。
     */
    fun shortKey(who: String): String {
        val x = who.trim().lowercase(Locale.ROOT)
        if (x.isEmpty()) return ANON
        val hex = runCatching {
            MessageDigest.getInstance("SHA-1").digest(x.toByteArray(Charsets.UTF_8))
                .joinToString("") { b -> "%02x".format(b) }
        }.getOrNull().orEmpty()
        return if (hex.length >= 16) hex.take(16) else ANON
    }

    // ---------------------------------------------------------------- 目录 / 文件

    /** 当前账号的数据目录 `filesDir/u-<key>/`（不存在就建）。*/
    fun dir(ctx: Context): File {
        val k = key(ctx)
        synchronized(dirCache) { dirCache[k]?.let { return it } }
        val base = ctx.applicationContext.filesDir
        val d = File(base, "u-" + k)
        if (!d.exists()) runCatching { d.mkdirs() }
        synchronized(dirCache) { dirCache[k] = d }
        return d
    }

    /** 当前账号目录下的一个文件：`filesDir/u-<key>/<name>`。*/
    fun file(ctx: Context, name: String): File =
        File(dir(ctx), name).also { runCatching { it.parentFile?.mkdirs() } }

    /** SharedPreferences 用的键：`<base>#<key>`。*/
    fun pkey(ctx: Context, base: String): String = base + "#" + key(ctx)

    // ---------------------------------------------------------------- 启动 / 迁移

    /** 冷启动时由 `MainActivity.onCreate` 调一次（必须在任何读盘之前）。*/
    fun onAppStart(ctx: Context) {
        runCatching { rememberLegacyOwner(ctx) }
        runCatching { migrateIfNeeded(ctx) }
    }

    /**
     * 记下「升级前那个账号」的 email。
     *
     * 只在还没记过的时候写 —— 整台设备只会记住第一个装上新版本的账号，
     * 那正是老全局数据的真正主人。
     */
    fun rememberLegacyOwner(ctx: Context) {
        val sp = prefs(ctx, PREFS_AEVIS)
        if (sp.contains(OWNER_KEY)) return
        if (sp.getString(K_TOKEN, "").orEmpty().isBlank()) return
        val who = sp.getString(K_EMAIL, "").orEmpty().trim().lowercase(Locale.ROOT)
        if (who.isEmpty()) return
        sp.edit().putString(OWNER_KEY, who).apply()
    }

    /**
     * 老数据搬家：**复制**（不是移动）到当前账号名下的键 / 目录，老数据原样留着当兜底。
     *
     * 三条保险（跟 iOS 一致）：
     * 1. 未登录不迁（否则会搬进 `u-anon`，一登录就「记录没了」）；
     * 2. 只迁给老数据真正的主人（[OWNER_KEY] 对得上），别的账号登录一律跳过；
     * 3. 迁过就打标记 —— 否则用户删掉聊天后，下次启动又从老数据「复活」一遍。
     */
    fun migrateIfNeeded(ctx: Context) {
        val k = key(ctx)
        if (k == ANON || k == handledFor) return
        synchronized(lock) {
            if (k == handledFor) return
            val sp = prefs(ctx, PREFS_AEVIS)
            val flag = "$MIGRATED#$k"
            if (sp.getBoolean(flag, false)) {
                handledFor = k
                return
            }
            if (!hasLegacyData(ctx)) {
                sp.edit().putBoolean(flag, true).apply()
                handledFor = k
                return
            }
            val owner = sp.getString(OWNER_KEY, "").orEmpty()
            if (owner.isNotEmpty() && shortKey(owner) != k) {
                Log.i(TAG, "老数据属于别的账号（${shortKey(owner)}），跳过迁移 $k")
                handledFor = k
                return
            }

            copyLegacyFiles(ctx, k)
            copyPrefix(sp, "conv", k)                                // conv_ / conv_at_ / conv_deleted
            copyKey(ctx, PREFS_PERSONA, "items", k)
            copyKey(ctx, PREFS_GROUP, "items", k)
            copyKey(ctx, PREFS_DIARY, "rows", k)
            copyPrefix(prefs(ctx, PREFS_STATUS), "status_", k)
            copyKey(ctx, PREFS_NETEASE, "cookie", k)
            copyKey(ctx, PREFS_NETEASE, "uid", k)
            copyKey(ctx, PREFS_NETEASE, "name", k)

            sp.edit().putBoolean(flag, true).apply()
            // 升级时是「未登录」状态、老数据主人没记上：谁先登录就把主人补成谁。
            // 不补的话，B 迁完 A 再登录还会再迁一次 —— 等于把同一份老记录发给两个人。
            if (sp.getString(OWNER_KEY, "").orEmpty().isEmpty()) {
                val who = sp.getString(K_EMAIL, "").orEmpty().trim().lowercase(Locale.ROOT)
                if (who.isNotEmpty()) sp.edit().putString(OWNER_KEY, who).apply()
            }
            handledFor = k
            Log.i(TAG, "已把老数据复制到账号 $k")
        }
    }

    /** 盘上还有没有「没带账号后缀」的老数据。*/
    private fun hasLegacyData(ctx: Context): Boolean {
        val sp = prefs(ctx, PREFS_AEVIS)
        if (sp.all.keys.any { it.startsWith("conv") && !it.contains('#') }) return true
        if (prefs(ctx, PREFS_PERSONA).contains("items")) return true
        if (prefs(ctx, PREFS_GROUP).contains("items")) return true
        if (prefs(ctx, PREFS_DIARY).contains("rows")) return true
        if (prefs(ctx, PREFS_NETEASE).contains("cookie")) return true
        val base = ctx.applicationContext.filesDir
        return listOf(CONVS_FILE, PERSONAS_FILE).any { File(base, it).exists() }
    }

    /** 老版本把聊天 / 人设落成 filesDir 根下的 json 的机型（安卓其实走 prefs，这里兜个底）。*/
    private fun copyLegacyFiles(ctx: Context, k: String) {
        val base = ctx.applicationContext.filesDir
        val target = dir(ctx)
        listOf(CONVS_FILE, PERSONAS_FILE).forEach { name ->
            val from = File(base, name)
            val to = File(target, name)
            if (!from.exists() || to.exists()) return@forEach
            runCatching { from.copyTo(to, overwrite = false) }
                .onSuccess { Log.i(TAG, "迁移文件 $name → u-$k") }
                .onFailure { Log.i(TAG, "迁移文件 $name 失败：${it.message}") }
        }
    }

    private fun copyPrefix(sp: SharedPreferences, prefix: String, k: String) {
        val ed = sp.edit()
        var n = 0
        sp.all.forEach { (key, v) ->
            if (!key.startsWith(prefix) || key.contains('#')) return@forEach
            val target = "$key#$k"
            if (sp.contains(target)) return@forEach
            putAny(ed, target, v)
            n++
        }
        if (n > 0) ed.apply()
    }

    private fun copyKey(ctx: Context, file: String, key: String, k: String) {
        val sp = prefs(ctx, file)
        if (!sp.contains(key)) return
        val target = "$key#$k"
        if (sp.contains(target)) return
        val ed = sp.edit()
        putAny(ed, target, sp.all[key])
        ed.apply()
    }

    private fun putAny(ed: SharedPreferences.Editor, key: String, v: Any?) {
        when (v) {
            null -> {}
            is String -> ed.putString(key, v)
            is Long -> ed.putLong(key, v)
            is Int -> ed.putInt(key, v)
            is Boolean -> ed.putBoolean(key, v)
            is Float -> ed.putFloat(key, v)
            is Set<*> -> ed.putStringSet(key, v.filterIsInstance<String>().toSet())
            else -> ed.putString(key, v.toString())
        }
    }

    private fun prefs(ctx: Context, file: String): SharedPreferences =
        ctx.applicationContext.getSharedPreferences(file, Context.MODE_PRIVATE)

    // ---------------------------------------------------------------- 换账号广播

    /** 账号变化时调一次（登录换账号 / 退出登录）：先补迁移，再清 cookie，再让各页重读。*/
    fun notifyChanged(ctx: Context, purgeNeteaseCookies: Boolean = true) {
        runCatching { migrateIfNeeded(ctx) }
        if (purgeNeteaseCookies) purgeWebCookies()
        bump()
    }

    /**
     * 清掉 WebView 的 cookie 罐（**必须主线程**）。
     *
     * 为什么要清：`CookieManager` 是**设备级**的，不清的话 B 打开网易云网页登录页
     * 会直接带出 A 的 `MUSIC_U`（等于把 A 的号送给 B）。同一账号重登（token 刷新）不清，
     * 否则用户每次都要重扫码 —— 调用方用 `purgeNeteaseCookies` 控制。
     */
    fun purgeWebCookies() {
        val job = Runnable {
            runCatching {
                CookieManager.getInstance().apply {
                    removeAllCookies(null)
                    flush()
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) job.run() else main.post(job)
    }

    /** 通知各页面重读本机数据（账号已切完时调）。*/
    fun bump() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            epoch++
        } else {
            runCatching { main.post { epoch++ } }
        }
    }
}
