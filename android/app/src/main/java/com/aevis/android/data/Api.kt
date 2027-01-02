package com.aevis.android.data

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import com.aevis.android.core.Gate
import com.aevis.android.core.I18n
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.withContext

import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/** 一次登录/注册调用的结果。`code` 是业务码（4113 注销 / 4114 封禁 / 4115 冻结）。 */
data class AuthResult(
    val ok: Boolean,
    val msg: String = "",
    val code: Int = 0,
    /** 注册带推广码时服务端返回的结果；null = 旧版后端没有 promoApplied 字段。 */
    val promoApplied: Boolean? = null,
    val promoMessage: String = "",
    val promoPoints: Int = 0,
    val newcomerGift: Int = 0
)

/**
 * 后端就一套：和 iOS / 网页版 / 小程序同一个（直连 / 北京反代 → 4-4）。
 *
 * ⚠️ 地址必须用已备案的 lingyan.cyou —— 这条链路 iOS 已经验过，安卓照抄最省事。
 */
object Api {
    /**
     * 线路常量（2026-11-16，106）：**Base64 + XOR(0x5A)** 存，运行时解出来。
     * 目的只是让 `strings` / apk 反编译时一眼看不到域名，不是真加密。
     * XOR 密钥改这里的话，四个密文要一起重算。
     */
    private fun d(s: String): String = runCatching {
        String(android.util.Base64.decode(s, android.util.Base64.DEFAULT)
            .map { (it.toInt() xor 0x5A).toByte() }.toByteArray())
    }.getOrDefault("")

    private val BASE get() = d("Mi4uKilgdXU2MzQ9Izs0dDkjNS91Kig1Pnc7KjN1Oz8sMyk=")

    /**
     * 主服务器（2026-11-27）：用户明确「4-4 就是 101.251.167.55」，
     * 对外域名 `api.lingyan.cyou`（A 记录指向它），公网 CA 证书、443 直连，不需要任何信任例外。
     */
    private val MAIN get() = d("Mi4uKilgdXU7KjN0NjM0PSM7NHQ5IzUv")

    /// 直连线路（2026-11-14）：机房新开的外网 54319 → 内网 5533，
    /// 不经过反代、不依赖域名。
    /// 自签 TLS：CA 打在 `res/raw/aevis_direct_ca.crt`，
    /// `network_security_config.xml` 只对这一个 IP 信任它。
    private val DIRECT get() = d("Mi4uKilgdXVraml0aGlsdG1odGtqbWBvbmlrYw==")

    /**
     * 主节点（2026-12-10 迁移）：西安 `103.236.99.231`，域名 `api2.lingyan.cyou`。
     * 实测 `/v1/ping` 往返 **0.11s**；原北京隧道 `q7m3ax.lingyan.cyou` 已返回 502，
     * 2026-12-10 起不再作为线路（冷启动撞它只会白等一次）。
     * 用法与 `BASE` 完全一致（`/v1/...` 路径），所以可以直接当候选。
     * ⚠️ 和 BASE/DIRECT 一样：**只允许出现在网络层**，界面/日志一律不露域名。
     */
    private val FASTLINE get() = d("Mi4uKilgdXU7KjNodDYzND0jOzR0OSM1Lw==")

    /**
     * 2026-12-31：动态 API 入口。App 启动先问北京 / 香港拿「主服务器 API 入口」（可更新），
     * 之后所有请求只打这个入口；不再按 /v1/ping 的负载自己选线（负载均衡放服务端）。
     */
    private const val ENTRY_DEFAULT = "https://api.lingyan.cyou"
    private val ENTRY_HOSTS = listOf("https://q7m3ax.lingyan.cyou", "https://aevis.cn")
    @Volatile
    private var entryBase: String = ""

    fun currentEntry(): String {
        if (entryBase.isEmpty()) {
            val cached = runCatching { prefs().getString("entry_base", "").orEmpty() }.getOrDefault("")
            entryBase = cached.trim().ifEmpty { ENTRY_DEFAULT }
        }
        return entryBase
    }

    private fun fetchEntry(): String? {
        for (h in ENTRY_HOSTS) {
            val r = runCatching { callOnce(h, "GET", "/v1/app/entry", null, null) }.getOrNull() ?: continue
            if (r.first in 200..299) {
                val e = r.second.optJSONObject("data")?.optString("entry").orEmpty().trim()
                if (e.startsWith("http")) {
                    if (e != entryBase) {
                        entryBase = e
                        runCatching { prefs().edit().putString("entry_base", e).apply() }
                    }
                    return e
                }
            }
        }
        return null
    }

    /**
     * 备用自签线路（2026-11-16，106）：，证书是自签的。
     * 靠  里登记的  才能连
     * （系统 CA 不认它）。**只作为最后一档兜底**。
     */
    private val API2LINE get() = d("Mi4uKilgdXU7KjNodDYzND0jOzR0OSM1L2BiYmNj")

    /// 上一次请求用的哪条线。**默认直连优先** ——
    /// 2026-11-14 实测：直连 56ms、中转反代 1493ms、aevis.lingyan.cyou 5192ms，
    /// 差 26 倍，没理由让用户先等慢线超时。直连一旦失败就切到备用，
    /// 下次也不会再去撞（除非进程重启）。
    @Volatile
    private var preferDirect = false

    /**
     * 当前线路连续失败次数（2026-11-16）。
     *
     * 只统计**网络层**失败（`call()` 里所有候选线路都没打通）。到 3 次且
     * 「自动选最快」开着时，`chat()` 会切到另一条线路重试一次。
     * 成功一次就归零 —— 偶尔抖一下不该立刻换线。
     */
    @Volatile
    private var lineFailStreak = 0

    /// 云端下发的额外线路（2026-11-14）。
    /// 用户：「有些路线不行了，我们还能云更新，拿一个保底，然后云更新加其他的线路。」
    /// 来源 `/v1/app/config` 的 `lines`，缓存在本地，冷启动先读缓存再后台刷新。
    @Volatile
    private var cloudBases: List<String> = emptyList()

    /**
     * 服务端下发的线路表（2026-11-29：唯一来源）。空 = 还没拿到配置。
     * 只在 `applySnapshot()` / `refreshConfig()` 里写。
     */
    @Volatile
    private var serverLines: List<Gate.LineSpec> = emptyList()

    /**
     * 服务端下发的模型表（`/v1/app/config` 的 `models`）。
     * 空 = 回落到 `/v1/llm/models`（那里有单价的权威数据）。
     */
    @Volatile
    private var serverModels: List<Gate.ModelSpec> = emptyList()

    // ---------------- 2026-11-25：功能开关 / 自动换线状态 ----------------

    /** `/v1/app/config` 的 `data.features` 落盘前缀。**服务端接管后键不存在 = false**（默认关）。*/
    private const val FEATURE_PREF = "aevis_feature_"

    /**
     * 服务端是否真的下发过 features。
     * false = 后端还没部署开关接口 → 兼容旧版「全开」，否则发版当天模块会被整片隐藏。
     * true  = 服务端已接管，未出现的键一律 false。
     */
    private const val FEATURE_SYNCED = "aevis_feature_synced"

    /** 请求耗时超过这个值算「慢」，连续 2 次触发自动换线评估。*/
    private const val SLOW_MS = 3000L

    /** 自动换线冷却，避免线在两条之间来回跳。*/
    private const val SWITCH_COOLDOWN_MS = 60_000L

    /** 候选至少要快 20%（ms <= 当前 * 0.8）才值得换。*/
    private const val SWITCH_GAIN = 0.8

    /** 每条线路最近一次 `/v1/ping` 的实测结果。ms<=0 = 探测失败。*/
    private class Probed {
        @Volatile var ms: Long = -1L
        @Volatile var busy: Boolean = false
    }

    private val probed = java.util.concurrent.ConcurrentHashMap<String, Probed>()

    /** 当前线路连续几次「成功请求」超过 [SLOW_MS]。*/
    @Volatile
    private var slowStreak = 0

    /** 上一次自动换线的时间戳。*/
    @Volatile
    private var lastAutoSwitchAt = 0L

    /** 自动换线的探测线程全局只允许一个，避免慢请求风暴。*/
    private val autoSwitching = java.util.concurrent.atomic.AtomicBoolean(false)

    // ---------------- 功能开关（2026-11-29：即时生效）----------------
    //
    // 以前是每次读 SharedPreferences，改完要等「下次进这个页面」才看见；
    // 现在内存里存一份 Map，[featureVer] 是 Compose 的订阅点 ——
    // 服务端改一个开关，客户端下一次刷新配置时**整棵树重组**，不用杀进程。
    //
    // 每次 5 分钟 / 回前台 / 冷启动都会刷新（见 [refreshConfig]）。

    /** 进程内的开关表。null = 还没拿到任何配置。*/
    @Volatile
    private var featureMap: Map<String, Boolean>? = null

    /** 读它 = 订阅「开关变了」。UI 里 `val v = Api.featureVer` 即可触发重组。*/
    var featureVer by mutableIntStateOf(0)
        private set

    /**
     * 功能模块开关。
     *
     * - 服务端下发过 `features`（`featureSynced`，或内存里已经有表）→ **未出现的键一律 false**。
     * - 从没下发过（老后端 / 首次装机还没进门）→ 返回 true，兼容旧版「全开」，
     *   否则后端没部署那天 App 会变空白壳。
     */
    fun featureEnabled(name: String): Boolean {
        // 2026-12-11：**以云端引导快照为准**（前台每 2 秒刷新一次，改完最多 2 秒生效）。
        // · features 键整个不出现 → 后台没配过 → 全开（老后端 / 新装机不要变空白壳）
        // · 键在但没这个 name → 关（后台明确配了表，就是开关表说了算）
        com.aevis.android.core.AppBootstrap.snapshot?.let { snap ->
            val f = snap.optJSONObject("features") ?: return true
            return f.optBoolean(name, false)
        }
        // 还没有任何快照（冷启动第一帧 / 从来没联网）→ 老逻辑兜底
        val m = featureMap
        if (m != null) return m[name] ?: false
        if (!prefs().getBoolean(FEATURE_SYNCED, false)) return true
        return prefs().getBoolean(FEATURE_PREF + name, false)
    }

    /** 与 iOS `featureEnabledOrTrue` 对齐：后台没显式下发该开关时默认开。 */
    fun featureEnabledOrTrue(name: String): Boolean {
        com.aevis.android.core.AppBootstrap.snapshot?.let { snap ->
            val f = snap.optJSONObject("features") ?: return true
            return if (f.has(name)) f.optBoolean(name, true) else true
        }
        val m = featureMap ?: return true
        return if (m.containsKey(name)) m[name] != false else true
    }

    /** 服务端有没有接管过开关（给「关于」页/诊断用）。*/
    fun featuresSynced(): Boolean {
        val m = featureMap
        if (m != null) return true
        return prefs().getBoolean(FEATURE_SYNCED, false)
    }

    // ---------------- 热更新配置中心（2026-12-11）----------------
    // 极轻量版本号端点 + 全量拉取。UI 读本地缓存，这里只负责拉。
    /** 拉 `/v1/app/hotcfg/version` 拿版本号；失败返回 0。*/
    fun hotcfgVersion(): Int {
        return try {
            val (code, j) = get("/v1/app/hotcfg/version", null)
            if (code in 200..299) j.optJSONObject("data")?.optInt("ver", 0) ?: 0 else 0
        } catch (e: Exception) {
            0
        }
    }

    /** 拉 `/v1/app/hotcfg?ver=N` 全量；返回 data 对象（含 ver/goods/channels/payPlan/payStyle/changed）。*/
    fun hotcfg(ver: Int): JSONObject? {
        return try {
            val (code, j) = get("/v1/app/hotcfg?ver=$ver", null)
            if (code in 200..299) j.optJSONObject("data") else null
        } catch (e: Exception) {
            null
        }
    }

    fun hotcfgCacheGet(): JSONObject? =
        runCatching { JSONObject(prefs().getString("aevis_hotcfg", "") ?: "") }.getOrNull()

    fun hotcfgCacheSave(data: JSONObject, ver: Int) {
        prefs().edit().putString("aevis_hotcfg", data.toString())
            .putInt("aevis_hotcfg_ver", ver).apply()
    }

    fun hotcfgCachedVer(): Int = prefs().getInt("aevis_hotcfg_ver", 0)

    // ---------------- 云端引导快照（2026-12-11）----------------
    //
    // `GET /v1/app/bootstrap` 一次拿回所有云端配置（开关 / 维护 / 更新 / 公告 / 线路 / 热配置）。
    // 前台每 2 秒拉一次（见 `core/AppBootstrap.kt`），所以这里**必须短超时**（3 秒）、
    // 而且只试「当前在用的那条 + 两条内置引导线」，不做竞速 —— 2 秒的节拍经不起一次竞速。
    //
    // @param v 上次拿到的指纹；带上它且没变化时服务端只回 `{v, changed:false}`。
    // @return 响应里的 `data` 对象；网络层失败 / 非 2xx 返回 null（调用方 fail-open）。
    fun bootstrap(v: String): JSONObject? {
        val q = buildString {
            append("/v1/app/bootstrap?platform=android&version=")
            append(com.aevis.android.BuildConfig.VERSION_NAME)
            append("&build=")
            append(com.aevis.android.BuildConfig.VERSION_CODE)
            if (v.isNotBlank()) {
                append("&v=")
                append(runCatching { URLEncoder.encode(v, "UTF-8") }.getOrDefault(v))
            }
        }
        val order = LinkedHashSet<String>(4)
        runCatching { order.add(baseUrl()) }
        order.addAll(bootstrapOrder())
        // 2026-12-14：带上登录态 —— 服务端据此在 2 秒一次的 bootstrap 里附带
        // proactive（主动消息未读指令）；未登录时 token() 为 null，行为与之前一致。
        val tk = token()
        for (host in order) {
            val r = callOnce(host, "GET", q, null, tk, poll = true)
            if (r.first in 200..299) return r.second.optJSONObject("data")
        }
        return null
    }

    /** 引导快照发现开关变化 → 立刻递增版本，触发 Compose 重组（不额外打网络请求）。*/
    fun bumpFeatureVer() {
        featureVer++
    }

    /** 把一份开关表灌进内存 + 落盘，并通知 Compose 重组。*/
    private fun applyFeatures(map: Map<String, Boolean>) {
        featureMap = HashMap(map)
        val ed = prefs().edit()
        for ((k, v) in map) ed.putBoolean(FEATURE_PREF + k, v)
        ed.putBoolean(FEATURE_SYNCED, true)
        ed.apply()
        featureVer++
    }

    /**
     * 把 HTTP 状态码翻成**人话**（2026-12-04）。
     *
     * 规矩（team-lead 定的，iOS 同口径）：
     * · `code >= 500` → 「网络不太稳定，点重试」（绝对不把 502 这种给用户看）
     * · `401`        → 「登录已过期，请重新登录」
     * · 4xx 且有服务端 msg → 用服务端 msg（那才是给用户看的）
     * · 其它          → 「网络不太稳定，点重试」
     *
     * ⚠️ **任何时候不要把状态码拼进用户可见文案**。
     */
    fun friendlyError(code: Int, serverMsg: String = ""): String = when {
        code == 401 -> "登录已过期，请重新登录"
        code >= 500 -> "网络不太稳定，点重试"
        serverMsg.isNotBlank() -> serverMsg
        code <= 0 -> serverMsg.ifBlank { "网络不太稳定，点重试" }
        else -> "网络不太稳定，点重试"
    }

    // ---------------- 登录的三种方式（与 iOS LoginView 一一对应）----------------

    /** 验证码登录第 1 步：给邮箱发 6 位码。**只发给已注册的邮箱**。 */
    fun sendLoginCode(email: String): AuthResult =
        simple("/v1/auth/email/code", JSONObject().put("email", norm(email)))

    /** 验证码登录第 2 步。 */
    fun loginWithCode(email: String, code: String): AuthResult =
        auth("/v1/auth/login/email-code",
             JSONObject().put("email", norm(email)).put("code", code.trim()), email)

    /** 密码登录。 */
    fun loginPassword(email: String, password: String): AuthResult =
        auth("/v1/auth/login/email",
             JSONObject().put("email", norm(email)).put("password", password), email)

    /** 手机号 + 密码登录（2026-12-19）。 */
    fun loginPhone(phone: String, password: String): AuthResult =
        auth("/v1/auth/login/phone",
             JSONObject().put("phone", phone.trim()).put("password", password), phone.trim())

    /** 2027-01-01：短信验证码登录（自己的服务器 /v1/auth/sms/login）。 */
    fun loginBySmsCode(phone: String, code: String): AuthResult =
        auth("/v1/auth/sms/login",
             JSONObject().put("phone", phone.trim()).put("code", code.trim()), phone.trim())

    /** 登录态绑定/更换手机号。返回 (成功, 提示)。 */
    fun bindPhone(phone: String, code: String): Pair<Boolean, String> {
        val t = token() ?: return false to "还没登录"
        val (http, json) = runCatching {
            post("/v1/auth/phone/bind",
                 JSONObject().put("phone", phone.trim()).put("code", code.trim()), t)
        }.getOrElse { return false to "网络异常，检查一下网络再试" }
        val d = json.optJSONObject("data") ?: json
        val ok = d.optBoolean("ok", false) || (http in 200..299 && d.optInt("code", 0) == 200)
        val msg = d.optString("msg").ifEmpty { json.optString("msg") }
        if (ok) { runCatching { identitiesTick.intValue++ }; return true to "" }
        return false to msg.ifEmpty { "绑定失败" }
    }

    /** 登录态绑定 QQ（原生 SDK：access_token + openid）。返回 (成功, 提示)。 */
    fun qqBindSession(accessToken: String, openId: String): Pair<Boolean, String> {
        val t = token() ?: return false to "还没登录"
        val (http, json) = runCatching {
            post("/v1/auth/qq/bind-session",
                 JSONObject().put("access_token", accessToken).put("openid", openId), t)
        }.getOrElse { return false to "网络异常，检查一下网络再试" }
        val d = json.optJSONObject("data") ?: json
        val ok = d.optBoolean("ok", false) || (http in 200..299 && d.optInt("code", 0) == 200)
        val msg = d.optString("msg").ifEmpty { json.optString("msg") }
        if (ok) { runCatching { identitiesTick.intValue++ }; return true to "" }
        return false to msg.ifEmpty { "绑定失败" }
    }

    /** 短信验证码：scene = register / reset / bind（验证码只能用于注册/找回/绑定，不能登录）。 */
    fun sendSmsCode(phone: String, scene: String): AuthResult =
        simple("/v1/auth/sms/send", JSONObject().put("phone", phone.trim()).put("scene", scene))

    /** 手机号注册：手机号 + 密码 + 短信验证码。 */
    fun registerPhone(phone: String, password: String, code: String, promoCode: String = ""): AuthResult {
        val body = JSONObject().put("phone", phone.trim()).put("password", password).put("code", code.trim())
        val promo = promoCode.trim()
        if (promo.isNotEmpty()) body.put("promo_code", promo)
        return auth("/v1/auth/register", body, phone.trim())
    }

    /** 手机号找回密码：手机号 + 短信验证码 + 新密码（成功直接签发 token）。 */
    fun resetPasswordByPhone(phone: String, code: String, newPassword: String): AuthResult {
        val (http, json) = post("/v1/auth/password/reset",
            JSONObject().put("phone", phone.trim()).put("code", code.trim())
                .put("new_password", newPassword), null)
        if (http !in 200..299) return AuthResult(false, "网络异常（$http）", http)
        val d = json.optJSONObject("data") ?: json
        if (d.optBoolean("ok")) {
            val tok = d.optString("token")
            if (tok.isNotEmpty()) save(tok, d.optString("email"), d.optString("uid"))
            return AuthResult(true)
        }
        return AuthResult(false,
            d.optString("msg").ifEmpty { json.optString("msg").ifEmpty { "重置失败" } }, http)
    }

    /** 2026-12-19：合并账号 —— 把当前账号的 QQ 绑定并到老账号（老账号的手机号/邮箱 + 密码）。 */
    fun mergeAccount(identifier: String, password: String): AuthResult {
        val (http, json) = post("/v1/auth/account/merge",
            JSONObject().put("identifier", identifier.trim()).put("password", password), null)
        if (http !in 200..299) return AuthResult(false, json.optString("msg").ifEmpty { "网络异常（$http）" }, http)
        val d = json.optJSONObject("data") ?: json
        val tok = d.optString("token").ifEmpty { json.optString("token") }
        if (tok.isNotEmpty()) {
            save(tok, d.optString("email"), d.optString("uid"))
            return AuthResult(true)
        }
        return AuthResult(false, d.optString("msg").ifEmpty { json.optString("msg").ifEmpty { "合并失败" } }, http)
    }

    /**
     * QQ 登录（2026-11-16，97）：SDK 拿到的 `access_token` + `openid` 交给服务端校验。
     *
     * 服务端会自己打 `graph.qq.com/oauth2.0/me` 反查 openid，并硬校验 AppID=1906403793，
     * **不信任**客户端传的 openid；首次登录自动建号（`auth_identity(provider='qq')`）。
     */
    fun qqLogin(accessToken: String, openid: String): AuthResult {
        val (code, json) = post(
            "/v1/auth/qqlogin",
            JSONObject().put("access_token", accessToken).put("openid", openid),
            null
        )
        if (code !in 200..299) return AuthResult(false, "网络异常（$code）", code)
        if (json.optInt("code", -1) != 0)
            return AuthResult(false, json.optString("msg").ifBlank { "QQ 登录失败" }, code)
        val d = json.optJSONObject("data")
            ?: return AuthResult(false, "返回格式不对", code)
        val tok = d.optString("token")
        if (tok.isBlank()) return AuthResult(false, d.optString("msg").ifBlank { "QQ 登录失败" }, code)
        // 落库：跟邮箱/微信登录同一个 `save(token, email, uid)`
        save(tok, d.optString("email"), d.optString("uid"))
        return AuthResult(true)
    }

    /** 注册第 1 步：发码（注册也要先验证邮箱能收信）。 */
    fun sendRegisterCode(email: String): AuthResult =
        simple("/v1/auth/email/code", JSONObject().put("email", norm(email)))

    /**
     * 注册第 2 步。邮箱 + 密码 + 验证码；`promoCode` 选填（推广码，服务端字段 `promo_code`）。
     * 合法码：注册成功即绑定并发奖；非法码：注册仍成功，返回 promoApplied=false + promoMessage。
     */
    fun register(email: String, password: String, code: String, promoCode: String = ""): AuthResult {
        val body = JSONObject().put("email", norm(email)).put("password", password)
            .put("code", code.trim())
        val promo = promoCode.trim()
        if (promo.isNotEmpty()) body.put("promo_code", promo)
        return auth("/v1/auth/register", body, email)
    }

    /**
     * QQ 一键登录：拿授权地址。用法跟 iOS 一样 —— 丢给**系统浏览器**打开，
     * QQ 授权完服务端 302 回 `aevis://login?token=…`，由 MainActivity 接。
     * 返回 (地址, 错误文案)。
     */
    fun qqAuthUrl(): Pair<String, String> {
        val (code, json) = post("/v1/auth/qq/url", JSONObject(), null)
        if (code !in 200..299) return "" to "网络异常（HTTP $code）"
        val data = json.optJSONObject("data") ?: json
        val url = data.optString("auth_url").ifEmpty { data.optString("url") }
        if (url.isEmpty()) return "" to json.optString("msg").ifEmpty { "QQ 登录还没配置" }
        return url to ""
    }

    // ---------------- 第三方登录 · 按机型问后端要（2026-12-09）----------------
    // 后端 /v1/auth/social/* 已上线实测：先问「这台机器能用哪些方式」，再拿各自跳转地址。
    // **厂商判断全交给后端**（荣耀归华为、红米/POCO 归小米），客户端只如实上报
    // Build.MANUFACTURER / Build.BRAND —— 本地绝不写品牌判断表。

    data class SocialProvider(
        val key: String,
        val name: String,
        val vendor: String = "",
        /** 自家授权（目前只有 qq）：不能走 social/start，必须走 [qqAuthUrl]。*/
        val own: Boolean = false,
        val hint: String = ""
    )

