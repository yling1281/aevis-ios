package com.aevis.android.ui.bubble

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * 气泡/动效主题的只读取数（2026-12-15 新增）。
 * 零新增依赖：HttpURLConnection + org.json + Thread/Handler，不依赖 kotlinx.serialization，也不需要协程。
 *
 * 取值顺序：内存缓存 → 网络 → SharedPreferences 上次成功 → [BubbleTheme.Default]
 * 缓存文件为 **新文件** `aevis_theme_remote`，不碰老的 `aevis_theme`。只读，不写后端。
 */
object BubbleThemeRepository {

    private const val SP = "aevis_theme_remote"
    private const val KEY = "bubble_theme_json"
    private const val PATH = "/v1/theme/bubble"

    @Volatile private var memory: BubbleTheme? = null
    private val main = Handler(Looper.getMainLooper())

    /** 进程内已取到的值（同步，可主线程调用）。 */
    fun cached(): BubbleTheme? = memory ?: BubbleTheme.Default

    /** 读上次成功值（同步、无网络，冷启动断网时用）。 */
    fun loadCache(ctx: Context): BubbleTheme? {
        val raw = runCatching {
            ctx.getSharedPreferences(SP, Context.MODE_PRIVATE).getString(KEY, null)
        }.getOrNull() ?: return null
        return BubbleTheme.fromJson(raw)
    }

    /** 阻塞式拉取：必须在后台线程调用（不要放主线程）。 */
    fun loadBlocking(ctx: Context, baseUrl: String, characterId: String? = null): BubbleTheme {
        memory?.let { return it }

        val body = runCatching {
            val url = buildString {
                append(baseUrl.trimEnd('/')).append(PATH)
                if (!characterId.isNullOrBlank()) append("?character_id=").append(characterId)
            }
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 6000
                readTimeout = 6000
                setRequestProperty("Accept", "application/json")
            }
            try {
                if (conn.responseCode in 200..299) {
                    conn.inputStream.bufferedReader().use { it.readText() }
                } else null
            } finally {
                conn.disconnect()
            }
        }.getOrNull()

        val parsed = BubbleTheme.fromJson(body)
        if (parsed != null) {
            memory = parsed
            runCatching {
                ctx.getSharedPreferences(SP, Context.MODE_PRIVATE).edit()
                    .putString(KEY, body)
                    .apply()
            }
            return parsed
        }
        return loadCache(ctx) ?: BubbleTheme.Default
    }

    /**
     * 异步拉取：回调固定回主线程。失败也会回调（给的是缓存或默认值），调用方无需处理 null。
     * 不新增任何依赖：用 Thread + Handler 实现。
     */
    fun loadAsync(
        ctx: Context,
        baseUrl: String,
        characterId: String? = null,
        onReady: (BubbleTheme) -> Unit
    ) {
        memory?.let { onReady(it); return }
        val app = ctx.applicationContext
        Thread {
            val t = runCatching { loadBlocking(app, baseUrl, characterId) }
                .getOrElse { BubbleTheme.Default }
            main.post { onReady(t) }
        }.start()
    }
}
