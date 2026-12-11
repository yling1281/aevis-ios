package com.aevis.android.core

import com.aevis.android.data.Api
import org.json.JSONObject

/**
 * 热更新配置中心（2026-12-11 改：**不再自己轮询**）。
 *
 * 原来这里是「每 8 秒拉一次版本号，版本变了才拉全量」。用户要求改成
 * 「一两秒就去云端拉一次、一次拉回所有配置」，于是轮询搬到了 [AppBootstrap]
 * —— `/v1/app/bootstrap` 每 2 秒把 hotcfg 子对象一起带回来。
 *
 * 所以本对象现在只剩一个职责：**从引导快照里读出 hotcfg**，保持对外函数签名不变
 * （调用点一个都不用改）。`start()/stop()` 保留成空实现，避免老调用点报错。
 */
object HotConfig {

    /** 兼容旧调用点：真正的变化通知现在由 [AppBootstrap.onChanged] 发。*/
    @Volatile
    var onChanged: (() -> Unit)? = null

    /** 空实现（轮询已交给 [AppBootstrap]）。*/
    fun start(intervalSec: Long = 8) {
        // no-op：为了不改调用点而保留
    }

    /** 空实现（轮询已交给 [AppBootstrap]）。*/
    fun stop() {
        // no-op
    }

    /** 立刻让 [AppBootstrap] 拉一次。*/
    fun refreshNow() {
        AppBootstrap.refreshNow()
    }

    // ---------- 读取（同步，走 AppBootstrap 的内存快照）----------
    // 冷启动第一趟还没回来时，退回旧版本自己在磁盘上留的那份（`aevis_hotcfg`）。
    private fun payload(): JSONObject? =
        AppBootstrap.hotcfg() ?: Api.hotcfgCacheGet()

    fun goods(): List<JSONObject> {
        val arr = payload()?.optJSONArray("goods") ?: return emptyList()
        return (0 until arr.length()).mapNotNull { arr.optJSONObject(it) }
    }

    fun channels(): JSONObject? = payload()?.optJSONObject("channels")

    fun payPlan(): JSONObject? = payload()?.optJSONObject("payPlan")

    fun payStyle(): JSONObject? = payload()?.optJSONObject("payStyle")

    /** 某渠道是否启用；没配该渠道 = true（沿用服务端现有渠道）。*/
    fun channelEnabled(key: String): Boolean {
        val ch = channels()?.opt(key) ?: return true
        if (ch is Boolean) return ch
        if (ch is JSONObject) return ch.optBoolean("enabled", true)
        return true
    }
}