    /**
     * 这台机器可用的第三方登录方式（key/name/vendor/own）。
     *
     * 拉不到 / 后端没配 / 返回 not ok → **空表**，界面静默不显示这排，绝不弹错。
     */
    fun socialProviders(os: String, manufacturer: String, brand: String): List<SocialProvider> {
        fun q(s: String) = runCatching { URLEncoder.encode(s, "UTF-8") }.getOrDefault(s)
        val path = "/v1/auth/social/providers?os=" + q(os) +
            "&manufacturer=" + q(manufacturer) + "&brand=" + q(brand)
        val (code, json) = runCatching { get(path, null) }
            .getOrElse { return emptyList() }
        if (code !in 200..299) return emptyList()
        val d = json.optJSONObject("data") ?: json
        if (!d.optBoolean("ok", false)) return emptyList()
        val arr = d.optJSONArray("providers") ?: return emptyList()
        val out = ArrayList<SocialProvider>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val key = o.optString("key")
            if (key.isEmpty()) continue
            out.add(
                SocialProvider(
                    key = key,
                    name = o.optString("name").ifEmpty { key },
                    vendor = o.optString("vendor"),
                    own = o.optBoolean("own", false),
                    hint = o.optString("hint")
                )
            )
        }
        return out
    }

    /** `/v1/auth/social/start` 的结果：url 是浏览器授权地址，qrcode 可选（微信那条会给）。*/
    data class SocialStart(
        val url: String = "",
        val qrcode: String = "",
        val name: String = "",
        val err: String = ""
    ) {
        val ok: Boolean get() = url.isNotEmpty()
    }

    /**
     * 拿某个平台的授权跳转地址（聚合中转 login.uz6.cn 那套）。
     *
     * 客户端只做一件事：把 `url` 丢给 **Custom Tabs / 系统浏览器**打开（千万不能塞内嵌
     * WebView，微信/抖音在 WebView 里一律授权失败）。平台回调后端，后端 302 回
     * `aevis://login?src=<t>&token=…`，由 MainActivity 接。
     *
     * 响应两种形状都吃：`{"ok":true,"url":…}` 顶层，或 `{"code":0,"data":{"ok":true,"url":…}}`。
     *
     * ⚠️ `type=qq` 后端会直接拒（4301「请改用 /v1/auth/qq/url」）——
     * QQ 必须走 [qqAuthUrl]（自家 QQ 互联），这条只给 wx/sina/douyin/huawei/xiaomi 这类用。
     */
    fun socialStart(type: String): SocialStart {
        val t = runCatching { URLEncoder.encode(type, "UTF-8") }.getOrDefault(type)
        val (code, json) = runCatching { get("/v1/auth/social/start?type=" + t, null) }
            .getOrElse { return SocialStart(err = "网络异常，检查一下网络再试") }
        if (code !in 200..299) return SocialStart(err = "网络异常（HTTP $code）")
        // 后端：顶层 {ok,url}；包一层时 {code, data:{ok,url}} —— 两处都兼容
        val body = json.optJSONObject("data") ?: json
        val okTop = json.optBoolean("ok", false)
        val okBody = body.optBoolean("ok", false)
        val url = body.optString("url").ifEmpty { json.optString("url") }
        val msg = body.optString("msg").ifEmpty { json.optString("msg") }
        if (url.isEmpty() && !okTop && !okBody) {
            return SocialStart(err = msg.ifEmpty { "登录方式暂时不可用" })
        }
        return SocialStart(
            url = url,
            qrcode = body.optString("qrcode").ifEmpty { json.optString("qrcode") },
            name = body.optString("name").ifEmpty { json.optString("name") },
            err = if (url.isEmpty()) msg.ifEmpty { "没拿到授权地址" } else ""
        )
    }

    fun logout() = signOut()

    // ---------------- 第三方账号绑定管理（2026-12-10，1.1.122）----------------
    //
    // 和登录那条（socialStart）分开：登录是「还没有账号」，绑定是「已经有账号，再挂一个」。
    // 后端 `/v1/me/identities` 一次给齐六个平台，每行自带 `can_bind` / `can_unbind`，
    // **客户端不做业务判断**（最后一种不能解、要不要先绑邮箱 —— 全由后端算好）。
    // 老节点没有 `platforms` 时回退读 `wechat` / `qq` 对象，界面别整块消失。

    /** 一个第三方平台（微信/QQ/微博/抖音/华为/小米）的绑定状态。*/
    data class Identity(
        val key: String,
        val name: String,
        /** 解绑时要原样回传的 `provider`（微博/抖音/华为/小米 是 `uz6_*`）。*/
        val provider: String,
        val bound: Boolean,
        val nickname: String = "",
        val boundAt: String = "",
        val canBind: Boolean = false,
        val canUnbind: Boolean = false
    )

    /** `/v1/me/identities` 的结果。`err` 非空 = 没拉到（界面给可点重试，不许空白）。*/
    data class Identities(
        val platforms: List<Identity> = emptyList(),
        val email: String = "",
        val err: String = ""
    )

    fun identities(): Identities {
        val t = token() ?: return Identities(err = "还没登录")
        val (code, json) = runCatching { get("/v1/me/identities", t) }
            .getOrElse { return Identities(err = "网络异常，检查一下网络再试") }
        // 信封两种都吃：`{"code":200,"data":{…}}` / 直接把字段铺在顶层
        val d = json.optJSONObject("data") ?: json
        val msg = d.optString("msg").ifEmpty { json.optString("msg") }
        if (code !in 200..299) return Identities(err = msg.ifEmpty { "加载失败（HTTP $code）" })
        val arr = d.optJSONArray("platforms") ?: json.optJSONArray("platforms")
        val out = ArrayList<Identity>()
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val k = o.optString("key")
                if (k.isEmpty()) continue
                val bound = o.optBoolean("bound", false)
                out.add(
                    Identity(
                        key = k,
                        name = o.optString("name").ifEmpty { k },
                        provider = o.optString("provider").ifEmpty { k },
                        bound = bound,
                        nickname = o.optString("nickname"),
                        boundAt = o.optString("bound_at"),
                        canBind = o.optBoolean("can_bind", !bound),
                        canUnbind = o.optBoolean("can_unbind", bound)
                    )
                )
            }
        }
        if (out.isEmpty()) {
            // 老节点兜底：`wechat` / `qq` 两个对象（只有绑定状态，没有 can_*）
            fun legacy(key: String, name: String): Identity? {
                val o = d.optJSONObject(key) ?: return null
                val b = o.optBoolean("bound", false)
                return Identity(key, name, key, b, o.optString("nickname"),
                                o.optString("bound_at"), !b, b)
            }
            legacy("wechat", "微信")?.let { out.add(it) }
            legacy("qq", "QQ")?.let { out.add(it) }
            if (out.isEmpty()) return Identities(err = msg.ifEmpty { "没拿到第三方账号信息" })
        }
        return Identities(
            platforms = out,
            // 后端 `email` 是个对象（{bound,value,placeholder…}），老节点是字符串 —— 两种都读
            email = d.optJSONObject("email")?.optString("value").orEmpty()
                .ifEmpty { d.optString("email") },
            err = ""
        )
    }

    /**
     * 开始绑定某个平台：`GET /v1/auth/social/bind/start?type=<key>`。
     *
     * 拿到 `url` 后由界面用 **Custom Tabs** 打开（失败退回 `ACTION_VIEW`），
     * 千万别内嵌 WebView（微信/抖音在 WebView 里一律授权失败）。
     * 平台回调后端，后端 302 回 `aevis://bind?src=wx&ok=1`，由 MainActivity 接。
     *
     * ⚠️ **QQ 不走这条**（后端直接 4301）—— QQ 还是老路 `/v1/auth/qq/bind-session`。
     */
    data class BindStart(
        val url: String = "",
        val name: String = "",
        val key: String = "",
        val code: Int = 0,
        val err: String = ""
    ) {
        val ok: Boolean get() = url.isNotEmpty()
    }

    fun socialBindStart(type: String): BindStart {
        val t = token() ?: return BindStart(err = "还没登录")
        val q = runCatching { URLEncoder.encode(type, "UTF-8") }.getOrDefault(type)
        val (code, json) = runCatching { get("/v1/auth/social/bind/start?type=" + q, t) }
            .getOrElse { return BindStart(err = "网络异常，检查一下网络再试") }
        val body = json.optJSONObject("data") ?: json
        val url = body.optString("url").ifEmpty { json.optString("url") }
        val name = body.optString("name").ifEmpty { json.optString("name") }
        val msg = body.optString("msg").ifEmpty { json.optString("msg") }
        val bcode = body.optInt("code", json.optInt("code", 0))
        if (code !in 200..299) return BindStart(err = msg.ifEmpty { "网络异常（HTTP $code）" })
        if (url.isEmpty()) {
            return BindStart(
                code = bcode,
                err = when (bcode) {
                    4301 -> "QQ 绑定暂不支持在 App 内完成，先去网页版绑定吧"
                    4041 -> "这是最后一个登录方式，不能动"
                    else -> msg.ifEmpty { "暂时绑不了，稍后再试" }
                }
            )
        }
        return BindStart(url = url, name = name, key = body.optString("type"))
    }

    /** 解绑结果。`code` 是后端 body 里的业务码（HTTP 仍是 200）。*/
    data class UnbindResult(val ok: Boolean, val code: Int = 0, val msg: String = "")

    /**
     * 解绑一个第三方平台：`POST /v1/auth/unbind {"provider": <identities 里的原值>}`。
     *
     * 错误码（HTTP 200，看 body.code）：
     * `4041` 最后一种不能解 / `4044` 要先绑真实邮箱 / `4045` 要先过邮箱验证码 /
     * `4040` provider 非法。
     */
    fun unbind(provider: String, code: String = ""): UnbindResult {
        val t = token() ?: return UnbindResult(false, 0, "还没登录")
        val body0 = JSONObject().put("provider", provider)
        // 有真实邮箱的账号解绑第三方要邮箱验证码（后端 4045 会要），没有就不传
        if (code.isNotBlank()) body0.put("code", code.trim())
        val (http, json) = runCatching { post("/v1/auth/unbind", body0, t) }
            .getOrElse { return UnbindResult(false, 0, "网络异常，检查一下网络再试") }
        val d = json.optJSONObject("data") ?: json
        val bcode = when {
            d.has("code") -> d.optInt("code", 0)
            json.has("code") -> json.optInt("code", 0)
            else -> 0
        }
        val msg = d.optString("msg").ifEmpty { json.optString("msg") }
        if (http !in 200..299) {
            return UnbindResult(false, http, msg.ifEmpty { "网络异常（HTTP $http）" })
        }
        val ok = if (d.has("ok")) d.optBoolean("ok", false) && (bcode == 0 || bcode == 200)
                 else bcode == 0 || bcode == 200
        if (ok) {
            runCatching { identitiesTick.intValue++ }
            return UnbindResult(true)
        }
        return UnbindResult(false, bcode, unbindMsg(bcode, msg))
    }

    /**
     * 给**当前账号自己的邮箱**发一枚验证码（`{"self": true}`）。
     *
     * 解绑微信/QQ（以及有真实邮箱时的聚合平台）要邮箱验证码，但客户端只拿得到
     * 打码地址（`a***@x.com`），拼不回去 —— 所以让服务端按 uid 取真实地址发。
     */
    fun sendEmailCodeSelf(): AuthResult {
        // 要 Bearer（后端按 uid 取真实邮箱），所以不能走 simple()
        val t = token() ?: return AuthResult(false, "还没登录")
        val (code, json) = runCatching {
            post("/v1/auth/email/code", JSONObject().put("self", true), t)
        }.getOrElse { return AuthResult(false, "网络异常，检查一下网络再试") }
        if (code !in 200..299) {
            return AuthResult(false, json.optString("msg").ifEmpty { "网络异常（HTTP $code）" }, code)
        }
        val biz = json.optInt("code", 200)
        val okFlag = json.optBoolean("ok", biz == 200)
        if (!okFlag && biz != 0 && biz != 200) {
            return AuthResult(false, json.optString("msg").ifEmpty { "验证码没发出去，稍后再试" }, biz)
        }
        return AuthResult(true)
    }

    /** 解绑失败的中文说法（后端也会给 msg，它为空/英文时按码兜底）。*/
    private fun unbindMsg(code: Int, msg: String): String {
        if (msg.isNotBlank() && msg != "ok" && msg != "success") return msg
        return when (code) {
            4041 -> "这是最后一个登录方式，解绑后就登不进来了"
            4044 -> "先换绑一个真实邮箱，再来解绑"
            4045 -> "要先完成邮箱验证码校验"
            4040 -> "这个平台不支持解绑"
            else -> "解绑没成功，稍后再试"
        }
    }

    /**
     * 绑定 / 解绑成功后自增（2026-12-10）。
     *
     * 账号页 `LaunchedEffect(这个值)` 订阅它 —— `aevis://bind` 回跳时 Activity 不重建，
     * 不通知就只能看到旧状态（刚绑好还写着「未绑定」）。
     */
    val identitiesTick = androidx.compose.runtime.mutableIntStateOf(0)

    // ---------------- 微信扫码登录（2026-11-14）----------------
    // 后端 /v1/auth/wx/qr/create 出 ticket + 小程序码 PNG，App 轮 /poll 拿 token。
    // 之前安卓这两个入口只是说明弹窗（不装作能用），现在真接上。

    data class WxQr(val ticket: String, val imageUrl: String, val jumpUrl: String,
                    val err: String = "")

    /** 拿一张新的小程序码。err 非空表示这条路当下不可用，界面如实说。 */
    fun wxQrCreate(): WxQr {
        val (code, json) = post("/v1/auth/wx/qr/create", JSONObject(), null)
        if (code !in 200..299) return WxQr("", "", "", "网络异常（HTTP $code）")
        val d = json.optJSONObject("data") ?: json
        if (!d.optBoolean("ok", false)) {
            return WxQr("", "", "",
                d.optString("msg").ifEmpty { "微信登录暂不可用" })
        }
        return WxQr(d.optString("ticket"), d.optString("image_url"),
                    d.optString("jump_url"))
    }

    /** 轮询结果：status = pending / ok / expired / err */
    data class WxPoll(val status: String, val token: String = "",
                      val email: String = "", val uid: String = "",
                      val msg: String = "")

    fun wxQrPoll(ticket: String): WxPoll {
        val (code, json) = post("/v1/auth/wx/qr/poll",
                                JSONObject().put("ticket", ticket), null)
        if (code !in 200..299) return WxPoll("err", msg = "网络异常（HTTP $code）")
        val d = json.optJSONObject("data") ?: json
        if (!d.optBoolean("ok", false)) {
            val m = d.optString("msg")
            return WxPoll(if (m.contains("过期")) "expired" else "err", msg = m)
        }
        return if (d.optString("status") == "ok") {
            WxPoll("ok", d.optString("token"), d.optString("email"),
                   d.optString("uid"))
        } else {
            WxPoll("pending")
        }
    }

    /** 拉二维码图片（小程序码）。相对路径补上当前线路。 */
    fun loadQrBitmap(url: String): android.graphics.Bitmap? {
        if (url.isEmpty()) return null
        val full = if (url.startsWith("http")) url else baseUrl() + url
        val bytes = Http.bytes(full, 10000, 15000) ?: return null
        return runCatching {
            android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        }.getOrNull()
    }

    // ---------------- 账号 / 站内信 / 商城（2026-11-14 补）----------------
    //
    // 用户：「这个账号的头像也不行，名称也不行，都没接入，通知也不行」
    // → 之前「我」页拿 email 首字母当头像、UID 当名字，其实 `/v1/me` 一直有
    //   `nickname` / `avatar`（`/v1/me/profile` 还能改），只是从来没调过。

    data class MeInfo(val nickname: String, val avatar: String, val email: String,
                      val uid: String, val membership: String,
                      // 语音音色（2026-11-16）：后端给了就用它念，没给就退到 /v1/tts/voices 第一个
                      val voice: String = "")

    /** 2026-12-19：改个人资料（只支持 nickname、avatar）—— POST /v1/me/profile。 */
    fun saveProfile(nickname: String, avatar: String): AuthResult {
        val (code, json) = post("/v1/me/profile",
            JSONObject().put("nickname", nickname).put("avatar", avatar), token())
        if (code !in 200..299) return AuthResult(false, json.optString("msg").ifEmpty { "网络异常（$code）" }, code)
        val biz = json.optInt("code", 200)
        if (biz != 200 && biz != 0) return AuthResult(false, json.optString("msg").ifEmpty { "保存失败" }, biz)
        return AuthResult(true)
    }

    fun me(): MeInfo? {
        val t = token() ?: return null
        val (code, json) = get("/v1/me", t)
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: return null
        if (!d.optBoolean("ok", false)) return null
        val mem = d.optJSONObject("membership")?.optString("plan").orEmpty()
        return MeInfo(
            d.optString("nickname"), d.optString("avatar"),
            d.optString("email"), d.optString("uid"), mem,
            d.optString("voice").ifBlank { d.optString("tts_voice") }
        )
    }

    /** 站内信。后端用的是 `X-Account` 头（不是 Bearer），别的模块都这么认。 */
    data class InboxItem(val id: Int, val title: String, val body: String,
                         val read: Boolean, val createdAt: String)

    fun inbox(): Pair<List<InboxItem>, Int> {
        val acc = email()
        if (acc.isEmpty()) return emptyList<InboxItem>() to 0
        val (code, json) = getWith("/v1/inbox/list", mapOf("X-Account" to acc), null)
        if (code !in 200..299) return emptyList<InboxItem>() to 0
        val d = json.optJSONObject("data") ?: return emptyList<InboxItem>() to 0
        val arr = d.optJSONArray("rows") ?: return emptyList<InboxItem>() to d.optInt("unread")
        val out = ArrayList<InboxItem>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(
                InboxItem(
                    o.optInt("id"), o.optString("title"), o.optString("body"),
                    o.optBoolean("read") || o.optBoolean("claimed"),
                    o.optString("created_at")
                )
            )
        }
        return out to d.optInt("unread")
    }

    // ---------------- 墨点扫码充值（2026-11-18，181）----------------

    /** 二维码下单结果。*/
    data class QrOrder(
        val orderNo: String,
        val amountYuan: String,
        val points: Int,
        val qrContent: String,
        /// 2026-12-09 支付分链：`alipay` = 支付宝 H5（App 内**外跳**，不出码）；
        /// `epay` = 聚合短链（扫同一张码，按 UA 出微信码）；空 = 老服务端。
        val channel: String = "",
        /// 支付宝 H5 链接（`https://openapi.alipay.com/gateway.do?...`）。**只给
        /// `Intent.ACTION_VIEW`**，绝不用 WebView 加载（支付宝会拒付）。
        val payUrl: String = ""
    ) {
        /** 支付宝单：不出二维码，直接交给支付宝 App。*/
        val isAlipay: Boolean get() = channel.equals("alipay", ignoreCase = true)

        /**
         * 真正要编码进二维码的内容。2026-12-09 的口径：
         *   · `alipay` → 空串（收银台 HTTPS 链接画成码，支付宝扫出来只会提示
         *     「请用浏览器打开」，这就是用户投诉的那个坑）；
         *   · `epay`   → 网关码 `qrContent` 优先，退聚合短链；
         *   · 空 channel（老服务端）→ 原样沿用。
         */
        val qrContentForScan: String get() = when {
            isAlipay -> ""
            qrContent.isNotBlank() -> qrContent
            else -> payUrl
        }
    }

    /**
     * `POST /v1/points/recharge/qr` —— 拿二维码内容（不跳浏览器）。
     * 失败返回 null，原因写进 [lastPayError]（网关原话，例如「下单频率过快」）。
     *
     * 2026-12-09：老端点只给码、**不认 pay_type 分流**，新后端里已经下线（405/404）。
     * 所以这里先打老的，拿不到 `data`（下线 / 没给码）就退回
     * `POST /v1/points/recharge`（按 pay_type 真分支付宝 / 微信，返回 `channel`）。
     */
    fun rechargeQr(pkg: String, type: String = "wxpay"): QrOrder? {
        lastPayError = ""
        val body = JSONObject()
            .put("pkg", pkg).put("type", type).put("pay_type", type)
            // 支付宝要手机站 H5 才能唤起支付宝 App；后端按这个字段判 pc=False
            .put("platform", "android")
        val (c, j) = post("/v1/points/recharge/qr", body, token())
        if (c in 200..299) {
            val code = j.optInt("code", -1)
            if (code == 200 || code == 0) {
                val d = j.optJSONObject("data")
                if (d != null) {
                    val qr = d.optString("qrContent").ifBlank { d.optString("qrcode") }
                    val url = d.optString("payurl").ifBlank { d.optString("payUrl") }
                        .ifBlank { d.optString("pay_url") }
                    if (qr.isNotBlank() || url.isNotBlank()) {
                        return QrOrder(
                            d.optString("orderNo"), d.optString("amountYuan"),
                            d.optInt("points"), qr,
                            channel = channelOf(d), payUrl = url
                        )
                    }
                }
            }
        }
        // 老端点不可用 → 新契约
        return rechargeOrder(pkg, type)
    }

    /**
     * `POST /v1/points/recharge`（2026-12-09 后端已按 `pay_type` 分流）。
     * 返回同一种 [QrOrder]，老调用点不用改。
     */
    fun rechargeOrder(pkg: String, type: String = "wxpay"): QrOrder? {
        lastPayError = ""
        val (c, j) = post(
            "/v1/points/recharge",
            JSONObject().put("package", pkg).put("pkg", pkg).put("pay_type", type)
                .put("platform", "android"),
            token()
        )
        if (c !in 200..299) { lastPayError = friendlyError(c, j.optString("msg")); return null }
        val code = j.optInt("code", -1)
        if (code != 200 && code != 0) {
            lastPayError = j.optString("msg").ifBlank { "下单失败" }
            return null
        }
        val d = j.optJSONObject("data") ?: run { lastPayError = "返回格式不对"; return null }
        // 支付宝单没有二维码，只有 H5 链接 —— 只认链接存在与否
        val url = d.optString("pay_url").ifBlank { d.optString("payUrl") }
        val link = d.optString("pay_link").ifBlank { d.optString("payLink") }
        val qr = d.optString("qrcode").ifBlank { d.optString("qrContent") }
        if (url.isBlank() && link.isBlank() && qr.isBlank()) {
            lastPayError = "没拿到支付链接"; return null
        }
        return QrOrder(
            d.optString("orderNo").ifBlank { d.optString("order_id") },
            d.optString("amountYuan").ifBlank {
                "%.2f".format(java.util.Locale.US, d.optInt("amountCents") / 100.0)
            },
            d.optInt("points"), qr.ifBlank { link },
            channel = channelOf(d), payUrl = url.ifBlank { link }
        )
    }

    /** `channel` / `pay_channel` 两种写法都兼容（2026-12-09 后端下发 `channel`）。*/
    private fun channelOf(d: JSONObject): String =
        d.optString("channel").ifBlank { d.optString("pay_channel") }

    /** 会员扫码下单（2026-11-18，182）：`POST /v1/pay/member/qr {plan}`。*/
    data class MemberQr(
        val orderNo: String, val plan: String, val days: Int,
        val amountYuan: String, val qrContent: String
    )

    fun memberQr(plan: String): MemberQr? {
        lastPayError = ""
        val (c, j) = post("/v1/pay/member/qr", JSONObject().put("plan", plan), token())
        if (c !in 200..299) { lastPayError = friendlyError(c, j.optString("msg")); return null }
        val code = j.optInt("code", -1)
        if (code != 200 && code != 0) {
            lastPayError = j.optString("msg").ifBlank { "下单失败" }
            return null
        }
        val d = j.optJSONObject("data") ?: run { lastPayError = "返回格式不对"; return null }
        val qr = d.optString("qrContent")
        if (qr.isBlank()) { lastPayError = "没拿到二维码内容"; return null }
        return MemberQr(
            d.optString("orderNo"), d.optString("plan"), d.optInt("days"),
            d.optString("amountYuan"), qr
        )
    }

    /** `GET /v1/points/recharge/<no>` —— 读 `status`（没有就退 `state`）。*/
    fun rechargeStatus(orderNo: String): Pair<String, Int> {
        val (c, j) = get("/v1/points/recharge/" + URLEncoder.encode(orderNo, "UTF-8"), token())
        if (c !in 200..299) return "" to 0
        val d = j.optJSONObject("data") ?: return "" to 0
        val st = d.optString("status").ifBlank { d.optString("state") }
        return st to d.optInt("points")
    }

    /** 只取未读数（2026-11-16，104）：底部 tab 红点用，不拉整表。*/
    // ---------------- 模型统计 / 天气（2026-11-16，109） ----------------

    data class Bucket(val ok: Int, val fail: Int) {
        val total: Int get() = ok + fail
    }

    data class LlmStat(
        val model: String,
        val calls: Int,
        val fails: Int,
        val avgMs: Long,
        val buckets: List<Bucket>
    ) {
        fun successRate(): Double = if (calls <= 0) 0.0
        else (calls - fails).toDouble() / calls
    }

    /**
     * 近 30 分钟按模型聚合。服务端没上线/没数据 → 返回 null（界面显示 `—`，**不造假**）。
     * 期望结构：`{"code":0,"data":{"models":[{"model":"gpt-4o","calls":10,"fails":2,
     *            "avg_ms":3300,"buckets":[{"ok":3,"fail":1},…]}]}}`
     */
    fun llmStats(): List<LlmStat>? {
        val t = token() ?: return null
        val (c, j) = get("/v1/llm/stats", t)
        if (c !in 200..299) return null
        val arr = j.optJSONObject("data")?.optJSONArray("models") ?: return null
        if (arr.length() == 0) return emptyList()
        val out = ArrayList<LlmStat>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val bs = ArrayList<Bucket>()
            val ba = o.optJSONArray("buckets")
            if (ba != null) for (k in 0 until ba.length()) {
                val b = ba.optJSONObject(k) ?: continue
                bs.add(Bucket(b.optInt("ok"), b.optInt("fail")))
            }
            out.add(
                LlmStat(
                    o.optString("model"),
                    o.optInt("calls"),
                    o.optInt("fails"),
                    o.optLong("avg_ms"),
                    bs
                )
            )
        }
        return out
    }

    // ---------------- 模型状态：/v1/relay/status（110，官网 /status 同源） ----------------

    /**
     * 一个模型的状态块。字段名严格照接口，**不要改语义**：
     * `ping`（毫秒，可空）/ `uptime24`（0–1，可空）/ `beats`（近 24 小时，50 个 30 分钟槽，1 绿 0 红）。
     */
    data class RelayModel(
        val model: String,
        val name: String,
        val vendor: String,
        val ping: Long?,          // null = 没测到
        val uptime24: Double?,    // null = 没数据
        val beats: List<Int>,
        val matched: Boolean,
        val note: String
    )

    /**
     * `/v1/relay/status` 的**进程内缓存**（2026-11-16，115）。
     *
     * 返回体 ~13KB、30+ 个模型，服务状态页每次进来都全量拉一遍既慢又费流量；
     * 5 分钟内直接给缓存，用户点「刷新」才 `force = true` 重新请求。
     */
    @Volatile
    private var relayCache: List<RelayModel>? = null
    @Volatile
    private var relayCacheAt: Long = 0L
    private const val RELAY_TTL = 5 * 60_000L

    /** 只读缓存（不发起请求）—— 页面第一帧就该拿它渲染。 */
    fun relayStatusCached(): List<RelayModel>? = relayCache

    fun relayStatus(force: Boolean = false): List<RelayModel>? {
        val now = System.currentTimeMillis()
        val hit = relayCache
        if (!force && hit != null && now - relayCacheAt < RELAY_TTL) return hit
        val fresh = fetchRelayStatus() ?: return hit
        relayCache = fresh
        relayCacheAt = now
        return fresh
    }

    private fun fetchRelayStatus(): List<RelayModel>? = runCatching {
        val (c, j) = get("/v1/relay/status", token())
        if (c !in 200..299) return null
        val arr = j.optJSONObject("data")?.optJSONArray("models") ?: return null
        val out = ArrayList<RelayModel>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val beats = ArrayList<Int>()
            o.optJSONArray("beats")?.let { ba ->
                for (k in 0 until ba.length()) beats.add(ba.optInt(k))
            }
            out.add(
                RelayModel(
                    model = o.optString("model"),
                    name = o.optString("name").ifBlank { o.optString("model") },
                    vendor = o.optString("vendor"),
                    ping = if (o.isNull("ping")) null else o.optLong("ping"),
                    uptime24 = if (o.isNull("uptime24")) null else o.optDouble("uptime24"),
                    beats = beats,
                    matched = o.optBoolean("matched", true),
                    note = o.optJSONObject("relay")?.optString("note").orEmpty()
                )
            )
        }
        out
    }.getOrNull()

    /** 天气（现实感知用）。拿不到返回 null（整行不显示，不显示 `--`）。*/
    data class Weather(val temp: Double, val desc: String, val humidity: Int, val wind: Double)

    /**
     * 天气（现实感知 / 聊天注入用）。拿不到返回 null（不编假天气）。
     *
     * 1.1.120：`quick = true` 走 [Http.exec] 的 2s 硬超时客户端，只打当前活跃线路一次 ——
     * 天气是"有就用、没有就算"的附加信息，绝不能把发消息拖住。
     */
    fun weather(lat: Double, lon: Double, quick: Boolean = true): Weather? = runCatching {
        val path = "/v1/weather?lat=$lat&lon=$lon"
        val (c, j) = if (quick) {
            val host = activeHost ?: endpoints().firstOrNull()?.host ?: return null
            val headers = HashMap<String, String>()
            token()?.takeIf { it.isNotEmpty() }?.let { headers["Authorization"] = "Bearer $it" }
            val r = Http.exec("GET", host + path, null, headers, quick = true)
            r.code to runCatching { JSONObject(r.body) }
                .getOrElse { JSONObject().put("msg", r.body.take(200)) }
        } else {
            get(path, token())
        }
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: return null
        val desc = d.optString("desc")
        if (desc.isBlank()) return null
        Weather(d.optDouble("temp"), desc, d.optInt("humidity"), d.optDouble("wind"))
    }.getOrNull()

    fun inboxUnread(): Int = runCatching { inbox().second }.getOrDefault(0)

    /** 标记站内信已读（`POST /v1/inbox/read`，同样用 `X-Account`）。*/
    fun inboxMarkRead(): Boolean = runCatching {
        val acc = email()
        if (acc.isEmpty()) return false
        val (c, j) = postWith("/v1/inbox/read", JSONObject(), mapOf("X-Account" to acc), null)
        c in 200..299 && j.optInt("code", 0) == 0
    }.getOrDefault(false)

    /** 人设广场一条（公开资源目录）。后端 `persona_public` 的真实字段：
     *  `tagline`（一句话）/ `avatar_url` / `adopt_count`（被下载导入次数）/ `is_official`。
     *
     * 2026-12-11 广场重做（对齐 iOS）：后端每行多了 `author`（打码作者名，官方是「官方」）、
     * `cover_url`、`created_at`；正文由 `personality` + `appearance` + `worldview` 拼成。
     * **四个字段都给默认值** —— 老缓存 / 老后端缺字段时不至于渲染成空白，也不会动到别处的构造点。
     * 注意 `post` 开头那行"relation" 是老字段，保持位置不变（PlazaCache 用位置参数构造）。*/
    data class Persona(val id: String, val name: String, val tagline: String,
                       val avatar: String, val adopt: Int, val official: Boolean,
                       val relation: String,
                       /** 作者显示名（后端 `author`，如 `3**`；官方为「官方」）。空 = 后端没给。*/
                       val author: String = "",
                       /** 封面图（`cover_url`）：列表 3:4 大图用，空就退回 `avatar`。*/
                       val cover: String = "",
                       /** 人设正文（personality + appearance + worldview，`\n` 分隔）。*/
                       val body: String = "",
                       /** 上架时间（`created_at` 原样字符串），「最新」排序用。*/
                       val createdAt: String = "")

    /**
     * 一行人设 JSON → [Persona]（`/v1/psquare/list`、`/v1/psquare/mine` 同一套字段）。
     * 抽出来是为了两个解析点（`personas()` / `personasChecked()`）不再各写一遍、
     * 以后加字段只改这一处。
     */
    private fun personaRow(o: JSONObject): Persona {
        // 正文：后端把人设拆成三段，详情页要的是一段连续文字 —— 空段落直接跳过。
        val body = listOf(
            o.optString("personality"),
            o.optString("appearance"),
            o.optString("worldview")
        ).filter { it.isNotBlank() }.joinToString("\n")
        return Persona(
            id = o.optString("id"),
            name = o.optString("name"),
            tagline = o.optString("tagline").ifEmpty { o.optString("personality") },
            avatar = o.optString("avatar_url").ifEmpty { o.optString("avatar") },
            adopt = o.optInt("adopt_count"),
            official = o.optInt("is_official") == 1,
            relation = o.optString("relation"),
            author = o.optString("author"),
            cover = o.optString("cover_url").ifEmpty { o.optString("cover") },
            body = body,
            createdAt = o.optString("created_at")
        )
    }

    /**
     * 通讯录/会话列表真正该显示的人（2026-11-15 建；1.1.120 保留给 REST 兼容，
     * UI 侧一律走 `PersonaLib.localList()`）。
     *
     * 🔴 原来的坑：云端"我发布的"那份是服务端账号下所有角色，不是"我导入的"；
     *    且下载计数只 +1、**没有关系表** —— 真正的关系一直只存在本地。
     *    结果曾把账号下所有人设全列进通讯录（用户：「你怎么给我把所有的人都加进来了」）。
     *
     * 现在的口径：**有联系的人才算联系人** ——
     *   · 本地导入过的（`adoptedIds`）
     *   · 或者已经聊过的（本地有会话记录）
     * 两个都空（全新账号）才回落到列表前 20 个，免得空着一屏没法开始。
     */
    fun contacts(): List<Persona> {
        val all = personas()
        if (all.isEmpty()) return emptyList()
        val adopted = adoptedIds()
        val mine = all.filter { p ->
            adopted.contains(p.id) || loadConv(p.id).isNotEmpty()
        }
        return if (mine.isEmpty()) all.take(20) else mine
    }

    /**
     * 广场公开目录（**可下载的资源目录**，不是"我的人设"）。
     *
     * 1.1.120：「自家角色」不再从云端拉 —— 云端「我发布的」那一路已删除，
     * 只保留这一个公开列表给广场浏览 / 下载导入用。点导入后写进 `LocalPersonaStore`，
     * 之后改名 / 改正文 / 改头像 / 删除全在本地，跟服务端没关系。
     */
    fun personas(): List<Persona> {
        val path = "/v1/psquare/list"
        val (code, json) = getWith(path, mapOf("X-Account" to email()), token())
        if (code !in 200..299) return emptyList()
        val d = json.optJSONObject("data") ?: return emptyList()
        val arr = d.optJSONArray("rows") ?: d.optJSONArray("items") ?: return emptyList()
        val out = ArrayList<Persona>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(personaRow(o))
        }
        return out
    }

    // 1.1.120：云端「我的人设」接口已删除 —— 自家角色只在本机，
    // 广场是公开资源目录，不承载个人角色。设置页的「从云端恢复人设」入口也一并撤了。

    // ---------------- 主动唤醒（2026-11-16，132）----------------
    //
    // 服务端契约（team-lead 定的）：
    //   POST /v1/proactive/pref    {enabled, persona_id, min_interval_min, daily_max, quiet_start, quiet_end}
    //   GET  /v1/proactive/pending?persona_id=…   → {items:[{id, persona_id, text, at}]}
    //   POST /v1/proactive/ack     {ids:[…]}
    // 失败一律**静默**（返回空/false），由下一次轮询自然重试，不弹错、不重试风暴。

    /**
     * 开/关某个角色的主动唤醒。
     * 2026-12-14 新默认：60 分钟一档 + 0~30 分钟抖动 / 每天 14 条 / 23-7 点免打扰
     * （用户口径「每天十几次」；老默认 30/5 服务端也会自动升级成这套）。
     */
    fun proactivePref(
        enabled: Boolean,
        pid: String,
        minIntervalMin: Int = 60,
        dailyMax: Int = 14,
        quietStart: Int = 23,
        quietEnd: Int = 7
    ): Boolean {
        val b = JSONObject().put("enabled", enabled)
        if (enabled) {
            b.put("persona_id", pid)
                .put("min_interval_min", minIntervalMin)
                .put("daily_max", dailyMax)
                .put("quiet_start", quietStart)
                .put("quiet_end", quietEnd)
        } else if (pid.isNotBlank()) {
            b.put("persona_id", pid)
        }
        val (code, json) = post("/v1/proactive/pref", b, token())
        return code in 200..299 && json.optInt("ok", 0) == 1
    }

    data class ProactiveMsg(val id: Long, val pid: String, val text: String)

    /** 拉某个角色待投递的主动消息（只拉当前打开的角色）。失败返回空列表。*/
    fun proactivePending(pid: String): List<ProactiveMsg> {
        if (token() == null || pid.isBlank()) return emptyList()
        val q = runCatching { java.net.URLEncoder.encode(pid, "UTF-8") }.getOrDefault(pid)
        val (code, json) = get("/v1/proactive/pending?persona_id=$q", token())
        if (code !in 200..299) return emptyList()
        val arr = json.optJSONArray("items") ?: return emptyList()
        val out = ArrayList<ProactiveMsg>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val text = o.optString("text")
            if (text.isBlank()) continue
            out.add(
                ProactiveMsg(
                    id = o.optLong("id", 0L),
                    pid = o.optString("persona_id").ifBlank { pid },
                    text = text
                )
            )
        }
        return out
    }

    /** 投递确认（拿到的就别再推一次）。失败不管。*/
    fun proactiveAck(ids: List<Long>) {
        if (ids.isEmpty() || token() == null) return
        runCatching {
            val arr = org.json.JSONArray()
            ids.forEach { arr.put(it) }
            post("/v1/proactive/ack", JSONObject().put("ids", arr), token())
        }
    }

    // ---------------- 网易云（2026-11-14）----------------
    //
    // 搜索走网易的**明文**接口 `/api/search/get`（不需要 weapi 加密，
    // iOS 的 `NeteaseClient` 也是先试明文）。播放地址不让客户端直连：
    // 后端 `/v1/music/url` 带 `Cookie: os=ios` 代取，否则网易回 -110 风控。

    data class Track(val id: String, val name: String, val artist: String,
                     val album: String, val cover: String, val durationMs: Int,
                     val source: com.aevis.android.core.MusicSource =
                         com.aevis.android.core.MusicSource.NETEASE)

    fun searchMusic(keyword: String): List<Track> {
        val kw = keyword.trim()
        if (kw.isEmpty()) return emptyList()
        val q = URLEncoder.encode(kw, "UTF-8")
        val url = "https://music.163.com/api/search/get?s=$q&type=1&limit=20&offset=0"
        val text = try {
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 8000
                readTimeout = 12000
                setRequestProperty("User-Agent",
                    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
                        "(KHTML, like Gecko) Chrome/120.0 Safari/537.36")
                setRequestProperty("Referer", "https://music.163.com/")
                // 少了这个头网易回 -110（风控），跟后端注释里踩过的是同一个坑
                setRequestProperty("Cookie", "os=ios; appver=8.9.70")
            }
            conn.inputStream.bufferedReader().use { it.readText() }
        } catch (e: Exception) {
            throw IllegalStateException("网易云搜索失败（网络异常），检查一下网络", e)
        }
        val arr = runCatching {
            JSONObject(text).optJSONObject("result")?.optJSONArray("songs")
        }.getOrNull() ?: throw IllegalStateException("网易云搜索没有返回结果")

        val out = ArrayList<Track>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val artists = o.optJSONArray("artists")
            val names = ArrayList<String>()
            if (artists != null) {
                for (j in 0 until artists.length()) {
                    val a = artists.optJSONObject(j)?.optString("name").orEmpty()
                    if (a.isNotEmpty()) names.add(a)
                }
            }
            val albumObj = o.optJSONObject("album")
            val cover = albumObj?.optString("picUrl").orEmpty()
                .ifEmpty { artists?.optJSONObject(0)?.optString("img1v1Url").orEmpty() }
            out.add(
                Track(
                    o.optString("id"), o.optString("name"),
                    names.joinToString(" / "),
                    albumObj?.optString("name").orEmpty(),
                    cover, o.optInt("duration")
                )
            )
        }
        return out
    }

    // ---------------- 登录设备（2026-11-14）----------------

    data class Device(val token: String, val device: String, val ip: String,
                      val createdAt: String, val current: Boolean)

    fun sessions(): List<Device> {
        val t = token() ?: return emptyList()
        val (code, json) = get("/v1/auth/sessions", t)
        if (code !in 200..299) return emptyList()
        val arr = json.optJSONObject("data")?.optJSONArray("items") ?: return emptyList()
        val out = ArrayList<Device>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(
                Device(
                    o.optString("token"), o.optString("device_id"),
                    o.optString("ip"), o.optString("created_at"),
                    o.optBoolean("current")
                )
            )
        }
        return out
    }

    fun revokeSession(tok: String): Boolean {
        val t = token() ?: return false
        val (code, _) = post("/v1/auth/sessions/revoke",
                             JSONObject().put("token", tok), t)
        return code in 200..299
    }

    // ---------------- 广场资源「下载导入」（2026-12-10 改口径）----------------
    //
    // 用户：「人设广场其实就是下载导入，其他的也是」—— 广场是公开资源市场，
    // `adopt()` 只给服务端那一条目录 +1 计数（当作"被下载了一次"），
    // **不是领养关系**：真正的导入动作由 UI 调 `LocalPersonaStore.save(...)` 完成，
    // 导入后就是普通本地角色，能编辑 / 删除 / 聊天，跟服务端没有关系。

    private const val PREF_ADOPT = "aevis_adopted"

    fun adoptedIds(): Set<String> =
        prefs().getStringSet(PREF_ADOPT, emptySet())?.toSet() ?: emptySet()

    fun markAdopted(pid: String) {
        val cur = adoptedIds().toMutableSet()
        cur.add(pid)
        prefs().edit().putStringSet(PREF_ADOPT, cur).apply()
    }

    fun isAdopted(pid: String): Boolean = adoptedIds().contains(pid)

    /** 广场那条资源被调用方"下载导入"成功后，顺手给服务端计数 +1；失败不影响本地导入。*/
    fun adopt(pid: String): Boolean {
        val (code, json) = post("/v1/psquare/adopt", JSONObject().put("id", pid), token())
        if (code !in 200..299) return false
        val d = json.optJSONObject("data") ?: json
        return d.optBoolean("ok", json.optInt("code", 200) == 200)
    }

    // ---------------- 聊天（2026-11-15）----------------
    //
    // 走 `/v1/llm/chat`（认用户 token、按真实 token 扣墨点）。
    // ⚠️ 别改回 `/v1/chat/completions` —— 那条是给 sk- API Key 用的，**不扣费**。
    // 安卓以前**根本没有聊天页**，这是第一版。

    /**
     * 一条消息。role = "user" / "assistant" / "system"。
     *
     * `who`（2026-11-16）：群聊里要知道这句是**哪个人设**说的 ——
     * 单聊用不到，所以给了默认空串，所有老调用点一行都不用改。
     *
     * `img`（2026-11-16）：表情包消息。非空时表示这条不是文字，而是一张图
     * （`/v1/media/…` 相对路径）。这种消息**不能原样发给模型** ——
     * `chat()` 里会把它转成 `[发了一个表情包]` 的文字，否则接口直接 400。
     */
    data class Msg(
        val role: String,
        val content: String,
        val who: String = "",
        val img: String = "",
        /**
         * 「从上下文移除」（2026-11-16）：消息**还在聊天记录里看得见**，
         * 但组 `messages` 发给模型时会被过滤掉 —— 专门解决"上下文拥堵"。
         * 落盘写 `"x": "1"`，老数据没有这个键 → 默认 false。
         */
        val skip: Boolean = false,
        /**
         * 引用回复（2026-11-16）：把被引用的那条**缩略**存下来（前 40 字），
         * 显示在自己这条气泡上方。存文本而不是索引 —— 被引用的那条可能后来被删掉。
         */
        val quote: String = "",
        /**
         * 「TA 主动找你」的消息（2026-11-16，132）。
         * 落盘写 `"p": "1"`；老数据没有这个键 → 默认 false。
         */
        val proactive: Boolean = false,
        /**
         * 通话记录气泡（2026-12-19，对齐 iOS `Msg.call`）：JSON `{"status":"通话时长 00:12","seconds":12}`。
         * 为空 = 普通消息；非空时聊天页画成「电话图标 + 文字」的通话气泡，点一下重拨。
         */
        val call: String = ""
    )

    /**
     * 发一轮对话，返回助手回复。
     * 失败返回 null，错误信息放进 [lastChatError]（界面直接显示，不吞掉）。
     */
    @Volatile
    var lastChatError: String = ""

    /**
     * 上一轮对话**实际扣了多少墨点**（来自 `/v1/llm/chat` 的 `usage.points`）。
     * 接口没给就是 0。界面可以顺手显示，让用户看得见"钱花在哪"。
     */
    @Volatile
    var lastChatPoints: Double = 0.0

    /** 扣完还剩多少墨点（`usage.balance`）。`-1` = 这次没拿到。*/
    @Volatile
    var lastChatBalance: Int = -1

    /** 上一轮从哪个池扣的：`member` / `points`（`usage.charge_from`，空 = 服务端没给）。*/
    @Volatile
    var lastChargeFrom: String = ""

    /** 会员本周额度还剩多少（`usage.quota_left`）。`-1` = 没拿到。*/
    @Volatile
    var lastQuotaLeft: Int = -1

    /**
     * AI 操控手机最多几轮工具调用（2026-12-05）。
     * 每轮都是一次真实扣费请求，所以卡死在 5 轮 —— 够完成「读屏 → 点 → 读屏 → 确认」，
     * 又不至于让模型自己绕圈子把墨点刷光。
     */
    private const val MAX_TOOL_ROUNDS = 5

    /**
     * 发一轮对话，返回助手回复。
     * 失败返回 null，错误信息放进 [lastChatError]（界面直接显示，不吞掉）。
     *
     * 🔴 2026-11-16 修**最严重的一个 bug**：这里原来打的是 `/v1/chat/completions`，
     * 那是**给 sk- API Key 用的**公开链路，**完全不扣墨点** ——
     * 用户：「你这个（墨点）好像都没扣过我的，我靠」。
     * 扣费实现在 `/v1/llm/chat`（认用户 token，末尾 `_settle()` 按真实 token 扣，
     * 余额不足返回 402）。单聊、群聊、日记都走这个函数，所以改一处就全生效。
     */
    fun chat(
        model: String,
        history: List<Msg>,
        systemPrompt: String = "",
        /**
         * 2026-12-05：允许这一轮带 `tools`（AI 操控手机）。
         * **默认 false** —— 只有聊天页主动传 true。日记 / 主动消息 / 群聊这些
         * 「后台自己发起」的请求一律不带，免得模型在没人看着的时候动手。
         */
        allowTools: Boolean = false,
        /**
         * 2026-12-11：调用方已经按「轮」拼好、并且要原样发给模型的上下文条数。
         * `0` = 沿用 `ChatPrefs.ctxWindow`（老调用点行为不变）。
         *
         * 聊天页传 `ctxLimitOf()`（= max(ctxWindow, 20)）：微信模式下一条 AI 回复会被
         * 拆成 3-8 条独立消息落盘，12 条窗口只够 1 轮半 —— 这就是用户说的
         * 「上下文不是动态的 / 记不住」。调用方合并过同角色连发，窗口才代表「轮」。
         */
        ctxLimit: Int = 0
    ): String? {
        lastChatError = ""
        lastChatPoints = 0.0
        lastChatBalance = -1
        val arr = org.json.JSONArray()
        if (systemPrompt.isNotBlank()) {
            arr.put(JSONObject().put("role", "system").put("content", systemPrompt))
        }
        // 「从上下文移除」的消息（`skip = true`）**不发**给模型 ——
        // 用户长按选"从上下文移除"就是为了让它不再占 token、不再影响后续回答。
        // 注意：表情包/图片消息本来就转成占位文本，skip 判断放在转文本**之前**。
        // 上下文条数（2026-11-16）：只把最近 N 条发给模型，避免上下文越来越长、越来越贵。
        // 默认 12，跟改之前的行为一致（3–24 可调）。
        val win = if (ctxLimit > 0) ctxLimit else com.aevis.android.core.ChatPrefs.ctxWindow
        history.filter { !it.skip }.takeLast(win).forEach {
            arr.put(
                JSONObject().put("role", it.role).put(
                    "content",
                    // 表情包消息（`img` 非空）**必须转成文字**再发。
                    // 接口只吃 "content" 字符串，把空 content 或 URL 塞进去会被拒（400）。
                    if (it.img.isNotEmpty())
                        if (it.content == "[图片]") "[发了一张图片]" else "[发了一个表情包]"
                    else it.content
                )
            )
        }
        // 【现实感知】环境三件套（2026-11-16）：时间 / 电量 / 网络（+ 可选城市）。
        // 全都在发请求这一刻现取，**不做监听、不常驻**（省电）。
        // 拿不到的字段**不写**（服务端那边也是"没拿到就不写、不猜"）。
        val env = envJson()

        // 每次真正发请求前，把这次用的完整 system 报给后台（变了才发）
        runCatching { reportPrompt(systemPrompt) }

        val body = JSONObject()
            .put("model", model)
            .put("messages", arr)
            // 174：把"上下文上限"也告诉服务端（客户端已 takeLast 截断，这是让它可感知）
            // 字段名用 `ctx`（服务端文档里没找到正式的，先用这个；你确认后我改）
            .put("ctx", win)
            .put("stream", false)
            // 2026-12-05（1.1.118）：回复风格。`chat` = 微信短句 / `narrative` = 括号叙事。
            // 服务端已支持这个字段，端上只负责透传（不拼提示词，免得两端口径漂）。
            .put("output_style", com.aevis.android.core.ChatPrefs.outputStyle)
            .apply { if (env != null) put("env", env) }
            // 扣费来源（2026-11-16）：会员额度 / 墨点。
            // ⚠️ **只在用户显式选了「墨点优先」时才带这个字段** —— 默认（会员额度优先）就是
            // 服务端原来的行为，不带字段 = 老接口契约，避免服务端没上线时被未知字段打成 400。
            .apply {
                if (com.aevis.android.core.ChatPrefs.chargeSource == 1) {
                    put("charge_source", "points")
                }
            }

        // ---------------- AI 操控手机（2026-12-05，1.1.118）----------------
        //
        // **只有「AI 操控」开关打开 + 无障碍服务真的连着** 才把工具表塞进请求体。
        // 否则不带 —— 带了模型就会一直想动手，动不了还白花墨点。
        // 2026-12-31（2.0.11）：米家云端工具不依赖无障碍，但必须登录了米家账号才下发。
        // 2026-12-31（2.0.12）：健康数据工具同样不依赖无障碍，但必须已授予 Health Connect 只读权限且 AI 开关未关。
        val toolsOn = allowTools && (com.aevis.android.core.PhoneTools.available() || com.aevis.android.core.XiaomiCloud.isLoggedIn(appCtx) || com.aevis.android.core.HealthCenter.aiToolsReady(appCtx))
        if (toolsOn) body.put("tools", com.aevis.android.core.PhoneTools.spec())

        // 多轮循环：模型要动手 → 我们执行 → 把结果当 role:"tool" 回传 → 再问一次。
        // 最多 MAX_TOOL_ROUNDS 轮，防止模型来回刷（每轮都真扣墨点）。
        var rounds = 0
        while (true) {
            // ⚠️ 扣费的那条接口（别改回 /v1/chat/completions，那条不扣墨点）
            var (code, json) = post("/v1/llm/chat", body, token())

            // 自动换线（2026-11-16；118 收紧到 **连续 2 次**）：
            // 只在 `code <= 0`（连不上 / 超时）时触发 —— 402 余额不足、401 登录过期换线路也没用。
            // 118：不再粗暴翻转 `preferDirect`，而是把"记住的线路"丢掉，让下一次 `call()`
            // 重新竞速 —— 竞速会自己挑出最快且真的通的那条。
            if (code <= 0 &&
                com.aevis.android.core.ChatPrefs.autoLine &&
                lineFailStreak >= 2
            ) {
                activeHost = null
                activeAt = 0L
                lineFailStreak = 0
                val r2 = post("/v1/llm/chat", body, token())
                code = r2.first
                json = r2.second
            }

            if (code !in 200..299) {
                // 这条接口的错误结构是 `{"code":4011,"msg":"..."}`，**不是** `{"error":{...}}`
                val biz = json.optInt("code", code)
                val msg = json.optJSONObject("error")?.optString("message").orEmpty()
                    .ifBlank { json.optString("msg") }
                lastChatError = when {
                    code == 402 || biz == 402 || msg.contains("余额") || msg.contains("墨点") ->
                        "墨点不够了，去商城充值"
                    code == 401 || biz == 401 -> "登录过期，重新登录"
                    msg.isNotBlank() -> msg
                    else -> "请求失败（$code）"
                }
                return null
            }

            val choices = json.optJSONArray("choices")
            val msg = choices?.optJSONObject(0)?.optJSONObject("message")

            // ---- 模型要动手？执行完回传，再请求下一轮 ----
            val calls = msg?.optJSONArray("tool_calls")
            if (toolsOn && calls != null && calls.length() > 0) {
                if (rounds >= MAX_TOOL_ROUNDS) {
                    lastChatError = "AI 连续操作次数太多，先停一下"
                    return null
                }
                rounds++
                // assistant 那条（带 tool_calls）必须原样放回上下文，
                // 否则下一轮服务端会觉得「tool 消息没有对应的调用」而 400。
                arr.put(msg)
                for (i in 0 until calls.length()) {
                    val c = calls.optJSONObject(i) ?: continue
                    val id = c.optString("id")
                    val fn = c.optJSONObject("function")
                    val name = fn?.optString("name").orEmpty()
                    val rawArgs = fn?.optString("arguments").orEmpty()
                    val args = runCatching { JSONObject(rawArgs) }.getOrElse { JSONObject() }
                    // 前台可见提示（硬性要求：不能静默操控）
                    runCatching {
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            android.widget.Toast.makeText(
                                appCtx, "Aevis 正在替你操作：${toolLabel(name)}",
                                android.widget.Toast.LENGTH_SHORT
                            ).show()
                        }
                    }
                    val out = com.aevis.android.core.PhoneTools.exec(name, args)
                    arr.put(com.aevis.android.core.PhoneTools.toolMessage(id, out))
                }
                continue
            }

            val text = msg?.optString("content").orEmpty()
            // 这次扣了多少 / 还剩多少（有就记下来，界面可以顺手显示；没有就保持 0 / -1）
            val usage = json.optJSONObject("usage")
            if (usage != null) {
                lastChatPoints = usage.optDouble("points", 0.0)
                lastChatBalance = usage.optInt("balance", -1)
                // 2026-11-16：从哪个池扣的 / 本周会员额度还剩多少（服务端新加，拿不到就空着）
                lastChargeFrom = usage.optString("charge_from")
                lastQuotaLeft = usage.optInt("quota_left", -1)
            }
            if (text.isBlank()) {
                lastChatError = "模型没返回内容"
                return null
            }
            return text
        }
    }

    /** 工具名 → 给用户看的中文名（Toast 用，别让用户看到 `read_screen` 这种）。*/
    private fun toolLabel(name: String): String = when (name) {
        "tap" -> "点击"
        "swipe" -> "滑动"
        "back" -> "返回"
        "home" -> "回桌面"
        "recents" -> "最近任务"
        "type" -> "输入文字"
        "lock" -> "锁屏"
        "lock_app" -> "锁 App"
        "unlock_app" -> "解锁 App"
        "read_screen" -> "读取屏幕"
        "mihome_cloud_devices" -> "查看米家设备"
        "mihome_cloud_get" -> "读取米家设备属性"
        "mihome_cloud_set" -> "设置米家设备属性"
        "mihome_cloud_action" -> "执行米家设备动作"
        "get_health_summary" -> "读取健康摘要"
        "get_health_workouts" -> "读取运动记录"
        else -> name
    }

    /**
     * 上传一张图片（2026-11-16）。
     *
     * 走 `POST /v1/media`（multipart，字段名 `file`），返回服务端**相对路径**
     * （`/v1/media/xxx.jpg`）—— 这个路径就是消息里的 `img`，后面渲染/发给模型都用它。
     * 失败返回 null（调用方 Toast，不要把空消息塞进列表）。
     */
    fun uploadImage(ctx: android.content.Context, uri: android.net.Uri): String? {
        val bytes = runCatching {
            ctx.contentResolver.openInputStream(uri)?.use { it.readBytes() }
        }.getOrNull() ?: return null
        if (bytes.isEmpty()) return null

        val boundary = "----aevis" + System.currentTimeMillis()
        var conn: java.net.HttpURLConnection? = null
        return try {
            conn = (java.net.URL(baseUrl() + "/v1/media").openConnection()
                    as java.net.HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 20000
                readTimeout = 40000
                doOutput = true
                setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
                token()?.let { setRequestProperty("Authorization", "Bearer $it") }
            }
            conn.outputStream.use { out ->
                val head = ("--$boundary\r\n"
                        + "Content-Disposition: form-data; name=\"file\"; filename=\"upload.jpg\"\r\n"
                        + "Content-Type: image/jpeg\r\n\r\n").toByteArray()
                out.write(head)
                out.write(bytes)
                out.write("\r\n--$boundary--\r\n".toByteArray())
                out.flush()
            }
            val code = conn.responseCode
            val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
                ?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (code !in 200..299) return null
            // 后端可能回 {"path":...} / {"data":{"url":...}} / 直接一个字符串，都兜住
            val txt = body.trim()
            if (txt.startsWith("/")) return txt.trim('"')
            val j = runCatching { JSONObject(txt) }.getOrNull() ?: return null
            val d = j.optJSONObject("data")
            val candidates = listOf(
                d?.optString("path").orEmpty(), d?.optString("url").orEmpty(),
                j.optString("path"), j.optString("url"), j.optString("data")
            )
            candidates.firstOrNull { it.startsWith("/") || it.startsWith("http") }
        } catch (e: Exception) {
            null
        } finally {
            runCatching { conn?.disconnect() }
        }
    }

    // ---------------- 聊天云备份（2026-11-16）----------------
    //
    // 服务端：`GET /v1/chat/backup` 读、`POST /v1/chat/backup` 写（body `{"convs":{...}}`），
    // 一个账号一行**覆盖写**，上限 4MB（超了 413）。未登录返回 `{"code":4011,"msg":"请先登录"}`。
    //
    // 策略：**本地永远权威**。上行只在「本地有数据」时推，下行只在「本地一条会话都没有」时恢复
    // —— 否则换台手机一登录，云上的旧记录会把新聊的盖掉。

    /** 把本地**本账号**的会话打包成 `{ pid: [msg...] }`。*/
    fun packConvs(): JSONObject {
        val out = JSONObject()
        prefs().all.forEach { (k, v) ->
            if (v !is String || v.isBlank()) return@forEach
            val pid = pidOfConvKey(k) ?: return@forEach
            runCatching {
                out.put(pid, org.json.JSONArray(v))
            }
        }
        return out
    }

    /** 推一次云备份。失败返回 false（不抛 —— 备份失败不该影响聊天）。
     *
     * `allowEmpty`（2026-12-12）：删完最后一个会话后本地 `convs` 是空的，
     * 老逻辑直接 return true 不推 —— 结果云上那份原样留着，下次恢复又回来。
     * 删会话时必须带上它，让服务端也清空。
     */
    fun backupPush(allowEmpty: Boolean = false): Boolean {
        val convs = packConvs()
        if (convs.length() == 0 && !allowEmpty) return true
        val body = JSONObject().put("convs", convs)
        // 2026-12-12：把删过的 pid 一起报给服务端，服务端会从 payload 里摘掉，
        // 老客户端哪天又把整包推上去也不会让这些会话复活。
        val dead = deletedConvPids()
        if (dead.isNotEmpty()) {
            val arr = JSONArray()
            dead.takeLast(300).forEach { arr.put(it) }
            body.put("deleted", arr)
        }
        // 3.9MB 保险线：超过就先不传（服务端 4MB 会 413），别每次都白跑一趟
        if (body.toString().toByteArray().size > 3_900_000) return false
        val (code, json) = post("/v1/chat/backup", body, token())
        // 成功 = **HTTP 2xx 且 body.code == 0**（2026-11-16，92）。
        // 之前只看 2xx，服务端 502 兜底页/网关错误时会误判成"已同步"。
        val apiCode = json.optInt("code", -1)
        if (code in 200..299 && apiCode == 0) {
            lastBackupOkAt = System.currentTimeMillis()
            lastBackupBytes = body.toString().toByteArray().size.toLong()
            lastBackupError = ""
            return true
        }
        // 失败：HTTP 状态码 + 服务端 msg 都要留下（502 也原样显示）
        val srvMsg = json.optString("msg").orEmpty()
        // 413 = 云空间满了。服务端给的 msg 原样提示给用户（别吞成"备份失败"）。
        if (code == 413) {
            val msg = json.optString("msg").ifBlank { "空间满了，去云空间清理或扩容" }
            lastBackupError = msg
            runCatching {
                android.widget.Toast.makeText(appCtx, msg, android.widget.Toast.LENGTH_LONG).show()
            }
        } else {
            lastBackupError = buildString {
                append("HTTP ").append(code)
                if (code in 200..299 && apiCode >= 0) append(" · code ").append(apiCode)
                if (srvMsg.isNotBlank()) append(" · ").append(srvMsg)
            }
        }
        return false
    }

    /** 上一次备份失败的原因（413 = 空间满）。*/
    @Volatile
    var lastBackupError: String = ""

    /** 上一次成功同步的时间 / 大小（云空间页底部那行小字用）。*/
    @Volatile
    var lastBackupOkAt: Long = 0L

    @Volatile
    var lastBackupBytes: Long = 0L

    /** 30 秒内只推一次（每次发消息都推太费流量）。*/
    @Volatile
    private var lastBackupAt = 0L

    /** 绕过节流强制推一次（App 退到后台时用 —— 要离开了，不能再等 30 秒）。*/
    /** 有没有登录态（`token()` 是私有的，给 MainActivity 用这个）。*/
    fun tokenIsThere(): Boolean = runCatching { token() != null }.getOrDefault(false)

    fun backupPushNow() {
        lastBackupAt = System.currentTimeMillis()
        // 允许空包：全删光之后退到后台，也要把「什么都没了」这个状态推上去
        runCatching { backupPush(allowEmpty = true) }
    }

    fun backupPushThrottled() {
        val now = System.currentTimeMillis()
        if (now - lastBackupAt < 30_000L) return
        lastBackupAt = now
        backupPush()
    }

    // ---------------- 个人账号卡（2026-11-16，92）----------------
    //
    // `GET /v1/account/card` → { public_id, email, email_bound, bindings:[{provider,nickname}] }
    // public_id 是给别人看的「Aevis 号」，等宽大字展示 + 可复制。

    data class Binding(val provider: String, val nickname: String)

    data class AccountCard(
        val publicId: String,
        val email: String,
        val emailBound: Boolean,
        val bindings: List<Binding>,
        val nickname: String = "",
        val avatar: String = ""
    )

    fun accountCard(): AccountCard? {
        val t = token() ?: return null
        val (code, json) = get("/v1/account/card", t)
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: return null
        val arr = d.optJSONArray("bindings")
        val list = ArrayList<Binding>()
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                list.add(Binding(o.optString("provider"), o.optString("nickname")))
            }
        }
        return AccountCard(
            d.optString("public_id"),
            d.optString("email"),
            d.optBoolean("email_bound", false),
            list,
            d.optString("nickname"),
            d.optString("avatar")
        )
    }

    /**
     * 把**完整 system** 报给后台（2026-11-16，102）：`POST /v1/prompt/report`（Bearer）。
     *
     * 只在 **md5 变化时**才发（进程内缓存上次 hash），失败静默、绝不阻塞聊天。
     * 这样后台能看到喂给模型的整体提示词：人设 + 规则 + 状态 + 现实感知。
     */
    @Volatile
    private var lastPromptHash: String = ""

    fun reportPrompt(sys: String) {
        if (sys.isBlank()) return
        runCatching {
            val h = md5Hex(sys)
            if (h == lastPromptHash) return
            val (c, j) = post(
                "/v1/prompt/report",
                JSONObject()
                    .put("hash", h)
                    .put("sys", sys.take(60000))
                    .put("ver", com.aevis.android.BuildConfig.VERSION_CODE.toString()),
                token()
            )
            if (c in 200..299 && j.optInt("code", 0) == 0) lastPromptHash = h
        }
    }

    /** 简易 md5（只用于"内容有没有变"的判断）。*/
    private fun md5Hex(s: String): String = runCatching {
        val d = java.security.MessageDigest.getInstance("MD5")
            .digest(s.toByteArray(Charsets.UTF_8))
        d.joinToString("") { "%02x".format(it) }
    }.getOrDefault(s.hashCode().toString())

    /**
     * 崩溃上报（2026-11-16，101）：`POST /v1/crash`，**不需要登录**。
     * 服务端写 `/opt/aevis/logs/crash.log`。
     */
    fun postCrash(tag: String, stack: String, device: String): Boolean = runCatching {
        val body = JSONObject()
            .put("tag", tag)
            .put("stack", stack.take(20000))
            .put("ver", com.aevis.android.BuildConfig.VERSION_CODE.toString())
            .put("device", device)
        val (c, j) = post("/v1/crash", body, null)
        c in 200..299 && j.optInt("code", 0) == 0
    }.getOrDefault(false)

    /** 清空云端备份（2026-11-16）：`DELETE /v1/chat/backup`。成功返回 true。*/
    fun deleteBackup(): Boolean {
        val t = token() ?: return false
        var conn: java.net.HttpURLConnection? = null
        return try {
            conn = (java.net.URL(baseUrl() + "/v1/chat/backup").openConnection()
                    as java.net.HttpURLConnection).apply {
                requestMethod = "DELETE"
                connectTimeout = 12000
                readTimeout = 30000
                setRequestProperty("Authorization", "Bearer $t")
            }
            conn.responseCode in 200..299
        } catch (e: Exception) {
            false
        } finally {
            runCatching { conn?.disconnect() }
        }
    }

    /** 云上有几个会话（登录时用来问「云端有记录，恢复吗」）。失败/未登录返回 0。*/
    fun backupPeek(): Int = backupMeta()?.count ?: 0

    /**
     * 云备份的元信息（2026-11-16，116）。
     *
     * 服务端 `GET /v1/chat/backup` 现在除了 `convs` 还会带 `{count, bytes, at}`；
     * 老版本（或某些网关）可能只回 `convs`，所以这里两条路都兜：
     *   · `count` 没有就从 `convs.length()` 数；
     *   · `bytes` 没有就给 0（界面显示「大小未知」，不编数字）；
     *   · `at` 为 0 表示服务端没记时间 —— 这种情况不拿它跟本地比新旧。
     */
    data class BackupMeta(val count: Int, val bytes: Long, val at: Long)

    fun backupMeta(): BackupMeta? {
        if (token() == null) return null
        val (code, json) = get("/v1/chat/backup", token())
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        // 123：payload 也可能是**扁平 map**（没有 convs 这层），用同一套归一函数数会话
        val convs = com.aevis.android.core.ChatArchive.convsOf(json)
        val count = d.optInt("count", convs?.length() ?: 0)
        val bytes = d.optLong("bytes", 0L)
        var at = d.optLong("at", 0L)
        // 秒/毫秒：1.7e9 以前的量级只可能是秒
        if (at in 1..1_700_000_000L) at *= 1000L
        return BackupMeta(count, bytes, at)
    }

    /** 本账号最后一条聊天记录的时间（没有任何会话时返回 0）。*/
    fun lastLocalChatAt(): Long {
        var max = 0L
        val suffix = "#" + com.aevis.android.core.AccountScope.key(appCtx)
        prefs().all.forEach { (k, v) ->
            if (!k.startsWith("conv_at_") || !k.endsWith(suffix)) return@forEach
            val t = (v as? Long) ?: return@forEach
            if (t > max) max = t
        }
        return max
    }

    /**
     * 上次恢复失败的原因（2026-11-16，116）。
     *
     * `backupPull` 的返回值只有"恢复了几个"，失败全返回 0 ——
     * 界面没法告诉用户是没登录、网关 502 还是返回体不对。所以这里记一条人话。
     */
    @Volatile
    var lastRestoreError: String = ""
        private set

    /**
     * 取本账号的**恢复码**（2026-11-16，119）。
     *
     * `POST /v1/chat/recover/code`（带 Bearer）→ `{"code":"AE7K-3M9Q"}`。
     * ⚠️ 成功时 `code` 是**字符串**，失败时 `code` 是**数字**（404 之类）——
     * 所以不能按 `optInt("code") == 0` 判成功，得看它是不是"长得像恢复码"的串。
     */
    fun recoverCode(): String? {
        val (http, json) = post("/v1/chat/recover/code", JSONObject(), token())
        if (http !in 200..299) return null
        val d = json.optJSONObject("data")
        val candidates = listOf(
            d?.optString("code").orEmpty(),
            d?.optString("recover_code").orEmpty(),
            json.optString("code")
        )
        return candidates.firstOrNull { it.length >= 6 && it.any { ch -> ch.isLetter() } }
    }

    /** 一个恢复码对应的备份概要。`hasBackup = false` 表示码对但没备份。*/
    data class RecoverStat(val hasBackup: Boolean, val bytes: Long, val at: Long)

    /**
     * 查这个恢复码有没有备份（`POST /v1/chat/recover/stat`）。
     * 返回 `(stat, 错误文案)`：stat 为 null 时看第二项。
     */
    fun recoverStat(code: String): Pair<RecoverStat?, String> {
        val (http, json) = post(
            "/v1/chat/recover/stat", JSONObject().put("code", normCode(code)), null
        )
        if (http !in 200..299) return null to "网络异常（HTTP $http）"
        // 失败时服务端回 {"code":404,"msg":"恢复码不存在"} —— code 是数字
        val biz = json.optInt("code", 0)
        if (biz != 0 && !json.has("has_backup")) {
            return null to json.optString("msg").ifBlank { "恢复码不存在" }
        }
        val d = json.optJSONObject("data") ?: json
        val has = d.optBoolean("has_backup", false)
        val bytes = d.optLong("bytes", 0L)
        var at = parseIsoTime(d.optString("at"))
        if (at == 0L) {
            // 也兼容数字时间戳（秒/毫秒）
            val raw = d.optLong("at", 0L)
            at = if (raw in 1..1_700_000_000L) raw * 1000L else raw
        }
        return RecoverStat(has, bytes, at) to ""
    }

    /**
     * 用恢复码拉回完整备份（`POST /v1/chat/recover`）。
     * 返回 `(backupJson, 错误文案)`，backupJson 是 `{"convs":{…}}` 这种完整 JSON 串。
     */
    fun recoverPull(code: String): Pair<String, String> {
        val (http, json) = post(
            "/v1/chat/recover", JSONObject().put("code", normCode(code)), null
        )
        if (http !in 200..299) return "" to "网络异常（HTTP $http）"
        val biz = json.optInt("code", 0)
        val d = json.optJSONObject("data") ?: json
        val backup = d.optString("backup")
        if (backup.isBlank()) {
            val msg = json.optString("msg").ifBlank {
                if (biz == 404) "恢复码不存在" else "这个恢复码还没有备份"
            }
            return "" to msg
        }
        return backup to ""
    }

    /**
     * 恢复码归一（2026-11-16，122）。
     *
     * 服务端做的是 `replace("-","").strip().upper()`，所以客户端**只需要吐出 8 位 A-Z0-9**：
     * 横杠、空格、小写、全角字符全部在这里吃掉。
     * ⚠️ 别在这儿做「必须 8 位/必须带横杠」这种校验 —— 那是界面的事，
     *    而且一旦校验错就会把合法输入挡在门外（122 就是这么报的"格式失败"）。
     */
    fun normCode(raw: String): String {
        val sb = StringBuilder(8)
        raw.forEach { ch ->
            val c = when {
                ch in '0'..'9' -> ch
                ch in 'A'..'Z' -> ch
                ch in 'a'..'z' -> ch - 32
                // 全角数字 / 大写 / 小写（中文输入法下很容易打出来）
                ch.code in 0xFF10..0xFF19 -> (ch.code - 0xFF10 + '0'.code).toChar()
                ch.code in 0xFF21..0xFF3A -> (ch.code - 0xFF21 + 'A'.code).toChar()
                ch.code in 0xFF41..0xFF5A -> (ch.code - 0xFF41 + 'A'.code).toChar()
                else -> null
            }
            if (c != null) sb.append(c)
        }
        return sb.toString()
    }

    /** `2026-11-16T15:36:45Z` / `2026-11-16T15:36:45+08:00` → 毫秒。解析不了返回 0。*/
    private fun parseIsoTime(s: String): Long {
        if (s.isBlank()) return 0L
        val pats = listOf(
            "yyyy-MM-dd'T'HH:mm:ss'Z'",
            "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'",
            "yyyy-MM-dd'T'HH:mm:ssXXX",
            "yyyy-MM-dd HH:mm:ss"
        )
        pats.forEach { p ->
            val v = runCatching {
                val f = java.text.SimpleDateFormat(p, java.util.Locale.US)
                f.timeZone = java.util.TimeZone.getTimeZone("UTC")
                f.parse(s)?.time
            }.getOrNull()
            if (v != null && v > 0) return v
        }
        return 0L
    }

    /**
     * 拉云备份，返回恢复了几个会话。
     *
     * `force = false`（默认）：**只在本地一条会话都没有时**恢复 —— 防止换手机登录时
     * 云上的旧记录把新聊的盖掉。
     * `force = true`：用户明确点了「恢复」，照做。
     */
    fun backupPull(force: Boolean = false): Int {
        lastRestoreError = ""
        // 2026-12-13：「本地已经有记录就不覆盖」这条守卫必须只数**本账号**的会话 ——
        // 键尾带账号后缀之后，A 的记录在盘上也会被 startsWith("conv_") 数进来，
        // 那样 B 登录就永远恢复不了自己的云端备份。
        if (!force && allConvPids().isNotEmpty()) return 0
        val (code, json) = get("/v1/chat/backup", token())
        if (code !in 200..299) {
            lastRestoreError = "网络异常（HTTP $code）"
            return 0
        }
        // 123：扁平 map / 带 convs 的壳 / data 包装，三种都认
        val convs = com.aevis.android.core.ChatArchive.convsOf(json)
        if (convs == null) {
            lastRestoreError = "云端没有可恢复的记录"
            return 0
        }
        var n = 0
        // 2026-12-12：用户删掉的会话一个都不许恢复回来（服务端已删；这里再兜一层，
        // 防止老客户端/别的设备把旧包又推上来）。
        val dead = deletedConvPids().toSet()
        val ed = prefs().edit()
        convs.keys().forEach { pid ->
            if (dead.contains(pid)) return@forEach
            val arr = convs.optJSONArray(pid) ?: return@forEach
            if (arr.length() == 0) return@forEach
            ed.putString(convKey(pid), arr.toString())
            n++
        }
        ed.apply()
        if (n == 0) lastRestoreError = "云端备份是空的"
        return n
    }

    // ---------------- 导出 / 导入聊天记录（2026-11-16）----------------
    //
    // 导出结构**和云备份的 `convs` 一致**（`{ pid: [msg...] }`），外加 `app` / `exported_at`，
    // 这样导出的文件既能自己留档，也能直接喂回导入。

    /** 导出用的 JSON 全文（结构同云备份）。*/
    fun exportConvsJson(): String {
        val o = JSONObject()
        o.put("app", "aevis-android")
        o.put("version", com.aevis.android.BuildConfig.VERSION_NAME)
        o.put("exported_at", System.currentTimeMillis() / 1000L)
        o.put("convs", packConvs())
        return o.toString()
    }

    /**
     * 导入：校验结构后**覆盖写**本地，再推一次云备份。返回导入的会话数，结构不对返回 -1。
     *
     * ⚠️ 先整体校验再写：不能读到一半发现结构不对，留下半套数据。
     */
    fun importConvsJson(text: String): Int {
        val o = runCatching { JSONObject(text) }.getOrNull() ?: return -1
        val convs = o.optJSONObject("convs") ?: return -1
        if (convs.length() == 0) return -1
        // 先校验：每个值必须是数组，且每条消息至少有 role/content
        val pids = convs.keys()
        while (pids.hasNext()) {
            val pid = pids.next()
            val arr = convs.optJSONArray(pid) ?: return -1
            for (i in 0 until arr.length()) {
                val m = arr.optJSONObject(i) ?: return -1
                if (!m.has("role") || !m.has("content")) return -1
            }
        }
        // 校验通过 → 覆盖写（2026-12-13：只清**本账号**那批，别的账号的会话不许被删）
        val ed = prefs().edit()
        val scopeSuffix = "#" + com.aevis.android.core.AccountScope.key(appCtx)
        prefs().all.keys
            .filter { it.startsWith("conv") && it.endsWith(scopeSuffix) }
            .forEach { ed.remove(it) }
        var n = 0
        val it2 = convs.keys()
        while (it2.hasNext()) {
            val pid = it2.next()
            val arr = convs.optJSONArray(pid) ?: continue
            ed.putString(convKey(pid), arr.toString())
            ed.putLong(convAtKey(pid), System.currentTimeMillis())
            n++
        }
        ed.apply()
        runCatching { backupPush() }
        return n
    }

    // ---------------- 更新日志（2026-11-16）----------------
    //
    // `GET /v1/app/changelog` → { data: { items: [ { version, date, items: [...] } ] } }

    data class ChangeLog(val version: String, val date: String, val items: List<String>)

    fun changeLog(): List<ChangeLog> {
        val (code, json) = get("/v1/app/changelog", token())
        if (code !in 200..299) return emptyList()
        // 2026-11-29：两种口径都认 —— `data.items[]`（现行）和 `data[]`（后台改版过一版）。
        // 再往下兼容 `items` / `lines` / `changes` 三种条目字段名。
        val d = json.optJSONObject("data")
        val arr = d?.optJSONArray("items")
            ?: json.optJSONArray("data")
            ?: json.optJSONArray("items")
            ?: return emptyList()
        val out = ArrayList<ChangeLog>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val lines = o.optJSONArray("items")
                ?: o.optJSONArray("lines")
                ?: o.optJSONArray("changes")
                ?: continue
            val ls = ArrayList<String>(lines.length())
            for (j in 0 until lines.length()) {
                val t = lines.optString(j)
                if (t.isNotBlank()) ls.add(t)
            }
            out.add(ChangeLog(o.optString("version"), o.optString("date"), ls))
        }
        return out
    }

    // ---------------- 法律文档（2026-12-03）----------------
    //
    // 隐私政策 / 用户协议 / 第三方 SDK 清单。内容全在服务端（`aevis_app_doc.privacy`），
    // 客户端只负责**渲染**（WebView + UTF-8），一个字都不写死。
    // 路径做了三种兼容：`/v1/app/doc?key=`（现行）/ `/v1/app/legal/<key>` / `/v1/app/docs/<key>`，
    // 后端换实现也不用再发版。

    /**
     * 拿一份法律文档的 HTML 片段。
     *
     * ⚠️ 2026-12-04 team-lead 线上 curl 确认：**只有一条真实路径**
     * `GET /v1/app/legal/<kind>`（kind = privacy / terms / sdk），返回
     * `{"code":200,"data":{"html":"…片段…"}}`。之前那三条猜测路径已删。
     *
     * 片段没有 `<html>` 外壳，渲染方（`LegalScreen`）必须自己套一层带
     * `meta charset=utf-8` 的文档，否则 WebView 会按 latin-1 猜 → 中文乱码。
     */
    fun appDoc(key: String): String? {
        if (key.isBlank()) return null
        val (code, json) = get("/v1/app/legal/" + URLEncoder.encode(key, "UTF-8"), null)
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        val html = d.optString("html")
            .ifBlank { d.optString("content") }
            .ifBlank { d.optString("body") }
        return html.ifBlank { null }
    }

    // ---------------- 对话日志看板（2026-12-04）----------------
    //
    // 接口（team-lead 已用真实数据验证）：
    //   GET /v1/chat/logs/stats?range=today|7d|30d|all
    //   GET /v1/chat/logs?range=&q=&role=&model=&status=&cursor=
    //
    // 口径要点（**别自己发明**）：
    // · 轮数以 `rounds` 为准，**不能按条数除 2**（user 行 tokens 恒为 0，token 只记在 assistant）；
    // · 历史行 `tokens=0`（`est=1`）→ 界面显示「—」，不是 0；
    // · `bars` 固定 16 段，按最大值归一化画彩条。

    /** 一个时间范围的聚合统计。*/
    data class ChatLogStats(
        val rounds: Int = 0,
        val failed: Int = 0,
        val topModel: String = "",
        val topShare: Double = 0.0,
        val tokensPerRound: Int = 0,
        val tokensTotal: Int = 0,
        val pointsPerRound: Int = 0,
        val pointsTotal: Int = 0,
        /** 按天柱状：d=日期，label=周几，tokens=当天 token。*/
        val series: List<SeriesPoint> = emptyList(),
        /** 模型占比（color 由服务端给，端上不配色）。*/
        val modelShare: List<ModelShare> = emptyList()
    ) {
        data class SeriesPoint(val d: String, val label: String, val tokens: Int)
        data class ModelShare(val name: String, val rounds: Int, val share: Double, val color: String)
    }

    /** 一条日志。`bars` 是 16 段字数分布。*/
    data class ChatLogRow(
        val persona: String,
        val model: String,
        val status: String,
        val chars: Int,
        val tokens: Int,
        val requestId: String,
        val bars: List<Int>,
        val createdAt: String = ""
    )

    /** 拉统计。失败返回 null（界面保留上一次 / 显示重试）。*/
    fun chatLogStats(range: String): ChatLogStats? {
        val (code, json) = get("/v1/chat/logs/stats?range=$range", token())
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        val top = d.optJSONObject("top_model")
        val tokens = d.optJSONObject("tokens")
        val points = d.optJSONObject("points")
        val series = ArrayList<ChatLogStats.SeriesPoint>()
        d.optJSONArray("series")?.let { a ->
            for (i in 0 until a.length()) {
                val o = a.optJSONObject(i) ?: continue
                series.add(
                    ChatLogStats.SeriesPoint(
                        o.optString("d"), o.optString("label"), o.optInt("tokens")
                    )
                )
            }
        }
        val share = ArrayList<ChatLogStats.ModelShare>()
        d.optJSONArray("model_share")?.let { a ->
            for (i in 0 until a.length()) {
                val o = a.optJSONObject(i) ?: continue
                share.add(
                    ChatLogStats.ModelShare(
                        o.optString("name"), o.optInt("rounds"),
                        o.optDouble("share", 0.0), o.optString("color")
                    )
                )
            }
        }
        return ChatLogStats(
            rounds = d.optInt("rounds"),
            failed = d.optInt("failed"),
            topModel = top?.optString("name").orEmpty(),
            topShare = top?.optDouble("share", 0.0) ?: 0.0,
            tokensPerRound = tokens?.optInt("per_round") ?: 0,
            tokensTotal = tokens?.optInt("total") ?: 0,
            pointsPerRound = points?.optInt("per_round") ?: 0,
            pointsTotal = points?.optInt("total") ?: 0,
            series = series,
            modelShare = share
        )
    }

    /** 拉日志行。返回 (行, nextCursor)；网络失败返回 null（区分「空列表」）。*/
    fun chatLogRows(
        range: String,
        q: String = "",
        role: String = "",
        model: String = "",
        status: String = "",
        cursor: String = "",
        limit: Int = 30
    ): Pair<List<ChatLogRow>, String>? {
        val sb = StringBuilder("/v1/chat/logs?range=").append(range)
            .append("&limit=").append(limit)
        fun enc(k: String, v: String) {
            if (v.isNotBlank()) sb.append('&').append(k).append('=')
                .append(java.net.URLEncoder.encode(v, "UTF-8"))
        }
        enc("q", q); enc("role", role); enc("model", model)
        enc("status", status); enc("cursor", cursor)
        val (code, json) = get(sb.toString(), token())
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        val arr = d.optJSONArray("rows") ?: d.optJSONArray("items") ?: return emptyList<ChatLogRow>() to ""
        val out = ArrayList<ChatLogRow>(arr.length())
        for (i in 0 until arr.length()) {
            val r = arr.optJSONObject(i) ?: continue
            val bars = ArrayList<Int>(16)
            r.optJSONArray("bars")?.let { b ->
                for (j in 0 until b.length()) bars.add(b.optInt(j))
            }
            out.add(
                ChatLogRow(
                    persona = r.optString("persona"),
                    model = r.optString("model"),
                    status = r.optString("status"),
                    chars = r.optInt("chars"),
                    tokens = r.optInt("tokens"),
                    requestId = r.optString("request_id").ifEmpty { r.optString("requestId") },
                    bars = bars,
                    createdAt = r.optString("at").ifEmpty { r.optString("created_at") }
                        .ifEmpty { r.optString("createdAt") }
                )
            )
        }
        // 服务端 cursor 字段名是 `next`（team-lead 2026-12-04 字段清单），兼容旧名
        return out to d.optString("next").ifEmpty { d.optString("nextCursor") }
    }

    /**
     * 会员折扣（2026-12-04）。
     *
     * `GET /v1/shop/member-discount` → `{"enabled":bool,"rate":0.9,"label":"限时九折","ends_at":"…"}`
     *
     * 规矩：**折扣只认后端**。客户端算折扣那套（"没有原价就按 9 折反推"）已删除 ——
     * 那是写死的假折扣，后台关掉折扣后界面还在喊"九折"。
     * 接口失败/未上线 → 返回 null，调用方按「无折扣」处理（不划线、不显示折扣字样、价格用 price_cents）。
     */
    data class MemberDiscount(
        val enabled: Boolean = false,
        val rate: Double = 1.0,
        val label: String = "",
        val endsAt: String = ""
    )

    fun memberDiscount(): MemberDiscount? {
        val (code, json) = get("/v1/shop/member-discount", null)
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        // 字段缺失时按「未启用」——宁可少显示折扣，也不许凭空造折扣
        return MemberDiscount(
            enabled = d.optBoolean("enabled", false),
            rate = d.optDouble("rate", 1.0).takeIf { it > 0.0 && it <= 1.0 } ?: 1.0,
            label = d.optString("label"),
            endsAt = d.optString("ends_at").ifEmpty { d.optString("endsAt") }
        )
    }

    // ---------------- 维护公告（2026-12-04）----------------
    //
    // `GET /v1/app/maintenance` → `{"enabled":bool,"title":"","message":"","ends_at":""}`
    // 启动（门禁放行后）读一次；`enabled=true` 时全屏盖一层「服务器正在维修」。
    // 用户可以暂时关掉，但**留一个悬浮按钮**能再打开 —— 不然关掉就再也看不到了。

    data class Maintenance(
        val enabled: Boolean = false,
        val title: String = "",
        val message: String = "",
        val endsAt: String = ""
    )

    fun maintenance(): Maintenance? {
        val (code, json) = get("/v1/app/maintenance", null)
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        return Maintenance(
            enabled = d.optBoolean("enabled", false),
            title = d.optString("title"),
            message = d.optString("message"),
            endsAt = d.optString("ends_at").ifEmpty { d.optString("endsAt") }
        )
    }


    /**
     * 更新日志的本地缓存（2026-12-04）。
     *
     * 用户要求「更新日志云同步，离线可看」：拉到就写签名缓存（[CacheSig]），
     * 断网时用它兜底；**缓存内容同样要防篡改**，所以不直接写明文文件。
     */
    fun changeLogCached(ctx: android.content.Context): List<ChangeLog> {
        val raw = com.aevis.android.core.CacheSig.get(ctx, "changelog_v1") ?: return emptyList()
        return runCatching {
            val arr = org.json.JSONArray(raw)
            val out = ArrayList<ChangeLog>(arr.length())
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val lines = o.optJSONArray("items") ?: org.json.JSONArray()
                val ls = ArrayList<String>(lines.length())
                for (j in 0 until lines.length()) {
                    val t = lines.optString(j)
                    if (t.isNotBlank()) ls.add(t)
                }
                out.add(ChangeLog(o.optString("version"), o.optString("date"), ls))
            }
            out
        }.getOrDefault(emptyList())
    }

    /** 把更新日志写进签名缓存（7 天有效）。*/
    fun saveChangeLogCache(ctx: android.content.Context, list: List<ChangeLog>) {
        if (list.isEmpty()) return
        runCatching {
            val arr = org.json.JSONArray()
            list.forEach { lg ->
                val ls = org.json.JSONArray()
                lg.items.forEach { ls.put(it) }
                arr.put(
                    org.json.JSONObject()
                        .put("version", lg.version).put("date", lg.date).put("items", ls)
                )
            }
            com.aevis.android.core.CacheSig.put(ctx, "changelog_v1", arr.toString(), 7L * 24 * 3600)
        }
    }


    // ---------------- 人设解析（2026-12-04，创作者页专用）----------------
    //
    // `POST /v1/persona/parse {"text":"…","mode":"raw"|"ai"}`
    //   · raw：**逐字保存用户原文**（后端只 trim 两端），name/tagline 另抽，
    //          traits / opening / avatar_prompt 一律空 —— 客户端**不许**做任何格式化；
    //   · ai ：模型整理成结构化（约 4s，慢，UI 必须给加载态）；
    //   · mode 缺省 = ai；非法 mode → 400；两种模式**都不扣墨点**（响应 charged=0）。
    //
    // 自检口径（team-lead 给的）：`data.persona == 输入.trim()`，并且把 `data.mode` 回显出来。

    /** 解析结果。`persona` 是最终要保存的人设正文。*/
    data class PersonaParse(
        val persona: String = "",
        val name: String = "",
        val tagline: String = "",
        val traits: List<String> = emptyList(),
        val opening: String = "",
        val avatarPrompt: String = "",
        val mode: String = "",
        val charged: Int = 0
    )

    /**
     * 解析人设文本。
     *
     * @param mode `"raw"` = 原文保存 / `"ai"` = 模型整理；传空串等价于 ai（服务端缺省）
     * @return null = 网络层失败；`ok=false` 时 `msg` 带服务端原话（422 = 没读懂）
     */
    fun personaParse(text: String, mode: String): Pair<PersonaParse?, String> {
        val body = JSONObject().put("text", text)
        if (mode.isNotBlank()) body.put("mode", mode)
        val (c, j) = post("/v1/persona/parse", body, token())
        if (c !in 200..299) {
            // 422 是「没读懂」，把服务端话术原样带回去，界面不能清空用户原文
            return null to friendlyError(c, j.optString("msg"))
        }
        val code = j.optInt("code", 0)
        if (code != 200 && code != 0) {
            return null to j.optString("msg").ifBlank { "解析失败" }
        }
        val d = j.optJSONObject("data") ?: return null to "返回格式不对"
        val traits = ArrayList<String>()
        d.optJSONArray("traits")?.let { a ->
            for (i in 0 until a.length()) {
                val t = a.optString(i)
                if (t.isNotBlank()) traits.add(t)
            }
        }
        return PersonaParse(
            persona = d.optString("persona"),
            name = d.optString("name"),
            tagline = d.optString("tagline"),
            traits = traits,
            opening = d.optString("opening"),
            avatarPrompt = d.optString("avatar_prompt").ifEmpty { d.optString("avatarPrompt") },
            mode = d.optString("mode"),
            charged = d.optInt("charged", 0)
        ) to ""
    }

    // ---------------- 云空间（2026-11-16）----------------
    //
    // `GET /v1/cloud/usage` → { used, quota, percent, chat_bytes, chat_at }
    // 默认每人 1GB；超了备份接口会回 413 + "空间满了，去云空间清理或扩容"。
    // 拿不到就返回 null，界面显示 `—`（**不显示 0** —— 0 会让人以为空间用光了）。

    data class CloudUsage(
        val used: Long,
        val quota: Long,
        val percent: Float,
        val chatBytes: Long,
        val chatAt: String
    )

    /**
     * 拿图片**原始字节**（2026-11-16，94）。
     * 头像要支持 GIF / animated WebP，`BitmapFactory` 会把动图解码成第一帧，
     * 所以这里给 `ImageDecoder.createSource(ByteBuffer)` 用。
     */
    fun fetchImageRaw(url: String): ByteArray? {
        val full = if (url.startsWith("http")) url else baseUrl() + url
        // 2026-11-29：走全局 Http（连接池），头像几十张不再张张重新握手
        return Http.bytes(full, 10000, 20000)
    }

    fun cloudUsage(): CloudUsage? {
        val t = token() ?: return null
        val (code, json) = get("/v1/cloud/usage", t)
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: return null
        return CloudUsage(
            d.optLong("used", 0L),
            d.optLong("quota", 0L),
            d.optDouble("percent", 0.0).toFloat(),
            d.optLong("chat_bytes", 0L),
            d.optString("chat_at")
        )
    }

    // ---------------- 现实感知（2026-11-16）----------------
    //
    // 让角色知道"真实世界的当下"：本机时间、电量、充没充电、什么网络、用户在哪个城市。
    // 用户可以在聊天页 ⋯ 里关掉（`ChatPrefs.realityAware`），关了就不传整个 `env`。
    // 全部**现取**，不注册监听器（常驻监听是耗电大户，而这条每次发消息取一次就够）。

    /** 电量百分比，拿不到 -1。*/
    private fun batteryPct(): Int = runCatching {
        val bm = appCtx.getSystemService(Context.BATTERY_SERVICE) as android.os.BatteryManager
        bm.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)
    }.getOrDefault(-1)

    /** 在充电吗（充电 / 已充满都算 true）。*/
    private fun charging(): Boolean = runCatching {
        val i = appCtx.registerReceiver(
            null, android.content.IntentFilter(android.content.Intent.ACTION_BATTERY_CHANGED)
        ) ?: return false
        val st = i.getIntExtra(android.os.BatteryManager.EXTRA_STATUS, -1)
        st == android.os.BatteryManager.BATTERY_STATUS_CHARGING ||
            st == android.os.BatteryManager.BATTERY_STATUS_FULL
    }.getOrDefault(false)

    /** "wifi" / "mobile" / "offline"。*/
    private fun netKind(): String = runCatching {
        val cm = appCtx.getSystemService(Context.CONNECTIVITY_SERVICE)
            as android.net.ConnectivityManager
        val n = cm.activeNetwork ?: return "offline"
        val cap = cm.getNetworkCapabilities(n) ?: return "offline"
        when {
            cap.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            cap.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
            else -> "other"
        }
    }.getOrDefault("offline")

    /**
     * 组装 `env`；关掉现实感知时返回 null（= 请求里不带这个键）。
     * `city` 为空**不写这个键** —— 服务端会当"没给"，写空串反而可能被当成一个城市名去查天气。
     */
    private fun envJson(): JSONObject? {
        if (!com.aevis.android.core.ChatPrefs.realityAware) return null
        val tz = runCatching { java.util.TimeZone.getDefault().id }.getOrDefault("")
        val o = JSONObject()
            .put("ts", System.currentTimeMillis() / 1000L)
            .put("battery", batteryPct())
            .put("charging", charging())
            .put("net", netKind())
        if (tz.isNotBlank()) o.put("tz", tz)
        val city = com.aevis.android.core.ChatPrefs.city
        if (city.isNotBlank()) o.put("city", city)
        return o
    }

    // ---------------- 钱包（2026-11-16）----------------
    //
    // 服务端：`GET /v1/llm/wallet`（Bearer token）
    //   → { code, data: { points, member: { active, week_total, week_used, week_left, plan_end, week_start } } }
    // 会员改成按周发额度之后，「我还能聊多少」要看两个数：墨点 + 本周会员额度。
    // 失败返回 null（**不抛**），调用方退回 `Api.balance()` 只显示墨点。

    data class MemberQuota(
        val active: Boolean,
        val weekTotal: Int,
        val weekUsed: Int,
        val weekLeft: Int,
        val planEnd: String,
        val weekStart: String
    )

    data class Wallet(val points: Int, val member: MemberQuota?)

    fun wallet(): Wallet? {
        val t = token() ?: return null
        val (code, json) = get("/v1/llm/wallet", t)
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: return null
        val m = d.optJSONObject("member")
        return Wallet(
            d.optInt("points", 0),
            if (m == null) null else MemberQuota(
                m.optBoolean("active", false),
                m.optInt("week_total", 0),
                m.optInt("week_used", 0),
                m.optInt("week_left", 0),
                m.optString("plan_end"),
                m.optString("week_start")
            )
        )
    }

    // ---------------- 主页用量（2026-11-24，对标 iOS quotaState）----------------
    //
    // GET /v1/quota/state → data.quota { active, percent, left_pct, has_quota }。
    // 产品口径：主页用量卡只展示**百分比**，不写死数字、不按点数估算。
    // 取不到 → 返回 null，界面显示"—"，绝不回落成 92% / 6% 这种假数。

    data class QuotaState(
        val active: Boolean,
        val percent: Int,       // 本周已用百分比 0–100
        val leftPct: Int,       // 本周剩余百分比 0–100
        val hasQuota: Boolean,
        val resetAt: String = "",  // 重置时间（ISO-8601，取不到留空不显示）
        // 2026-11-25 服务端新增：本周剩余额度折成"还能聊多少条"（会员/免费都对）。
        // 0 = 老服务端没给，调用方回落到「免费基线 × 剩余百分比」。
        val estMessages: Int = 0,
        // 2026-11-27 用户：「额度是百分比，按 token 来，和模型」。
        // tokensLeft = 剩余 token 当量（服务端折算好，端上不自己除）；
        // packPct = 买断额度包剩余百分比。
        val tokensLeft: Int = 0,
        val packPct: Int = 0
    )

    fun quotaState(): QuotaState? {
        val (code, json) = get("/v1/quota/state", token())
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        val q = d.optJSONObject("quota") ?: d
        // 有些部署把字段直接铺在 data 上，没有 quota 这层，两种都兜一下
        val left = q.optInt("left_pct", 0)
        val reset = q.optString("reset_at")
            .ifEmpty { q.optString("next_reset") }
            .ifEmpty { q.optString("resetAt") }
            .ifEmpty { d.optString("reset_at") }
        return QuotaState(
            active = q.optBoolean("active", false),
            percent = q.optInt("percent", 0),
            leftPct = left,
            hasQuota = if (q.has("has_quota")) q.optBoolean("has_quota") else left > 0,
            resetAt = reset,
            estMessages = q.optInt("est_messages", 0).let {
                if (it > 0) it else d.optInt("est_messages", 0)
            },
            tokensLeft = q.optInt("tokens_left", 0).let {
                if (it > 0) it else d.optInt("tokens_left", 0)
            },
            packPct = q.optInt("pack_pct", 0).let {
                if (it > 0) it else d.optInt("pack_pct", 0)
            }
        )
    }

    /** 广场数据带"是否联网成功"的返回：失败时 ok=false，list 保留旧值由调用方决定。*/
    data class ListResult<T>(val items: List<T>, val ok: Boolean)

    /**
     * 广场人设列表。
     *
     * 2026-12-11：加了 [sort] / [limit]（默认空 = 老行为，页面调用点不用改）。
     * `SilentSync` 后台预拉时用 `sort=hot` / `sort=new` 各拿一页，合成一份缓存。
     * 老后端不认这两个参数也没关系，会当成「不带排序」全量返回。
     */
    fun personasChecked(sort: String = "", limit: Int = 0): ListResult<Persona> {
        val (code, json) = getWith(
            queryPath("/v1/psquare/list", sort, limit), mapOf("X-Account" to email()), token()
        )
        if (code !in 200..299) return ListResult(emptyList(), false)
        val d = json.optJSONObject("data") ?: return ListResult(emptyList(), false)
        val arr = d.optJSONArray("rows") ?: d.optJSONArray("items")
            ?: return ListResult(emptyList(), true)   // 200 但空 = 真的空，联网成功
        val out = ArrayList<Persona>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(personaRow(o))
        }
        return ListResult(out, true)
    }

    fun emojiPacksChecked(sort: String = "", limit: Int = 0): ListResult<EmojiPack> {
        val (code, json) = getWith(queryPath("/v1/emoji/list", sort, limit), emptyMap(), token())
        if (code !in 200..299) return ListResult(emptyList(), false)
        val d = json.optJSONObject("data") ?: return ListResult(emptyList(), false)
        val arr = d.optJSONArray("rows") ?: return ListResult(emptyList(), true)
        val out = ArrayList<EmojiPack>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(emojiPackRow(o))
        }
        return ListResult(out, true)
    }

    /** 拼 `?sort=&limit=`；两个都空就原样返回（老调用点行为完全不变）。*/
    private fun queryPath(path: String, sort: String, limit: Int): String {
        val q = ArrayList<String>(2)
        if (sort.isNotBlank()) {
            q.add("sort=" + runCatching { URLEncoder.encode(sort, "UTF-8") }.getOrDefault(sort))
        }
        if (limit > 0) q.add("limit=$limit")
        return if (q.isEmpty()) path else path + "?" + q.joinToString("&")
    }

    // ---------------- 广场「我的」+ 表情包下载（2026-12-11 广场重做）----------------
    //
    // 后端契约（plaza-api 已三节点上线）：
    //   GET  /v1/psquare/mine  需要 X-Account（邮箱/手机），未登录 401
    //   GET  /v1/emoji/mine    同上
    //   POST /v1/emoji/adopt   {id} → {code,data:{id,downloads}}，download_count +1，**游客可用**
    //
    // 「我的」只在用户主动切到那个二级 tab 时才调，不参与首屏加载（跟 iOS 一致）。

    /** 我的上传（人设）。需要 `X-Account`；未登录直接返回空，不发请求。*/
    fun squareMine(): ListResult<Persona> {
        val acc = email()
        if (acc.isEmpty() || token() == null) return ListResult(emptyList(), false)
        val (code, json) = getWith(
            "/v1/psquare/mine", mapOf("X-Account" to acc), token()
        )
        if (code !in 200..299) return ListResult(emptyList(), false)
        val d = json.optJSONObject("data") ?: return ListResult(emptyList(), false)
        val arr = d.optJSONArray("rows") ?: d.optJSONArray("items")
            ?: return ListResult(emptyList(), true)
        val out = ArrayList<Persona>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(personaRow(o))
        }
        return ListResult(out, true)
    }

    /** 我的分享（表情包）。需要 `X-Account`；未登录直接返回空，不发请求。*/
    fun emojiMine(): ListResult<EmojiPack> {
        val acc = email()
        if (acc.isEmpty() || token() == null) return ListResult(emptyList(), false)
        val (code, json) = getWith(
            "/v1/emoji/mine", mapOf("X-Account" to acc), token()
        )
        if (code !in 200..299) return ListResult(emptyList(), false)
        val d = json.optJSONObject("data") ?: return ListResult(emptyList(), false)
        val arr = d.optJSONArray("rows") ?: d.optJSONArray("items")
            ?: return ListResult(emptyList(), true)
        val out = ArrayList<EmojiPack>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(emojiPackRow(o))
        }
        return ListResult(out, true)
    }

    /**
     * 下载整组表情包：`POST /v1/emoji/adopt {id}` 把后端 `download_count` +1（游客可用）。
     *
     * 返回最新下载数；接口失败返回 null —— 调用方**照样记本地「已下载」**，
     * 后端没升级不该让用户下不了表情。
     */
    fun adoptEmoji(id: String): Int? {
        if (id.isBlank()) return null
        val acc = email()
        val headers = if (acc.isEmpty()) emptyMap() else mapOf("X-Account" to acc)
        val (code, json) = postWith(
            "/v1/emoji/adopt", JSONObject().put("id", id), headers, token()
        )
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        return if (d.has("downloads")) d.optInt("downloads") else null
    }

    // ---------------- 语音合成（2026-11-16）----------------
    //
    // 服务端现成接口（MiniMax 已配好）：
    //   POST /v1/tts/speech  {"input": "...", "voice": "<id>"} → **audio/mpeg 字节流**（不是 JSON！）
    //   GET  /v1/tts/voices  → 音色列表
    // 所以不能用 `post()`（那个会按 JSON 解析），这里单独走 HttpURLConnection。

    /** 音色列表：id → 显示名。失败返回空列表。*/
    fun ttsVoices(): List<Pair<String, String>> {
        val (code, json) = get("/v1/tts/voices", token())
        if (code !in 200..299) return emptyList()
        val arr = json.optJSONArray("data") ?: json.optJSONArray("voices") ?: return emptyList()
        val out = ArrayList<Pair<String, String>>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val id = o.optString("id").ifBlank { o.optString("voice_id") }
            if (id.isBlank()) continue
            out.add(id to o.optString("name").ifBlank { id })
        }
        return out
    }

    /** 音色（带 tag），2026-12-19：对齐 iOS 的 `/v1/tts/voices` 解析（data.voices 或 data 数组）。 */
    data class TtsVoice(val id: String, val name: String, val tag: String = "")

    fun ttsVoiceItems(): List<TtsVoice> {
        val (code, json) = get("/v1/tts/voices", token())
        if (code !in 200..299) return emptyList()
        val arr = json.optJSONArray("data")
            ?: json.optJSONObject("data")?.optJSONArray("voices")
            ?: json.optJSONArray("voices")
            ?: return emptyList()
        val out = ArrayList<TtsVoice>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val id = o.optString("id").ifBlank { o.optString("voice_id") }
            if (id.isBlank()) continue
            out.add(TtsVoice(id, o.optString("name").ifBlank { id }, o.optString("tag")))
        }
        return out
    }

    /** 合成语音，返回 mp3 字节。失败返回 null（503 = 还没开通，调用方给一句人话）。*/
    fun ttsSpeech(text: String, voice: String): ByteArray? {
        if (text.isBlank()) return null
        var conn: java.net.HttpURLConnection? = null
        return try {
            conn = (java.net.URL(baseUrl() + "/v1/tts/speech").openConnection()
                    as java.net.HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15000
                readTimeout = 60000
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
                token()?.let { setRequestProperty("Authorization", "Bearer $it") }
            }
            val body = JSONObject().put("input", text).put("voice", voice).toString()
            conn.outputStream.use { it.write(body.toByteArray()) }
            val code = conn.responseCode
            if (code !in 200..299) return null
            conn.inputStream.use { it.readBytes() }
        } catch (e: Exception) {
            null
        } finally {
            runCatching { conn?.disconnect() }
        }
    }

    /** 当前默认音色：先看 `me()` 里的人设 voice，没有就用音色列表第一个（不硬编码名字）。*/
    fun defaultVoice(): String {
        val mine = cachedMe()?.voice.orEmpty()
        if (mine.isNotBlank()) return mine
        return ttsVoices().firstOrNull()?.first.orEmpty()
    }

    // ---------------- 支付会话（2026-11-15）----------------

    /**
     * 向**我们服务端**要一次性支付链接。
     *
     * 用户给的架构：App 先打我们服务端 → 服务端生成订单 + 一次性 token（5 分钟）→
     * 返回 `https://aevis.lingyan.cyou/pay/?t=xxx`。URL 里**不含用户名**，过期即销毁。
     */
    fun paySession(product: String): String? = paySessionInfo(product)?.first

    /**
     * 支付订单三元组（2026-11-25 聚合码）：(收银台 url, code_url, pay_link)。
     * `pay_link` 是服务端聚合短链，微信 / 支付宝扫**同一张码**按 UA 自动分流。
     * 空串 = 老服务端还没下发，退回 code_url / 收银台 url。
     */
    data class PaySessionInfo(
        val url: String, val codeUrl: String, val payLink: String,
        /// 2026-12-09：老收银台接口也会带 `channel`（`alipay` 时 `url` 就是支付宝 H5）。
        val channel: String = ""
    ) {
        val isAlipay: Boolean get() = channel.equals("alipay", ignoreCase = true)
        /** 二维码真正应编码的内容：优先聚合短链。*/
        val qrContent: String get() = payLink.ifEmpty { codeUrl.ifEmpty { url } }
    }

    /** 下单，带聚合短链。老调用点 paySessionInfo 返回 Pair 的行为不变。*/
    fun paySessionInfoV2(product: String): PaySessionInfo? {
        val legacy = paySessionInfo(product) ?: return null
        // pay_link 从最后一次下单响应读 —— 见 paySessionInfo 内部解析
        return PaySessionInfo(legacy.first, legacy.second, lastPayLink, lastPayChannel)
    }

    /** 最近一次 paySession 的支付通道（`alipay` / `epay` / 空）。*/
    @Volatile
    var lastPayChannel: String = ""

    /** 最近一次 paySession 的聚合短链（paySessionInfo 解析时填）。*/
    @Volatile
    var lastPayLink: String = ""

    /**
     * 下单（2026-11-16，100）：body 带 **uid + account(email)**（后端按这两个对账）。
     *
     * 返回 `(收银台 url, code_url)`；`code_url` 是微信 Native 的支付串（收银台改完才会有，
     * 现在一般是空串 → 界面退化成"打开收银台页面"）。
     * 失败返回 null，原因写进 [lastPayError]（界面要显示服务端 msg，不能只说"失败"）。
     */
    @Volatile
    var lastPayError: String = ""

    fun paySessionInfo(product: String): Pair<String, String>? {
        lastPayError = ""
        lastPayLink = ""
        lastPayChannel = ""
        val body = JSONObject().put("product", product)
        runCatching {
            val me = cachedMe() ?: me()
            if (me != null) {
                body.put("uid", me.uid)
                body.put("account", me.email)
            }
        }
        val (c, j) = post("/v1/pay/session", body, token())
        if (c !in 200..299) {
            lastPayError = friendlyError(c, j.optString("msg"))
            return null
        }
        if (j.optInt("code", -1) != 0) {
            lastPayError = j.optString("msg").ifBlank { "下单失败" }
            return null
        }
        val d = j.optJSONObject("data") ?: return null
        val url = d.optString("url")
        if (!url.startsWith("http")) {
            lastPayError = "返回里没有收银台地址"
            return null
        }
        // 2026-11-25 聚合短链：微信 / 支付宝扫同一张码，按 UA 自动分流
        lastPayLink = d.optString("pay_link").ifEmpty { d.optString("payLink") }
        // 2026-12-09：支付宝单的 `url` 是官方 H5（openapi.alipay.com），必须外跳
        lastPayChannel = channelOf(d)
        return url to d.optString("code_url")
    }

    // ---------------- 签到（2026-11-15）----------------

    data class CheckinState(
        val done: Boolean, val streak: Int, val monthCount: Int,
        val totalPoints: Int, val days: List<String>, val nextReward: Int
    )

    data class CheckinResult(val already: Boolean, val points: Int, val streak: Int)

    fun checkinStatus(): CheckinState? {
        val (c, j) = get("/v1/checkin/status", token())
        android.util.Log.e("AevisCheckin", "status code=" + c + " body=" + j.toString().take(200))
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: return null
        val arr = d.optJSONArray("days")
        val ds = ArrayList<String>()
        if (arr != null) for (i in 0 until arr.length()) ds.add(arr.optString(i))
        return CheckinState(
            done = d.optBoolean("done"),
            streak = d.optInt("streak"),
            monthCount = d.optInt("monthCount"),
            totalPoints = d.optInt("totalPoints"),
            days = ds,
            nextReward = d.optInt("nextReward", 1)
        )
    }

    fun checkin(): CheckinResult? {
        val (c, j) = post("/v1/checkin", JSONObject(), token())
        android.util.Log.e("AevisCheckin", "code=" + c + " body=" + j.toString().take(200))
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: return null
        return CheckinResult(
            already = d.optBoolean("already"),
            points = d.optInt("points"),
            streak = d.optInt("streak")
        )
    }

    // ---------------- 微信 ClawBot 绑定（2026-11-15）----------------

    /** 出码。服务端保证「一个账号只有一个有效码」，重出会顶掉旧的。返回二维码内容串。*/
    fun wxClawQr(): String? {
        val (c, j) = post("/v1/wxbot/claw/qr", org.json.JSONObject(), token())
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: return null
        return d.optString("url").takeIf { it.startsWith("http") }
    }

    /** 查扫码状态：wait / ok / expired / none。*/
    fun wxClawStatus(): String? {
        val (c, j) = get("/v1/wxbot/claw/status", token())
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: return null
        val st = d.optString("status").ifBlank { "wait" }
        if (st == "ok") {
            val bot = d.optString("bot_account")
            if (bot.isNotBlank()) {
                prefs().edit().putString("wx_bot", bot).apply()
            }
        }
        return st
    }

    /** 我当前的绑定：(bot_account, persona)，没绑过返回 ("","").*/
    fun wxMy(): Pair<String, String>? {
        val (c, j) = get("/v1/wxbot/my", token())
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: return Pair("", "")
        return Pair(d.optString("bot_account"), d.optString("persona"))
    }

    /** 绑定：选人设 + 选模型（模型就是扣费依据）。*/
    fun wxBind(persona: String, model: String): Boolean {
        val bot = prefs().getString("wx_bot", "").orEmpty()
        val body = JSONObject()
            .put("bot_account", bot.ifBlank { "clawbot" })
            .put("persona", persona)
            .put("model", model)
        val (c, _) = post("/v1/wxbot/bind", body, token())
        return c in 200..299
    }

    // ---------------- QQ 接入（2026-11-28，官方 Bot）----------------
    //
    // 链路：App 出「二维码 + 六位绑定码」→ 用户扫码进 QQ 落地页 → 把六位码
    // 发给机器人 → 服务端核验 QQID 并写入 qq_bot_bind → App 轮询变「已绑定」。
    // 二维码和六位码都是**本地生成**的（不依赖官方扫码登录能力）。

    /** 一次绑定会话：六位验证码、落地页地址、二维码图地址、过期秒数。
     *  `botUin` = 机器人 QQ 号（未绑定态 `/status` 里可能还没有，所以由 `bind/start` 带回来）。*/
    data class QqBindCode(
        val code: String, val url: String, val qr: String, val expire: Int,
        val botUin: String = "",
        /// 官方扫码任务的 id。轮询必须带它走 `?task_id=`，不要再用老的 `?code=`
        /// （老路径只认「用户在 QQ 里发码」那条链，扫码绑定永远等不到 done）。
        val taskId: String = ""
    )

    /** 接入总状态：开关、是否已绑、绑的 QQ 昵称、人设。*/
    data class QqStatus(
        val enabled: Boolean, val configured: Boolean, val bound: Boolean,
        val qqNick: String, val persona: String,
        val botUin: String = "", val joinUrl: String = "",
        val qqGroup: String = "",
        val officialUrl: String = "", val appid: String = "",
        val botName: String = "", val state: String = "", val err: String = "",
        val boundMine: Boolean = false,
        /** 2026-12-04：QQ 机器人回复用的模型（空 = 默认）。和聊天页互不影响。*/
        val model: String = "",
        /** 2026-12-11 发言方式：`split` = 分段发（一句一条），`single` = 整段发。*/
        val speak: String = "",
        /** 2026-12-11 选了哪几套表情包（空 = 服务端没配过）。*/
        val stickerPacks: List<String> = emptyList(),
        /** 2026-12-11 全局工具开关（空 = 没配过，语义是**全开**）。*/
        val tools: Map<String, Boolean> = emptyMap(),
        /**
         * 2026-12-12：扫码已经连上、但还没把 6 位验证码发进 QQ。
         *
         * 服务端 `/v1/qqbot/status` 带 `need_verify=true` / `stage="verify"`。
         * 这一态**还不能聊天**（网关不接 AI），App 必须把验证码大字摆出来，
         * 不能显示成「已绑定」—— 否则用户以为好了，发消息却没反应。
         */
        val needVerify: Boolean = false,
        val stage: String = ""
    )

    /** 最近一次 QQ 接口失败原因（界面直接显示服务端原话）。*/
    var lastQqError: String = ""

    fun qqStatus(): QqStatus? {
        lastQqError = ""
        val (c, j) = get("/v1/qqbot/status", token())
        if (c !in 200..299) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return null
        }
        val d = j.optJSONObject("data") ?: run { lastQqError = "返回格式不对"; return null }
        // 表情包：后端给的是 id 数组；工具是「键 → 开关」的小对象
        val packIds = ArrayList<String>()
        d.optJSONArray("sticker_packs")?.let { a ->
            for (i in 0 until a.length()) a.optString(i).ifBlank { null }?.let { packIds.add(it) }
        }
        val toolMap = LinkedHashMap<String, Boolean>()
        d.optJSONObject("tools")?.let { o ->
            o.keys().forEach { k -> toolMap[k] = o.optBoolean(k, true) }
        }
        return QqStatus(
            enabled = d.optBoolean("enabled"),
            configured = d.optBoolean("configured", true),
            bound = d.optBoolean("bound"),
            qqNick = d.optString("qq_nick"),
            persona = d.optString("persona"),
            botUin = d.optString("bot_uin"),
            joinUrl = d.optString("join_url"),
            qqGroup = d.optString("qq_group"),
            officialUrl = d.optString("official_url"),
            appid = d.optString("appid"),
            botName = d.optString("bot_name"),
            state = d.optString("state"),
            err = d.optString("err"),
            boundMine = d.optBoolean("bound_mine"),
            // 2026-12-04：QQ 机器人自己用的模型（空 = 默认，跟随聊天页）
            model = d.optString("model"),
            speak = d.optString("speak"),
            stickerPacks = packIds,
            tools = toolMap,
            needVerify = d.optBoolean("need_verify"),
            stage = d.optString("stage")
        )
    }

    /**
     * 设置 QQ 机器人回复用的模型（2026-12-04）。
     *
     * `POST /v1/qqbot/model`，body `{"account":"<bot_uin>","model":"<id>"}`；
     * `model = ""` 表示回到默认。**和聊天页的模型选择互不影响** ——
     * QQ 侧是独立的会话，所以这里单独存一份。
     */
    fun qqSetModel(account: String, model: String): Boolean {
        lastQqError = ""
        val body = JSONObject().put("account", account).put("model", model)
        val (c, j) = post("/v1/qqbot/model", body, token())
        if (c !in 200..299) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return false
        }
        val code = j.optInt("code", 0)
        if (code != 200 && code != 0) {
            lastQqError = j.optString("msg").ifBlank { "保存失败" }
            return false
        }
        return true
    }

    /**
     * 第一步：开一次扫码绑定会话。
     *
     * 2026-12-11：`code` 是**六位验证码**，`qr` 是服务端直出的 PNG（二维码图由服务器画，
     * 客户端只下载解码，见 [fetchQrBitmap]）；用户扫码进机器人后把六位码发过去。
     */
    fun qqBindStart(persona: String): QqBindCode? {
        lastQqError = ""
        val (c, j) = post("/v1/qqbot/bind/start", JSONObject().put("persona", persona), token())
        if (c !in 200..299) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return null
        }
        val d = j.optJSONObject("data") ?: run { lastQqError = "返回格式不对"; return null }
        val url = d.optString("official_url").ifBlank { d.optString("url") }
        val qr = d.optString("qr")
        // 2026-12-11：二维码只有服务端能出，没这张图就没法绑 —— 直接报错，不要静默留空。
        if (qr.isBlank()) {
            lastQqError = "没拿到二维码"
            return null
        }
        if (url.isBlank()) {
            lastQqError = "没拿到官方入口地址"
            return null
        }
        return QqBindCode(
            d.optString("code"), url, qr, d.optInt("expire", 0),
            d.optString("bot_uin"), d.optString("task_id")
        )
    }

    /**
     * 只取「当前这个账号还活着的 6 位验证码」：`GET /v1/qqbot/bind/code`。
     *
     * 后台也能给同一个账号出码（后台那张是 10 分钟）。谁后出谁把前一张置 expired，
     * 所以扫码页拿到码之后要拿这个接口对一次，别把一个已经作废的码摆在用户眼前。
     */
    fun qqBindCode(): String? {
        val (c, j) = get("/v1/qqbot/bind/code", token())
        if (c !in 200..299) return null
        return j.optJSONObject("data")?.optString("code")?.ifBlank { null }
    }

    /** 服务端出的二维码 PNG → Bitmap（网络 + 解码都在 IO 线程，调用方直接 await）。*/
    suspend fun fetchQrBitmap(url: String): android.graphics.Bitmap? {
        if (url.isBlank()) return null
        return withContext(Dispatchers.IO) {
            val bytes = runCatching { fetchImageRaw(url) }.getOrNull() ?: return@withContext null
            if (bytes.isEmpty()) return@withContext null
            runCatching {
                android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            }.getOrNull()
        }
    }

    /** 第二步：把用户自己机器人的 AppID / AppSecret 交回服务端校验并落库。*/
    fun qqBindCred(appid: String, secret: String, persona: String): Boolean {
        lastQqError = ""
        val body = JSONObject().put("appid", appid.trim())
            .put("secret", secret.trim()).put("persona", persona)
        val (c, j) = post("/v1/qqbot/bind/cred", body, token())
        if (c !in 200..299 || j.optInt("code", 1) != 0) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return false
        }
        return true
    }

    /** 轮询绑定结果：pending / done / expired。
     *
     * 2026-12-12：**优先带 task_id** —— 官方扫码绑定只有 `?task_id=` 那条会返回 done。
     * 老的 `?code=` 只是兜底（用户把码发进 QQ 之后由网关置 done），扫码进来永远等不到。
     */
    fun qqBindPoll(code: String): String? = qqBindPoll("", code)

    fun qqBindPoll(taskId: String, code: String): String? {
        val q = if (taskId.isNotBlank()) "task_id=" + URLEncoder.encode(taskId, "UTF-8")
        else "code=" + URLEncoder.encode(code, "UTF-8")
        val (c, j) = get("/v1/qqbot/bind/poll?" + q, token())
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: return null
        // 服务端在 done 之后还可能带 stage / code 字段：stage=cred 表示「已连上、等验证码」
        val st = d.optString("status").ifBlank { "pending" }
        if (st == "done") return "done"
        if (d.optString("stage") == "cred") return "cred"
        return st
    }

    /** 解绑（换绑时先调这个）。*/
    fun qqUnbind(): Boolean {
        val (c, _) = post("/v1/qqbot/unbind", JSONObject(), token())
        return c in 200..299
    }

    /**
     * 绑完之后换人设（2026-12-11）：`POST /v1/qqbot/persona`，body `{"persona":"<pid>"}`。
     * 服务端同时更新两条绑定表，QQ 侧立刻按新人设回话 —— 不用解绑重绑。
     *
     * 2026-12-12：[prompt] 是**本地人设的正文**。本地人设（`local-` 前缀）只有手机里这份
     * 正文，服务端库里 `persona_prompt` 是空的，`_persona_from_pid` 拿不到就一路回退，
     * 最后落到 `im_channel` 里那条 QQ 记录的昵称 —— 用户就看见机器人自称别人（霍书沉）。
     * 后端 `POST /v1/qqbot/persona` 早就支持 `{"prompt": ...}` 落 `persona_prompt`，
     * 只是客户端从来没传。云端人设（`PS` 开头）传空串即可，走服务端自己的正文。
     * 只传一个参数时行为与旧版完全一致（老调用点不用改）。
     */
    fun qqSetPersona(persona: String, prompt: String = ""): Boolean {
        lastQqError = ""
        val body = JSONObject().put("persona", persona)
        if (prompt.isNotBlank()) body.put("prompt", prompt)
        val (c, j) = post("/v1/qqbot/persona", body, token())
        if (c !in 200..299) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return false
        }
        val code = j.optInt("code", 0)
        if (code != 200 && code != 0) {
            lastQqError = j.optString("msg").ifBlank { "保存失败" }
            return false
        }
        return true
    }

    // ---------------- QQ 发言方式 / 表情包 / 全局工具（2026-12-11）----------------
    //
    // 用户原话：「发言方式和模型这些都是可以调的，表情包也是可以……就是那个可用工具它是
    // 所有的……你要单独做一个叫工具这个东西」。所以：
    //   · 发言方式 = `split` 分段 / `single` 整段，按 QQ 侧单独存；
    //   · 表情包 = 挑具体哪几套（不是总开关）；
    //   · 工具 = **全局一份**，不分机器人（见 `ui/ToolsScreen.kt`）。

    /** 表情包选项（`GET /v1/qqbot/sticker/options` → `[{id,name,cover,count}]`）。*/
    data class QqStickerPack(val id: String, val name: String, val cover: String, val count: Int)

    /** 发言方式：`POST /v1/qqbot/speak`，body `{"mode":"split"|"single"}`。*/
    fun qqSetSpeak(mode: String): Boolean {
        lastQqError = ""
        val (c, j) = post("/v1/qqbot/speak", JSONObject().put("mode", mode), token())
        if (c !in 200..299) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return false
        }
        val code = j.optInt("code", 0)
        if (code != 200 && code != 0) {
            lastQqError = j.optString("msg").ifBlank { "保存失败" }
            return false
        }
        return true
    }

    /** 可选的表情包（拿不到就是空列表，界面显示「云端还没有表情包」）。*/
    fun qqStickerOptions(): List<QqStickerPack> {
        lastQqError = ""
        val (c, j) = get("/v1/qqbot/sticker/options", token())
        if (c !in 200..299) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return emptyList()
        }
        // 信封是 `{code,data,msg}`；data 既可能是数组，也可能被包一层 `rows` / `packs`
        val arr = j.optJSONArray("data")
            ?: j.optJSONObject("data")?.optJSONArray("rows")
            ?: j.optJSONObject("data")?.optJSONArray("packs")
            ?: return emptyList()
        val out = ArrayList<QqStickerPack>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val id = o.optString("id")
            if (id.isBlank()) continue
            out.add(
                QqStickerPack(
                    id = id,
                    name = o.optString("name").ifBlank { id },
                    cover = o.optString("cover"),
                    count = o.optInt("count", 0)
                )
            )
        }
        return out
    }

    /** 保存选中的表情包：`POST /v1/qqbot/sticker`，body `{"packs":["id",…]}`。*/
    fun qqSetStickers(packs: List<String>): Boolean {
        lastQqError = ""
        val arr = org.json.JSONArray()
        packs.forEach { arr.put(it) }
        val (c, j) = post("/v1/qqbot/sticker", JSONObject().put("packs", arr), token())
        if (c !in 200..299) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return false
        }
        val code = j.optInt("code", 0)
        if (code != 200 && code != 0) {
            lastQqError = j.optString("msg").ifBlank { "保存失败" }
            return false
        }
        return true
    }

    /**
     * 保存**全局**工具开关：`POST /v1/qqbot/tools`，body `{"tools":{...}}`。
     * 整份提交（不是逐项），服务端存的就是这一份，对所有角色 / QQ 回复统一生效。
     */
    fun qqSetTools(tools: Map<String, Boolean>): Boolean {
        lastQqError = ""
        val o = JSONObject()
        tools.forEach { (k, v) -> o.put(k, v) }
        val (c, j) = post("/v1/qqbot/tools", JSONObject().put("tools", o), token())
        if (c !in 200..299) {
            lastQqError = friendlyError(c, j.optString("msg"))
            return false
        }
        val code = j.optInt("code", 0)
        if (code != 200 && code != 0) {
            lastQqError = j.optString("msg").ifBlank { "保存失败" }
            return false
        }
        return true
    }

    /** 二维码内容串 → Bitmap（本地画，不依赖第三方库）。*/
    fun qrToBitmap(content: String): android.graphics.Bitmap? = runCatching {
        val size = 640
        val bits = com.google.zxing.qrcode.QRCodeWriter()
            .encode(content, com.google.zxing.BarcodeFormat.QR_CODE, size, size)
        val bmp = android.graphics.Bitmap.createBitmap(size, size,
            android.graphics.Bitmap.Config.ARGB_8888)
        for (x in 0 until size) {
            for (y in 0 until size) {
                bmp.setPixel(x, y, if (bits[x, y]) android.graphics.Color.BLACK
                else android.graphics.Color.WHITE)
            }
        }
        bmp
    }.getOrNull()

    // ---------------- 模型状态（2026-11-15）----------------

    /** 一个可选模型：id、显示名、是否在线、可用率、单价（墨点/次，约）。*/
    data class ModelInfo(
        val id: String,
        val label: String,
        val online: Boolean,
        val uptime: Double,
        val points: Double
    )

    /**
     * 拉到可切换的模型 + 在线状态。
     *
     * 价格走 `/v1/llm/models`（用户可见价），状态走 `/v1/llm/status`（uptime）。
     * 两个都失败就退回本地写死的四个常用模型，保证弹窗永远有东西可选。
     */
    /**
     * 模型显示名兜底。
     *
     * ⚠️ 正常情况下用服务端 `label`（"DeepSeek 官方版" 这种，后台可改）。
     * 这个只在 label 为空时把 id 拼成能读的样子：`deepseek-flash` → `Deepseek Flash`。
     * 不要在这里写死中文名 —— 用户 2026-11-15 明确要求「同步官网的模型状态」。
     */
    fun displayName(id: String): String {
        val parts = id.split("-").filter { it.isNotBlank() }
        if (parts.isEmpty()) return id
        return parts.joinToString(" ") { p ->
            when {
                p.length <= 3 && (p.all { it.isDigit() || it == '.' } || p.all { it.isDigit() }) -> p
                p.lowercase() == "deepseek" -> "DeepSeek"
                else -> p.replaceFirstChar { it.uppercase() }
            }
        }
    }

    /**
     * 已切模型 → 后台配的 label（由 [modelList] 顺手记下来，[shortLabel] 用）。
     * 2026-11-29：**客户端不再自己编「快速版 / 免费版」这种名字**。
     */
    @Volatile
    private var modelLabels: Map<String, String> = emptyMap()

    fun modelList(): List<ModelInfo> {
        // 在线状态
        val status = HashMap<String, Pair<Boolean, Double>>()
        runCatching {
            val (c, j) = get("/v1/llm/status", token())
            if (c in 200..299) {
                val d = j.optJSONObject("data") ?: j
                val arr = d.optJSONArray("rows") ?: d.optJSONArray("models")
                    ?: d.optJSONArray("data")
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        val o = arr.optJSONObject(i) ?: continue
                        val m = o.optString("model").ifBlank { o.optString("id") }
                        if (m.isBlank()) continue
                        status[m] = Pair(
                            o.optBoolean("online"),
                            o.optDouble("uptime", 100.0)
                        )
                    }
                }
            }
        }

        // 模型清单 + 后台配的 label + 单价
        //
        // ⚠️ 2026-11-15 修：这个接口返回的是 `data.models`（不是 `rows`），
        //    字段是驼峰（`perCallPoints` / `inputPointsPerM`），`label` 服务端**一直都有**
        //    （"DeepSeek 官方版" 这种）。之前解析错了，所以界面上显示的是我们自己编的
        //    「快速版/免费版」，跟官网对不上。
        val out = ArrayList<ModelInfo>()
        val labels = HashMap<String, String>()
        runCatching {
            val (c, j) = get("/v1/llm/models", token())
            if (c in 200..299) {
                val arr = j.optJSONObject("data")?.optJSONArray("models")
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        val o = arr.optJSONObject(i) ?: continue
                        val id = o.optString("id")
                        if (id.isBlank()) continue
                        val perCall = o.optDouble("perCallPoints", 0.0)
                        val inPerM = o.optDouble("inputPointsPerM", 0.0)
                        val st = status[id]
                        val label = o.optString("label").ifBlank { displayName(id) }
                        labels[id] = label
                        out.add(
                            ModelInfo(
                                id = id,
                                label = label,
                                online = st?.first ?: true,
                                uptime = st?.second ?: 100.0,
                                points = if (perCall > 0) perCall else inPerM / 1000.0 * 2.0
                            )
                        )
                    }
                }
            }
        }
        if (labels.isNotEmpty()) modelLabels = labels

        // 2026-11-29（空壳化）：接口拿不到就**不编造模型**。
        // 只回落到 `/v1/app/config` 下发的 `models`（后台配的 label / 单价）；
        // 两边都没有 → 空列表，界面写「模型列表暂时拿不到，检查网络后重试」。
        // 顺序也不在客户端排了 —— 服务端给什么顺序就什么顺序。
        if (out.isEmpty()) {
            return serverModels.map {
                ModelInfo(it.id, it.label.ifBlank { displayName(it.id) }, true, 100.0, it.points)
            }
        }
        return out
    }

    // ---------------- AI 生图（2026-12-31）----------------
    //
    // 服务端 `GET /v1/llm/models` 的 `data.images` 下发**生图模型**（不在 `data.models` 里）；
    // `POST /v1/llm/image`（认用户 token，同 /v1/llm/chat）按次扣墨点，返回
    // `{"code":0,"data":{"url":"/v1/media/<sha1>.jpg","model":...,"points":N,"balance":N}}`。
    // 返回的 `url` 是相对路径 —— 跟 `uploadImage` 的 `img` 同一种，聊天页/朋友圈现有渲染都能直接用。

    /** 生图模型（`data.images[]` 的一项）。[priceCall] 为每次调用扣的墨点。*/
    data class ImageModelInfo(
        val id: String,
        val label: String,
        val priceCall: Double,
        val billingText: String
    )

    /** 上一次生图失败的原因（仿 [lastChatError]，界面直接显示，不吞掉）。*/
    @Volatile
    var lastImageError: String = ""

    /** 上一次生图扣了多少墨点 / 扣完还剩多少（`data.points` / `data.balance`）。没拿到就是 0 / -1。*/
    @Volatile
    var lastImagePoints: Double = 0.0

    @Volatile
    var lastImageBalance: Int = -1

    /**
     * 生图模型清单：`GET /v1/llm/models` → `data.images`。
     * 失败返回空列表（界面不编造模型）。
     */
    fun imageModels(): List<ImageModelInfo> {
        val out = ArrayList<ImageModelInfo>()
        runCatching {
            val (c, j) = get("/v1/llm/models", token())
            if (c in 200..299) {
                val arr = j.optJSONObject("data")?.optJSONArray("images")
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        val o = arr.optJSONObject(i) ?: continue
                        val id = o.optString("id").trim()
                        if (id.isBlank()) continue
                        val price = o.optDouble("priceCall", Double.NaN)
                            .takeIf { !it.isNaN() }
                            ?: o.optDouble("perCallPoints", 0.0)
                        out.add(
                            ImageModelInfo(
                                id = id,
                                label = o.optString("label").ifBlank { displayName(id) },
                                priceCall = price,
                                billingText = o.optString("billingText").ifBlank {
                                    if (price > 0) "按次 " + trimNum(price) + " 墨点/次" else ""
                                }
                            )
                        )
                    }
                }
            }
        }
        return out
    }

    private fun trimNum(v: Double): String =
        if (v == Math.floor(v) && !v.isInfinite()) v.toLong().toString()
        else java.math.BigDecimal.valueOf(v).stripTrailingZeros().toPlainString()

    /** 是不是生图模型 id（`data.images` 里那种，如 `gemini-3.1-flash-lite-image`）。*/
    fun isImageModel(id: String): Boolean {
        val s = id.trim().lowercase()
        if (s.isEmpty()) return false
        return s.contains("-image") || s.startsWith("image-") || s.contains("image-")
    }

    /**
     * AI 生图：`POST /v1/llm/image`，body `{"prompt":..., "model":...}`。
     * 成功返回 `data.url`（`/v1/media/xxx.jpg` 相对路径）；失败把服务端 msg 记进
     * [lastImageError] 并返回 null。
     */
    fun generateImage(prompt: String, model: String): String? {
        lastImageError = ""
        lastImagePoints = 0.0
        lastImageBalance = -1
        val p = prompt.trim()
        if (p.isEmpty()) {
            lastImageError = "提示词不能为空"
            return null
        }
        val body = JSONObject().put("prompt", p).put("model", model)
        val (code, json) = post("/v1/llm/image", body, token())
        // 成功：HTTP 2xx 且业务 code == 0（且 data.url 非空）。
        val biz = json.optInt("code", 0)
        if (code !in 200..299 || biz != 0) {
            val msg = json.optJSONObject("error")?.optString("message").orEmpty()
                .ifBlank { json.optString("msg") }
            val need = json.optJSONObject("data")?.optDouble("need", 0.0) ?: 0.0
            lastImageError = when {
                code == 402 || biz == 402 || msg.contains("墨点") || msg.contains("余额") ->
                    if (need > 0) "墨点不够了（这次需要 " + trimNum(need) + " 墨点），去商城充值"
                    else "墨点不够了，去商城充值"
                code == 401 || biz == 401 -> "登录过期，重新登录"
                msg.isNotBlank() -> msg
                else -> "生图失败（$code）"
            }
            return null
        }
        val d = json.optJSONObject("data")
        val url = d?.optString("url").orEmpty()
        if (url.isBlank()) {
            lastImageError = "没有拿到图片地址"
            return null
        }
        lastImagePoints = d?.optDouble("points", 0.0) ?: 0.0
        lastImageBalance = d?.optInt("balance", -1) ?: -1
        return url
    }

    // ---------------- 商城商品（2026-11-24，对标 iOS ShopProduct）----------------
    //
    // 服务端驱动：会员几档、多少钱、按次套餐、权益文案全从 /v1/shop/products 读，
    // 客户端**不写死价格**（iOS 2.8 明确：档位数量与价格由服务端决定）。
    data class ShopProduct(
        val id: String,
        val title: String,
        val days: Int,
        val priceCents: Int,
        val weekTotal: Int = 0,
        val percent: Int = 0,
        val label: String = "",
        val kind: String = "member",   // "member" / "uses" / "quota"
        val uses: Int = 0,
        val listPriceCents: Int = 0,   // 面价（划线原价）；0 = 没给
        val discountPercent: Int = 100,
        val benefits: List<String> = emptyList(),
        val grantPoints: Int = 0,
        /// 额度包到账额度点数（服务端 points；老服务端只给 grant_points，两个都认）
        val points: Int = 0,
        /// 额度包折算的可聊条数（服务端 est_messages，端上别自己除法）
        val estMessages: Int = 0,
        /// 额度包折算的 token 当量（2026-11-27：额度按 token 讲，不再讲条数）
        val tokensTotal: Int = 0,
        val freeMinutes: Int = 0,
        val signinBonus: Int = 0,
        val usesPerYuan: Int = 0,
        val minSellUses: Int = 0
    )

    /** GET /v1/shop/products（无需 token）。失败返回空列表。*/
    fun shopProducts(): List<ShopProduct> {
        val (code, json) = get("/v1/shop/products", null)
        if (code !in 200..299) return emptyList()
        val d = json.optJSONObject("data") ?: json
        val arr = d.optJSONArray("items") ?: d.optJSONArray("rows") ?: return emptyList()
        val out = ArrayList<ShopProduct>(arr.length())
        for (i in 0 until arr.length()) {
            val r = arr.optJSONObject(i) ?: continue
            val id = r.optString("id").ifEmpty { r.optInt("id").toString() }
            if (id.isBlank() || id == "0") continue
            val benefits = ArrayList<String>()
            r.optJSONArray("benefits")?.let { ba ->
                for (k in 0 until ba.length()) benefits.add(ba.optString(k))
            }
            out.add(
                ShopProduct(
                    id = id, title = r.optString("title"), days = r.optInt("days"),
                    priceCents = r.optInt("price_cents"), weekTotal = r.optInt("week_total"),
                    percent = r.optInt("percent"), label = r.optString("label"),
                    kind = r.optString("kind", "member"), uses = r.optInt("uses"),
                    listPriceCents = r.optInt("list_price_cents"),
                    discountPercent = r.optInt("discount_percent", 100),
                    benefits = benefits, grantPoints = r.optInt("grant_points"),
                    freeMinutes = r.optInt("free_minutes"),
                    signinBonus = r.optInt("signin_bonus"),
                    usesPerYuan = r.optInt("uses_per_yuan"),
                    minSellUses = r.optInt("min_sell_uses"),
                    points = if (r.has("points")) r.optInt("points")
                             else r.optInt("grant_points"),
                    estMessages = r.optInt("est_messages"),
                    tokensTotal = r.optInt("tokens_total")
                )
            )
        }
        return out
    }

    // ---------------- 商城下单 / 查单（对齐 iOS /v1/shop/order）----------------
    //
    // 2026-11-27：会员、额度包（kind=quota）、按次共用这一条链路。
    // 之前商城会员走 /v1/pay/session（只给收银台跳转，没有聚合码、也没法轮询到账）；
    // 换成 /v1/shop/order 后与 iOS 完全同源：下单拿 order_id + pay_link，
    // 查单看 state == "paid"。

    data class ShopOrder(
        val orderId: String,
        val payUrl: String,
        val payLink: String,
        /// 2026-11-30：`/pay` 返回的二维码内容（可能是 `wxp://`、`https://liteapp…`、
        /// `https://qrs-…`、`https://qr.alipay.com/…`）。**是内容，不是图片地址。**
        val qrcode: String,
        val kind: String,
        val days: Int,
        val points: Int,
        val uses: Int,
        /// 2026-12-09 支付分链（`POST /v1/shop/order` 下发）：
        /// `alipay` = 支付宝官方 H5（App 内**外跳**，不出码）/ `epay` = 聚合短链出码 /
        /// `manual` = 人工。空 = 老服务端，按老逻辑走。
        val channel: String = ""
    ) {
        /** 支付宝单：不出二维码，直接 `Intent.ACTION_VIEW` 交给支付宝 App。*/
        val isAlipay: Boolean get() = channel.equals("alipay", ignoreCase = true)

        /**
         * 二维码真正要编码的内容。
         *
         * 2026-12-09 用户投诉的就是这里：支付宝单把
         * `https://openapi.alipay.com/gateway.do?...` 收银台链接画成二维码，
         * 支付宝「扫一扫」认出是普通网址 →「未完成支付，请用浏览器打开」。
         * 现在 `alipay` 一律**不出码**（返回空串），走外跳。
         */
        val qrContent: String get() = when {
            isAlipay -> ""
            // epay / 老服务端：网关码优先（微信能识别的 code_url），退聚合短链
            qrcode.isNotBlank() -> qrcode
            else -> payLink.ifBlank { payUrl }
        }
    }

    /** POST /v1/shop/order。失败返回 null，原因进 [lastPayError]。*/
    fun shopOrder(productId: String, payType: String = "wxpay"): ShopOrder? {
        lastPayError = ""
        val (c, j) = post(
            "/v1/shop/order",
            JSONObject().put("product_id", productId).put("pay_type", payType),
            token()
        )
        if (c !in 200..299) { lastPayError = friendlyError(c, j.optString("msg")); return null }
        val code = j.optInt("code", -1)
        if (code != 200 && code != 0) {
            lastPayError = j.optString("msg").ifBlank { "下单失败" }
            return null
        }
        val d = j.optJSONObject("data") ?: run { lastPayError = "返回格式不对"; return null }
        val oid = d.optString("order_id")
        if (oid.isBlank()) { lastPayError = "下单没有返回订单号"; return null }
        return ShopOrder(
            orderId = oid,
            payUrl = d.optString("pay_url").ifBlank { d.optString("payUrl") },
            payLink = d.optString("pay_link").ifBlank { d.optString("payLink") },
            // 2026-11-30：`/pay` 回来的二维码**内容**（wxp:// / liteapp / qrs- / qr.alipay.com），
            // 客户端一律当内容画码，绝不当图片 URL。
            qrcode = d.optString("qrcode").ifBlank { d.optString("qr_code") },
            kind = d.optString("kind", "member"),
            days = d.optInt("days"),
            points = d.optInt("points"),
            uses = d.optInt("uses"),
            // 2026-12-09：支付宝 / 聚合短链的分流标记，界面靠它决定「出码还是外跳」
            channel = channelOf(d)
        )
    }

    /** GET /v1/shop/orders/<id>：state=paid 即到账，amount 为到账墨点/天数/次数。*/
    fun shopOrderStatus(orderId: String): Pair<String, Int> {
        val (c, j) = get("/v1/shop/orders/" + URLEncoder.encode(orderId, "UTF-8"), token())
        if (c !in 200..299) return "" to 0
        val d = j.optJSONObject("data") ?: return "" to 0
        val st = d.optString("state")
        val amount = when {
            d.has("points") && d.optInt("points") > 0 -> d.optInt("points")
            d.optInt("uses") > 0 -> d.optInt("uses")
            else -> d.optInt("days")
        }
        return st to amount
    }

    // ---------------- 全屏收银台（2026-12-27，对齐 iOS `PayCashierView`）----------------
    //
    // 数据仍是同一套接口（订单号即凭证，免登录）—— 与 iOS `APIClient.*` 逐字段同口径：
    //   · 出码：GET  /v1/shop/paylink/<oid>/pay?type=wxpay|alipay   → 裸 JSON `{ok, qrcode, scheme, msg}`
    //   · 查单：GET  /v1/shop/paylink/<oid>/state                   → ok() 包装 `data.{state,kind,amount,uses,days,points}`
    //   · 支付宝下单：POST /v1/shop/alipay/create {order_id, pc:false} → 裸 JSON `{ok, pay_url, fallback, order_str, mobile_url, msg}`

    /**
     * 业务成功判定：兼容 `ok()` 包装的 `code==200/0` 和裸 JSON 的 `ok:true` 两种写法。
     * 两者都没有时（已经剥过 data 的内层对象）按成功算。
     */
    private fun okOf(d: JSONObject): Boolean {
        if (d.has("ok")) return d.optBoolean("ok", false)
        val code = d.optInt("code", 200)
        return code == 200 || code == 0
    }

    /** 收银台出码结果（`/v1/shop/paylink/<oid>/pay`）。*/
    data class PaylinkCode(
        val ok: Boolean,
        val qrcode: String,
        val scheme: String,
        val msg: String,
        /** 服务端直出的码图 URL（小程序码 / 静态码图片）：非空时直接显示这张图，别当文本编码。 */
        val qrImage: String = "",
        /** 可扫的真实码内容（wxp:// / qr.alipay.com / liteapp 短链等）：非空时本地 zxing 画码。 */
        val qrPayload: String = "",
        val codeType: String = "",
        val via: String = ""
    ) {
        /** 是否按图片显示（小程序码 / code_type=图片 / 微信收款单 data URI）。 */
        val isImageQr: Boolean
            get() = qrImage.isNotBlank()
                || codeType.contains("图片")
                || codeType.equals("image", ignoreCase = true)
                || qrPayload.startsWith("data:image/", ignoreCase = true)
                || (via.equals("sjt", ignoreCase = true) && qrcode.startsWith("http", ignoreCase = true))

        /** 真正要展示/编码的码：图片 URL 或可编码文本。 */
        val displayQr: String
            get() = if (isImageQr) qrImage.ifBlank { qrcode } else qrPayload.ifBlank { qrcode }
    }

    /**
     * `GET /v1/shop/paylink/<oid>/pay?type=wxpay|alipay`（免鉴权，订单号即凭证）。
     *
     * 返回是**裸 JSON**（`_issue_code` 直接 jsonify，没有 code/data 包装）：
     *   `{ok:true, qrcode, qr_payload, qr_image, code_type, via, scheme, amount, channel, order_no}`
     * 重要：sjt 发单助手 / payadmin 的 `code_type=图片` 通道只给**小程序码图片 URL**，
     * `qrcode` 此时是图片地址而不是可编码文本；客户端必须按 `isImageQr` 直接加载图片，
     * 否则会把图片地址编码成一个扫不出付款页的假二维码。
     */
    fun paylinkPay(orderId: String, type: String): PaylinkCode? {
        val enc = URLEncoder.encode(orderId, "UTF-8")
        val t = if (type.trim().equals("alipay", ignoreCase = true)) "alipay" else "wxpay"
        // 2026-12-30：带 img=1 —— 告诉云端「客户端能直接显示 data:image 小程序码」，
        // 否则云端会把微信收款单小程序码降级成聚合短链二维码（App 里只出短链码，付不了款）。
        val (c, j) = get("/v1/shop/paylink/$enc/pay?type=$t&img=1", null)
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: j
        return PaylinkCode(
            ok = okOf(d),
            qrcode = d.optString("qrcode"),
            scheme = d.optString("scheme"),
            msg = d.optString("msg"),
            qrImage = d.optString("qr_image").ifBlank { d.optString("qr_url") },
            qrPayload = d.optString("qr_payload"),
            codeType = d.optString("code_type"),
            via = d.optString("via")
        )
    }

    /** 收银台免鉴权查单结果（`/v1/shop/paylink/<oid>/state`）。*/
    data class PaylinkState(
        val state: String,
        val kind: String,
        val amount: String,
        val uses: Int,
        val days: Int,
        val points: Int
    ) {
        val paid: Boolean get() = state.equals("paid", ignoreCase = true)
    }

    /**
     * `GET /v1/shop/paylink/<oid>/state`（免鉴权，和网页「回到商家」结果页同一个接口）。
     * 后端是 `ok({...})` 包装 → `{code:200, data:{order_no,state,kind,amount,uses,days,points,…}}`；
     * `state`：pending / paid / closed / none（none = 订单不存在或跨节点还没同步到）。
     */
    fun paylinkState(orderId: String): PaylinkState? {
        val enc = URLEncoder.encode(orderId, "UTF-8")
        val (c, j) = get("/v1/shop/paylink/$enc/state", null)
        if (c !in 200..299) return null
        val outerOk = okOf(j)
        if (!outerOk) return null
        val d = j.optJSONObject("data") ?: j
        return PaylinkState(
            state = d.optString("state"),
            kind = d.optString("kind", "member"),
            amount = d.optString("amount"),
            uses = d.optInt("uses"),
            days = d.optInt("days"),
            points = d.optInt("points")
        )
    }

    /** 支付宝下单结果（`/v1/shop/alipay/create`）。*/
    data class AlipayCreate(
        val ok: Boolean,
        val payUrl: String,
        val fallback: String,
        val msg: String,
        val orderStr: String,
        /** `fallback == "copy_to_mobile"` 时给手机站链接（要复制给用户）。*/
        val mobileUrl: String = ""
    )

    /**
     * `POST /v1/shop/alipay/create {order_id, pc:false}`（带登录态）。
     *
     * 返回是**裸 JSON**（`jsonify(resp)` 没有 code/data 包装）：
     *   `{ok:true, pay_url, order_str?, fallback, mobile_url?, msg?}` / `{ok:false, code, msg}`。
     * `fallback`：`alipay_qr` = 手机端额度用完 → 用 `pay_url` 在 App 内画码；
     * `copy_to_mobile` = 电脑端额度用完 → 复制 `mobile_url`。
     */
    fun alipayCreate(orderId: String): AlipayCreate? {
        val (c, j) = post(
            "/v1/shop/alipay/create",
            JSONObject().put("order_id", orderId).put("pc", false),
            token()
        )
        if (c !in 200..299) return null
        val d = j.optJSONObject("data") ?: j
        return AlipayCreate(
            ok = okOf(d),
            payUrl = d.optString("pay_url"),
            fallback = d.optString("fallback"),
            msg = d.optString("msg"),
            orderStr = d.optString("order_str"),
            mobileUrl = d.optString("mobile_url")
        )
    }

    // ---------------- 模型状态（2026-11-24，对标官网 / iOS /v1/models/status）----------------
    //
    // 用户：「模型状态你不应该都是能看到历史的一个记录吗？你现在只有一个小圆点」。
    // 改成读 `/v1/models/status`（官网/iOS 同源，无需 token），每行带历史探测序列 +
    // 四态当前状态。解析口径严格照 iOS ServerStatusView.build / liveStatus。

    /** 每行模型状态。`samples` = 历史竖条（true 绿 / false 红）；空 = 没数据画灰占位。*/
    data class ModelStatus(
        val model: String,
        val state: Int,          // 0 正常 / 1 波动 / 2 异常 / 3 未监控（无 providers）
        val samples: List<Boolean>,
        val rangeLabel: String,  // "近 30 分钟" / "近 24 小时" / ""
        val rate: Double,        // 0..1 可用率
        val avgLatencySec: Double?,
        val recentSource: String,
        val coverageMinutes: Int,
        val officialState: String,   // 官方状态 state（stale=false 才有）
        val officialDetail: String
    ) {
        companion object {
            const val OK = 0
            const val UNSTABLE = 1
            const val DOWN = 2
            const val UNKNOWN = 3
        }
    }

    /** GET /v1/models/status，无需 token。失败返回 null（调用方用 relayStatus 缓存兜底）。*/
    fun modelsStatus(): List<ModelStatus>? {
        val (code, json) = get("/v1/models/status", null)
        if (code !in 200..299) return null
        val arr = json.optJSONObject("data")?.optJSONArray("rows")
            ?: json.optJSONArray("rows")
            ?: return null
        val out = ArrayList<ModelStatus>(arr.length())
        for (i in 0 until arr.length()) {
            val row = arr.optJSONObject(i) ?: continue
            val model = row.optString("model")
            if (model.isBlank()) continue

            // 当前状态：providers[].alive（任一存活）。alive 但 fail_count>0 = 波动。
            val providers = row.optJSONArray("providers")
            var state = ModelStatus.UNKNOWN
            if (providers != null && providers.length() > 0) {
                var alive = 0
                var failSum = 0
                for (k in 0 until providers.length()) {
                    val p = providers.optJSONObject(k) ?: continue
                    if (p.optBoolean("alive", false)) {
                        alive++
                        failSum += p.optInt("fail_count", 0)
                    }
                }
                state = when {
                    alive == 0 -> ModelStatus.DOWN
                    failSum > 0 -> ModelStatus.UNSTABLE
                    else -> ModelStatus.OK
                }
            }

            // 2026-11-25 固定口径（与 iOS build / 官网一致）：
            //   ① `recent`（近 30 分钟逐点，>=0.5 判绿）非空 → 竖条和可用率**都用它**，范围锁「近 30 分钟」；
            //      recent 存在但内容无效时**不回落**，按无数据显示，不拿 24h 旧口径冒充 30 分钟。
            //   ② 只有 recent 字段缺失 / 空数组才回落 `history`（30 分钟一桶，近 24 小时），如实写范围。
            //   ③ 两者都没有 → 空 samples，界面显示「— / 暂无探测数据」，绝不编造。
            val samples = ArrayList<Boolean>()
            var okSum = 0
            var totalSum = 0
            var range = ""
            val recent = row.optJSONArray("recent")
            val recentPresent = recent != null && recent.length() > 0
            if (recent != null && recentPresent) {
                val vals = ArrayList<Double>()
                var valid = true
                for (k in 0 until recent.length()) {
                    val v = recent.opt(k)
                    val num = when (v) {
                        is Number -> v.toDouble()
                        is Boolean -> if (v) 1.0 else 0.0
                        else -> Double.NaN
                    }
                    if (num.isNaN()) { valid = false; break }
                    vals.add(num)
                }
                if (valid && vals.isNotEmpty()) {
                    for (v in vals) {
                        val ok = v >= 0.5
                        samples.add(ok)
                        if (ok) okSum++
                        totalSum++
                    }
                }
                range = "近 30 分钟"   // recent 存在就锁 30 分钟口径，内容无效也不偷换 24h
            }
            if (!recentPresent) {
                val history = row.optJSONArray("history")
                if (history != null) {
                    for (k in 0 until history.length()) {
                        val h = history.optJSONObject(k) ?: continue
                        val t = h.optInt("total", 0)
                        if (t <= 0) continue   // 空桶跳过，别把"没探测过"画成红
                        val ok = h.optInt("ok", 0)
                        okSum += ok
                        totalSum += t
                        samples.add(ok >= t)   // 一桶全成功才绿
                    }
                    if (totalSum > 0) range = "近 24 小时"
                }
            }
            val rate = if (totalSum > 0) (okSum.toDouble() / totalSum).coerceIn(0.0, 1.0) else 0.0
            // 没数据时也按默认口径写「近 30 分钟」，不要凭空冒出 24 小时口径
            if (range.isEmpty()) range = "近 30 分钟"

            // 官方状态：stale=false 才显示（过期结论不摆给用户）
            var officialState = ""
            var officialDetail = ""
            val official = row.optJSONObject("official_status")
            if (official != null && !official.optBoolean("stale", false)) {
                officialState = official.optString("state")
                officialDetail = official.optString("detail")
            }

            val latency = if (row.isNull("avg_latency_sec")) null
                          else row.optDouble("avg_latency_sec", Double.NaN).let {
                              if (it.isNaN()) null else it
                          }
            out.add(
                ModelStatus(
                    model = model,
                    state = state,
                    samples = samples,
                    rangeLabel = range,
                    rate = rate,
                    avgLatencySec = latency,
                    recentSource = row.optString("recent_source"),
                    coverageMinutes = row.optInt("coverage_minutes", 0),
                    officialState = officialState,
                    officialDetail = officialDetail
                )
            )
        }
        return out
    }

    /**
     * 模型短名（2026-11-29 空壳化：**删掉写死的映射表**）。
     *
     * 优先级：`/v1/app/config` 下发的 label → `/v1/llm/models` 的 label →
     * 由 id 推出来的可读名。客户端不再自己起「快速版 / 免费版」这种业务别名，
     * 否则后台改了模型定位，界面上还挂着老名字。
     */
    fun shortLabel(id: String): String {
        serverModels.firstOrNull { it.id == id }?.let { if (it.label.isNotBlank()) return it.label }
        modelLabels[id]?.let { if (it.isNotBlank()) return it }
        return displayName(id)
    }

    /** 会话记录（本地存，`pid` 是人设 id）。*/
    /**
     * 枚举**本账号所有有消息的 pid**（2026-11-17，P0 诊断 + 孤儿救济用）。
     * 会话存在 prefs 的 `conv_<pid>#<账号>` 键里，不是文件 —— 所以这里扫 prefs，不扫目录。
     *
     * 2026-12-13：键尾带账号短标识（见 [com.aevis.android.core.AccountScope]），
     * 这里只认本账号的，别的账号的键原样躺在盘上但不出现。
     */
    fun allConvPids(): List<String> = runCatching {
        prefs().all.keys.mapNotNull { pidOfConvKey(it) }.filter { it.isNotBlank() }
    }.getOrDefault(emptyList())

    /**
     * `conv_<pid>#<key>` → `pid`；不是本账号的会话键返回 null。
     *
     * `conv_at_<pid>#<key>` 也算「以 conv_ 开头」，必须先排掉，不然会被当成 pid。
     */
    private fun pidOfConvKey(k: String): String? {
        val suffix = "#" + com.aevis.android.core.AccountScope.key(appCtx)
        if (!k.endsWith(suffix)) return null
        val body = k.removeSuffix(suffix)
        if (!body.startsWith("conv_") || body.startsWith("conv_at_")) return null
        return body.removePrefix("conv_").takeIf { it.isNotBlank() }
    }

    private fun convKey(pid: String) =
        com.aevis.android.core.AccountScope.pkey(appCtx, "conv_" + pid)

    fun loadConv(pid: String): List<Msg> {
        val raw = prefs().getString(convKey(pid), "") ?: return emptyList()
        if (raw.isBlank()) return emptyList()
        return runCatching {
            val arr = org.json.JSONArray(raw)
            (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                // `w` 是群聊的发言人（人设 id）；`i` 是表情包图片路径。
                // 老数据没这两个字段 → 空串，正好是默认值
                Msg(
                    o.optString("role"), o.optString("content"),
                    o.optString("w"), o.optString("i"),
                    o.optString("x") == "1",
                    o.optString("q"),
                    o.optString("p") == "1",
                    o.optString("call")
                )
            }
        }.getOrDefault(emptyList())
    }

    fun saveConv(pid: String, list: List<Msg>) {
        val arr = org.json.JSONArray()
        list.forEach {
            val o = JSONObject().put("role", it.role).put("content", it.content)
                .put("w", it.who)
            // 只有表情包消息才写 `i`，普通文字消息不多存一个空键（老版本读回来也不受影响）
            if (it.img.isNotEmpty()) o.put("i", it.img)
            // 「从上下文移除」的标记（不写 false，省空间）
            if (it.skip) o.put("x", "1")
            if (it.quote.isNotEmpty()) o.put("q", it.quote)
            // 主动唤醒来的一条（132），不写 false 省空间
            if (it.proactive) o.put("p", "1")
            // 通话记录气泡（2026-12-19）
            if (it.call.isNotEmpty()) o.put("call", it.call)
            arr.put(o)
        }
        prefs().edit().putString(convKey(pid), arr.toString())
            // 顺手记「最后一次说话的时间」：聊天列表要按它混排（群 + 人一起倒序）
            .putLong(convAtKey(pid), System.currentTimeMillis())
            .apply()
        // convAt 变了 → 通知聊天列表重算「按最近聊天时间倒序」（2026-12-12）。
        // 列表的 remember(persons, groups, q, sortTick) 靠这个 key 才会破缓存。
        com.aevis.android.core.ConvOrderTick.bump()
        // 又跟这个角色说话了 → 之前的「删会话」标记作废，列表里重新出现（2026-12-12）
        runCatching { unmarkConvDeleted(pid) }
        // 云备份（2026-11-16）：30 秒节流、后台线程推一次。
        // 放后台是因为 saveConv 是在 UI 线程调的，不能让它等网络。
        runCatching { Thread { runCatching { backupPushThrottled() } }.start() }
        // 常驻通知的正文 = 最近一条消息摘要（2026-11-16）
        runCatching {
            val last = list.lastOrNull()
            if (last != null) {
                com.aevis.android.core.AeviService.lastPreview =
                    if (last.content == "[图片]") "[图片]"
                    else if (last.img.isNotEmpty()) "[表情]"
                    else last.content.take(40)
                com.aevis.android.core.AeviService.refresh(appCtx)
            }
        }
    }

    private fun convAtKey(pid: String) =
        com.aevis.android.core.AccountScope.pkey(appCtx, "conv_at_" + pid)

    /**
     * 悬浮窗写会话时 +1（2026-12-05，1.1.118）。
     *
     * 聊天页 `LaunchedEffect(pid, 这个值)` 订阅它 —— 用户在悬浮窗里聊完回到 App，
     * 已打开的那个会话页会重新读盘，不会出现「浮窗里有、主界面没有」的错觉。
     * 只由 [saveConvFromOverlay] 自增：聊天页自己 saveConv 不会触发重载（否则会打断逐字动画）。
     */
    val convExternalTick = androidx.compose.runtime.mutableIntStateOf(0)

    /** 悬浮窗专用写会话（写完通知聊天页刷新）。*/
    fun saveConvFromOverlay(pid: String, list: List<Msg>) {
        saveConv(pid, list)
        runCatching { convExternalTick.intValue++ }
    }

    /** 这个会话最后一次落盘的时间。没聊过返回 0。*/
    fun convAt(pid: String): Long = prefs().getLong(convAtKey(pid), 0L)

    // ---------------- 删会话（2026-12-12）----------------
    //
    // 用户报的 bug：「删掉会话，切个 tab 回来它又有了」。
    // 根因有两层：
    //   ① `clearConv` 只删本地 prefs，云端 `/v1/chat/backup` 那份没动，下次
    //      「本地空 → 自动恢复」又把它拉回来（连人设都靠 OrphanConvs 补回来）；
    //   ② 列表是遍历人设重画的，只清消息不清人设时，行本身还在。
    // 所以这里落一个**删除标记**（tombstone），三件事一起做：
    //   · 列表按它过滤（见 ChatTab）
    //   · 云备份推送时把它作为 `deleted` 报上去
    //   · 备份恢复时跳过它，绝不复活
    // 用户再跟这个角色说话（saveConv）就自动清标记 —— 会话回来了是用户自己要的。

    // 2026-12-13：删除标记也按账号分 —— A 删过的会话，B 登录后照样能聊。
    private fun delKey() = com.aevis.android.core.AccountScope.pkey(appCtx, "conv_deleted")

    fun deletedConvPids(): List<String> = runCatching {
        val raw = prefs().getString(delKey(), "") ?: return emptyList()
        if (raw.isBlank()) return emptyList()
        val arr = org.json.JSONArray(raw)
        (0 until arr.length()).mapNotNull { arr.optString(it).takeIf { s -> s.isNotBlank() } }
    }.getOrDefault(emptyList())

    private fun markConvDeleted(pid: String) {
        val cur = deletedConvPids().toMutableList()
        if (cur.contains(pid)) return
        cur.add(pid)
        val arr = org.json.JSONArray()
        cur.forEach { arr.put(it) }
        prefs().edit().putString(delKey(), arr.toString()).apply()
    }

    private fun unmarkConvDeleted(pid: String) {
        val cur = deletedConvPids()
        if (cur.isEmpty() || !cur.contains(pid)) return
        val arr = org.json.JSONArray()
        cur.filterNot { it == pid }.forEach { arr.put(it) }
        prefs().edit().putString(delKey(), arr.toString()).apply()
    }

    /** 这个会话是不是被用户删过（删过且没再说话 → 列表不显示）。*/
    fun isConvDeleted(pid: String): Boolean = deletedConvPids().contains(pid)

    /** 清空这个会话的消息，角色本身保留（列表里还会在，显示「还没有聊过」）。
     *
     * 2026-12-12：清完也把云端那份覆盖掉，否则清空过的消息下次会被旧备份灌回来。
     */
    fun clearConv(pid: String) {
        prefs().edit().remove(convKey(pid)).remove(convAtKey(pid)).apply()
        runCatching { Thread { runCatching { backupPush(allowEmpty = true) } }.start() }
    }

    /** 彻底删掉这个会话（消息 + 时间 + 删除标记 + 云端那份）。
     *
     * 2026-12-12 用户报的「删了会话切个 tab 又回来」就是走这里修的：
     *   · 本地：消息键、时间键全删，并落一个删除标记（列表按它过滤）
     *   · 云端：`DELETE /v1/chat/backup?pid=` 定点删 + 整包覆盖（允许空包）
     */
    fun deleteConv(pid: String) {
        prefs().edit().remove(convKey(pid)).remove(convAtKey(pid)).apply()
        runCatching { markConvDeleted(pid) }
        // 服务端定点删一次（不依赖整包推送是否成功）
        runCatching { Thread { runCatching { deleteBackupConv(pid) } }.start() }
        // 整包覆盖：删除最后一个会话时本地是空的，必须 allowEmpty 才不会留残影
        runCatching { Thread { runCatching { backupPush(allowEmpty = true) } }.start() }
    }

    /** 只删云端这一个会话：`DELETE /v1/chat/backup?pid=<pid>`（2026-12-12）。*/
    fun deleteBackupConv(pid: String): Boolean {
        val t = token() ?: return false
        var conn: java.net.HttpURLConnection? = null
        return try {
            val q = java.net.URLEncoder.encode(pid, "UTF-8")
            conn = (java.net.URL(baseUrl() + "/v1/chat/backup?pid=" + q).openConnection()
                    as java.net.HttpURLConnection).apply {
                requestMethod = "DELETE"
                connectTimeout = 12000
                readTimeout = 30000
                setRequestProperty("Authorization", "Bearer $t")
            }
            conn.responseCode in 200..299
        } catch (e: Exception) {
            false
        } finally {
            runCatching { conn?.disconnect() }
        }
    }

    /**
     * 表情包一套。后端 `emoji_pack` + `emoji_item`（`items` 是图 URL 数组）。
     *
     * `items`（2026-11-16 补）：`/v1/emoji/list` 每一行**自带**这一套里所有的图 URL
     * （相对路径，如 `/v1/media/9801….jpg`），以前解析时丢掉了 —— 结果就是
     * App 里只能看到一套封面，点进去没有内容可发。放最后 + 默认空列表，老调用点不受影响。
     */
    data class EmojiPack(
        val id: String,
        val name: String,
        val intro: String,
        val cover: String,
        val count: Int,
        val official: Boolean,
        val items: List<String> = emptyList(),
        /** 2026-12-11 广场重做：作者显示名（后端 `author`；官方为「官方」，空 = 没给）。*/
        val author: String = "",
        /** 下载次数（后端 `download_count`；老后端没有就退回 `use_count`）。*/
        val downloads: Int = 0,
        /** 动图包（后端 `animated=1` 才有，卡片右上角出「动图」角标）。*/
        val animated: Boolean = false,
        /** 上架时间（`created_at`），「最新」排序用。*/
        val createdAt: String = ""
    )

    /** 一行表情包 JSON → [EmojiPack]（列表 / 我的分享共用一套字段）。*/
    private fun emojiPackRow(o: JSONObject): EmojiPack {
        val items = o.optJSONArray("items")
        // items 是这一套里所有图的相对路径；顺序就是后端的顺序（别 shuffle，用户认得位置）
        val urls = ArrayList<String>(items?.length() ?: 0)
        if (items != null) {
            for (j in 0 until items.length()) {
                val u = items.optString(j)
                if (u.isNotEmpty()) urls.add(u)
            }
        }
        val use = o.optInt("use_count")
        return EmojiPack(
            id = o.optString("id"),
            name = o.optString("name"),
            intro = o.optString("intro"),
            cover = o.optString("cover_url").ifEmpty { urls.firstOrNull().orEmpty() },
            count = o.optInt("count").let { if (it > 0) it else urls.size },
            official = o.optInt("is_official") == 1,
            items = urls,
            author = o.optString("author"),
            // `download_count` 缺失（老后端）→ 用 use_count 兜底，不编造 0
            downloads = if (o.has("download_count")) o.optInt("download_count") else use,
            animated = o.optInt("animated") == 1,
            createdAt = o.optString("created_at")
        )
    }

    fun emojiPacks(): List<EmojiPack> {
        val (code, json) = getWith("/v1/emoji/list", emptyMap(), token())
        if (code !in 200..299) return emptyList()
        val d = json.optJSONObject("data") ?: return emptyList()
        val arr = d.optJSONArray("rows") ?: return emptyList()
        val out = ArrayList<EmojiPack>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(emojiPackRow(o))
        }
        return out
    }

    /** 播放地址。后端代取（带 `Cookie: os=ios`），拿不到就降 128k 再试一次。 */
    /** 客户端直连网易云明文接口（不经我们服务器）；失败返回 null。 */
    private fun neteaseGet(url: String): JSONObject? {
        return try {
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 8000
                readTimeout = 8000
                setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36")
                setRequestProperty("Referer", "https://music.163.com/")
            }
            val text = conn.inputStream.bufferedReader().use { it.readText() }
            conn.disconnect()
            JSONObject(text)
        } catch (e: Exception) {
            null
        }
    }

    /** 音乐代理：GET /v1/music/<path>?query → data 对象（推荐/歌单/歌词等）。 */
    fun musicProxy(path: String, query: String = ""): JSONObject? {
        val p = "/v1/music/" + path.trimStart('/') + if (query.isBlank()) "" else "?" + query
        val (code, json) = runCatching { get(p, token()) }.getOrNull() ?: return null
        if (code !in 200..299) return null
        return json.optJSONObject("data") ?: json
    }

    /** 推荐歌单（personalized/playlist）。 */
    fun musicRecommendPlaylists(limit: Int = 12): JSONObject? =
        musicProxy("personalized/playlist", "limit=$limit")

    /** 推荐新歌（personalized/newsong）。 */
    fun musicNewSongs(limit: Int = 12): JSONObject? =
        musicProxy("personalized/newsong", "limit=$limit")

    /** 热歌榜（toplist，id=3778678）——客户端直连网易云。 */
    fun musicHotList(): JSONObject? {
        val d = neteaseGet("https://music.163.com/api/playlist/detail?id=3778678")
        if (d != null) return d
        return musicProxy("playlist/detail", "id=3778678")
    }

    /** 歌词：返回 (原文 LRC, 翻译 LRC)——客户端直连网易云，失败回落服务端代理。 */
    fun musicLyric(id: String): Pair<String, String> {
        val q = URLEncoder.encode(id, "UTF-8")
        var d = neteaseGet("https://music.163.com/api/song/lyric?id=$q&lv=1&kv=1&tv=-1")
        if (d == null) d = musicProxy("lyric", "id=$q")
        if (d == null) return "" to ""
        val lrc = d.optJSONObject("lrc")?.optString("lyric") ?: ""
        val tlyric = d.optJSONObject("tlyric")?.optString("lyric") ?: ""
        return lrc to tlyric
    }

    private fun songFromJson(o: JSONObject?): Track? {
        if (o == null) return null
        val id = o.optString("id")
        val name = o.optString("name")
        if (id.isEmpty() || name.isEmpty()) return null
        val album = o.optJSONObject("album") ?: o.optJSONObject("al")
        val artist = (o.optJSONArray("artists")?.optJSONObject(0)
            ?: o.optJSONArray("ar")?.optJSONObject(0))?.optString("name") ?: ""
        val cover = (album?.optString("picUrl") ?: "").let { if (it.startsWith("http://")) "https://" + it.removePrefix("http://") else it }
        return Track(id, name, artist, album?.optString("name") ?: "",
            cover, o.optInt("duration", o.optInt("dt")))
    }

    /** 喜欢 / 取消喜欢（客户端直连 weapi）。 */
    fun neteaseLike(ctx: android.content.Context, id: String, like: Boolean): Boolean {
        val o = com.aevis.android.core.NeteaseAuth.weapiJson(ctx, "/weapi/song/like",
            JSONObject().put("trackId", id).put("like", like)) ?: return false
        return o.optInt("code", 0) == 200
    }

    /** 通用歌曲数组解析（热歌榜等明文接口返回 tracks / songs / result.songs）。 */
    fun parseTrackList(obj: JSONObject?): List<Track> {
        val arr = obj?.optJSONArray("tracks")
            ?: obj?.optJSONArray("songs")
            ?: obj?.optJSONObject("result")?.optJSONArray("tracks")
            ?: obj?.optJSONObject("result")?.optJSONArray("songs")
            ?: return emptyList()
        val out = ArrayList<Track>()
        for (i in 0 until arr.length()) songFromJson(arr.optJSONObject(i))?.let { out.add(it) }
        return out
    }

    /** 推荐歌单（客户端直连 weapi）。失败抛真实原因，由界面显示错误 + 重试。 */
    fun neteaseRecommendPlaylists(ctx: android.content.Context): List<JSONObject> {
        val o = com.aevis.android.core.NeteaseAuth.weapiJson(ctx, "/weapi/personalized/playlist",
            JSONObject().put("limit", 12).put("total", true).put("n", 1000))
            ?: throw IllegalStateException("网易云推荐歌单加载失败，检查一下网络")
        val code = o.optInt("code", -1)
        if (code != 200) throw IllegalStateException("网易云推荐歌单加载失败（code $code）")
        val arr = o.optJSONArray("result") ?: return emptyList()
        val out = ArrayList<JSONObject>()
        for (i in 0 until arr.length()) arr.optJSONObject(i)?.let { out.add(it) }
        return out
    }

    /** 推荐新歌（客户端直连 weapi）。 */
    fun neteaseNewSongs(ctx: android.content.Context): List<Track> {
        val o = com.aevis.android.core.NeteaseAuth.weapiJson(ctx, "/weapi/personalized/newsong",
            JSONObject().put("limit", 12).put("type", "recommend"))
            ?: throw IllegalStateException("网易云推荐新歌加载失败，检查一下网络")
        val code = o.optInt("code", -1)
        if (code != 200) throw IllegalStateException("网易云推荐新歌加载失败（code $code）")
        val arr = o.optJSONArray("result") ?: return emptyList()
        val out = ArrayList<Track>()
        for (i in 0 until arr.length()) {
            val it = arr.optJSONObject(i) ?: continue
            val s2 = it.optJSONObject("song") ?: it
            songFromJson(s2)?.let { out.add(it) }
        }
        return out
    }

    /** 最近播放（客户端直连网易云，带本机登录 cookie）。 */
    fun neteaseRecent(ctx: android.content.Context, limit: Int = 30): List<Track> {
        val o = com.aevis.android.core.NeteaseAuth.weapiJson(ctx, "/weapi/v1/play/record?type=1",
            JSONObject().put("limit", limit).put("offset", 0))
            ?: throw IllegalStateException("网易云最近播放加载失败，检查一下网络或重新登录")
        val code = o.optInt("code", -1)
        if (code != 200) throw IllegalStateException("网易云最近播放加载失败（code $code），请重新登录")
        val arr = o.optJSONArray("allData") ?: return emptyList()
        val out = ArrayList<Track>()
        for (i in 0 until arr.length()) {
            val it = arr.optJSONObject(i) ?: continue
            songFromJson(it.optJSONObject("song"))?.let { out.add(it) }
        }
        return out
    }

    /** 我的歌单（返回 playlist 原始 JSON）；uid 缺失会先补一次账号信息，失败如实抛错。 */
    fun neteasePlaylists(ctx: android.content.Context): List<JSONObject> {
        if (!com.aevis.android.core.NeteaseAuth.ensureAccount(ctx)) {
            throw IllegalStateException("没能取到网易云账号 uid，请重新登录网易云")
        }
        val uid = com.aevis.android.core.NeteaseAuth.uid(ctx)
        val o = com.aevis.android.core.NeteaseAuth.weapiJson(ctx, "/weapi/user/playlist",
            JSONObject().put("uid", uid).put("limit", 30).put("offset", 0)
                .put("includeVideo", true))
            ?: throw IllegalStateException("网易云歌单加载失败，检查一下网络或登录态是否失效")
        val code = o.optInt("code", -1)
        if (code != 200) throw IllegalStateException("网易云歌单加载失败（code $code），请重新登录")
        val arr = o.optJSONArray("playlist") ?: throw IllegalStateException("网易云没有返回歌单数据，请重新登录试试")
        val out = ArrayList<JSONObject>()
        for (i in 0 until arr.length()) arr.optJSONObject(i)?.let { out.add(it) }
        return out
    }

    /** 歌单详情里的歌曲列表（客户端直连网易云）。 */
    fun neteasePlaylistTracks(ctx: android.content.Context, pid: String): List<Track> {
        val o = com.aevis.android.core.NeteaseAuth.weapiJson(ctx, "/weapi/v6/playlist/detail",
            JSONObject().put("id", pid).put("n", 1000).put("s", 8))
            ?: throw IllegalStateException("歌单曲目加载失败，检查一下网络")
        val code = o.optInt("code", -1)
        if (code != 200) throw IllegalStateException("歌单曲目加载失败（code $code）")
        val pl = o.optJSONObject("playlist") ?: throw IllegalStateException("歌单没有返回曲目数据")
        val arr = pl.optJSONArray("tracks") ?: return emptyList()
        val out = ArrayList<Track>()
        for (i in 0 until arr.length()) songFromJson(arr.optJSONObject(i))?.let { out.add(it) }
        return out
    }

    fun musicUrl(id: String): String? {
        val (code, json) = get("/v1/music/url?id=" + URLEncoder.encode(id, "UTF-8"), token())
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: json
        return d.optString("url").takeIf { it.startsWith("http") }
    }

    /** 余额（积分）。没登录或网络不通都返回 null，界面如实显示「—」。 */
    fun balance(): Int? {
        val t = token() ?: return null
        val (code, json) = get("/v1/llm/balance", t)
        if (code !in 200..299) return null
        // ⚠️ 2026-11-15：服务端 `data` 直接就是数字（`points_store.balance(uid)`），
        // 不是 `{balance: n}`。之前只按对象解析，所以主页永远显示「读取中…」。
        val d = json.opt("data") ?: return null
        if (d is Number) return d.toInt().takeIf { it >= 0 }
        val o = json.optJSONObject("data") ?: return null
        // 🔴 2026-11-15 根因：服务端 `balance()` 返回的是
        //    {"ok":true,"points":499,"yuan":4.99} —— 字段叫 **points**，不是 balance。
        //    客户端一直读 balance，所以主页永远「读取中…」（改了两次解析都没对）。
        o.optInt("points", -1).takeIf { it >= 0 }?.let { return it }
        o.optInt("balance", -1).takeIf { it >= 0 }?.let { return it }
        return null
    }

    // ---------------- 内部 ----------------

    private fun norm(email: String) = email.trim().lowercase()

    /** 不用 token 的调用（发验证码）：只关心成功与否 + 服务端那句话。 */
    private fun simple(path: String, body: JSONObject): AuthResult {
        val (code, json) = post(path, body, null)
        if (code !in 200..299) {
            return AuthResult(false, json.optString("msg").ifEmpty { "网络异常（HTTP $code）" }, code)
        }
        val biz = json.optInt("code", 200)
        if (biz != 200 && json.has("msg") && !json.optBoolean("ok", false)) {
            // 服务端的 `err()` 也是 HTTP 200 + code!=200 的形态，不能只看 HTTP 码
            return AuthResult(false, json.optString("msg", "发送失败"), biz)
        }
        return AuthResult(true)
    }

    /** 需要落 token 的调用：登录 / 注册。 */
    private fun auth(path: String, body: JSONObject, email: String): AuthResult {
        val (code, json) = post(path, body, null)
        if (code !in 200..299) {
            return AuthResult(false, json.optString("msg").ifEmpty { "网络异常（HTTP $code）" }, code)
        }
        // token 可能在顶层，也可能包在 data 里 —— 两种都认（后端有两个分支）
        val data = json.optJSONObject("data") ?: json
        val tok = data.optString("token").ifEmpty { json.optString("token") }
        if (tok.isEmpty()) {
            val biz = json.optInt("code", 0)
            val msg = json.optString("msg").ifEmpty { "账号或密码不正确" }
            return AuthResult(false, msg, biz)
        }
        save(tok, data.optString("email").ifEmpty { email.trim() },
             data.optString("uid").ifEmpty { json.optString("uid") })
        // 2026-12-14：注册带推广码时把服务端结果带出去（data 或顶层）
        val hasPromo = data.has("promoApplied") || json.has("promoApplied")
        val promoApplied: Boolean? = if (hasPromo) {
            if (data.has("promoApplied")) data.optBoolean("promoApplied", false)
            else json.optBoolean("promoApplied", false)
        } else null
        val promoMsg = data.optString("promoMessage").ifEmpty { json.optString("promoMessage") }
        return AuthResult(
            ok = true,
            msg = promoMsg,
            code = 0,
            promoApplied = promoApplied,
            promoMessage = promoMsg,
            promoPoints = if (data.has("promoPoints")) data.optInt("promoPoints", 0) else json.optInt("promoPoints", 0),
            newcomerGift = if (data.has("newcomerGift")) data.optInt("newcomerGift", 0) else json.optInt("newcomerGift", 0)
        )
    }

    private fun prefs(c: Context = appCtx) =
        c.getSharedPreferences("aevis", Context.MODE_PRIVATE)

    lateinit var appCtx: Context
        private set

    fun init(ctx: Context) {
        appCtx = ctx.applicationContext
        // 先吃上次缓存的云端线路，再后台刷一遍 —— 冷启动不等网络
        cloudBases = prefs().getString("cloud_lines", "").orEmpty()
            .split(",").map { it.trim() }.filter { it.startsWith("http") }
        // 2026-11-29：**只读骨架**。签名验过的上次配置先灌进内存，
        // 让首页 / 设置页在第一次请求回来之前不空白。它不放行进门（那看 Gate.check），
        // 也不放行任何写操作（见 call() 里的离线判断）。
        runCatching {
            com.aevis.android.core.Gate.loadSkeleton(ctx)?.let { applySnapshot(it) }
        }
        // 2026-11-30：监听 WiFi ⇄ 流量切换 —— 换了接入方式就重新竞速
        // （用户江西：电信 WiFi→厦门 20ms，移动流量→厦门 80ms、→北京 30ms，
        //  不重新竞速就会一直挂在慢线上）。
        runCatching { watchNetwork(appCtx) }
        runCatching { currentEntry() }
        Thread {
            runCatching { fetchEntry() }
            refreshConfig()
        }.start()
    }

    /** 兼容旧调用点（`init` / 关于页）：语义不变，只是内部节流了。*/
    fun refreshCloudLines() = refreshConfig()

    @Volatile
    private var lastConfigAt = 0L

    /** 两次主动刷新配置的最小间隔（回前台 / 5 分钟循环 / 手动点「重试」都走这里）。*/
    private const val CONFIG_MIN_GAP_MS = 20_000L

    /**
     * 拉 `/v1/app/config` 更新**功能开关 + 线路 + 模型**（2026-11-29 起三者同源）。
     *
     * 规矩：
     * - 20 秒内重复调直接返回（回前台 + 5 分钟循环 + 手动刷新会撞车，没必要打三次）。
     * - 服务端给了 `sig` 就必须验过；验不过**整份丢弃**，继续用上一次的（并记日志）。
     * - 没给 `sig`（后端还没上线签名）→ 允许用，但只用于老开关兼容。
     * - 失败不打扰用户：继续用现有配置 / 骨架。
     */
    fun refreshConfig() {
        val now = System.currentTimeMillis()
        if (now - lastConfigAt < CONFIG_MIN_GAP_MS) return
        lastConfigAt = now
        Thread {
            try {
                // 2026-12-31：只认动态入口（先刷一次 /v1/app/entry，拿不到就用缓存 / 默认）
                runCatching { fetchEntry() }
                var res = callOnce(currentEntry(), "GET", "/v1/app/config", null, token())
                if (res.first <= 0) res = callOnce(ENTRY_DEFAULT, "GET", "/v1/app/config", null, token())
                if (res.first <= 0) return@Thread
                val data = res.second.optJSONObject("data") ?: return@Thread

                // ---- 签名（有就必须过）----
                val hasSig = data.optString("sig").isNotBlank()
                if (hasSig &&
                    (!com.aevis.android.core.CacheSig.verify(data) ||
                        !com.aevis.android.core.CacheSig.fresh(data))
                ) {
                    android.util.Log.w("AevisGate", "config 签名不符，整份丢弃")
                    return@Thread
                }

                val snap = snapshotFromConfig(data, hasSig)

                // ---- 功能模块开关 ----
                // 服务端没下发 / 空对象 → 一个键都不写，保留上次缓存（离线可用）。
                if (snap.features.isNotEmpty()) applyFeatures(snap.features)

                // ---- 线路 & 模型（唯一来源，客户端不再写死）----
                if (snap.lines.isNotEmpty()) {
                    serverLines = snap.lines
                    cloudBases = snap.lines.map { it.base }
                    prefs().edit()
                        .putString("cloud_lines", snap.lines.joinToString(",") { it.base })
                        .apply()
                }
                if (snap.models.isNotEmpty()) serverModels = snap.models
                if (snap.notice.isNotEmpty()) serverNotice = snap.notice

                // 2026-12-19：违禁词云控（与 iOS 对齐）。服务端 /v1/app/config 下发
                // censorEnabled + censorWords；本地存一份，发送前先查（服务端还会再拦）。
                runCatching {
                    val hasEnabled = data.has("censorEnabled") || data.has("censor_enabled")
                    val enabled = if (data.has("censorEnabled"))
                        data.optBoolean("censorEnabled", true)
                    else data.optBoolean("censor_enabled", true)
                    val arr = data.optJSONArray("censorWords")
                    if (arr != null) {
                        val words = ArrayList<String>()
                        for (i in 0 until arr.length()) {
                            val w = arr.optString(i).trim()
                            if (w.isNotEmpty()) words.add(w)
                        }
                        prefs().edit()
                            .putBoolean("censor_enabled", enabled)
                            .putString("censor_words", words.joinToString("\n"))
                            .apply()
                    } else if (hasEnabled) {
                        prefs().edit().putBoolean("censor_enabled", enabled).apply()
                    }
                }

                // 落一份签名骨架（1 小时有效），断网时首页不空白
                runCatching { com.aevis.android.core.Gate.persist(appCtx, snap) }

                // 拿到配置顺手探一遍所有候选：自动换线要靠这里的 RTT / busy 判断。
                probeAll()
            } catch (e: Exception) {
                // 云更新是保底手段，拿不到就安静用现有的
            }
        }.start()
    }

    /**
     * 把 `/v1/app/config` 的 data 解析成 [Gate.Snapshot]。
     * 与 `Gate.check()` 里那份解析保持同一口径（字段一致，别两边各写一套）。
     */
    private fun snapshotFromConfig(data: JSONObject, trusted: Boolean): com.aevis.android.core.Gate.Snapshot {
        val features = LinkedHashMap<String, Boolean>()
        data.optJSONObject("features")?.let { f ->
            val it = f.keys()
            while (it.hasNext()) {
                val k = it.next()
                val v = f.opt(k)
                features[k] = when (v) {
                    is Boolean -> v
                    is Number -> v.toInt() != 0
                    is String -> v.equals("true", ignoreCase = true) || v == "1"
                    else -> false
                }
            }
        }
        val lines = ArrayList<com.aevis.android.core.Gate.LineSpec>()
        data.optJSONArray("lines")?.let { la ->
            for (i in 0 until la.length()) {
                val o = la.optJSONObject(i) ?: continue
                val base = o.optString("base").trim()
                if (!base.startsWith("http")) continue
                lines.add(
                    com.aevis.android.core.Gate.LineSpec(
                        id = o.optInt("id", i + 1),
                        base = base,
                        label = o.optString("label").ifBlank { "线路 ${i + 1}" },
                        note = o.optString("note"),
                        chat = o.optBoolean("chat", true)
                    )
                )
            }
        }
        val models = ArrayList<com.aevis.android.core.Gate.ModelSpec>()
        data.optJSONArray("models")?.let { ma ->
            for (i in 0 until ma.length()) {
                val o = ma.optJSONObject(i) ?: continue
                val id = o.optString("id").ifBlank { o.optString("model") }
                if (id.isBlank()) continue
                models.add(
                    com.aevis.android.core.Gate.ModelSpec(
                        id, o.optString("label").ifBlank { id },
                        o.optString("note"), o.optDouble("points", 0.0)
                    )
                )
            }
        }
        return com.aevis.android.core.Gate.Snapshot(
            features = features,
            lines = lines,
            models = models,
            notice = data.optString("notice"),
            minVersion = data.optString("min_version").ifBlank { data.optString("minVersion") },
            fetchedAt = System.currentTimeMillis(),
            featureSynced = features.isNotEmpty(),
            trusted = trusted
        )
    }

    /** 把一份快照灌进运行时（开关 / 线路 / 模型 / 公告）。门禁和骨架都走它。*/
    fun applySnapshot(snap: com.aevis.android.core.Gate.Snapshot) {
        if (snap.features.isNotEmpty()) applyFeatures(snap.features)
        if (snap.lines.isNotEmpty()) {
            serverLines = snap.lines
            cloudBases = snap.lines.map { it.base }
        }
        if (snap.models.isNotEmpty()) serverModels = snap.models
        if (snap.notice.isNotEmpty()) serverNotice = snap.notice
        if (snap.minVersion.isNotEmpty()) minVersion = snap.minVersion
    }

    /** 服务端公告（空 = 不显示）。*/
    @Volatile
    var serverNotice: String = ""
        private set

    /** 服务端要求的最低版本（空 = 不限制）。强更最终由 `/v1/app/update` 的 force 拍板。*/
    @Volatile
    var minVersion: String = ""
        private set

    // ---------------- 门禁 / 配置的裸请求（2026-11-29）----------------

    /** 一次「拿服务端配置」的原始结果。`code <= 0` = 网络层失败。*/
    data class ServerRaw(val code: Int, val data: JSONObject?, val msg: String = "")

    private fun gatePath(): String = "/v1/app/gate?platform=android&version=" +
        com.aevis.android.BuildConfig.VERSION_NAME +
        // 2026-12-27：服务端门禁/更新判定读的是 `build`（`_build_of(args["build"])`），
        // 以前这里只传 `vc`，服务端忽略 → build 门禁一直没生效。两个都带上（老兼容）。
        "&build=" + com.aevis.android.BuildConfig.VERSION_CODE +
        "&vc=" + com.aevis.android.BuildConfig.VERSION_CODE +
        "&device=" + runCatching {
            URLEncoder.encode(android.os.Build.MODEL.orEmpty(), "UTF-8")
        }.getOrDefault("")

    /**
     * `GET /v1/app/gate`：服务端门禁快照。
     *
     * 带 `platform` / `version` / `device`，服务端据此决定 allow / 强更 / 灰名单。
     * 不需要 token（登录前也要能过门禁）。多条线路依次试，第一条通的就用。
     */
    fun fetchGate(): ServerRaw {
        var last = ServerRaw(-1, null, "网络异常")
        for (host in bootstrapOrder()) {
            val r = callOnce(host, "GET", gatePath(), null, null)
            if (r.first > 0) {
                val data = r.second.optJSONObject("data") ?: r.second
                return ServerRaw(r.first, data, r.second.optString("msg"))
            }
            last = ServerRaw(r.first, null, r.second.optString("msg").ifBlank { "连不上服务器" })
        }
        return last
    }

    /**
     * 启动异步校验专用（2026-12-30）：只打一条引导线、硬超时 3 秒。
     *
     * 真客户端不该把首屏锁死在公网响应上 —— 冷启动先拿本地签名缓存进主界面，
     * 这一趟在后台慢慢校验即可；拿不到就静默沿用缓存，绝不阻塞、绝不踢人。
     */
    fun fetchGateFast(): ServerRaw {
        val host = bootstrapOrder().firstOrNull() ?: return ServerRaw(-1, null, "网络异常")
        val r = callOnce(host, "GET", gatePath(), null, null, poll = true)
        if (r.first <= 0) return ServerRaw(-1, null, r.second.optString("msg").ifBlank { "连不上服务器" })
        val data = r.second.optJSONObject("data") ?: r.second
        return ServerRaw(r.first, data, r.second.optString("msg"))
    }

    /** `GET /v1/app/config`：功能开关 / 线路 / 模型（老后端也在用它）。*/
    fun fetchAppConfig(): ServerRaw {
        var last = ServerRaw(-1, null, "网络异常")
        for (host in bootstrapOrder()) {
            val r = callOnce(host, "GET", "/v1/app/config", null, null)
            if (r.first > 0) {
                val data = r.second.optJSONObject("data") ?: r.second
                return ServerRaw(r.first, data, r.second.optString("msg"))
            }
            last = ServerRaw(r.first, null, r.second.optString("msg").ifBlank { "连不上服务器" })
        }
        return last
    }

    /** 2026-12-31：不再探路两条线，只认动态入口。*/
    private fun bootstrapOrder(): List<String> = listOf(currentEntry())

    /**
     * 现在到底有没有网（2026-11-29，空壳模式：断网只读）。
     * 只做连通性判断，不证明服务端可达 —— 服务端可达与否由请求结果说话。
     */
    fun online(ctx: Context = appCtx): Boolean = runCatching {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE)
            as android.net.ConnectivityManager
        val n = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(n) ?: return false
        caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }.getOrDefault(false)


    /** 当前优先线路的根地址 —— 图片这类不走 call() 的请求要用它拼绝对地址。*/
    fun baseUrl(): String {
        // 118：优先用"实际记住的那条"（竞速赢家），没有才回落到用户选择 / 老的两态
        val h = activeHost
        if (h != null && activeIsFresh()) return h
        return endpoints().firstOrNull { it.id == pinnedLine }?.host
            ?: endpoints().firstOrNull()?.host
            ?: FASTLINE
    }

    /**
     * 线路的**对外叫法**。2026-11-14 用户：「你不要直接把我们的 IP 明着写出来啊，
     * 你应该写一个简称，就是哪个线哪个线」—— 所以界面上只说「线路一 / 线路二」，
     * 具体地址不外露（截图、发给别人时也不会把机房 IP 带出去）。
     */
    // ---------------- 图片：多线路竞速（2026-11-14）----------------

    /**
     * 用户：「下载图片怎么下载这么慢，你直接多路线下载呀」。
     *
     * 以前图片只走 `baseUrl()` 一条线，那条挂/慢就干等（头像、表情包封面全卡住）。
     * 现在把两条线路**同时发**，谁先回就用谁 —— 图片是小文件，
     * 并发两份的流量代价可以忽略，换来的是"不会因为一条线慢而干等"。
     */
    suspend fun fetchImage(path: String): android.graphics.Bitmap? = fetchImage(path, 512)

    /**
     * 同一套多线路兜底，但按调用方要的边长采样（2026-12-11）。
     *
     * 广场的 3:4 大图卡 / 详情形象图按 512 解会糊，这里让调用方指定
     * （大图给 1080，网格给 512）。默认 512 = 原来头像/表情那条路径，行为不变。
     */
    suspend fun fetchImage(path: String, reqPx: Int): android.graphics.Bitmap? {
        if (path.startsWith("http") || path.startsWith("data:image/", ignoreCase = true))
            return loadBitmap(path, reqPx)
        // 118：先走"实际在用的那条"（竞速赢家 / 用户选择），再按线路表兜底。
        // 顺序试而不是并发，是 105 那轮踩过的坑（Channel 版实测一张图都出不来）；
        // 图片是小文件，多试一次的代价只是一次超时。
        val primary = baseUrl()
        val order = (listOf(primary) + endpoints().map { it.host }).distinct().take(4)
        for (b in order) {
            val r = runCatching { loadBitmap(b + path, reqPx) }.getOrNull()
            if (r != null) return r
        }
        return null
    }

    private fun loadBitmap(full: String, reqPx: Int = 512): android.graphics.Bitmap? {
        // 2026-12-30：微信收款单小程序码是 `data:image/jpeg;base64,...` —— 不是网络地址，
        // OkHttp 不认 data: 协议，必须本地解码（否则码面永远转圈「加载中」不出码）。
        if (full.startsWith("data:image/", ignoreCase = true)) {
            val mark = full.indexOf("base64,")
            if (mark < 0) return null
            val raw = runCatching {
                android.util.Base64.decode(full.substring(mark + 7), android.util.Base64.DEFAULT)
            }.getOrNull() ?: return null
            val px0 = if (reqPx > 0) reqPx else 512
            return java.io.ByteArrayInputStream(raw).use { decodeSampled(it, px0, px0) }
        }
        // R-02：头像按 512 采样解码（原来解全尺寸，列表里几十张就 OOM）
        // 2026-11-29：走全局 Http（连接池复用）
        val bytes = Http.bytes(full, 5000, 10000) ?: return null
        val px = if (reqPx > 0) reqPx else 512
        return java.io.ByteArrayInputStream(bytes).use { decodeSampled(it, px, px) }
    }

    /**
     * 手动切线路（关于页里点一下在 直连 / 中转 之间换）。
     * 112：先取消「钉住某条线路」—— 不然点了这一下，标签还是钉住的那条，看着像没反应。
     */
    fun switchLine(): String {
        pinnedLine = 0
        preferDirect = !preferDirect
        return lineName()
    }

    // ---------------- 线路状态（2026-11-16）----------------
    //
    // 2026-11-25：用户可见的 API 线路只有北京（`FASTLINE`）。
    // 网络层内部仍保留直连 / 自签常量做兜底，但不作为可选线路展示。

    /**
     * 一条**可以被界面看到**的线路。
     *
     * ⚠️ 2026-11-16 收紧：这里**没有 host、没有端口、没有域名**。
     * 用户原话：「不要暴露真实 IP…用主域名，不用完整域名，不用暴露」——
     * 真机上把 `103.236.72.107:54319` 摆在用户眼前既不专业也不安全。
     * `FASTLINE` / `DIRECT` 这些常量**只允许存在于网络层**，
     * 界面 / 日志 / 错误提示一律用 `label`。
     */
    data class Line(
        val id: Int,          // 跟下面的 `endpoints()` 一一对应，只用来做「面板里哪一行」的稳定 key
        val label: String,
        val note: String,
        val chat: Boolean     // 能不能跑对话
    )

    /**
     * 一条可用的线路端点（2026-11-16，112）。
     *
     * **线路表就是这一张数组** —— 用户要求「有几条显示几条，不许藏」，
     * 所以 UI 只遍历 `lines()`，加一条这里多一行，界面自动多一行，不用改 UI 代码。
     * `host` 只在网络层用，界面拿到的 `Line` 里没有地址（不暴露域名/IP）。
     */
    private data class Endpoint(
        val id: Int,
        val host: String,
        val labelKey: String,
        val noteKey: String
    )

    /**
     * 当前对外提供服务的线路（2026-12-10：西安 + 福建，由后台 `lines` 下发）。
     *
     * 界面可选线路以服务端下发为准；内置兜底只有西安（`FASTLINE`，≈0.11s）+ 福建（`MAIN`）。
     * 直连 / 备用 / 原主站入口都从**用户可选列表**里移除（网络层内部兜底常量仍保留，
     * 但不再作为可选线路显示）。界面只显示 label，不露 IP / 端口。
     */
    /**
     * 可选线路表 —— **服务端 `lines` 是唯一来源**（2026-11-29 空壳化）。
     *
     * 以前这里是客户端写死的两条常量；现在后台改顺序、加线路、下线线路都不需要发版。
     * 排序规则：**服务端返回顺序**（后台已按 RTT / 机房位置调好），
     * 状态页再按实测 RTT 升序显示（见 `SettingsMoreScreen`）。
     *
     * 拿不到配置时用 [BOOTSTRAP_LINES] 探路 —— 它只用于「把配置拉回来」，
     * 界面上的线路列表在配置到达前是空的（[lines] 会返回空，不骗用户）。
     */
    private fun endpoints(): List<Endpoint> {
        // 2026-12-31：只认动态入口，不再暴露/轮换多节点
        return listOf(Endpoint(1, currentEntry(), "主服务器", ""))
    }

    /**
     * 引导线路（**不是**展示用线路）：只在内置配置还没到手时用来打 `/v1/app/gate`。
     *
     * 2026-12-10 收敛成**西安 + 福建**两条（原北京隧道已 502 下线）：
     * - 香港（`aevis.lingyan.cyou`）900–1900ms、偶发 502，已从云端线路表删除，
     *   客户端也不能再留 —— 留着只会让冷启动白等一次超时。
     * - 旧 4-4 直连（自签 CA）也不再进引导表：它在 2026-12-10 实测只剩兜底价值
     *   （0.28s，且部分网络到 54319 被封），留给 `DIRECT` 常量在全部失败时最后一试。
     *
     * 顺序按实测：西安 ≈0.11s → 福建 ≈0.20s。
     */
    private val BOOTSTRAP_LINES: List<Endpoint> = listOf(
        Endpoint(1, FASTLINE, "西安", "主节点"),
        Endpoint(2, MAIN, "福建", "主库")
    )

    /**
     * 界面上能看到的线路 —— **只报服务端下发的**，没配置就是空表。
     *
     * 「空表」比「显示两条其实用不了的兜底」诚实：空的时候界面写「正在获取线路」，
     * 而不是让用户点一条打不通的线。
     */
    fun lines(): List<Line> = serverLines.map {
        Line(it.id, I18n.tr(it.label), I18n.tr(it.note), it.chat)
    }

    /** 2026-11-25：用户明确「服务器只有北京」，只有一个可选线路（id 1）；此常量保留仅为兼容旧引用。*/
    private const val DEFAULT_LINE_ID = 1

    /**
     * 用户手动选的线路 id；`0` = 自动（**竞速**：直连 vs 北京，谁先通走谁）。
     * 2026-11-25：服务器只有北京一条，`pinnedLine` 实际只可能是 0（自动）或 1（北京）。
     * 网络层仍保留直连/备用常量做内部兜底，但它们不再出现在 `lines()` 的可选列表里。
     */
    @Volatile
    private var pinnedLine: Int = 0

    fun currentLineId(): Int = pinnedLine

    fun setLineById(id: Int) {
        pinnedLine = id
        // 换了线路就把"记住的那条"也作废，下一次请求立刻按新选择走
        activeHost = null
        activeAt = 0L
    }

    /** 实际在用的线路 id（0 = 还没跑过请求 / 不知道）。界面用它点亮勾选，别显示 A 实际用 B。*/
    fun activeLineId(): Int =
        endpoints().firstOrNull { it.host == activeHost }?.id ?: 0

    /** 当前在用的对话线路名字。优先报**实际**那条，其次才是用户选的。*/
    fun lineLabel(): String {
        val byActive = endpoints().firstOrNull { it.host == activeHost }
        if (byActive != null) return com.aevis.android.core.I18n.tr(byActive.labelKey)
        val e = endpoints().firstOrNull { it.id == pinnedLine }
        if (e != null) return I18n.tr(e.labelKey)
        // 2026-11-29：兜底报**服务端的第一条**，不再写死「北京」
        return I18n.tr(endpoints().firstOrNull()?.labelKey ?: "线路")
    }

    /** 当前正在用的是不是直连。*/
    fun currentDirect(): Boolean = preferDirect

    // ---------------- 线路竞速（2026-11-16，118）----------------
    //
    // 目标：冷启动第一条消息别再等"逐个试" —— 同时向「首选 + 一条备用」发轻探针
    // （`/v1/app/config`），谁先 200 就用谁，另一条立刻 disconnect()。
    //
    // 三条规矩：
    //   ① 竞速只在「没有记住的线路」或「记住的那条连续 2 次失败」时做；
    //      成功后 5 分钟内直接走记住的那条，不重复竞速（省一个请求）。
    //   ② 单次失败先**重试同一条**，连续 2 次才换线（偶发抖动不跳线）。
    //   ③ 所有结果打 `AevisLine` 日志（`竞速结果 = 直连 · 最佳 120ms`），便于现场判断。

    @Volatile
    private var activeHost: String? = null

    @Volatile
    private var activeAt: Long = 0L

    /** 记住的线路能用多久（毫秒）。*/
    private const val RACE_TTL = 5 * 60_000L

    /** 竞速探针超时：比正常请求短，慢的那条本来也该让位。*/
    private const val RACE_TIMEOUT = 4000

    private fun labelOf(host: String): String =
        endpoints().firstOrNull { it.host == host }?.let {
            com.aevis.android.core.I18n.tr(it.labelKey)
        } ?: "未知线路"

    /**
     * 同时打两条线的轻探针，返回先通的那条（都不通返回 null）。
     *
     * 用裸 `Thread` 而不是协程：`call()` 是**阻塞**函数，调用方本来就在 IO 线程，
     * 这里再套 `runBlocking` 只会多一层调度；线程 + CountDownLatch 最直白。
     */
    private fun race(candidates: List<String>): String? {
        val pool = candidates.distinct().take(2)
        if (pool.isEmpty()) return null

        val t0 = System.currentTimeMillis()
        // 每条候选一个线程，各自打 `/v1/ping`（走 Http 的探测客户端，4s/6s 超时）。
        // 输的那条不"取消" —— 它把连接建起来正好留给业务请求复用，不算浪费。
        val hit = java.util.concurrent.ConcurrentHashMap<String, Long>()
        // 2026-12-14：竞速时顺手记下每条的负载标记（`/v1/ping` 的 `data.busy`），
        // 竞速结束后要用它判断「最快的这条是不是已经满载」。
        val busyHit = java.util.concurrent.ConcurrentHashMap<String, Boolean>()
        val threads = pool.map { host ->
            Thread {
                val r = Http.exec("GET", host + "/v1/ping", probe = true)
                if (r.code > 0) {
                    hit[host] = r.rttMs
                    busyHit[host] = parseBusy(r.body)
                }
            }.apply { isDaemon = true; start() }
        }
        // 最多等一个探测超时；到点就按已回来的结果判
        val deadline = System.currentTimeMillis() + RACE_TIMEOUT
        for (t in threads) {
            val left = deadline - System.currentTimeMillis()
            if (left > 0) runCatching { t.join(left) }
        }

        // 先记下「最快的那条」，再判断要不要按负载覆盖（覆盖只改 winner，不改 fastest，
        // 日志里两条都留着，现场一看就知道是被分流挤走的还是本来就慢）。
        val fastest = hit.minByOrNull { it.value }?.key
        var winner = fastest
        // 2026-12-14 冷启动也要分负载：返回者**全部** busy 时，光看谁先回来就会把
        // 同一片网络里的用户全挤到最快那台 —— 分流在冷启动这一层直接失效，
        // 而且同账号每次重启可能被抖到不同机器。
        // 这时按均衡键在「ping 通的返回者」里稳定挑一条覆盖首选（顺序走 pool，
        // 不依赖 map 迭代顺序，保证同样的输入永远同样的落点）。
        val alive = pool.filter { hit.containsKey(it) }
        if (fastest != null && alive.isNotEmpty() && alive.all { busyHit[it] == true }) {
            val pick = alive[balanceIndex(balanceKey(), alive.size)]
            if (pick != fastest) {
                android.util.Log.i(
                    "AevisLine",
                    "竞速：${alive.size} 条全过 60% → 按均衡键改走 ${labelOf(pick)}" +
                        "（原最快 ${labelOf(fastest)}）"
                )
                winner = pick
            }
        }
        if (winner != null) {
            activeHost = winner
            activeAt = System.currentTimeMillis()
            lineFailStreak = 0
            android.util.Log.i(
                "AevisLine",
                "竞速结果 = ${labelOf(winner)} RTT ${hit[winner]}ms" +
                    "（对手 ${pool.size - 1} 条，总耗时 ${System.currentTimeMillis() - t0}ms）"
            )
        } else {
            android.util.Log.w("AevisLine", "竞速失败：${pool.size} 条都没通")
        }
        return winner
    }

    /** 记住的那条现在还信不信得过。*/
    private fun activeIsFresh(): Boolean {
        val h = activeHost ?: return false
        if (System.currentTimeMillis() - activeAt >= RACE_TTL) return false
        // 用户手动换了线路 → 记住的那条必须属于新选择
        val pinned = pinnedLine
        if (pinned != 0 && endpoints().firstOrNull { it.id == pinned }?.host != h) return false
        return true
    }

    /** 指定切到哪条（老接口，`true`=直连；新代码请用 `setLineById`）。*/
    fun setLine(direct: Boolean) {
        preferDirect = direct
    }

    /** 探测失败的类别（2026-11-16，114）——界面据此显示「超时 / TLS 失败 / HTTP 5xx」。*/
    enum class PingFail {
        NONE,      // 通
        TIMEOUT,   // 6 秒没响应（连接或读）
        TLS,       // SSLHandshakeException / 证书链不认
        HTTP,      // 连上了但服务端 5xx
        NET        // 其它网络错（DNS、断网、连接被拒…）
    }

    /**
     * 一次线路探测的结果（2026-11-16，114；2026-11-29 改 RTT 口径）。
     *
     * ⚠️ 2026-11-29 用户拍板：**别再把握手成本算成「线路慢」**。
     * 以前 [ms] 是「DNS + TCP + TLS + 首包」全趟，冷连接 60–70ms 里几乎全是握手，
     * 服务器明明 20ms，看着像线路烂。现在：
     * - [ms] = **连接复用后的 RTT**（连打 3 次取最小值），这才是网络质量；
     * - [handshakeMs] = 单独量的建连 + 握手成本（复用连接时为 0，界面显示「已复用」）；
     * - [reused] = 这一次有没有吃连接池。
     */
    data class PingResult(
        val ms: Long,
        val fail: PingFail = PingFail.NONE,
        val detail: String = "",
        // 2026-11-25：`/v1/ping` 的 `data.busy`（人多）。状态页据此显示「繁忙」并排到后面。
        val busy: Boolean = false,
        /** 复用连接上的最小 RTT（= [ms]，单独留一个字段给界面读，语义更清楚）。*/
        val rttMs: Long = -1L,
        /** 建连 + TLS 握手耗时；0 = 连接被复用。*/
        val handshakeMs: Long = 0L,
        /** 是否有连接复用。*/
        val reused: Boolean = false
    )

    /** 一次 `/v1/ping` 的结果：RTT + 服务端负载标记 + 握手成本。*/
    data class PingDetail(
        val ms: Long,
        val busy: Boolean,
        val fail: PingFail = PingFail.NONE,
        val detail: String = "",
        val handshakeMs: Long = 0L,
        val reused: Boolean = false
    )

    /**
     * 测一条线路的质量（2026-11-29 改口径）。
     *
     * 做法：先打一次**预热请求**把连接建起来（这一次的耗时就是「握手 xx ms」），
     * 再在**同一条复用连接**上连打 3 次 `/v1/ping`，取最小值当 RTT
     * （最小值能滤掉服务端偶发抖动和手机侧调度噪声）。
     *
     * ⚠️ 只在打开线路面板 / 自动换线评估时测，**不要常驻轮询**。
     * ⚠️ 界面里每条线路各自一个 `LaunchedEffect(id)` 调它 → 天然并发，不会串行叠加。
     */
    fun pingLineById(id: Int): PingResult {
        val host = endpoints().firstOrNull { it.id == id }?.host
            ?: return PingResult(-1, PingFail.NET, "未配置")
        val p = probeDetail(host)
        val detail = if (p.detail.isNotBlank()) p.detail else p.fail.name
        val r = PingResult(
            ms = p.ms,
            fail = p.fail,
            detail = detail,
            busy = p.busy,
            rttMs = p.ms,
            handshakeMs = p.handshakeMs,
            reused = p.reused
        )
        noteProbe(host, p)
        return r
    }

    /** 把一次探测结果写进进程内缓存，供自动换线/状态页共用。*/
    private fun noteProbe(host: String, p: PingDetail) {
        if (p.ms > 0 || p.busy) {
            val x = probed.getOrPut(host) { Probed() }
            x.ms = p.ms
            x.busy = p.busy
        }
    }

    /**
     * 打 `/v1/ping`（零 DB / 零鉴权 / no-store）：
     * 预热 1 次量握手 → 复用连接 3 次取最小 RTT，同时读 `data.busy`。
     * 负载读不到时 busy=false，**不让探针失败**。
     */
    private fun probeDetail(host: String): PingDetail {
        val url = host + "/v1/ping"
        // ① 预热：这一次承担 DNS + TCP + TLS，专门用来量「握手」
        val warm = Http.exec("GET", url, probe = true)
        if (warm.code <= 0) {
            return PingDetail(-1, false, classifyFail(warm.body), warm.body.take(60))
        }
        val busy = parseBusy(warm.body)
        if (warm.code >= 500) {
            return PingDetail(warm.rttMs, busy, PingFail.HTTP, warm.code.toString(), warm.handshakeMs, warm.reused)
        }
        // ② 复用连接打 3 次，取最小值当 RTT
        var best = warm.rttMs
        repeat(3) {
            val r = Http.exec("GET", url, probe = true)
            if (r.code > 0 && r.rttMs > 0 && r.rttMs < best) best = r.rttMs
        }
        return PingDetail(
            ms = best,
            busy = busy,
            fail = PingFail.NONE,
            detail = "",
            handshakeMs = warm.handshakeMs,
            reused = warm.reused
        )
    }

    /** 从 `/v1/ping` 的响应里读负载标记（读不到就当不忙）。*/
    private fun parseBusy(text: String): Boolean = runCatching {
        val j = JSONObject(text)
        val d = j.optJSONObject("data") ?: j
        // 2026-12-14：`busy` 是服务端算好的结论（loadPct>=60 或 load1/cpus>=1.0），有就照用。
        // 只回 `loadPct` / `thrPct`（阈值）的时候自己按阈值判 —— 否则「满载」会被当成「空闲」，
        // 分流逻辑会把用户往已经过 60% 的机器上推。
        if (d.has("busy")) return@runCatching d.optBoolean("busy", false)
        val pct = d.optDouble("loadPct", Double.NaN)
        if (pct.isNaN()) return@runCatching false
        pct >= d.optDouble("thrPct", 60.0)
    }.getOrDefault(false)

    // ---------------- 按负载分流（2026-12-14）----------------
    //
    // 用户口径：「a 服务器负载超过 60 就分流到 b，b 超过 60 就分流到 a，
    // 两个都到 60 就两边平衡分流」。
    // 服务端 `/v1/ping` 的 `data.busy` 已经是「这台过 60% 了，别往我这塞人」，
    // 所以客户端只剩一件事：**全线都 busy 时，得有一个稳定的落点算法**。
    //
    // 为什么不能「谁快走谁」：两台都满载时速度差不多，谁先回来纯看抖动，
    // 同一个用户每次冷启动可能换机器 —— 既看不出「分流」，也让会话/缓存反复冷启。
    // 所以用账号维度的哈希做落点：同一账号永远落同一条线，不同账号大致对半。

    /** 全线过 60% 时的均衡分流键：同一账号永远落同一条线，不同账号大致对半分。*/
    private fun balanceHash(key: String): Int {
        var h = -0x340d631b7bdddcdbL // FNV-1a 64 offset basis
        for (b in key.toByteArray(Charsets.UTF_8)) {
            h = h xor (b.toLong() and 0xff)
            h *= 0x100000001b3L
        }
        return (h and Long.MAX_VALUE).toInt()
    }

    /**
     * 取均衡键下标。
     *
     * 单独包一层是因为 [balanceHash] 只清了 long 的最高位，截成 Int 后**仍可能是负数**
     * （低 32 位的 bit31 没清），直接拿去 `%` 当数组下标会越界。这里再清一次符号位，
     * 顺便兜住 `size <= 0`。
     */
    private fun balanceIndex(key: String, size: Int): Int =
        if (size <= 0) 0 else (balanceHash(key) and Int.MAX_VALUE) % size

    /**
     * 分流键：**已登录优先用 uid**（账号维度，换设备也一致），
     * 没有 uid 退 email，再退 token 的稳定前段（不落库、不外发，只在本机算哈希）。
     *
     * 未登录时不现场随机 —— 随机数每次都不同，等于「每次冷启动重新分班」。
     * 改为**只生成一次并持久化**的 `anonBalanceKey`，同机同人始终落同一条线。
     */
    private fun balanceKey(): String = runCatching {
        val sp = prefs()
        val u = sp.getString("uid", "").orEmpty().trim()
        if (u.isNotEmpty()) return@runCatching "u:" + u
        val m = sp.getString("email", "").orEmpty().trim()
        if (m.isNotEmpty()) return@runCatching "e:" + m
        val t = sp.getString("token", "").orEmpty().trim()
        if (t.isNotEmpty()) return@runCatching "t:" + t.take(24)
        val saved = sp.getString("anonBalanceKey", "").orEmpty()
        if (saved.isNotEmpty()) return@runCatching "a:" + saved
        val made = java.util.UUID.randomUUID().toString()
        sp.edit().putString("anonBalanceKey", made).apply()
        "a:$made"
    }.getOrDefault("a:device")

    /**
     * 网络层异常归类。OkHttp 把原因塞在 message 里，这里按关键字分三档 ——
     * 界面要能分开「超时」「证书不认」「其它」。
     */
    private fun classifyFail(msg: String): PingFail {
        val m = msg.lowercase()
        return when {
            m.contains("timeout") || m.contains("timed out") -> PingFail.TIMEOUT
            m.contains("ssl") || m.contains("certificat") || m.contains("handshake") ||
                m.contains("trust") -> PingFail.TLS
            else -> PingFail.NET
        }
    }

    /**
     * 网络路径变化 / 回前台时**重新竞速**（2026-11-30）。
     *
     * 为什么要有这个：之前只有在「当前线路连续 2 次失败 / 连续慢请求」时才换线。
     * 但用户是江西的「WiFi=电信、流量=移动」：
     *   · 电信到厦门（福建主库）同网 ≈20ms → 竞速赢了福建，`activeHost` 记住它；
     *   · 切到移动流量后，到厦门跨网稳定 80+ms，到北京 BGP 只有 30ms；
     *   · 福建并没有「失败」，只是变慢，所以老逻辑永远不会换 → 「独立 IP 还是稳在 80 多 ms」。
     *
     * 现在按**相对差距**判断，比「超过 3 秒才算慢」敏感得多：
     * 最优线比当前快 ≥25% **且** 至少快 15ms 才换（80→30 切；45→40 不切，避免来回抖）。
     *
     * ⚠️ 用户手动钉了某条线（[pinnedLine] != 0）时**完全不动状态** —— 手动选择优先。
     * ⚠️ 25 秒内重复调用直接返回（网络回调和回前台可能连着触发）。
     */
    fun reevaluateLines(reason: String) {
        if (pinnedLine != 0) return
        val now = System.currentTimeMillis()
        if (now - lastReevalAt < REEVAL_MIN_GAP_MS) return
        lastReevalAt = now
        val eps = endpoints()
        if (eps.isEmpty()) return
        Thread {
            // 串行探：线路只有 2–3 条，串行还能让后一条吃到前一条刚建好的连接池
            val results = ArrayList<Pair<Endpoint, PingResult>>(eps.size)
            for (e in eps.take(3)) {
                results.add(e to pingLineById(e.id))
            }
            if (pinnedLine != 0) return@Thread          // 探测期间用户手动选了线
            val ok = results.filter {
                it.second.fail == PingFail.NONE && it.second.ms > 0 && !it.second.busy
            }
            // 2026-12-14 全线过 60%：**不再原地不动**，改按均衡键落一条。
            // `busy=true` 的服务端语义是「这台满载，别塞人」；全线都满载说明没有「空线」可挑，
            // 这时如果直接 return，等于所有用户都钉在各自当前线上，负载永远平不下来。
            // 落点用账号均衡键（见 [balanceKey]）：同账号每次算出来都是同一条，
            // 不会在两条线之间来回跳；不同账号自然对半分。
            if (ok.isEmpty()) {
                // 只用「探测通」的候选（ms>0 且没有网络层失败）—— 满载不等于连不上，
                // 真连不上（fail != NONE）的线不能因为哈希落到它就把用户切过去。
                val alive = results.filter { it.second.fail == PingFail.NONE && it.second.ms > 0 }
                if (alive.isEmpty()) return@Thread
                val key = balanceKey()
                val idx = balanceIndex(key, alive.size)
                val curHost = activeHost ?: baseUrl()
                val pick = alive[idx]
                if (pick.first.host == curHost) {
                    android.util.Log.i(
                        "AutoLine",
                        "$reason: all-busy，均衡键落点就是当前线 ${labelOf(curHost)}，保持"
                    )
                    return@Thread
                }
                if (pinnedLine != 0) return@Thread       // 再校验一次：期间用户手动选了线
                activeHost = pick.first.host
                activeAt = System.currentTimeMillis()
                lineFailStreak = 0
                android.util.Log.i(
                    "AutoLine",
                    "$reason: all-busy → 按均衡键切到 ${labelOf(pick.first.host)}" +
                        "（${alive.size} 条全忙，落点 #$idx）"
                )
                return@Thread
            }
            val best = ok.minByOrNull { it.second.ms } ?: return@Thread
            val cur = activeHost ?: baseUrl()
            val curMs = results.firstOrNull { it.first.host == cur }?.second?.ms
                ?.takeIf { it > 0 } ?: Long.MAX_VALUE
            val bestMs = best.second.ms
            val gain = bestMs <= curMs * REEVAL_GAIN && (curMs - bestMs) >= REEVAL_MIN_DELTA_MS
            if (best.first.host == cur || !gain) {
                android.util.Log.i(
                    "AutoLine",
                    "$reason: 保持 ${labelOf(cur)} ${if (curMs == Long.MAX_VALUE) "?" else "${curMs}ms"}" +
                        "（最优 ${labelOf(best.first.host)} ${bestMs}ms）"
                )
                return@Thread
            }
            if (pinnedLine != 0) return@Thread
            activeHost = best.first.host
            activeAt = System.currentTimeMillis()
            lineFailStreak = 0
            android.util.Log.i(
                "AutoLine",
                "$reason: ${if (curMs == Long.MAX_VALUE) "?" else "${curMs}ms"}" +
                    " -> ${labelOf(best.first.host)} ${bestMs}ms"
            )
        }.apply { isDaemon = true; name = "aevis-relines" }.start()
    }

    /** 重新竞速的最小间隔（网络回调 + 回前台容易连着触发）。*/
    private const val REEVAL_MIN_GAP_MS = 25_000L

    /** 候选至少快 25% 才值得换（80→30 换，45→40 不换）。*/
    private const val REEVAL_GAIN = 0.75

    /** 并且绝对差距至少 15ms —— 3ms 的差别是测量噪声，不值得换线。*/
    private const val REEVAL_MIN_DELTA_MS = 15L

    @Volatile
    private var lastReevalAt = 0L

    // ---------------- 网络路径监听（2026-11-30）----------------

    /** 只注册一次（Activity 会重建，`init` 也会被重复调）。*/
    @Volatile
    private var netRegistered = false

    /** 上一次的接入方式（wifi / cell / eth / other）。只有**类型变了**才重测。*/
    @Volatile
    private var lastTransport = ""

    /**
     * 监听接入方式变化（WiFi ⇄ 流量），变了就重新竞速。
     *
     * 用 `applicationContext` 注册、只注册一次；回调线程**不是主线程**，
     * 所以这里只做「判断类型 + 起后台线程」，不阻塞回调、不碰 UI。
     * 同一个 WiFi 里重连不触发（transport 没变）。
     */
    private fun watchNetwork(ctx: Context) {
        if (netRegistered) return
        netRegistered = true
        runCatching {
            val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE)
                as android.net.ConnectivityManager
            val req = android.net.NetworkRequest.Builder()
                .addCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            cm.registerNetworkCallback(
                req,
                object : android.net.ConnectivityManager.NetworkCallback() {
                    override fun onCapabilitiesChanged(
                        network: android.net.Network,
                        caps: android.net.NetworkCapabilities
                    ) {
                        val t = when {
                            caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                            caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) -> "cell"
                            caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) -> "eth"
                            else -> "other"
                        }
                        if (t != lastTransport) {
                            lastTransport = t
                            // 真正的探测在自己的 IO 线程里跑，别占回调线程
                            reevaluateLines("网络变化:$t")
                        }
                    }
                }
            )
        }
    }


    private fun probeAll(): Map<String, PingDetail> {
        val hosts = (endpoints().map { it.host } + cloudBases).distinct()
        val out = LinkedHashMap<String, PingDetail>()
        for (h in hosts) {
            val p = probeDetail(h)
            out[h] = p
            noteProbe(h, p)
        }
        return out
    }

    /** 界面读：某条线路最近一次 ping 是不是「繁忙」。*/
    fun isLineBusy(id: Int): Boolean {
        val host = endpoints().firstOrNull { it.id == id }?.host ?: return false
        return probed[host]?.busy ?: false
    }

    /** 当前是否在自动模式（0 = 自动；手动选线后为具体 id，不再自动换）。*/
    fun isAutoMode(): Boolean = pinnedLine == 0

    /**
     * 自动换线：慢（连续 2 次请求 >3s）或当前线路 busy=true，且仅在自动模式下。
     * 切到「最快、非繁忙、且至少快 20%」的候选；60 秒冷却。
     * 探测线程全局只有一个，避免慢请求风暴叠加。
     */
    private fun scheduleAutoSwitch(reason: String) {
        if (pinnedLine != 0) return                       // 用户手动选线后自动模式关闭
        val cur = activeHost ?: return
        if (System.currentTimeMillis() - lastAutoSwitchAt < SWITCH_COOLDOWN_MS) return
        if (!autoSwitching.compareAndSet(false, true)) return
        Thread {
            try {
                val details = probeAll()
                val curInfo = probed[cur]
                // 探测期间可能已经被别的快请求把 slowStreak 归零 —— 以当下状态为准
                if (slowStreak < 2 && curInfo?.busy != true) {
                    android.util.Log.i("AevisLine", "自动换线评估（$reason）：当前不慢也不忙，跳过")
                    return@Thread
                }
                val curMs = curInfo?.ms?.takeIf { it > 0 } ?: SLOW_MS
                // busy 的候选排到后面（这里直接排除）；至少快 20% 才换，避免来回跳
                val best = details.filter { (h, p) ->
                    h != cur && p.ms > 0 && !p.busy && p.ms <= curMs * SWITCH_GAIN
                }.minByOrNull { it.value.ms }
                val now = System.currentTimeMillis()
                if (best == null || now - lastAutoSwitchAt < SWITCH_COOLDOWN_MS) {
                    if (best == null) android.util.Log.i("AevisLine", "自动换线：没有快 20% 的非繁忙候选")
                    return@Thread
                }
                activeHost = best.key
                activeAt = now
                lastAutoSwitchAt = now
                slowStreak = 0
                lineFailStreak = 0
                preferDirect = (best.key == DIRECT)
                android.util.Log.i(
                    "AevisLine",
                    "自动换线（$reason）→ ${labelOf(best.key)}，${curMs}ms → ${best.value.ms}ms"
                )
            } catch (e: Exception) {
                android.util.Log.w("AevisLine", "自动换线失败：${e.javaClass.simpleName}")
            } finally {
                autoSwitching.set(false)
            }
        }.apply { isDaemon = true }.start()
    }

    /** 记一次成功请求的耗时；连续 2 次 >3s 或当前线路忙 → 自动换线评估。*/
    private fun noteRequestLatency(host: String, ms: Long) {
        slowStreak = if (ms > SLOW_MS) slowStreak + 1 else 0
        if (slowStreak >= 2 || probed[host]?.busy == true) {
            scheduleAutoSwitch(if (slowStreak >= 2) "连续慢请求" else "线路繁忙")
        }
    }

    fun pingLine(direct: Boolean): Long {
        // 2026-11-25：非直连改测北京
        val host = if (direct) DIRECT else FASTLINE
        // 2026-11-29：走全局 Http（连接池复用后这里量的基本就是 RTT）
        val r = Http.exec("GET", host + "/v1/app/config", probe = true)
        return if (r.code > 0) r.rttMs else -1L
    }

    /**
     * 更新检查（2026-11-16 修正）。
     *
     * 之前打的是 `/v1/app/version?platform=&build=` —— 那个路径服务端没有，永远 404，
     * 所以**从来没弹过更新**（用户问「旧版本更新弹窗会有吗」）。
     * 真正可用的是：
     *   `GET /v1/app/update?platform=android&version=1.0.0`
     *   → { code, data: { current, update, force, latest, minVersion, notes, ipaUrl } }
     * ⚠️ 字段名是 `latest` / `ipaUrl`，不是 `latest_version` / `ipa_url`。
     */
    data class UpdateInfo(
        val update: Boolean,
        val force: Boolean,
        val latest: String,
        val notes: String,
        val url: String
    )

    fun checkUpdate(): UpdateInfo? {
        // 2026-12-27 修「点击检查更新永远说已是最新版本」：
        // 服务端 `_update_flags` 优先级是「release 配了 latest_build 且客户端带了 build → 按整数 build 比」，
        // 以前只传 version（对外版本名固定 2.0），2.0 对 2.0 永远相等 → update=false。
        // 必须把 versionCode 作为 `build` 带上，否则永远检测不到新包。
        val (code, json) = getWith(
            "/v1/app/update?platform=android&version=" + com.aevis.android.BuildConfig.VERSION_NAME +
                "&build=" + com.aevis.android.BuildConfig.VERSION_CODE,
            emptyMap(), token()
        )
        if (code !in 200..299) return null
        val d = json.optJSONObject("data") ?: return null
        return UpdateInfo(
            update = d.optBoolean("update", false),
            force = d.optBoolean("force", false),
            latest = d.optString("latest"),
            notes = d.optString("notes"),
            url = d.optString("ipaUrl")
        )
    }

    /** 当前对话线路的名字（跟 [lineLabel] 同一口径，别在这里另写一套）。
     *  2026-11-16：文案从「线路一 · 直连」改成「直连」—— 用户要求不暴露内部细节。*/
    fun lineName(): String = lineLabel()

    // ---------------- 资料缓存（2026-11-14）----------------
    //
    // 用户：「这个头像和这个名字是要缓存到本地的」。
    // 之前每次进「我」页都要等 /v1/me 回来才有名字头像，
    // 网慢的时候先闪一下邮箱首字母。现在落盘，冷启动直接有。

    /**
     * 资料缓存按账号分（2026-12-13）。
     *
     * 以前存在 `aevis` 的 `me_name` / `me_avatar` / `me_mem` 三个裸键里，B 登录后
     * 首页第一帧会先闪出 A 的昵称和头像，等 `/v1/me` 回来才纠正。
     */
    fun cachedMe(): MeInfo? {
        val n = scoped("me_name")
        val a = scoped("me_avatar")
        if (n.isEmpty() && a.isEmpty()) return null
        return MeInfo(n, a, email(), uid(), scoped("me_mem"))
    }

    fun saveMe(m: MeInfo) {
        prefs().edit()
            .putString(scoped("me_name"), m.nickname)
            .putString(scoped("me_avatar"), m.avatar)
            .putString(scoped("me_mem"), m.membership)
            .apply()
    }

    /** `aevis` 里按账号分键的读（键 = `<base>#<账号短标识>`，见 AccountScope）。*/
    private fun scoped(base: String): String =
        prefs().getString(com.aevis.android.core.AccountScope.pkey(appCtx, base), "").orEmpty()

    fun token(): String? = prefs().getString("token", null)

    // ---------------- 2026-12-19：违禁词（云控词表） ----------------

    /** 违禁词开关（云控 app_censor_enabled；没下发过默认开，与 iOS 一致）。 */
    fun censorEnabled(): Boolean = runCatching {
        prefs().getBoolean("censor_enabled", true)
    }.getOrDefault(true)

    /** 发消息前本地查词：命中返回命中的词，否则 null。英文不区分大小写。 */
    fun censorHit(text: String): String? {
        if (text.isBlank() || !censorEnabled()) return null
        val raw = prefs().getString("censor_words", "") ?: ""
        if (raw.isBlank()) return null
        val low = text.lowercase()
        return raw.split("\n").firstOrNull { it.isNotBlank() && low.contains(it.trim().lowercase()) }
    }
    fun email(): String = prefs().getString("email", "") ?: ""
    fun uid(): String = prefs().getString("uid", "") ?: ""
    fun signedIn(): Boolean = !token().isNullOrEmpty()

    fun save(token: String, email: String, uid: String) {
        // 换账号了没有？换之前先算旧 key —— 换完要把别的账号的登录态（网易云 cookie 罐）清掉，
        // 同一账号 token 刷新则不清（否则每次重登都要重新扫码）。
        val before = runCatching { com.aevis.android.core.AccountScope.key(appCtx) }.getOrDefault("")
        prefs().edit().putString("token", token).putString("email", email)
            .putString("uid", uid).apply()
        val after = runCatching { com.aevis.android.core.AccountScope.key(appCtx) }.getOrDefault("")
        // 2026-12-11：登录成功是**唯一**能拿到 token 的时刻 —— 让静默预拉补一次
        // 「我的上传 / 我的表情包」（异步、不阻塞登录，失败无感）。
        runCatching { com.aevis.android.core.SilentSync.afterLogin() }
        // 2026-12-14：登录成功立刻敲一次主动消息拉取（主界面循环 1 秒内看到 seq 变化 →
        // 拉 /v1/proactive/pending 写本地会话+未读/横幅），不用等下一次 3 分钟兜底。
        runCatching { com.aevis.android.core.ProactiveHint.requestRefresh() }
        // 2026-12-13：账号真的变了 → 补迁移 + 通知各页重读（聊天列表 / 人设 / 音乐 / 网易云）。
        if (before != after) {
            runCatching {
                com.aevis.android.core.AccountScope.notifyChanged(
                    appCtx, purgeNeteaseCookies = before.isNotEmpty() && before != "anon"
                )
            }
        }
    }

    /**
     * 退出登录（2026-11-16 改，2026-12-13 再改）。
     *
     * **先推云备份**（推失败也照样退，不能把用户卡在登录态），
     * 但**不再 `prefs().clear()`**：聊天记录 / 人设 / 群 / 日记现在都带账号后缀存在本机，
     * 清空等于把 A 的本地记录整份删掉 —— A 再登回来就只剩云端那份了。
     * 现在只掉「会话身份」三个键，数据留着，B 登录读的是 B 自己的那份（见 AccountScope）。
     */
    fun signOut() {
        if (token() != null) runCatching { backupPush() }
        prefs().edit().remove("token").remove("email").remove("uid").apply()
        // 账号变了 → 通知各页重读 + 清网易云 cookie 罐（否则 B 打开网易云网页直接是 A 的号）
        runCatching { com.aevis.android.core.AccountScope.notifyChanged(appCtx) }
    }

    // ---------------- 小程序配对码登录（2026-12-10）----------------
    //
    // 微信禁止小程序跳外部 App，所以 App ↔ 小程序改成「两端各出一个 6 位码、互相确认」：
    //   1. App `init` 拿自己的码 → 用户在**小程序**里输入它（小程序那边 `join`）
    //      （或者反过来：用户把小程序上的码填进来，App `join`，`join` 会回一个**新码**给自己）
    //   2. 两端各自轮 `status`，到 `waiting_confirm` 时把对方的码 + 设备名显示出来
    //   3. 人工点确认 → `confirm`（approve=true/false）
    //   4. 两边都确认 → `approved`，`status` 里直接带 `token` / `uid`
    //
    // 这几步**都不需要 token**（这时候还没登录），`side` 固定 `app`。
    // 接口信封仍是 `{code,data,msg}`，字段同时兼容 camelCase / snake_case。

    /** `init` 的结果：`code` 是给**自己**看的 6 位码，让对方输入。*/
    data class PairInit(
        val pairId: String = "",
        val code: String = "",
        val expireSeconds: Int = 0,
        val err: String = ""
    ) {
        val ok: Boolean get() = pairId.isNotEmpty() && code.isNotEmpty()
    }

    /** `join` 的结果：`code` 是**自己**的新码（不是对方的），`peerDevice` 是对方的设备名。*/
    data class PairJoin(
        val pairId: String = "",
        val code: String = "",
        val peerDevice: String = "",
        val status: String = "",
        val err: String = ""
    ) {
        val ok: Boolean get() = pairId.isNotEmpty()
    }

    /**
     * `status` 的结果。
     *
     * `status` 取值：`waiting_join` / `waiting_confirm` / `approved` / `rejected` / `expired`。
     * `msg` 非空 = 这一次没问成（网络抖动），**不代表配对失败**，调用方下一轮接着问。
     */
    data class PairStatus(
        val status: String = "",
        val peerCode: String = "",
        val peerDevice: String = "",
        val peerApproved: Boolean = false,
        val myApproved: Boolean = false,
        val expireSeconds: Int = 0,
        val token: String = "",
        val uid: String = "",
        val email: String = "",
        val msg: String = ""
    )

    /** 这台机器报给对端看的名字（「Xiaomi 14」这种），别把型号写死。*/
    fun pairDeviceName(): String {
        val maker = android.os.Build.MANUFACTURER.orEmpty()
        val model = android.os.Build.MODEL.orEmpty()
        if (model.isEmpty()) return maker.ifEmpty { "Android" }
        // 小米/华为的 MODEL 本身就以品牌开头（Xiaomi 14 / HUAWEI Mate…），别写两遍
        if (maker.isEmpty() || model.startsWith(maker, ignoreCase = true)) return model
        return "$maker $model"
    }

    /** 信封两种都吃：`{"code":0,"data":{…}}` 或字段直接铺在顶层。*/
    private fun pairData(json: JSONObject): JSONObject = json.optJSONObject("data") ?: json

    /** 第一步（出码）：拿自己的 6 位码。*/
    fun pairInit(device: String = pairDeviceName()): PairInit {
        val (http, json) = runCatching {
            post(
                "/v1/pair/init",
                JSONObject().put("role", "app").put("device", device)
                    .put("platform", "android"),
                null
            )
        }.getOrElse { return PairInit(err = "网络异常，检查一下网络再试") }
        val d = pairData(json)
        val msg = d.optString("msg").ifEmpty { json.optString("msg") }
        if (http !in 200..299) return PairInit(err = friendlyError(http, msg))
        val pid = d.optString("pairId").ifEmpty { d.optString("pair_id") }
        val code = d.optString("code")
        if (pid.isEmpty() || code.isEmpty()) {
            return PairInit(err = msg.ifEmpty { "配对服务暂时不可用，稍后再试" })
        }
        return PairInit(pid, code, d.optInt("expireSeconds", d.optInt("expire_seconds", 0)))
    }

    /** 第一步（填码）：用小程序给的码进来，后端回一个**自己的新码**。*/
    fun pairJoin(code: String, device: String = pairDeviceName()): PairJoin {
        val c = code.trim()
        if (c.length < 4) return PairJoin(err = "请先填小程序的 6 位数字")
        val (http, json) = runCatching {
            post(
                "/v1/pair/join",
                JSONObject().put("code", c).put("role", "app").put("device", device)
                    .put("platform", "android"),
                null
            )
        }.getOrElse { return PairJoin(err = "网络异常，检查一下网络再试") }
        val d = pairData(json)
        val msg = d.optString("msg").ifEmpty { json.optString("msg") }
        if (http !in 200..299) return PairJoin(err = friendlyError(http, msg))
        val pid = d.optString("pairId").ifEmpty { d.optString("pair_id") }
        if (pid.isEmpty()) return PairJoin(err = msg.ifEmpty { "这串码用不了，换一个再试" })
        return PairJoin(
            pairId = pid,
            code = d.optString("code"),
            peerDevice = d.optString("peerDevice").ifEmpty { d.optString("peer_device") },
            status = d.optString("status")
        )
    }

    /** 轮询：2 秒一次（界面用 `LaunchedEffect` + `delay`，离开页面自动取消）。*/
    fun pairStatus(pairId: String): PairStatus {
        if (pairId.isEmpty()) return PairStatus(msg = "配对已经失效了")
        val q = runCatching { URLEncoder.encode(pairId, "UTF-8") }.getOrDefault(pairId)
        val (http, json) = runCatching {
            get("/v1/pair/status?pairId=$q&side=app", null)
        }.getOrElse { return PairStatus(msg = "网络异常，检查一下网络再试") }
        val d = pairData(json)
        val msg = d.optString("msg").ifEmpty { json.optString("msg") }
        if (http !in 200..299) return PairStatus(msg = friendlyError(http, msg))
        val st = d.optString("status")
        if (st.isEmpty()) return PairStatus(msg = msg.ifEmpty { "配对状态拿不到，稍后再试" })
        return PairStatus(
            status = st,
            peerCode = d.optString("peerCode").ifEmpty { d.optString("peer_code") },
            peerDevice = d.optString("peerDevice").ifEmpty { d.optString("peer_device") },
            peerApproved = d.optBoolean("peerApproved", d.optBoolean("peer_approved", false)),
            myApproved = d.optBoolean("myApproved", d.optBoolean("my_approved", false)),
            expireSeconds = d.optInt("expireSeconds", d.optInt("expire_seconds", 0)),
            token = d.optString("token"),
            uid = d.optString("uid"),
            email = d.optString("email"),
            msg = msg
        )
    }

    /**
     * 确认 / 否认对方的码。返回 (成功?, 失败原因)。
     * 后端只回 `{code:0}` 时没有明确失败就算成功 —— 不让用户卡在「确认没生效」。
     */
    fun pairConfirm(pairId: String, approve: Boolean): Pair<Boolean, String> {
        if (pairId.isEmpty()) return false to "配对已经失效了，重新来一次"
        val (http, json) = runCatching {
            post(
                "/v1/pair/confirm",
                JSONObject().put("pairId", pairId).put("side", "app").put("approve", approve),
                null
            )
        }.getOrElse { return false to "网络异常，检查一下网络再试" }
        val d = pairData(json)
        val msg = d.optString("msg").ifEmpty { json.optString("msg") }
        if (http !in 200..299) return false to friendlyError(http, msg)
        val biz = d.optInt("code", json.optInt("code", 0))
        if (biz != 0 && biz !in 200..299) {
            return false to msg.ifEmpty { "确认没发出去，再点一次试试" }
        }
        return true to ""
    }

    /** 取消（返回上一页 / 点了「不是我」）。失败静默 —— 服务端有超时，不能挡着用户退出。*/
    fun pairCancel(pairId: String) {
        if (pairId.isEmpty()) return
        runCatching {
            post(
                "/v1/pair/cancel",
                JSONObject().put("pairId", pairId).put("side", "app"),
                null
            )
        }
    }

    // ---------------- 网页授权登录（2026-11-13）----------------
    //
    // 浏览器打开 aevis.lingyan.cyou/recharge → 点「用 Aevis App 授权」→ `aevis://weblogin?t=…`
    // → 这里看一眼票、弹确认框、点允许。网页那边自己轮询拿到登录态。

    /** 确认框要显示的东西：四位验证码 + 是哪个设备在请求。 */
    fun webLoginPeek(ticket: String): Pair<Int, JSONObject> =
        get("/v1/web/auth/peek?t=" + URLEncoder.encode(ticket, "UTF-8"), token())

    fun webLoginConfirm(ticket: String): Pair<Int, JSONObject> =
        post("/v1/web/auth/confirm", JSONObject().put("ticket", ticket), token())

    fun webLoginCancel(ticket: String) {
        post("/v1/web/auth/cancel", JSONObject().put("ticket", ticket), token())
    }

    // ---------------- 增长 / 链接热更新（2026-11-25，对标 iOS GrowthAPI）----------------
    //
    // 服务端四个链接可后台热更新，客户端**不写死 URL**：每次进页面 force 拉一次，
    // 断网用本地缓存兜底。取不到就显示"暂无"，不编造活动 / 群链接。

    data class GrowthConfig(
        val groupJoinUrl: String = "",
        val wechatWorkUrl: String = "",
        val wechatWorkQrUrl: String = "",
        val activityUrl: String = "",
        val inviteBaseUrl: String = "",
        /**
         * 宣传投稿「每条最高多少墨点」（2026-12-11）。
         * 后台字段名还没定死，这里按几个常见别名取第一个非 0 的；都没有就是 0（页面不编数字）。
         */
        val submissionRewardMax: Int = 0,
        val ok: Boolean = false
    ) {
        val hasAny: Boolean get() =
            groupJoinUrl.isNotEmpty() || wechatWorkUrl.isNotEmpty() ||
                wechatWorkQrUrl.isNotEmpty() ||
                activityUrl.isNotEmpty() || inviteBaseUrl.isNotEmpty()
    }

    data class GrowthActivity(
        val id: String, val title: String, val summary: String,
        val url: String, val rewardPoints: Int,
        val startAt: String, val endAt: String
    )

    data class InviteResult(val ok: Boolean, val points: Int, val message: String)

    data class ChatLogEntry(
        val id: String, val role: String, val content: String, val createdAt: String
    )

    /** 拉增长链接配置（ok=false 表示网络失败，调用方用缓存）。*/
    fun growthConfig(): GrowthConfig {
        val (code, json) = get("/v1/growth/config", token())
        if (code !in 200..299) return GrowthConfig()
        val d = json.optJSONObject("data") ?: json
        return GrowthConfig(
            groupJoinUrl = d.optString("groupJoinUrl"),
            wechatWorkUrl = d.optString("wechatWorkUrl"),
            wechatWorkQrUrl = d.optString("wechatWorkQrUrl"),
            activityUrl = d.optString("activityUrl"),
            inviteBaseUrl = d.optString("inviteBaseUrl"),
            submissionRewardMax = listOf(
                "submissionRewardMax", "submission_reward_max", "submissionReward",
                "submission_reward", "rewardPoints", "maxRewardPoints"
            ).firstNotNullOfOrNull { k ->
                d.optInt(k, 0).takeIf { it > 0 }
            } ?: 0,
            ok = true
        )
    }

    fun growthActivities(): List<GrowthActivity> {
        val (code, json) = get("/v1/growth/activities", token())
        if (code !in 200..299) return emptyList()
        val d = json.optJSONObject("data") ?: json
        val arr = d.optJSONArray("rows") ?: return emptyList()
        val out = ArrayList<GrowthActivity>(arr.length())
        for (i in 0 until arr.length()) {
            val r = arr.optJSONObject(i) ?: continue
            val id = r.optString("id").ifEmpty { r.optInt("id").toString() }
            if (id.isBlank() || id == "0") continue
            out.add(
                GrowthActivity(
                    id = id, title = r.optString("title"), summary = r.optString("summary"),
                    url = r.optString("url"), rewardPoints = r.optInt("rewardPoints"),
                    startAt = r.optString("startAt"), endAt = r.optString("endAt")
                )
            )
        }
        return out
    }

    fun bindInvite(code: String): InviteResult {
        val trimmed = code.trim()
        if (trimmed.isEmpty()) return InviteResult(false, 0, "请先填写邀请码")
        val (c, j) = post("/v1/growth/invite/bind", JSONObject().put("code", trimmed), token())
        if (c !in 200..299) return InviteResult(false, 0, "网络异常（HTTP $c）")
        val d = j.optJSONObject("data") ?: j
        return InviteResult(
            ok = d.optBoolean("ok", false),
            points = d.optInt("points", 0),
            message = d.optString("message").ifEmpty { j.optString("msg") }
        )
    }

    // ============ 2026-12-11：四个「有入口没功能」的页面接上后端 ============
    //
    // 契约（后端已三节点上线）：
    //   GET  /v1/emoji/list?sort=hot|new&q=&page=&size=  → data:{rows:[…], total}
    //   GET  /v1/emoji/pack/<id>                         → data:{…pack…, items:[…]}
    //   POST /v1/emoji/pack/<id>/download                → data:{ok, added}
    //   POST /v1/import/deepseek/parse  {url}            → data:{ok, convs:[…], count, chars, warnings}
    //   GET  /v1/growth/promo                            → data:{ok, code, invited, rewardPoints, earned}
    //   POST /v1/growth/submission {activityId,url,note}  → data:{ok, id}
    //   GET  /v1/growth/submission/mine                   → data:{rows:[…]}
    //
    // 失败**一定**把话带出去（服务端 `msg` 优先）—— 页面直接显示，不静默吞掉。

    /** 需要 `X-Account` 的接口统一带这个头；没登录就空 map（服务端会回 401）。*/
    private fun acctHeaders(): Map<String, String> {
        val acc = email()
        return if (acc.isEmpty()) emptyMap() else mapOf("X-Account" to acc)
    }

    /** 一句可读的错误：服务端 `msg` → 常见 HTTP 码的人话。*/
    private fun errText(code: Int, json: JSONObject): String {
        val m = json.optString("msg").ifBlank { json.optString("message") }
        if (m.isNotBlank()) return m
        return when {
            code <= 0 -> "连不上服务器，请检查网络"
            code == 401 -> "登录后才能使用"
            code == 403 -> "没有权限"
            code == 404 -> "接口还没上线"
            code == 429 -> "操作太频繁，稍后再试"
            code >= 500 -> "服务器繁忙（HTTP $code）"
            else -> "请求失败（HTTP $code）"
        }
    }

    // ---------------- 表情包市场 ----------------

    data class EmojiPage(
        val items: List<EmojiPack>,
        val ok: Boolean,
        /** 服务端给的总数；没给就按本页条数。翻页用。*/
        val total: Int = 0,
        val err: String = ""
    )

    /** 表情包列表（热门 / 最新 + 搜索 + 翻页）。失败时 `ok=false` 且 `err` 可读。*/
    fun emojiListPage(
        sort: String = "hot",
        q: String = "",
        page: Int = 1,
        size: Int = 21
    ): EmojiPage {
        val qs = ArrayList<String>(4)
        qs.add("sort=" + URLEncoder.encode(sort.ifBlank { "hot" }, "UTF-8"))
        if (q.isNotBlank()) qs.add("q=" + URLEncoder.encode(q, "UTF-8"))
        qs.add("page=" + page.coerceAtLeast(1))
        qs.add("size=" + size.coerceIn(1, 60))
        val (code, json) = getWith(
            "/v1/emoji/list?" + qs.joinToString("&"), acctHeaders(), token()
        )
        if (code !in 200..299) return EmojiPage(emptyList(), false, 0, errText(code, json))
        val d = json.optJSONObject("data") ?: return EmojiPage(emptyList(), false, 0, "返回格式不对")
        val arr = d.optJSONArray("rows") ?: d.optJSONArray("items")
            ?: return EmojiPage(emptyList(), true, d.optInt("total"), "")
        val out = ArrayList<EmojiPack>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            out.add(emojiPackRow(o))
        }
        val total = d.optInt("total", 0).let { if (it > 0) it else out.size }
        return EmojiPage(out, true, total, "")
    }

    /** 单套表情包详情。`data` 可能是包本身，也可能裹一层 `pack` / `row` —— 都认。*/
    fun emojiPackDetail(id: String): Pair<EmojiPack?, String> {
        if (id.isBlank()) return null to "表情包 id 为空"
        val (code, json) = getWith(
            "/v1/emoji/pack/" + URLEncoder.encode(id, "UTF-8"), acctHeaders(), token()
        )
        if (code !in 200..299) return null to errText(code, json)
        val d = json.optJSONObject("data") ?: return null to "返回格式不对"
        val o = d.optJSONObject("pack") ?: d.optJSONObject("row") ?: d
        return emojiPackRow(o) to ""
    }

    /**
     * 整组下载到本地（后端记账 + 客户端记「已保存」）。
     * 返回 `(新增张数, 错误)` —— 失败时张数为 0、错误是可读的一句话。
     */
    fun emojiPackDownload(id: String): Pair<Int, String> {
        if (id.isBlank()) return 0 to "表情包 id 为空"
        if (token().isNullOrEmpty()) return 0 to "登录后才能下载表情包"
        val (code, json) = postWith(
            "/v1/emoji/pack/" + URLEncoder.encode(id, "UTF-8") + "/download",
            JSONObject(), acctHeaders(), token()
        )
        if (code !in 200..299) return 0 to errText(code, json)
        val d = json.optJSONObject("data") ?: json
        if (!d.optBoolean("ok", true)) return 0 to errText(code, d)
        return d.optInt("added", 0) to ""
    }

    // ---------------- 导入 DeepSeek ----------------

    /** DeepSeek 一个会话。`messages` 已经按本地口径（`user` / `assistant`）归一。*/
    data class ImportConv(
        val id: String,
        val title: String,
        val createdAt: String,
        val messages: List<Msg>
    )

    data class DeepseekParse(
        val ok: Boolean,
        val convs: List<ImportConv>,
        val chars: Int = 0,
        val warnings: List<String> = emptyList(),
        val err: String = ""
    ) {
        val msgCount: Int get() = convs.sumOf { it.messages.size }
    }

    /** 解析 DeepSeek 分享链接（服务端抓取 + 转成统一消息结构）。*/
    fun deepseekParse(url: String): DeepseekParse {
        val u = url.trim()
        if (u.isEmpty()) return DeepseekParse(false, emptyList(), err = "请先粘贴 DeepSeek 分享链接")
        if (!u.startsWith("http", true)) {
            return DeepseekParse(false, emptyList(), err = "链接要以 http:// 或 https:// 开头")
        }
        if (token().isNullOrEmpty()) {
            return DeepseekParse(false, emptyList(), err = "登录后才能导入")
        }
        val (code, json) = postWith(
            "/v1/import/deepseek/parse", JSONObject().put("url", u), acctHeaders(), token()
        )
        if (code !in 200..299) return DeepseekParse(false, emptyList(), err = errText(code, json))
        val d = json.optJSONObject("data") ?: return DeepseekParse(false, emptyList(), err = "返回格式不对")
        if (!d.optBoolean("ok", true)) {
            return DeepseekParse(
                false, emptyList(), err = d.optString("msg").ifBlank { "这个链接没解析出内容" }
            )
        }
        val arr = d.optJSONArray("convs") ?: JSONArray()
        val convs = ArrayList<ImportConv>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val ms = ArrayList<Msg>()
            val ma = o.optJSONArray("messages")
            if (ma != null) {
                for (j in 0 until ma.length()) {
                    val m = ma.optJSONObject(j) ?: continue
                    val role = when (m.optString("role").lowercase()) {
                        "user", "human" -> "user"
                        "assistant", "ai", "model", "bot" -> "assistant"
                        else -> m.optString("role").ifBlank { "user" }
                    }
                    val content = m.optString("content").ifEmpty { m.optString("text") }
                    if (content.isBlank()) continue
                    ms.add(Msg(role, content, quote = ""))
                }
            }
            if (ms.isEmpty()) continue
            convs.add(
                ImportConv(
                    id = o.optString("id").ifEmpty { "ds_${i + 1}" },
                    title = o.optString("title").ifEmpty { "DeepSeek 会话 ${i + 1}" },
                    createdAt = o.optString("createdAt"),
                    messages = ms
                )
            )
        }
        val warns = ArrayList<String>()
        val wa = d.optJSONArray("warnings")
        if (wa != null) for (i in 0 until wa.length()) {
            val w = wa.optString(i)
            if (w.isNotBlank()) warns.add(w)
        }
        return DeepseekParse(true, convs, d.optInt("chars", 0), warns, "")
    }

    /**
     * 选中的 DeepSeek 会话 → 本地合并用的 `{"convs":{pid:[…]}}` JSON。
     *
     * 落盘复用 `ChatArchive.applyJson`（同一套去重 / 占位角色逻辑），这里只负责拼形状。
     * 多个会话按时间顺序接在同一个角色下 —— 本地会话是「一个角色一条」，不是多线程。
     */
    fun deepseekConvsJson(pid: String, convs: List<ImportConv>): String {
        val arr = JSONArray()
        convs.forEach { c ->
            c.messages.forEach { m ->
                arr.put(
                    JSONObject()
                        .put("role", m.role)
                        .put("content", m.content)
                )
            }
        }
        return JSONObject().put("convs", JSONObject().put(pid, arr)).toString()
    }

    // ---------------- 邀请推广 / 宣传投稿 ----------------

    data class PromoInfo(
        val ok: Boolean = false,
        val code: String = "",
        val invited: Int = 0,
        /** 每邀请 1 人**自己**得多少墨点（服务端给的，缺省 50 只用于文案）。*/
        val rewardPoints: Int = 0,
        /** 累计已到手多少墨点。*/
        val earned: Int = 0,
        val err: String = ""
    )

    fun growthPromo(): PromoInfo {
        if (token().isNullOrEmpty()) return PromoInfo(err = "登录后才能查看自己的推广码")
        val (code, json) = getWith("/v1/growth/promo", acctHeaders(), token())
        if (code !in 200..299) return PromoInfo(err = errText(code, json))
        val d = json.optJSONObject("data") ?: return PromoInfo(err = "返回格式不对")
        return PromoInfo(
            ok = d.optBoolean("ok", true),
            code = d.optString("code"),
            invited = d.optInt("invited", 0),
            rewardPoints = d.optInt("rewardPoints", 0),
            earned = d.optInt("earned", 0),
            err = ""
        )
    }

    /** 一条宣传投稿（`status` 服务端可能是英文码、数字或中文，界面统一归一）。*/
    data class GrowthSubmission(
        val id: String,
        val activityId: String,
        val activityTitle: String,
        val url: String,
        val note: String,
        val status: String,
        val rewardPoints: Int,
        val createdAt: String,
        val reason: String = ""
    )

    /** 我的投稿列表。第二个值是错误话术（空 = 成功）。*/
    fun growthSubmissionMine(): Pair<List<GrowthSubmission>, String> {
        if (token().isNullOrEmpty()) return emptyList<GrowthSubmission>() to "登录后才能查看投稿记录"
        val (code, json) = getWith("/v1/growth/submission/mine", acctHeaders(), token())
        if (code !in 200..299) return emptyList<GrowthSubmission>() to errText(code, json)
        val d = json.optJSONObject("data") ?: return emptyList<GrowthSubmission>() to "返回格式不对"
        val arr = d.optJSONArray("rows") ?: d.optJSONArray("items")
            ?: return emptyList<GrowthSubmission>() to ""
        val out = ArrayList<GrowthSubmission>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val act = o.optJSONObject("activity")
            out.add(
                GrowthSubmission(
                    id = o.optString("id").ifEmpty { o.optInt("id").toString() },
                    activityId = o.optString("activityId").ifEmpty { o.optString("activity_id") },
                    activityTitle = o.optString("activityTitle").ifEmpty {
                        act?.optString("title").orEmpty()
                    },
                    url = o.optString("url"),
                    note = o.optString("note"),
                    status = o.optString("status").ifEmpty {
                        if (o.has("status")) o.optInt("status").toString() else ""
                    },
                    rewardPoints = o.optInt("rewardPoints", o.optInt("reward_points", 0)),
                    createdAt = o.optString("createdAt").ifEmpty { o.optString("created_at") },
                    reason = o.optString("reason").ifEmpty { o.optString("reviewNote") }
                )
            )
        }
        return out to ""
    }

    /** 提交宣传投稿。返回 `(是否成功, 一句话)`。*/
    fun growthSubmit(activityId: String, url: String, note: String): Pair<Boolean, String> {
        val u = url.trim()
        if (activityId.isBlank()) return false to "先选一个活动"
        if (u.isEmpty()) return false to "请填写作品链接"
        if (!u.startsWith("http", true)) return false to "链接要以 http:// 或 https:// 开头"
        if (token().isNullOrEmpty()) return false to "登录后才能投稿"
        val body = JSONObject().put("activityId", activityId).put("url", u).put("note", note.trim())
        val (code, json) = postWith("/v1/growth/submission", body, acctHeaders(), token())
        if (code !in 200..299) return false to errText(code, json)
        val d = json.optJSONObject("data") ?: json
        if (!d.optBoolean("ok", true)) return false to errText(code, d)
        return true to ""
    }

    /** 对话日志第一页。cursor 翻页由调用方另发（这里只做第一页 + 可选 cursor）。*/
    fun chatLogs(cursor: String = "", limit: Int = 20): Pair<List<ChatLogEntry>, String> {
        var path = "/v1/chat/logs?limit=$limit"
        if (cursor.isNotEmpty()) {
            path += "&cursor=" + java.net.URLEncoder.encode(cursor, "UTF-8")
        }
        val (code, json) = get(path, token())
        if (code !in 200..299) return emptyList<ChatLogEntry>() to ""
        val d = json.optJSONObject("data") ?: json
        val arr = d.optJSONArray("rows") ?: return emptyList<ChatLogEntry>() to ""
        val out = ArrayList<ChatLogEntry>(arr.length())
        for (i in 0 until arr.length()) {
            val r = arr.optJSONObject(i) ?: continue
            out.add(
                ChatLogEntry(
                    id = r.optString("id").ifEmpty { r.optInt("id").toString() },
                    role = r.optString("role"), content = r.optString("content"),
                    createdAt = r.optString("createdAt")
                )
            )
        }
        // 服务端 cursor 字段名是 `next`（team-lead 2026-12-04 字段清单），兼容旧名
        return out to d.optString("next").ifEmpty { d.optString("nextCursor") }
    }

    /**
     * 写请求（带额外头）的候选顺序 —— 与服务端线路表一致，最后才是内置引导地址。
     * 2026-11-29：不再写死「直连 / 北京」两条常量。
     */
    private fun writeOrder(): List<String> =
        (endpoints().map { it.host } + bootstrapOrder()).distinct().take(4)

    /** 需要额外头的 POST（站内信认 `X-Account`）。*/
    private fun postWith(
        path: String,
        body: JSONObject?,
        headers: Map<String, String>,
        token: String?
    ): Pair<Int, JSONObject> {
        var last: Pair<Int, JSONObject> = -1 to JSONObject().put("msg", "网络异常")
        for (base in writeOrder()) {
            val r = callOnce(base, "POST", path, body, token, headers)
            if (r.first > 0) return r
            last = r
        }
        return last
    }

    private fun post(path: String, body: JSONObject?, token: String?): Pair<Int, JSONObject> =
        call("POST", path, body, token)

    private fun get(path: String, token: String?): Pair<Int, JSONObject> =
        call("GET", path, null, token)

    /** 需要额外头的 GET（站内信认 `X-Account`，不认 Bearer）。 */
    private fun getWith(path: String, headers: Map<String, String>,
                        token: String?): Pair<Int, JSONObject> {
        var last: Pair<Int, JSONObject> = -1 to JSONObject().put("msg", "网络异常")
        for (base in writeOrder()) {
            val r = callOnce(base, "GET", path, null, token, headers)
            if (r.first > 0) return r
            last = r
        }
        return last
    }

    private fun call(method: String, path: String, body: JSONObject?,
                     token: String?): Pair<Int, JSONObject> {
        // 2026-11-29 空壳模式：**断网只读**。
        // 写操作（发消息 / 下单 / 签到 / 改资料 / 领奖励…）在没网时一律不放行，
        // 直接把「需要联网」交给调用方去显示 —— 不去假装成功、也不排队重发。
        //
        // 2026-12-12 豁免：**崩溃上报（/v1/crash）不过这道门禁**。
        // `online()` 读的是 ConnectivityManager 的 NET_CAPABILITY_INTERNET，
        // 冷启动第一秒往往还没算好（或者连着但系统还没验证完）→ 崩溃上报被这里静默
        // 丢掉，服务端一条真实崩溃都收不到。崩溃上报是最不能因为「还没测速完」被丢的请求：
        // 它本身也不产生任何业务副作用，多发一条最多多一条日志，不发就永远丢了证据。
        if (method != "GET" && path.contains("/v1/crash").not() && !online()) {
            return -1 to JSONObject().put("msg", "需要联网才能操作")
        }
        // 2026-12-31：所有请求只打动态入口（服务端负载均衡；客户端不再看负载/竞速换线）
        val entryNow = currentEntry()
        var entryRes = callOnce(entryNow, method, path, body, token)
        if (entryRes.first <= 0 && entryNow != ENTRY_DEFAULT) {
            entryRes = callOnce(ENTRY_DEFAULT, method, path, body, token)
        }
        if (entryRes.first > 0) {
            activeHost = entryNow
            activeAt = System.currentTimeMillis()
        } else {
            // 2027-01-01：自家 API 网络层失败（超时 / 连不上，非业务错误）→
            // 让云服务兜底公告探一次（GateStatus 内部 30 秒节流 + 后台线程，绝不拖慢这里）。
            runCatching { com.aevis.android.core.GateStatus.onApiNetworkFailure() }
        }
        return entryRes

        val eps = endpoints()
        val pinnedHost = eps.firstOrNull { it.id == pinnedLine }?.host
        val fresh = activeIsFresh()

        var last: Pair<Int, JSONObject> = -1 to JSONObject().put("msg", "网络异常")

        /** 打一条线；成功就记住它并返回。失败顺手记下最后一次错误。*/
        fun tryHost(host: String): Pair<Int, JSONObject>? {
            val r = callOnce(host, method, path, body, token)
            if (r.first <= 0) {
                last = r
                return null
            }
            if (activeHost != host) {
                android.util.Log.i("AevisLine", "线路切换到 ${labelOf(host)}")
            }
            activeHost = host
            activeAt = System.currentTimeMillis()
            lineFailStreak = 0
            preferDirect = (host == DIRECT)
            return r
        }

        // ---------- ① 记住的那条：失败先重试一次（偶发抖动不跳线）----------
        if (fresh) {
            // R-08：别用 `!!` —— 进程内还没记忆线路时这里会直接崩，改成走候选
            // R-08：没有记忆线路时抛出去，交给外层 runCatching 走候选列表
            val host = activeHost ?: error("no active host yet")
            tryHost(host)?.let { return it }
            // 单次失败：先重试同一条
            tryHost(host)?.let { return it }
            // 两次都失败 → 这条不可信了，丢掉记忆，往下走其它候选
            android.util.Log.w("AevisLine", "连续 2 次失败，弃用 ${labelOf(host)}")
            activeHost = null
            activeAt = 0L
            lineFailStreak++
        }

        // ---------- ② 没有可用记忆 ----------
        // 自动模式（pinned == 0）：**竞速**「直连（首选）+ 北京（备用）」，谁先通走谁；
        // 手动选了某条：不再竞速（用户明确表态，不能偷偷换成别的），严格走它，
        // 连挂两次才由下面的兜底链接管。
        val primary = pinnedHost ?: eps.firstOrNull()?.host
        var winner: String? = null
        if (pinnedHost != null) {
            android.util.Log.i("AevisLine", "用户指定线路 = ${labelOf(pinnedHost)}（不竞速）")
            tryHost(pinnedHost)?.let { return it }
            tryHost(pinnedHost)?.let { return it }
            android.util.Log.w("AevisLine", "手动线路 ${labelOf(pinnedHost)} 连续 2 次失败，改走备用")
        } else if (primary != null) {
            val backup = eps.firstOrNull { it.host != primary }?.host
            winner = race(listOfNotNull(primary, backup))
            if (winner != null) {
                tryHost(winner)?.let { return it }
            }
        }

        // ---------- ③ 竞速赢家也失败（或竞速没结果）：按顺序兜底，每条只试一次 ----------
        val order = ArrayList<String>(6)
        if (winner != null) order.add(winner)
        if (primary != null && !order.contains(primary)) order.add(primary)
        for (e in eps) if (!order.contains(e.host)) order.add(e.host)
        // 2026-11-25：兜底改直连 / 北京
        if (preferDirect) {
            if (!order.contains(DIRECT)) order.add(DIRECT)
            if (!order.contains(FASTLINE)) order.add(FASTLINE)
        } else {
            if (!order.contains(FASTLINE)) order.add(FASTLINE)
            if (!order.contains(DIRECT)) order.add(DIRECT)
        }
        for (b in cloudBases) {
            if (order.size >= 5) break
            if (!order.contains(b)) order.add(b)
        }

        for (base in order) {
            val r = callOnce(base, method, path, body, token)
            if (r.first > 0) {
                activeHost = base
                activeAt = System.currentTimeMillis()
                preferDirect = (base == DIRECT)
                lineFailStreak = 0
                return r
            }
            last = r
        }
        // 所有候选线路都没打通 → 记一次失败；连续两轮失败就清掉记忆（下次重新竞速）
        lineFailStreak++
        if (lineFailStreak >= 2) {
            activeHost = null
            activeAt = 0L
        }
        android.util.Log.w("AevisLine", "全部线路失败（连续 $lineFailStreak 次）")
        return last
    }

    /**
     * 打一条线路（**不重试、不换线**，换线交给 [call]）。
     *
     * 2026-11-29：改用 [Http]（全局 OkHttp 单例 + 连接池）。
     * 老实现有个致命细节：`finally { conn?.disconnect() }` —— 成功了也断，
     * keep-alive 全废，每个请求都重握手。现在 OkHttp 读完 body 就把连接还回池子，
     * 同域名第二个请求只剩服务端处理时间。
     */
    private fun callOnce(host: String, method: String, path: String, body: JSONObject?,
                         token: String?, extra: Map<String, String> = emptyMap(),
                         poll: Boolean = false)
            : Pair<Int, JSONObject> {
        val headers = HashMap<String, String>(extra.size + 1)
        if (!token.isNullOrEmpty()) headers["Authorization"] = "Bearer $token"
        for ((k, v) in extra) if (v.isNotEmpty()) headers[k] = v

        val r = Http.exec(method, host + path, body?.toString(), headers, poll = poll)
        // 2026-11-25：成功请求记耗时，连续 2 次 >3s（或当前线忙）触发自动换线评估
        if (r.code > 0) noteRequestLatency(host, r.rttMs)
        if (r.code <= 0) {
            return -1 to JSONObject().put("msg", r.body.ifBlank { "网络异常" })
        }
        val json = runCatching { JSONObject(r.body) }
            .getOrElse { JSONObject().put("msg", r.body.take(200)) }
        return r.code to json
    }

    // ---------------- 2026-12-12：重要公告（后台可配「强制阅读 N 秒」） ----------------

    /**
     * 一条「重要公告」。
     *
     * [minReadSec] 是**后台可配的强制阅读秒数**：`0` = 立刻能关；`>0` = 「确定」按钮要等这么多秒才亮。
     * [version] 用于「已读」判重 —— 比 id 更合适（同一条公告改了正文，version 变了就该重新弹）。
     */
    data class AppNotice(
        val id: String,
        val title: String,
        val body: String,
        val version: String,
        val updatedAt: String,
        val minReadSec: Int
    )

    /**
     * 拉重要公告（2026-12-12）：`GET /v1/app/notice?platform=android&v=<上次看过的 version>`。
     *
     * 刻意**永不抛异常**，也刻意把三种「没有公告」都收敛成 null：
     * · `data.notModified = true`（服务端说版本没变）；
     * · `body` 为空 —— 空正文弹一个空壳卡片只会被当成 bug；
     * · 网络失败 / 非 2xx。
     * 公告是锦上添花，不能因为它挂了而卡住启动（对比：门禁才是硬阻断）。
     */
    fun appNotice(platform: String = "android", seenVersion: String = ""): AppNotice? = runCatching {
        val q = "?platform=" + URLEncoder.encode(platform, "UTF-8") +
            "&v=" + URLEncoder.encode(seenVersion, "UTF-8")
        val (code, j) = get("/v1/app/notice$q", token())
        if (code <= 0 || code >= 400) return@runCatching null
        val d = j.optJSONObject("data") ?: j
        if (d.optBoolean("notModified", false)) return@runCatching null
        val body = d.optString("body")
        if (body.isBlank()) return@runCatching null
        AppNotice(
            id = d.optString("id"),
            title = d.optString("title").ifBlank { "重要公告" },
            body = body,
            // 没有 version 就退回 updatedAt，两者都没有就退回 id —— 至少要有个能记住的键
            version = d.optString("version").ifBlank { d.optString("updatedAt") }
                .ifBlank { d.optString("id") },
            updatedAt = d.optString("updatedAt"),
            // 上限 120 秒：后台手滑写个 9999 会把用户彻底锁在弹窗里
            minReadSec = d.optInt("minReadSec", 0).coerceIn(0, 120)
        )
    }.getOrNull()

    // ---------------- 2026-12-19：气泡主题（与 iOS 共用的五段协议） ----------------
    // 接口：GET/PUT /v1/theme/bubble（?characterId= / body.characterId）、POST /v1/theme/bubble/reset
    // 返回 data 直接是五段主题 JSON（bubble/motion/dock/back/transition + source）。

    fun themeBubbleGet(characterId: String = ""): JSONObject? = runCatching {
        val q = if (characterId.isNotBlank())
            "?characterId=" + URLEncoder.encode(characterId, "UTF-8") else ""
        val (code, j) = get("/v1/theme/bubble$q", token())
        if (code <= 0 || code >= 400) return@runCatching null
        j.optJSONObject("data") ?: j
    }.getOrNull()

    fun themeBubblePut(patch: JSONObject, characterId: String = ""): JSONObject? = runCatching {
        val body = JSONObject(patch.toString())
        if (characterId.isNotBlank()) body.put("characterId", characterId)
        val (code, j) = call("PUT", "/v1/theme/bubble", body, token())
        if (code <= 0 || code >= 400) return@runCatching null
        j.optJSONObject("data") ?: j
    }.getOrNull()

    fun themeBubbleReset(characterId: String = ""): JSONObject? = runCatching {
        val body = JSONObject()
        if (characterId.isNotBlank()) body.put("characterId", characterId)
        val (code, j) = post("/v1/theme/bubble/reset", body, token())
        if (code <= 0 || code >= 400) return@runCatching null
        j.optJSONObject("data") ?: j
    }.getOrNull()

    // ---------------- 2026-12-19：通话 / 不定时打电话 / 音色 ----------------

    data class AutoCallCfg(
        val enabled: Boolean = false,
        val minMinutes: Int = 60,
        val maxMinutes: Int = 240,
        val windowStart: Int = 9,
        val windowEnd: Int = 22,
        val nextAt: Long = 0L
    )

    private fun parseAutoCall(d: JSONObject?): AutoCallCfg? {
        if (d == null) return null
        val x = d.optJSONObject("data") ?: d
        return AutoCallCfg(
            enabled = x.optBoolean("enabled", false),
            minMinutes = x.optInt("minMinutes", 60),
            maxMinutes = x.optInt("maxMinutes", 240),
            windowStart = x.optInt("windowStart", 9),
            windowEnd = x.optInt("windowEnd", 22),
            nextAt = x.optLong("nextAt", 0L)
        )
    }

    fun autocallSelfGet(): AutoCallCfg? = runCatching {
        val (code, j) = get("/v1/push/autocall/self", token())
        if (code <= 0 || code >= 400) return@runCatching null
        parseAutoCall(j)
    }.getOrNull()

    fun autocallSelfSet(
        enabled: Boolean,
        minMinutes: Int,
        maxMinutes: Int,
        windowStart: Int,
        windowEnd: Int
    ): AutoCallCfg? = runCatching {
        val body = JSONObject()
            .put("enabled", enabled)
            .put("minMinutes", minMinutes)
            .put("maxMinutes", maxMinutes)
            .put("windowStart", windowStart)
            .put("windowEnd", windowEnd)
        val (code, j) = post("/v1/push/autocall/self", body, token())
        if (code <= 0 || code >= 400) return@runCatching null
        parseAutoCall(j)
    }.getOrNull()

    /** 音色克隆手续费：1 元 = 100 墨点（后端扣，MiniMax 的 9.9 另算）。成功返回 true。 */
    fun voiceCloneFee(): Boolean = runCatching {
        val (code, j) = post("/v1/voice/clone/fee", JSONObject(), token())
        code in 200..299 && j.optInt("code", 200) == 200
    }.getOrDefault(false)

    // ---------------- 2027-01-01：云服务扫码登录（云授权中转） ----------------

    /** `/v1/auth/gate/exchange` 的结果。*/
    data class GateExchangeResult(
        val ok: Boolean = false,
        /** 新号用占位邮箱 → 要提醒去换绑真邮箱（与 src=wx 的 need_email 同口径）。*/
        val needEmail: Boolean = false,
        val provider: String = "",
        val isNew: Boolean = false,
        val uid: String = "",
        val email: String = "",
        val msg: String = ""
    )

    /**
     * 云授权登录换票（2027-01-01）：云服务网页（login.html）完成微信扫码 / 邮箱 /
     * 手机号验证后，302 回 `aevis://login?src=gate&provider=…&gate=<64hex>&payload=v1.<b64url>.<b64url>`，
     * MainActivity 把 `gate` + `payload` 这对一次性凭据原样交到这里，POST
     * `/v1/auth/gate/exchange` 换正式 token。
     *
     * 响应契约与现有社交登录同源：`{code, data:{token, uid, need_email, provider, isNew}}`。
     * 拿到 token 直接走 [save]（与 src=wx 同一条「写入登录态 → 进主界面」路径）。
     * **永不抛异常**，网络 / 格式问题统一折成 msg。
     */
    suspend fun gateExchange(gate: String, payload: String): GateExchangeResult =
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            runCatching {
                val (code, json) = post(
                    "/v1/auth/gate/exchange",
                    JSONObject().put("gate", gate).put("payload", payload),
                    null
                )
                if (code !in 200..299)
                    return@runCatching GateExchangeResult(msg = "网络异常（$code）")
                val d = json.optJSONObject("data") ?: json
                val tok = d.optString("token")
                if (tok.isBlank()) return@runCatching GateExchangeResult(
                    msg = d.optString("msg").ifBlank {
                        json.optString("msg").ifBlank { "云授权登录失败" }
                    })
                save(tok, d.optString("email"), d.optString("uid"))
                val ne = d.optBoolean("need_email", false) ||
                    d.optString("need_email") == "1" ||
                    d.optString("need_email") == "true"
                GateExchangeResult(
                    ok = true,
                    needEmail = ne,
                    provider = d.optString("provider"),
                    isNew = d.optBoolean("isNew", false) || d.optBoolean("is_new", false),
                    uid = d.optString("uid"),
                    email = d.optString("email")
                )
            }.getOrElse { GateExchangeResult(msg = it.message ?: "网络异常，检查一下网络再试") }
        }

    // ---------------- 2027-01-02：连接器（米家扫码绑定 + Zepp Life 健康，对齐 iOS ConnectorView） ----------------
    //
    // 全部走服务端代理（`/v1/connector/*`，Bearer）：小米/Zepp 的凭据只存服务端，
    // 客户端不接触任何小米账号凭据；AI 控制工具由服务端在聊天 tools 里执行，
    // 客户端只管「绑定 / 白名单 / 解绑 / 看健康数据」。
    // 后端已双节点上线；字段解析做 camel/snake 双兼容。

    /** `GET /v1/connector/status`：两卡初始态。服务端未绑定时 `mi`/`zepp` 可能是 null。 */
    data class ConnectorStatus(
        val miBound: Boolean = false,
        val miUserId: String = "",
        val zeppBound: Boolean = false,
        val zeppAccount: String = ""
    )

    /** `POST /v1/connector/mi/qr/start`：出码。`qrUrl` 是要用扫码 App 打开的确认 URL。 */
    data class MiQrStart(
        val ok: Boolean = false,
        val qrUrl: String = "",
        val pollToken: String = "",
        val expiresIn: Int = 300,
        val qrTips: String = "",
        val msg: String = ""
    )

    /** `GET /v1/connector/mi/qr/poll`：waiting / scanned / confirmed / expired。 */
    data class MiQrPoll(val state: String = "waiting", val msg: String = "")

    /** 米家设备（`allowed` = 在 AI 白名单里）。 */
    data class MiDevice(
        val did: String,
        val name: String,
        val model: String,
        val allowed: Boolean
    )

    /** Zepp Life 一天的健康摘要。 */
    data class ZeppDay(
        val date: String,
        val steps: Int,
        val sleepHours: Double,
        val restingHr: Int
    )

    private fun connData(j: JSONObject): JSONObject = j.optJSONObject("data") ?: j

    private fun connFlag(src: JSONObject?, keys: List<String>): Boolean {
        if (src == null) return false
        for (k in keys) {
            if (src.has(k) && !src.isNull(k)) {
                val v = src.opt(k) ?: continue
                if (v is Boolean) return v
                if (v is String) return v == "1" || v.equals("true", ignoreCase = true)
            }
        }
        return false
    }

    private fun parseMiDevices(d: JSONObject): List<MiDevice> {
        val arr = d.optJSONArray("devices") ?: d.optJSONArray("list") ?: return emptyList()
        val out = mutableListOf<MiDevice>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val did = o.optString("did").trim()
            if (did.isEmpty() || did == "0") continue
            out.add(MiDevice(
                did = did,
                name = o.optString("name").ifBlank { "未命名设备" },
                model = o.optString("model"),
                allowed = connFlag(o, listOf("allowed", "whitelisted", "in_whitelist", "ai_allowed"))
            ))
        }
        return out
    }

    private fun parseZeppDays(d: JSONObject): List<ZeppDay> {
        val arr = d.optJSONArray("days") ?: d.optJSONArray("items") ?: d.optJSONArray("list") ?: return emptyList()
        val out = mutableListOf<ZeppDay>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val date = o.optString("date").ifBlank { o.optString("date_time") }
            if (date.isBlank()) continue
            val sleepMin = o.optDouble("sleep_minutes", -1.0)
            val sleep = when {
                o.has("sleep_hours") -> o.optDouble("sleep_hours", 0.0)
                o.has("sleepHours") -> o.optDouble("sleepHours", 0.0)
                o.has("sleep_h") -> o.optDouble("sleep_h", 0.0)
                sleepMin >= 0 -> sleepMin / 60.0
                else -> 0.0
            }
            out.add(ZeppDay(
                date = date,
                steps = o.optInt("steps", o.optInt("stp", 0)),
                sleepHours = sleep,
                restingHr = o.optInt("resting_hr", o.optInt("rhr", 0))
            ))
        }
        return out
    }

    /** 状态查询。失败返回 null（调用方显示网络错误，不改变现有绑定态）。 */
    suspend fun connectorStatus(): ConnectorStatus? = withContext(Dispatchers.IO) {
        runCatching {
            val (code, j) = get("/v1/connector/status", token())
            if (code !in 200..299) return@runCatching null
            val d = connData(j)
            ConnectorStatus(
                miBound = connFlag(d.optJSONObject("mi"), listOf("bound", "is_bound")),
                miUserId = (d.optJSONObject("mi")?.optString("user_id").orEmpty())
                    .ifBlank { d.optJSONObject("mi")?.optString("userId").orEmpty() }
                    .ifBlank { d.optJSONObject("mi")?.optString("account").orEmpty() },
                zeppBound = connFlag(d.optJSONObject("zepp"), listOf("bound", "is_bound")),
                zeppAccount = (d.optJSONObject("zepp")?.optString("account").orEmpty())
                    .ifBlank { d.optJSONObject("zepp")?.optString("user_id").orEmpty() }
            )
        }.getOrNull()
    }

    suspend fun miQrStart(): MiQrStart = withContext(Dispatchers.IO) {
        runCatching {
            val (code, j) = post("/v1/connector/mi/qr/start", JSONObject(), token())
            if (code !in 200..299) return@runCatching MiQrStart(
                msg = j.optString("msg").ifBlank { "出码失败（$code）" })
            val d = connData(j)
            val qr = d.optString("qrUrl").ifBlank { d.optString("qr_url") }
            val poll = d.optString("pollToken").ifBlank { d.optString("poll_token") }
            if (qr.isBlank() || poll.isBlank()) return@runCatching MiQrStart(
                msg = j.optString("msg").ifBlank { "出码失败" })
            MiQrStart(
                ok = true,
                qrUrl = qr,
                pollToken = poll,
                expiresIn = d.optInt("expiresIn", d.optInt("expires_in", 300)),
                qrTips = d.optString("qrTips").ifBlank { d.optString("qr_tips") }
            )
        }.getOrElse { MiQrStart(msg = it.message ?: "网络异常，检查一下网络再试") }
    }

    suspend fun miQrPoll(pollToken: String): MiQrPoll = withContext(Dispatchers.IO) {
        runCatching {
            val enc = URLEncoder.encode(pollToken, "UTF-8")
            val (code, j) = get("/v1/connector/mi/qr/poll?token=$enc", token())
            if (code !in 200..299) return@runCatching MiQrPoll(state = "waiting", msg = "网络异常（$code）")
            val d = connData(j)
            MiQrPoll(state = d.optString("status").ifBlank { d.optString("state") }.lowercase())
        }.getOrElse { MiQrPoll(state = "waiting", msg = it.message ?: "网络异常") }
    }

    suspend fun miDevices(): List<MiDevice> = withContext(Dispatchers.IO) {
        runCatching {
            val (code, j) = get("/v1/connector/mi/devices", token())
            if (code !in 200..299) return@runCatching emptyList<MiDevice>()
            parseMiDevices(connData(j))
        }.getOrDefault(emptyList())
    }

    /** 白名单整表覆盖：勾选变化即全量 POST（客户端不做 diff）。返回 null = 失败（调用方回滚勾选）。 */
    suspend fun miWhitelist(dids: List<String>): Boolean = withContext(Dispatchers.IO) {
        runCatching {
            val arr = JSONArray()
            dids.forEach { arr.put(it) }
            val (code, _) = post("/v1/connector/mi/whitelist", JSONObject().put("dids", arr), token())
            code in 200..299
        }.getOrDefault(false)
    }

    suspend fun miUnbind(): Boolean = withContext(Dispatchers.IO) {
        runCatching {
            val (code, _) = post("/v1/connector/mi/unbind", JSONObject(), token())
            code in 200..299
        }.getOrDefault(false)
    }

    /** Zepp Life 账密绑定（该云无任何免密/扫码通道）。失败返回 msg。 */
    suspend fun zeppBind(account: String, password: String): String = withContext(Dispatchers.IO) {
        runCatching {
            val body = JSONObject().put("account", account).put("password", password)
            val (code, j) = post("/v1/connector/zepp/bind", body, token())
            if (code !in 200..299) j.optString("msg").ifBlank { "绑定失败（$code）" } else ""
        }.getOrElse { it.message ?: "网络异常，检查一下网络再试" }
    }

    suspend fun zeppHealth(days: Int = 7): List<ZeppDay> = withContext(Dispatchers.IO) {
        runCatching {
            val (code, j) = get("/v1/connector/zepp/health?days=$days", token())
            if (code !in 200..299) return@runCatching emptyList<ZeppDay>()
            parseZeppDays(connData(j))
        }.getOrDefault(emptyList())
    }

    suspend fun zeppUnbind(): Boolean = withContext(Dispatchers.IO) {
        runCatching {
            val (code, _) = post("/v1/connector/zepp/unbind", JSONObject(), token())
            code in 200..299
        }.getOrDefault(false)
    }
}
