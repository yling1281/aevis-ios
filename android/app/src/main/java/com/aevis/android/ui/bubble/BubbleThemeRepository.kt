package com.aevis.android.ui.bubble

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.aevis.android.data.Api
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

/**
 * 气泡/动效主题的取数与保存（2026-12-15 新增；2026-12-19 对齐线上协议）。
 *
 * 取值顺序：内存缓存 → 网络（Api.themeBubbleGet，带登录 Bearer）→ SharedPreferences
 * 上次成功 → [BubbleTheme.Default]。缓存文件为 `aevis_theme_remote`，不碰老的 `aevis_theme`。
 *
 * 2026-12-19 修正：
 *  - 接口参数名是 `characterId`（之前写了 `character_id`，服务端读不到 → 永远拿不到角色级覆盖）；
 *  - 请求要带登录 token（之前没带 → 服务端永远返回 default，用户存的主题读不回来）；
 *  - 缓存按角色分开存（之前只存一份，切角色串用）。
 *
 * 写接口：PUT /v1/theme/bubble（深合并 patch）、POST /v1/theme/bubble/reset。
 * 保存成功返回服务端合并后的完整主题，并同步内存/本地缓存。
 */
object BubbleThemeRepository {

    private const val SP = "aevis_theme_remote"
    private const val KEY = "bubble_theme_json"

    private val memory = ConcurrentHashMap<String, BubbleTheme>()
    private val main = Handler(Looper.getMainLooper())

    private fun keyOf(characterId: String): String =
        if (characterId.isBlank()) KEY else KEY + "_" + characterId

    /** 进程内已取到的值（同步，可主线程调用）。 */
    fun cached(characterId: String = ""): BubbleTheme =
        memory[characterId] ?: BubbleTheme.Default

    /** 读上次成功值（同步、无网络，冷启动断网时用）。 */
    fun loadCache(ctx: Context, characterId: String = ""): BubbleTheme? {
        memory[characterId]?.let { return it }
        val raw = runCatching {
            ctx.applicationContext.getSharedPreferences(SP, Context.MODE_PRIVATE)
                .getString(keyOf(characterId), null)
        }.getOrNull()
        val parsed = BubbleTheme.fromJson(raw)
        if (parsed != null) memory[characterId] = parsed
        return parsed
    }

    private fun remember(ctx: Context, characterId: String, theme: BubbleTheme, raw: String?) {
        memory[characterId] = theme
        runCatching {
            ctx.applicationContext.getSharedPreferences(SP, Context.MODE_PRIVATE).edit()
                .putString(keyOf(characterId), raw ?: toJson(theme))
                .apply()
        }
    }

    /** 阻塞式拉取：必须在后台线程调用（不要放主线程）。 */
    fun loadBlocking(ctx: Context, characterId: String = ""): BubbleTheme {
        memory[characterId]?.let { return it }
        val data = Api.themeBubbleGet(characterId)
        if (data != null) {
            val parsed = BubbleTheme.fromJson(data.toString())
            if (parsed != null) {
                remember(ctx, characterId, parsed, data.toString())
                return parsed
            }
        }
        return loadCache(ctx, characterId) ?: BubbleTheme.Default
    }

    /** 异步拉取：回调固定回主线程。失败也会回调（给的是缓存或默认值）。 */
    fun loadAsync(
        ctx: Context,
        characterId: String = "",
        onReady: (BubbleTheme) -> Unit
    ) {
        memory[characterId]?.let { onReady(it); return }
        val app = ctx.applicationContext
        Thread {
            val t = runCatching { loadBlocking(app, characterId) }
                .getOrElse { BubbleTheme.Default }
            main.post { onReady(t) }
        }.start()
    }

    /**
     * 保存主题（深合并 patch 到服务端）。成功返回合并后的完整主题；失败返回 null。
     * 必须在后台线程调用。
     */
    fun save(ctx: Context, patch: JSONObject, characterId: String = ""): BubbleTheme? {
        val data = Api.themeBubblePut(patch, characterId) ?: return null
        val parsed = BubbleTheme.fromJson(data.toString()) ?: return null
        remember(ctx, characterId, parsed, data.toString())
        return parsed
    }

    /** 重置为默认主题。成功返回默认主题；失败返回 null。必须在后台线程调用。 */
    fun reset(ctx: Context, characterId: String = ""): BubbleTheme? {
        val data = Api.themeBubbleReset(characterId) ?: return null
        val parsed = BubbleTheme.fromJson(data.toString()) ?: return null
        remember(ctx, characterId, parsed, data.toString())
        return parsed
    }

    /** 服务端返回的 data 是裸五段 JSON（没有外层的 code/data），直接序列化回去即可。 */
    private fun toJson(theme: BubbleTheme): String = JSONObject().apply {
        // 只在没有原始 JSON 时兜底使用；只写关键字段，保证下次解析不丢。
        put("version", theme.version)
        put("source", theme.source)
    }.toString()
}
