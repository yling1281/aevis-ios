package com.aevis.android.core

import com.aevis.android.data.Api
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/**
 * 统一热更新配置中心（2026-12-11）
 *
 * 服务端 `/v1/app/hotcfg/version` 极轻量，前台每 8 秒轮询；版本变了才拉全量并落盘。
 * 读取走本地缓存，永不阻塞 UI。当前台生效，退后台停（MainActivity onStart/onStop 控制）。
 */
object HotConfig {

    private var scheduler: ScheduledExecutorService? = null
    private val io = Executors.newSingleThreadExecutor()

    /** 版本变化回调（在 IO 线程，UI 侧自行切主线程）。 */
    @Volatile
    var onChanged: (() -> Unit)? = null

    fun start(intervalSec: Long = 8) {
        if (scheduler != null) return
        val s = Executors.newSingleThreadScheduledExecutor()
        s.scheduleWithFixedDelay({ tick(false) }, 1, intervalSec, TimeUnit.SECONDS)
        scheduler = s
    }

    fun stop() {
        scheduler?.shutdownNow()
        scheduler = null
    }

    /** 立即拉一次（冷启动/手动刷新）。 */
    fun refreshNow() {
        io.execute { tick(true) }
    }

    private fun tick(force: Boolean) {
        try {
            val ver = Api.hotcfgVersion()
            if (ver <= 0) return
            val cached = Api.hotcfgCachedVer()
            if (ver == cached && !force) return
            val data = Api.hotcfg(cached) ?: return
            if (data.optBoolean("changed", true) == false) {
                // 服务端认为一致，仅更新版本号，避免反复拉
                Api.hotcfgCacheSave(Api.hotcfgCacheGet() ?: JSONObject(), ver)
                return
            }
            Api.hotcfgCacheSave(data, ver)
            onChanged?.invoke()
        } catch (e: Exception) {
            // fail-open：拉失败沿用旧缓存
        }
    }

    // ---------- 读取（同步，走本地缓存）----------
    private fun payload(): JSONObject? = Api.hotcfgCacheGet()

    fun goods(): List<JSONObject> {
        val arr = payload()?.optJSONArray("goods") ?: return emptyList()
        return (0 until arr.length()).mapNotNull { arr.optJSONObject(it) }
    }

    fun channels(): JSONObject? = payload()?.optJSONObject("channels")

    fun payPlan(): JSONObject? = payload()?.optJSONObject("payPlan")

    fun payStyle(): JSONObject? = payload()?.optJSONObject("payStyle")

    /** 某渠道是否启用；没配该渠道 = true（沿用服务端现有渠道）。 */
    fun channelEnabled(key: String): Boolean {
        val ch = channels()?.opt(key) ?: return true
        if (ch is Boolean) return ch
        if (ch is JSONObject) return ch.optBoolean("enabled", true)
        return true
    }
}
