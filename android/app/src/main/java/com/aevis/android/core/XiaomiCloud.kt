package com.aevis.android.core

import android.content.Context
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Locale
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/**
 * 米家云端（2026-12-31，Android 2.0.11 / build295）。
 *
 * ## 干什么
 * 用米家 App 扫码登录拿到 userId / serviceToken / ssecurity，之后在本机直接调小米云端
 * 加密 API（MIoT 规范）：读家庭列表、读设备列表、读/写设备属性、执行动作。
 * 不经过 Aevis 服务器；凭据仅用 [SecureCache]（本机随机密钥 AES-256-CBC）保存，
 * 不写日志、不导出、不上传。
 *
 * ## 协议（按公开的小米云端协议与参考实现核对过）
 * - nonce = base64(8 字节随机 + 当前分钟 UInt32 大端)
 * - signedNonce = base64(SHA256(base64(ssecurity) + base64(nonce)))
 * - 签名 = base64(SHA1(METHOD + "&" + path + "&" + 按插入顺序 "k=v" + "&" + signedNonce))
 *   其中 path 是 URL 去掉 "…com" 前缀后把 "/app/" 换成 "/"
 * - 参数全部 RC4 加密（key = base64(signedNonce)，丢弃前 1024 字节流），
 *   先算明文 rc4_hash__ 并加密进去，再对加密后的 data + rc4_hash__ 算 signature；
 *   ssecurity 与 _nonce 明文附在最后。
 * - 请求：POST 空 body，字段放 URL query。
 *
 * ⚠️ 真实账号扫码/云端控制尚未真机验证；MIoT 属性编号因型号而异，结果以设备返回为准。
 */
object XiaomiCloud {

    private const val PREF_FILE = "aevis_cache"
    private const val STORE_KEY = "xiaomi_cloud_session_v1"

    data class Account(
        val userId: String,
        val serviceToken: String,
        val ssecurity: String,
        val name: String = "小米账号",
        val country: String = "cn"
    )

    data class Home(val id: String, val name: String, val owner: String)

    data class Device(
        val did: String,
        val name: String,
        val model: String,
        val homeId: String,
        val homeName: String,
        val owner: String,
        val isOnline: Boolean,
        val localip: String,
        val mac: String,
        val token: String,
        val category: String,
        val parentId: String,
        val roomName: String
    ) {
        val hasLocalToken: Boolean
            get() = token.length == 32 && token.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
    }

    class CloudException(message: String) : Exception(message)

    // ------------------------------------------------------------------ 凭据

    @Volatile
    private var cachedAccount: Account? = null

    @Synchronized
    fun load(ctx: Context): Account? {
        cachedAccount?.let { return it }
        val raw = runCatching { SecureCache.getText(ctx.applicationContext, STORE_KEY) }.getOrNull() ?: return null
        val a = runCatching {
            val j = JSONObject(raw)
            val userId = j.optString("userId")
            val token = j.optString("serviceToken")
            val sec = j.optString("ssecurity")
            if (userId.isEmpty() || token.isEmpty() || sec.isEmpty()) null
            else Account(userId, token, sec, j.optString("name", "小米账号"), j.optString("country", "cn"))
        }.getOrNull()
        cachedAccount = a
        return a
    }

    @Synchronized
    fun save(ctx: Context, a: Account) {
        val j = JSONObject()
            .put("userId", a.userId)
            .put("serviceToken", a.serviceToken)
            .put("ssecurity", a.ssecurity)
            .put("name", a.name)
            .put("country", a.country)
        SecureCache.putText(ctx.applicationContext, STORE_KEY, j.toString())
        cachedAccount = a
    }

    @Synchronized
    fun logout(ctx: Context) {
        runCatching { SecureCache.putText(ctx.applicationContext, STORE_KEY, "") }
        cachedAccount = null
    }

    fun isLoggedIn(ctx: Context): Boolean = load(ctx) != null

    // ------------------------------------------------------------------ 密码学

