package com.aevis.android.core

import com.aevis.android.data.Api
import org.json.JSONArray

/**
 * 云服务兜底公告 / 停服状态（2027-01-01）。
 *
 * ## 一句话
 * **不替代现有公告系统**，只做「自家 API 全都连不上」时的兜底：
 * 自家域名打不通（超时 / DNS / 断网，非业务错误）时，问云服务的 `gate_notice` 表；
 * 里面有 `kind=maintenance` 的启用行 → 复用现有维护遮罩展示 title/body。
 *
 * ## REST 契约（实测通过）
 * ```text
 * GET https://aevis.app.workbuddy.host/.cloud/database/rest/gate_notice
 *     ?select=*&enabled=eq.true&order=created_at.desc
 * 头：x-wb-webapp-access-key: wbpk_ATMUOvfD4wLDAUK671CzCW_u0hUfTh3goTPCx40GBlfp2qW2U6vFXay
 * 返回：JSON 数组 [{kind,title,body,...}]（服务端已过滤 enabled=true）
 * ```
 * URL + 头按任务口径硬编码（这是兜底通道，本身就是要脱离自家线路表存在）。
 *
 * ## 两条触发路径
 * 1. `MainActivity.runGate`：云端门禁返回 `NEED_NETWORK`（启动/重试时自家 API 打不通）
 *    → 立刻同步拉一次；
 * 2. `Api.call`：任意自家 API 网络层失败 → [onApiNetworkFailure]（30 秒节流 + 后台线程）。
 *
 * 拉到的结论写进 [cached]，`MainActivity.applyBootstrap`（2 秒一轮的引导轮询）
 * 每一拍都会来问 [cachedMaintenance] —— 没有这层缓存，兜底弹窗会被下一拍轮询清掉。
 */
object GateStatus {

    private const val BASE = "https://aevis.app.workbuddy.host"
    private const val KEY = "wbpk_ATMUOvfD4wLDAUK671CzCW_u0hUfTh3goTPCx40GBlfp2qW2U6vFXay"

    /** 拉到的结论缓存有效期：10 分钟内可复用（避免 2 秒轮询反复触发网络）。*/
    private const val CACHE_TTL = 10 * 60 * 1000L

    /** 兜底请求节流：30 秒内不重复打（Api.call 的失败路径可能高频触发）。*/
    private const val FETCH_MIN_GAP = 30 * 1000L

    /** 最近一次拉到的兜底维护行；null = 拉过但没维护，或还没拉过。*/
    @Volatile private var cached: Api.Maintenance? = null
    @Volatile private var cachedAt = 0L
    @Volatile private var lastFetchAt = 0L

    /** 最近一次拉到的兜底维护（没有 / 已过期 → null）。MainActivity.applyBootstrap 兜底用。*/
    fun cachedMaintenance(): Api.Maintenance? {
        val c = cached ?: return null
        if (System.currentTimeMillis() - cachedAt > CACHE_TTL) return null
        return c
    }

    /**
     * 拉云端兜底公告。**必须在 IO 线程调**（会阻塞网络）。
     * 拉不到 / 没有 maintenance 行 → 返回 null **并把缓存也更新成 null**
     * （自家 API 恢复后，applyBootstrap 的正常路径要能把兜底弹窗收掉）。
     */
    fun fetchMaintenance(): Api.Maintenance? {
        lastFetchAt = System.currentTimeMillis()
        val r = runCatching {
            com.aevis.android.data.Http.exec(
                "GET",
                BASE + "/.cloud/database/rest/gate_notice?select=*&enabled=eq.true&order=created_at.desc",
                null,
                mapOf("x-wb-webapp-access-key" to KEY),
                probe = true   // 兜底探测：4s/6s 短超时，别拖住启动
            )
        }.getOrNull()
        val parsed = if (r == null || r.code !in 200..299) null else parse(r.body)
        cached = parsed
        cachedAt = System.currentTimeMillis()
        return parsed
    }

    /** 解析数组，取最新一条 `kind=maintenance`（order=created_at.desc，第一行就是最新）。*/
    private fun parse(raw: String): Api.Maintenance? = runCatching {
        val arr = JSONArray(raw)
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val kind = o.optString("kind").trim()
            if (!kind.equals("maintenance", ignoreCase = true)) continue
            val body = o.optString("body")
            if (body.isBlank()) continue   // 空正文弹个空壳只会被当成 bug
            return@runCatching Api.Maintenance(
                enabled = true,
                title = o.optString("title").ifBlank { "服务维护中" },
                message = body,
                endsAt = o.optString("ends_at").ifBlank { o.optString("endsAt") }
            )
        }
        null
    }.getOrNull()

    /**
     * 自家 API 网络层失败（超时 / 连不上，非业务错误）时敲一下。
     * 30 秒节流 + 后台线程，**绝不阻塞调用方**；拉到维护后写缓存，
     * MainActivity.applyBootstrap 的轮询下一拍就会弹现有维护遮罩。
     */
    fun onApiNetworkFailure() {
        val now = System.currentTimeMillis()
        if (now - lastFetchAt < FETCH_MIN_GAP) return
        lastFetchAt = now
        Thread {
            runCatching { fetchMaintenance() }
        }.start()
    }
}
