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

    // ------------------------------------------------------------------ 商城 UI
    // 2026-12-11 用户：「商城都说是可以热更新的，就上面那个那些名称也是可以热更新的」。
    // 契约（后端 `GET /v1/app/hotcfg` 的 `shopUi` 段）：
    //   "shopUi": {
    //     "tabs": [{"key":"points","label":"墨点","icon":"drop.fill","badge":""}, …],
    //     "currency": {"name":"墨点","rate":100,"rateText":"1 元 = 100 墨点","icon":"<url>"},
    //     "banners": [...],
    //     "sort": ["points","reset","uses","quota"]
    //   }
    // ⚠️ 字段名一个都不能改（后端按这个名字下发）。整段读不到 → `shopUi()` 返回 null，
    //    调用方用 [shopTabFallback] / 自己的默认文案兜底，**不要**在这里编默认值。

    /** 商城顶部一个分段（`shopUi.tabs[]` 的一项）。*/
    data class ShopTab(
        val key: String,
        val label: String,
        val icon: String = "",
        val badge: String = ""
    )

    /** 商城币种（`shopUi.currency`）：名字 / 单位 / 换算说明 / 图标。*/
    data class ShopCurrency(
        val name: String,
        val rate: Int,
        val rateText: String,
        val icon: String = ""
    )

    /** 商城 banner（`shopUi.banners[]`）：字段全部可选，服务端没给就是空串。*/
    data class ShopBanner(
        val title: String = "",
        val subtitle: String = "",
        val image: String = "",
        val url: String = ""
    )

    /** `shopUi` 整段。*/
    data class ShopUi(
        val tabs: List<ShopTab> = emptyList(),
        val currency: ShopCurrency? = null,
        val banners: List<ShopBanner> = emptyList(),
        val sort: List<String> = emptyList()
    ) {
        /** 按 key 取 tab 文案；没有 / 空串 → null（调用方兜底）。*/
        fun label(key: String): String? =
            tabs.firstOrNull { it.key.equals(key, ignoreCase = true) }
                ?.label?.takeIf { it.isNotBlank() }
    }

    /** tab key → 客户端默认文案。后端没下发时用它兜底（顺序由客户端各页自己定）。*/
    val shopTabFallback: Map<String, String> = mapOf(
        "points" to "墨点",
        "reset" to "重置",
        "uses" to "按次",
        "quota" to "额度",
        "member" to "会员",
        "voice" to "音色包"
    )

    /** 读 `shopUi`；没这一段（老服务端 / 冷启动没拉到）返回 null。*/
    fun shopUi(): ShopUi? {
        val o = payload()?.optJSONObject("shopUi") ?: return null

        val tabs = o.optJSONArray("tabs")?.let { arr ->
            (0 until arr.length()).mapNotNull { i ->
                val t = arr.optJSONObject(i) ?: return@mapNotNull null
                val key = t.optString("key").orEmpty()
                if (key.isBlank()) null else ShopTab(
                    key = key,
                    label = t.optString("label"),
                    icon = t.optString("icon"),
                    badge = t.optString("badge")
                )
            }
        }.orEmpty()

        val currency = o.optJSONObject("currency")?.let { c ->
            ShopCurrency(
                name = c.optString("name"),
                rate = c.optInt("rate"),
                rateText = c.optString("rateText"),
                icon = c.optString("icon")
            )
        }

        val banners = o.optJSONArray("banners")?.let { arr ->
            (0 until arr.length()).mapNotNull { i ->
                arr.optJSONObject(i)?.let { b ->
                    ShopBanner(
                        title = b.optString("title"),
                        subtitle = b.optString("subtitle"),
                        image = b.optString("image"),
                        url = b.optString("url")
                    )
                }
            }
        }.orEmpty()

        val sort = o.optJSONArray("sort")?.let { arr ->
            (0 until arr.length()).mapNotNull { i ->
                arr.optString(i).takeIf { it.isNotBlank() }
            }
        }.orEmpty()

        // 三样都空 = 服务端给了个空壳，按"没配"处理，别让调用方拿到一堆空串
        if (tabs.isEmpty() && currency == null && banners.isEmpty() && sort.isEmpty()) return null
        return ShopUi(tabs = tabs, currency = currency, banners = banners, sort = sort)
    }

    // ------------------------------------------------------------------ 主页 UI
    // 2026-12-12：后台「主页/文案热更」上线后，客户端必须真的读得到，否则改了无感。
    // 契约（后端 `GET /v1/app/hotcfg` 的 `homeUi` / `texts` 两段）：
    //   "homeUi": {
    //     "services":[{"key":"shop","label":"商城","icon":"","enabled":true,"sort":10}, …],
    //     "notice":"", "welcome":""
    //   }
    //   "texts": {"pointsName":"墨点","pointsRate":100,"pointsRateText":"1 元 = 100 墨点","coinIcon":""}
    // ⚠️ 字段名一个都不能改（后端按这个名字下发）。
    // 规则：`homeUi()` / `texts()` 读不到就是 null，**不在这里编默认 UI**；
    // 只有 [pointsName] / [pointsRateText] 这两个「文案取值」给缺省值（用户看到的字不能是空的）。

    /** 主页服务宫格里的一项（`homeUi.services[]` 的一项）。*/
    data class HomeService(
        val key: String,
        val label: String,
        val icon: String = "",
        val enabled: Boolean = true,
        val sort: Int = 0
    )

    /** `homeUi` 整段；没配返回 null。*/
    fun homeUi(): JSONObject? =
        runCatching { payload()?.optJSONObject("homeUi") }.getOrNull()

    /** `texts` 整段；没配返回 null。*/
    fun texts(): JSONObject? =
        runCatching { payload()?.optJSONObject("texts") }.getOrNull()

    /**
     * 后端声明的服务宫格顺序。
     *
     * 注意：这里**只返回后端真配了的东西**，不拼客户端默认值 ——
     * 「后端没配 / 解析失败」时返回空列表，调用方（主页）整段回落到自己的默认宫格。
     */
    fun homeServices(): List<HomeService> {
        val arr = runCatching { homeUi()?.optJSONArray("services") }.getOrNull() ?: return emptyList()
        return (0 until arr.length()).mapNotNull { i ->
            val o = arr.optJSONObject(i) ?: return@mapNotNull null
            val key = o.optString("key").orEmpty()
            if (key.isBlank()) null else HomeService(
                key = key,
                label = o.optString("label").orEmpty(),
                icon = o.optString("icon").orEmpty(),
                // 没写 enabled 就当开（后台省略字段不该把功能藏掉）
                enabled = o.optBoolean("enabled", true),
                sort = o.optInt("sort", 0)
            )
        }
    }

    /** 主页顶部公告（`homeUi.notice`）；没配返回空串。*/
    fun homeNotice(): String =
        runCatching { homeUi()?.optString("notice").orEmpty() }.getOrDefault("")

    /** 主页欢迎语（`homeUi.welcome`）；没配返回空串。*/
    fun homeWelcome(): String =
        runCatching { homeUi()?.optString("welcome").orEmpty() }.getOrDefault("")

    // ------------------------------------------------------------------ 文案
    // 「墨点」这类货币名后台可以随时改（例如改叫「星尘」），客户端所有展示文案都得跟着变。

    /** 货币名（`texts.pointsName`），缺省「墨点」。*/
    fun pointsName(): String =
        runCatching { texts()?.optString("pointsName") }
            .getOrNull()?.takeIf { it.isNotBlank() } ?: "墨点"

    /** 换算说明（`texts.pointsRateText`），缺省「1 元 = 100 墨点」。*/
    fun pointsRateText(): String =
        runCatching { texts()?.optString("pointsRateText") }
            .getOrNull()?.takeIf { it.isNotBlank() } ?: "1 元 = 100 墨点"

    /** 换算比例（`texts.pointsRate`），缺省 100。*/
    fun pointsRate(): Int =
        runCatching { texts()?.optInt("pointsRate", 100) }
            .getOrNull()?.takeIf { it > 0 } ?: 100

    // ------------------------------------------------------------------ 模型 logo
    // 2026-12-12：用户「模型 logo 都说了对应模型用对应模型真实的 logo」。
    // 契约（后端 `GET /v1/app/hotcfg` 的 `assets` 段）：
    //   "assets": { "models": { "<modelId>": {"url": "https://…/logos/<id>.png", "ver": 1} } }
    // · 整段缺失 / 字段缺失 / JSON 异常 → 返回**空 map**（客户端走本地自绘兜底），绝不抛异常；
    // · `ver` 只用于缓存失效（同 url 换 ver 要重下），不参与界面逻辑。
    // ⚠️ 只做解析，不在这里下载图片 —— 下载 / 缓存见 `core/ModelLogoStore.kt`。

    /** 一个模型 logo 的远端描述（`assets.models[id]`）。*/
    data class ModelAsset(val url: String, val ver: Int = 1)

    /** 读 `assets.models`；没配 / 解析失败返回空 map。*/
    fun modelAssets(): Map<String, ModelAsset> {
        val o = runCatching {
            payload()?.optJSONObject("assets")?.optJSONObject("models")
        }.getOrNull() ?: return emptyMap()
        val out = HashMap<String, ModelAsset>()
        runCatching {
            val keys = o.keys()
            while (keys.hasNext()) {
                val id = keys.next().trim()
                if (id.isEmpty()) continue
                // 兼容两种写法：{"url":…,"ver":1} 或直接给 url 字符串
                val item = o.opt(id)
                val url: String
                val ver: Int
                if (item is JSONObject) {
                    url = item.optString("url").orEmpty()
                    ver = item.optInt("ver", 1)
                } else {
                    url = item?.toString().orEmpty()
                    ver = 1
                }
                if (url.isBlank()) continue
                out[id] = ModelAsset(url = url, ver = ver.coerceAtLeast(1))
            }
        }
        return out
    }

    /**
     * 取某模型的 logo 描述：**先精确 id**，再按厂商前缀最长匹配
     * （后台只配一条 `deepseek` 时，`deepseek-v4-flash` 也能命中）。
     */
    fun modelAsset(id: String): ModelAsset? {
        if (id.isBlank()) return null
        val all = modelAssets()
        if (all.isEmpty()) return null
        all[id]?.let { return it }
        // 大小写不敏感地再找一遍（后端可能配 `DeepSeek-Flash`）
        all.entries.firstOrNull { it.key.equals(id, ignoreCase = true) }?.let { return it.value }
        return all.entries
            .filter { it.key.length < id.length && id.startsWith(it.key, ignoreCase = true) }
            .maxByOrNull { it.key.length }
            ?.value
    }
}