    /** 手写 RC4：KSA + PRGA，丢弃 [drop] 字节后与 [data] 异或。加密解密同一函数。*/
    fun rc4(data: ByteArray, key: ByteArray, drop: Int = 1024): ByteArray {
        val s = IntArray(256) { it }
        var j = 0
        for (i in 0 until 256) {
            j = (j + s[i] + (key[i % key.size].toInt() and 0xFF)) and 0xFF
            val t = s[i]; s[i] = s[j]; s[j] = t
        }
        var i = 0
        var outIdx = 0
        val out = ByteArray(data.size)
        var left = drop
        while (true) {
            i = (i + 1) and 0xFF
            j = (j + s[i]) and 0xFF
            val t = s[i]; s[i] = s[j]; s[j] = t
            val k = s[(s[i] + s[j]) and 0xFF]
            if (left > 0) { left--; continue }
            if (outIdx >= data.size) break
            out[outIdx] = (data[outIdx].toInt() xor k).toByte()
            outIdx++
            if (outIdx >= data.size) break
        }
        return out
    }

    private fun b64e(b: ByteArray): String = Base64.encodeToString(b, Base64.NO_WRAP)
    private fun b64d(s: String): ByteArray = Base64.decode(s, Base64.DEFAULT)

    private fun sha256(b: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(b)
    private fun sha1(b: ByteArray): ByteArray = MessageDigest.getInstance("SHA-1").digest(b)

    fun randomNonce(): String {
        val rnd = ByteArray(8)
        SecureRandom().nextBytes(rnd)
        val minutes = (System.currentTimeMillis() / 60000L).toInt()
        val all = ByteArray(12)
        System.arraycopy(rnd, 0, all, 0, 8)
        all[8] = ((minutes ushr 24) and 0xFF).toByte()
        all[9] = ((minutes ushr 16) and 0xFF).toByte()
        all[10] = ((minutes ushr 8) and 0xFF).toByte()
        all[11] = (minutes and 0xFF).toByte()
        return b64e(all)
    }

    fun signedNonce(ssecurity: String, nonce: String): String {
        val a = b64d(ssecurity)
        val b = b64d(nonce)
        val all = ByteArray(a.size + b.size)
        System.arraycopy(a, 0, all, 0, a.size)
        System.arraycopy(b, 0, all, a.size, b.size)
        return b64e(sha256(all))
    }

    /** 加密签名用（SHA1）。[params] 必须保持插入顺序。*/
    private fun encSignature(url: String, method: String, signedNonce: String, params: List<Pair<String, String>>): String {
        val sb = StringBuilder()
        sb.append(method.uppercase(Locale.US)).append('&')
        val path = url.substringAfter(".com").replace("/app/", "/")
        sb.append(path).append('&')
        for ((k, v) in params) sb.append(k).append('=').append(v).append('&')
        sb.append(signedNonce)
        return b64e(sha1(sb.toString().toByteArray(Charsets.UTF_8)))
    }

    private fun rc4Encrypt(password: String, payload: String): String {
        val key = b64d(password)
        val enc = rc4(payload.toByteArray(Charsets.UTF_8), key, 1024)
        return b64e(enc)
    }

    fun decryptRc4(password: String, payload: String): ByteArray {
        val key = b64d(password)
        return rc4(b64d(payload), key, 1024)
    }

    /**
     * 生成加密后的请求字段（保持插入顺序）：
     * 1) rc4_hash__ = sign(明文 params) 并加入 params；2) 逐项 RC4 加密（含 rc4_hash__）；
     * 3) signature = sign(加密后的 params)；4) 附 ssecurity、_nonce 明文。
     */
    fun encryptParams(url: String, method: String, signedNonce: String, nonce: String, params: List<Pair<String, String>>, ssecurity: String): LinkedHashMap<String, String> {
        val withHash = params.toMutableList()
        withHash.add("rc4_hash__" to encSignature(url, method, signedNonce, withHash))
        val out = LinkedHashMap<String, String>()
        for ((k, v) in withHash) out[k] = rc4Encrypt(signedNonce, v)
        val sig = encSignature(url, method, signedNonce, out.entries.map { it.key to it.value })
        out["signature"] = sig
        out["ssecurity"] = ssecurity
        out["_nonce"] = nonce
        return out
    }

    // ------------------------------------------------------------------ 客户端

    private val cloudHttp: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, java.util.concurrent.TimeUnit.SECONDS)
            .readTimeout(25, java.util.concurrent.TimeUnit.SECONDS)
            .writeTimeout(20, java.util.concurrent.TimeUnit.SECONDS)
            .callTimeout(35, java.util.concurrent.TimeUnit.SECONDS)
            .build()
    }

    private fun apiBase(country: String): String {
        val c = country.lowercase(Locale.US)
        return if (c.isEmpty() || c == "cn") "https://api.io.mi.com/app" else "https://$c.api.io.mi.com/app"
    }

    private fun uaAgent(): String {
        val lower = CharArray(18) { ('a'.code + SecureRandom().nextInt(26)).toChar() }
        val upper = CharArray(13) { ('A'.code + SecureRandom().nextInt(5)).toChar() }
        return "${String(lower)}-${String(upper)} APP/com.xiaomi.mihome APPV/10.5.201"
    }

    private fun cookieHeader(a: Account): String = listOf(
        "userId=${a.userId}",
        "yetAnotherServiceToken=${a.serviceToken}",
        "serviceToken=${a.serviceToken}",
        "locale=en_GB", "timezone=GMT+02:00", "is_daylight=1", "dst_offset=3600000", "channel=MI_APP_STORE"
    ).joinToString("; ")

    private fun formEncoded(s: String): String = URLEncoder.encode(s, "UTF-8").replace("+", "%20").replace("*", "%2A").replace("%7E", "~")

    /** 调一个加密接口，返回解密后的 JSON 顶层对象。阻塞，需在 IO 线程调用。*/
    fun call(a: Account, endpoint: String, data: JSONObject): JSONObject {
        val url = apiBase(a.country) + endpoint
        val nonce = randomNonce()
        val signedNonce = signedNonce(a.ssecurity, nonce)
        val fields = encryptParams(url, "POST", signedNonce, nonce, listOf("data" to data.toString()), a.ssecurity)
        val query = fields.entries.joinToString("&") { "${formEncoded(it.key)}=${formEncoded(it.value)}" }
        val req = Request.Builder()
            .url("$url?$query")
            .header("Accept-Encoding", "identity")
            .header("User-Agent", uaAgent())
            .header("Content-Type", "application/x-www-form-urlencoded")
            .header("x-xiaomi-protocal-flag-cli", "PROTOCAL-HTTP2")
            .header("MIOT-ENCRYPT-ALGORITHM", "ENCRYPT-RC4")
            .header("Cookie", cookieHeader(a))
            .post("".toRequestBody("application/x-www-form-urlencoded".toMediaType()))
            .build()
        cloudHttp.newCall(req).execute().use { resp ->
            val body = resp.body?.string().orEmpty()
            if (resp.code != 200) throw CloudException("米家云端返回 HTTP ${resp.code}")
            val trimmed = body.trim()
            // 少数接口会返回明文 JSON
            if (trimmed.startsWith("{")) return runCatching { JSONObject(trimmed) }.getOrElse { throw CloudException("云端响应格式异常") }
            val decKey = signedNonce(a.ssecurity, fields["_nonce"] ?: nonce)
            val plain = runCatching { decryptRc4(decKey, trimmed) }.getOrElse { throw CloudException("响应解密失败") }
            val text = String(plain, Charsets.UTF_8).trim()
            return runCatching { JSONObject(text) }.getOrElse { throw CloudException("云端响应不是 JSON") }
        }
    }

    // ------------------------------------------------------------------ 业务

    private fun numberString(v: Any?): String? = when (v) {
        null -> null
        is String -> v.ifBlank { null }
        is Number -> v.toLong().toString()
        else -> v.toString().ifBlank { null }
    }

    fun homes(a: Account): List<Home> {
        val data = JSONObject().put("fg", true).put("fetch_share", true).put("fetch_share_dev", true).put("limit", 300).put("app_ver", 7)
        val j = call(a, "/v2/homeroom/gethome", data)
        val arr = j.optJSONObject("result")?.optJSONArray("homelist") ?: JSONArray()
        val out = ArrayList<Home>()
        for (i in 0 until arr.length()) {
            val h = arr.optJSONObject(i) ?: continue
            val id = numberString(h.opt("home_id") ?: h.opt("id")) ?: continue
            out.add(Home(id, h.optString("name", "家庭"), numberString(h.opt("uid") ?: h.opt("owner")) ?: ""))
        }
        return out
    }

    data class DeviceList(val homes: List<Home>, val devices: List<Device>, val skippedHomes: Int)

    fun devices(a: Account): DeviceList {
        val hs = homes(a)
        val all = ArrayList<Device>()
        var skipped = 0
        for (h in hs) {
            try {
                val data = JSONObject().put("home_owner", h.owner).put("home_id", h.id).put("limit", 200)
                    .put("get_split_device", true).put("support_smart_home", true)
                val j = call(a, "/v2/home/home_device_list", data)
                val arr = j.optJSONObject("result")?.optJSONArray("device_info") ?: JSONArray()
                for (i in 0 until arr.length()) {
                    val d = arr.optJSONObject(i) ?: continue
                    val did = d.optString("did")
                    if (did.isEmpty()) continue
                    all.add(Device(
                        did = did,
                        name = d.optString("name").ifBlank { "未命名设备" },
                        model = d.optString("model"),
                        homeId = h.id, homeName = h.name,
                        owner = numberString(d.opt("uid") ?: d.opt("owner")) ?: h.owner,
                        isOnline = d.optBoolean("isOnline", false) || d.optInt("isOnline", 0) == 1,
                        localip = d.optString("localip"),
                        mac = d.optString("mac"),
                        token = d.optString("token"),
                        category = d.optString("category"),
                        parentId = numberString(d.opt("parent_id")) ?: "",
                        roomName = d.optString("roomName")
                    ))
                }
            } catch (e: Exception) {
                skipped++
            }
        }
        return DeviceList(hs, all, skipped)
    }

    data class PropResult(val code: Int, val value: Any?, val message: String)

    private fun codeText(code: Int): String = when (code) {
        0 -> "成功"
        -40001 -> "设备离线或不可达"
        -40002 -> "属性不存在"
        -40003 -> "该属性不支持此操作"
        -70401000 -> "参数无效"
        -70401001 -> "设备不支持"
        -70402001 -> "设备离线"
        -70402003 -> "设备忙"
        -70402004 -> "设备异常"
        -70404003 -> "没有权限"
        -70404201 -> "设备超时"
        else -> "错误码 $code"
    }

    fun getProps(a: Account, did: String, siid: Int, piid: Int): PropResult {
        val item = JSONObject().put("did", did).put("siid", siid).put("piid", piid)
        val data = JSONObject().put("datas", JSONArray().put(item)).put("params", JSONArray())
        val j = call(a, "/miotspec/prop/get", data)
        val r = j.optJSONArray("result")?.optJSONObject(0)
        val code = r?.optInt("code", -1) ?: -1
        val msg = if (code == 0) "成功" else codeText(code)
        return PropResult(code, r?.opt("value"), msg)
    }

    fun setProp(a: Account, did: String, siid: Int, piid: Int, value: Any): PropResult {
        val item = JSONObject().put("did", did).put("siid", siid).put("piid", piid).put("value", value)
        val data = JSONObject().put("datas", JSONArray().put(item))
        val j = call(a, "/miotspec/prop/set", data)
        val r = j.optJSONArray("result")?.optJSONObject(0)
        val code = r?.optInt("code", -1) ?: -1
        val msg = if (code == 0) "成功" else codeText(code)
        return PropResult(code, r?.opt("value") ?: value, msg)
    }

    fun action(a: Account, did: String, siid: Int, aiid: Int, input: List<Any>): PropResult {
        val data = JSONObject().put("did", did).put("siid", siid).put("aiid", aiid).put("in", JSONArray(input))
        val j = call(a, "/miotspec/action", data)
        val result = j.optJSONObject("result")
        val code = result?.optInt("code", 0) ?: 0
        val msg = if (code == 0) "成功" else codeText(code)
        return PropResult(code, result?.opt("out"), msg)
    }

    fun describeValue(v: Any?): String = when (v) {
        null -> "（空）"
        is JSONArray -> (0 until v.length()).joinToString(", ") { describeValue(v.opt(it)) }
        is JSONObject -> v.toString()
        is Boolean -> if (v) "true" else "false"
        is Number -> {
            val d = v.toDouble()
            if (d == Math.floor(d) && !d.isInfinite() && d >= Long.MIN_VALUE && d <= Long.MAX_VALUE) v.toLong().toString() else v.toString()
        }
        else -> v.toString()
    }

    // ------------------------------------------------------------------ 扫码登录

    data class LoginTicket(val qrImageUrl: String, val loginUrl: String, val lpUrl: String, val timeoutSeconds: Int)

    private val noRedirect: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(8, java.util.concurrent.TimeUnit.SECONDS)
            .readTimeout(20, java.util.concurrent.TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .build()
    }

    private val pollHttp: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(8, java.util.concurrent.TimeUnit.SECONDS)
            .readTimeout(40, java.util.concurrent.TimeUnit.SECONDS)
            .callTimeout(45, java.util.concurrent.TimeUnit.SECONDS)
            .build()
    }

    private fun stripPrefix(s: String): String = s.replace("&&&START&&&", "").trim().removePrefix("\uFEFF")

    /** 第 1 步：取登录二维码与长轮询地址。阻塞。*/
    fun fetchLoginTicket(): LoginTicket {
        val millis = System.currentTimeMillis()
        val qs = listOf(
            "_qrsize" to "480",
            "qs" to "?sid=xiaomiio&_json=true",
            "callback" to "https://sts.api.io.mi.com/sts",
            "_hasLogo" to "false",
            "sid" to "xiaomiio",
            "serviceParam" to "",
            "_locale" to "en_GB",
            "_dc" to millis.toString()
        ).joinToString("&") { "${formEncoded(it.first)}=${formEncoded(it.second)}" }
        val req = Request.Builder()
            .url("https://account.xiaomi.com/longPolling/loginUrl?$qs")
            .header("User-Agent", "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36")
            .get().build()
        cloudHttp.newCall(req).execute().use { resp ->
            val text = resp.body?.string().orEmpty()
            if (resp.code != 200) throw CloudException("获取登录二维码失败（HTTP ${resp.code}）")
            val j = runCatching { JSONObject(stripPrefix(text)) }.getOrElse { throw CloudException("登录接口返回格式异常") }
            val qr = j.optString("qr")
            val login = j.optString("loginUrl")
            val lp = j.optString("lp")
            if (qr.isEmpty() || login.isEmpty() || lp.isEmpty()) throw CloudException("登录接口没有返回二维码")
            return LoginTicket(qr, login, lp, j.optInt("timeout", 300).coerceAtLeast(60))
        }
    }

    data class ScanGrant(val location: String, val userId: String, val ssecurity: String)

    /** 取消：协程 Job.cancel() 会中断阻塞的长轮询线程。*/
    private fun OkHttpClient.cancellable(): OkHttpClient = newBuilder()
        .eventListener(object : okhttp3.EventListener() {
            override fun callStart(call: okhttp3.Call) {
                if (Thread.currentThread().isInterrupted) runCatching { call.cancel() }
            }
            override fun requestHeadersStart(call: okhttp3.Call) {
                if (Thread.currentThread().isInterrupted) runCatching { call.cancel() }
            }
        })
        .build()

    /** 长轮询一次。返回 null 表示还没扫/还没确认或网络抖动；抛异常表示被取消。阻塞，在 IO 线程调用。*/
    fun pollOnce(ticket: LoginTicket): ScanGrant? {
        if (Thread.currentThread().isInterrupted) throw java.io.InterruptedIOException("已取消")
        val req = Request.Builder().url(ticket.lpUrl).header("User-Agent", uaAgent()).get().build()
        pollHttp.cancellable().newCall(req).execute().use { resp ->
            val text = resp.body?.string().orEmpty()
            if (resp.code != 200) return null
            val j = runCatching { JSONObject(stripPrefix(text)) }.getOrNull() ?: return null
            val loc = j.optString("location")
            val uid = numberString(j.opt("userId")) ?: ""
            val sec = j.optString("ssecurity")
            if (loc.isNotEmpty() && uid.isNotEmpty() && sec.isNotEmpty()) return ScanGrant(loc, uid, sec)
        }
        return null
    }

    /** 第 3 步：访问 location，从 Set-Cookie 里取 serviceToken。阻塞。*/
    fun exchange(location: String, userId: String, ssecurity: String, name: String = "小米账号"): Account {
        val req = Request.Builder().url(location)
            .header("User-Agent", "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36")
            .header("content-type", "application/x-www-form-urlencoded")
            .get().build()
        var token = ""
        cloudHttp.newCall(req).execute().use { resp ->
            if (resp.code != 200) throw CloudException("获取登录凭据失败（HTTP ${resp.code}）")
            val cookies = resp.headers("Set-Cookie")
            for (c in cookies) {
                if (!c.startsWith("serviceToken=")) continue
                val v = c.substringAfter("serviceToken=").substringBefore(";").trim()
                if (v.isNotEmpty()) { token = v; break }
            }
        }
        if (token.isEmpty()) throw CloudException("登录凭据里没有 serviceToken")
        return Account(userId = userId, serviceToken = token, ssecurity = ssecurity, name = name, country = "cn")
    }

    // ------------------------------------------------------------------ 偏好与缓存（UI 用）

    private const val PREF_UI = "aevis_connector"

    /** 用户在连接器中心是否允许 AI 通过云端控制米家设备（默认开）。*/
    fun aiControlEnabled(ctx: Context): Boolean =
        ctx.applicationContext.getSharedPreferences(PREF_UI, Context.MODE_PRIVATE).getBoolean("mihomeAi", true)

    fun setAiControlEnabled(ctx: Context, on: Boolean) {
        ctx.applicationContext.getSharedPreferences(PREF_UI, Context.MODE_PRIVATE).edit().putBoolean("mihomeAi", on).apply()
    }

    // ------------------------------------------------------------------ AI 工具辅助（给 PhoneTools 用）

    fun findDevice(devices: List<Device>, raw: String): Device? {
        val q = raw.trim()
        if (q.isEmpty()) return null
        val lower = q.lowercase(Locale.US)
        return devices.firstOrNull { it.name.lowercase(Locale.US) == lower || it.did == q }
            ?: devices.firstOrNull { it.name.lowercase(Locale.US).contains(lower) || it.model.lowercase(Locale.US).contains(lower) }
    }

    // ------------------------------------------------------------------ AI 工具入口（同步阻塞，返回给模型看的中文文本）

    private fun accountOrHint(ctx: Context): Pair<Account, String?> {
        val a = load(ctx)
        return if (a == null) Pair(Account("", "", ""), "失败：还没有登录米家账号。请让用户到 设置 → 连接器中心 → 米家账号（云端） 扫码登录后再试。") else Pair(a, null)
    }

    fun toolDevices(ctx: Context): String {
        val (a, hint) = accountOrHint(ctx)
        if (hint != null) return hint
        return try {
            val dl = devices(a)
            if (dl.devices.isEmpty()) return if (dl.skippedHomes > 0) "米家云端返回了 ${dl.homes.size} 个家庭，但设备列表都没取到（可能登录态失效或网络问题）。" else "米家账号下没有找到设备（共 ${dl.homes.size} 个家庭）。"
            val sb = StringBuilder("米家云端设备共 ${dl.devices.size} 台（${dl.homes.size} 个家庭）：\n")
            for (d in dl.devices) {
                sb.append("- ").append(d.name).append(if (d.isOnline) "（在线）" else "（离线）")
                sb.append(" 型号 ").append(d.model.ifBlank { "未知" })
                if (d.homeName.isNotBlank()) sb.append(" 家庭 ").append(d.homeName)
                if (d.isOnline && d.localip.isNotBlank()) sb.append(" IP ").append(d.localip)
                sb.append(" did=").append(d.did).append('\n')
            }
            if (dl.skippedHomes > 0) sb.append("（有 ${dl.skippedHomes} 个家庭的设备列表没取到）\n")
            sb.append("提示：型号不同属性编号不同，读/写属性需要 siid/piid（如小爱音箱音量 siid=2 piid=1）。不确定就先说明需要型号对应的属性编号。").toString()
        } catch (e: Exception) {
            "失败：读取米家设备失败（${e.message ?: "网络错误"}）。可能登录已过期，请让用户重新扫码登录。"
        }
    }

    fun toolGet(ctx: Context, device: String, siid: Int, piid: Int): String {
        val (a, hint) = accountOrHint(ctx)
        if (hint != null) return hint
        return try {
            val dl = devices(a)
            val d = findDevice(dl.devices, device)
                ?: return "失败：米家账号下没找到设备「$device」。可用设备：" + dl.devices.joinToString("、") { it.name }
            if (!d.isOnline) return "设备「${d.name}」当前离线，读不到属性。"
            val r = getProps(a, d.did, siid, piid)
            if (r.code == 0) "${d.name} 属性 ($siid,$piid) = ${describeValue(r.value)}" else "读取 ${d.name} 属性 ($siid,$piid) 失败：${r.message}"
        } catch (e: Exception) {
            "失败：读取米家属性失败（${e.message ?: "网络错误"}）。"
        }
    }

    fun toolSet(ctx: Context, device: String, siid: Int, piid: Int, rawValue: Any?): String {
        val (a, hint) = accountOrHint(ctx)
        if (hint != null) return hint
        return try {
            val dl = devices(a)
            val d = findDevice(dl.devices, device)
                ?: return "失败：米家账号下没找到设备「$device」。可用设备：" + dl.devices.joinToString("、") { it.name }
            val v = parseValue(rawValue)
            if (v == null) return "失败：写入值不能为空"
            if (!d.isOnline) return "设备「${d.name}」当前离线，无法写入属性。"
            val r = setProp(a, d.did, siid, piid, v)
            if (r.code == 0) "已把 ${d.name} 的属性 ($siid,$piid) 设为 ${describeValue(v)}。" else "写入 ${d.name} 属性 ($siid,$piid) 失败：${r.message}"
        } catch (e: Exception) {
            "失败：写入米家属性失败（${e.message ?: "网络错误"}）。"
        }
    }

    fun toolAction(ctx: Context, device: String, siid: Int, aiid: Int, input: List<Any>): String {
        val (a, hint) = accountOrHint(ctx)
        if (hint != null) return hint
        return try {
            val dl = devices(a)
            val d = findDevice(dl.devices, device)
                ?: return "失败：米家账号下没找到设备「$device」。可用设备：" + dl.devices.joinToString("、") { it.name }
            if (!d.isOnline) return "设备「${d.name}」当前离线，无法执行动作。"
            val r = action(a, d.did, siid, aiid, input.map { parseValue(it) ?: it })
            if (r.code == 0) "已在 ${d.name} 上执行动作 ($siid,$aiid)，返回：${describeValue(r.value)}" else "执行 ${d.name} 动作 ($siid,$aiid) 失败：${r.message}"
        } catch (e: Exception) {
            "失败：执行米家动作失败（${e.message ?: "网络错误"}）。"
        }
    }

    private fun parseValue(v: Any?): Any? = when (v) {
        null -> null
        is Boolean, is Number -> v
        is JSONObject, is JSONArray -> v
        else -> {
            val s = v.toString().trim()
            when {
                s.isEmpty() -> null
                s.equals("true", true) -> true
                s.equals("false", true) -> false
                s.toLongOrNull() != null -> s.toLong()
                s.toDoubleOrNull() != null -> s.toDouble()
                else -> s
            }
        }
    }
}
