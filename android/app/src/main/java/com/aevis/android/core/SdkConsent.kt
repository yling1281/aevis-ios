package com.aevis.android.core

import android.content.Context
import org.json.JSONObject

/**
 * 第三方 SDK 的逐项开关（2026-12-11）。
 *
 * 合规上「列出来」不够 —— 清单页得能**真关掉**。这里只存用户的勾选状态：
 * `SharedPreferences("aevis_sdk_consent")` 里一个 JSON：`{"wechat":true,"qq":false,…}`。
 *
 * 约定：
 *   · **默认全开**（键缺失 = true）—— 老用户升级上来不会突然少功能；
 *   · 只有清单页能写；登录页 / 支付页只读；
 *   · 读的地方一律走 [allowed]，禁用即隐藏入口，不做「点了提示已关闭」这种糊弄。
 *
 * 键名跟后端 `aevis_app_doc` 的 `sdk` 文档里 `<!--sdk:{"key":"…"}-->` 的 key 对齐。
 * 同一个渠道可能有好几个写法（`wxpay` / `wechatpay`），[allowed] 支持给多个别名。
 */
object SdkConsent {

    private const val P = "aevis_sdk_consent"
    private const val K = "map"

    /** 微信登录入口的 SDK 键。*/
    val WECHAT_LOGIN = "wechat"

    /** QQ 登录入口的 SDK 键。*/
    val QQ_LOGIN = "qq"

    /** 支付宝支付通道的 SDK 键。*/
    val ALIPAY_PAY = "alipay"

    /** 微信支付通道的 SDK 键（后端文档可能写成 `wechatpay`）。*/
    val WXPAY = "wxpay"

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(P, Context.MODE_PRIVATE)

    /** 全部勾选状态。没存过 = 空表（各处读出来即默认 true）。*/
    fun all(ctx: Context): Map<String, Boolean> {
        val raw = prefs(ctx).getString(K, "") ?: return emptyMap()
        if (raw.isBlank()) return emptyMap()
        val o = runCatching { JSONObject(raw) }.getOrNull() ?: return emptyMap()
        val out = LinkedHashMap<String, Boolean>()
        o.keys().forEach { k -> out[k] = o.optBoolean(k, true) }
        return out
    }

    /** 某一项是否启用（没存过 = 启用）。*/
    fun enabled(ctx: Context, key: String): Boolean = all(ctx)[key] ?: true

    /**
     * 一组别名里**任意一个被关掉**就算关掉（`wxpay` / `wechatpay` 这种）。
     * 一个都没存过 → true。
     */
    fun allowed(ctx: Context, vararg keys: String): Boolean {
        val m = all(ctx)
        return keys.none { m[it] == false }
    }

    fun set(ctx: Context, key: String, on: Boolean) {
        if (key.isBlank()) return
        val m = LinkedHashMap(all(ctx))
        m[key] = on
        val o = JSONObject()
        m.forEach { (k, v) -> o.put(k, v) }
        prefs(ctx).edit().putString(K, o.toString()).apply()
    }
}
