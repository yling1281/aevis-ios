package com.aevis.android.core

import android.util.Base64
import org.json.JSONObject
import java.math.BigInteger
import java.net.HttpURLConnection
import java.net.URL
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 网易云 weapi 加密 + 扫码登录（2026-11-14）。
 *
 * 移植自 iOS 的 `NeteaseCrypto.swift` / `NeteaseQRLogin.swift`。
 * 算法没得选，网易云只认这一套：
 *
 *   1. 随机 16 位 base62 串当 secretKey
 *   2. AES-128-CBC(明文, presetKey)                  → base64
 *   3. AES-128-CBC(第 2 步的 base64, secretKey)      → params
 *   4. encSecKey = (倒序 secretKey 的十六进制) ^ 65537 mod N，左补 0 到 256 位
 *
 * Swift 那边自己写了套大数（Big），Kotlin 直接用 `java.math.BigInteger`。
 */
object NeteaseAuth {

    private const val PRESET = "0CoJUm6Qyw8W8jud"
    private const val IV = "0102030405060708"
    private const val B62 = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    private const val UA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/120.0 Safari/537.36"

    private val MODULUS = BigInteger(
        "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725" +
            "152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ec" +
            "bda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d8" +
            "13cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7", 16
    )
    private val EXP = BigInteger.valueOf(65537)

    // ---------------- 加密 ----------------

    private fun randomKey(): String {
        val r = SecureRandom()
        val sb = StringBuilder(16)
        repeat(16) { sb.append(B62[r.nextInt(B62.length)]) }
        return sb.toString()
    }

    private fun aes(text: String, key: String): String {
        val c = Cipher.getInstance("AES/CBC/PKCS5Padding")
        c.init(
            Cipher.ENCRYPT_MODE,
            SecretKeySpec(key.toByteArray(Charsets.UTF_8), "AES"),
            IvParameterSpec(IV.toByteArray(Charsets.UTF_8))
        )
        return Base64.encodeToString(c.doFinal(text.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP)
    }

    private fun encSecKey(secret: String): String {
        val hex = secret.reversed().toByteArray(Charsets.UTF_8)
            .joinToString("") { "%02x".format(it) }
        val enc = BigInteger(hex, 16).modPow(EXP, MODULUS)
        return enc.toString(16).padStart(256, '0')
    }

    fun weapi(json: String): Pair<String, String> {
        val secret = randomKey()
        val first = aes(json, PRESET)
        val second = aes(first, secret)
        return second to encSecKey(secret)
    }

    // ---------------- 请求 ----------------

    private data class Resp(val code: Int, val text: String, val cookie: String)

    private fun post(path: String, params: JSONObject, cookie: String = ""): Resp {
        val (p, k) = weapi(params.toString())
        val body = "params=" + java.net.URLEncoder.encode(p, "UTF-8") +
            "&encSecKey=" + java.net.URLEncoder.encode(k, "UTF-8")
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL("https://music.163.com" + path).openConnection() as HttpURLConnection)
                .apply {
                    requestMethod = "POST"
                    connectTimeout = 10000
                    readTimeout = 15000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
                    setRequestProperty("User-Agent", UA)
                    setRequestProperty("Referer", "https://music.163.com/")
                    if (cookie.isNotEmpty()) setRequestProperty("Cookie", cookie)
                }
            conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val text = (if (code in 200..299) conn.inputStream else conn.errorStream)
                ?.bufferedReader()?.use { it.readText() } ?: ""
            val ck = conn.headerFields
                .filterKeys { it != null && it.equals("Set-Cookie", true) }
                .values.flatten()
                .mapNotNull { it.substringBefore(";").takeIf { s -> s.contains("=") } }
                .joinToString("; ")
            Resp(code, text, ck)
        } catch (e: Exception) {
            Resp(-1, e.message ?: "网络异常", "")
        } finally {
            conn?.disconnect()
        }
    }

    /** 带本机登录 cookie 直连调 weapi（客户端直连网易云）。 */
    fun weapiJson(ctx: android.content.Context, path: String, json: JSONObject): JSONObject? {
        val ck = cookie(ctx)
        // 有些 weapi 接口要 csrf_token 与 cookie 里的 __csrf 一致，否则拿不到数据
        if (!json.has("csrf_token")) {
            val m = Regex("__csrf=([^;]+)").find(ck)
            if (m != null) json.put("csrf_token", m.groupValues[1])
        }
        val r = post(path, json, ck)
        if (r.code !in 200..299) return null
        return runCatching { JSONObject(r.text) }.getOrNull()
    }

    // ---------------- Cookie 存取 ----------------

    private const val PREF = "aevis_netease"
    private const val KEY_COOKIE = "cookie"
    private const val KEY_UID = "uid"
    private const val KEY_NAME = "name"

    /**
     * 2026-12-13：网易云登录态按**登录账号**分（键 = `<base>#<账号短标识>`）。
     *
     * 用户原话：「网易云登录态那些都没有隔离」—— 以前这三个键是设备级的，
     * B 登录 Aevis 后打开音乐页，显示的还是 A 的网易云昵称、听的还是 A 的号。
     *
     * 同一台设备上不同 Aevis 账号可以各绑一个网易云号；未登录（anon）时只能看到 anon 那份。
     */
    private fun k(ctx: android.content.Context, base: String): String =
        AccountScope.pkey(ctx, base)

    private fun sp(ctx: android.content.Context) =
        ctx.getSharedPreferences(PREF, android.content.Context.MODE_PRIVATE)

    fun cookie(ctx: android.content.Context): String =
        sp(ctx).getString(k(ctx, KEY_COOKIE), "").orEmpty()

    fun loggedIn(ctx: android.content.Context): Boolean = cookie(ctx).contains("MUSIC_U=")

    fun saveLogin(ctx: android.content.Context, cookie: String, uid: String, name: String) {
        sp(ctx).edit()
            .putString(k(ctx, KEY_COOKIE), cookie)
            .putString(k(ctx, KEY_UID), uid)
            .putString(k(ctx, KEY_NAME), name)
            .apply()
    }

    fun uid(ctx: android.content.Context): String =
        sp(ctx).getString(k(ctx, KEY_UID), "").orEmpty()

    fun nickName(ctx: android.content.Context): String =
        sp(ctx).getString(k(ctx, KEY_NAME), "").orEmpty()

    /** 只清**本账号**那份（别的账号绑的网易云号不能跟着掉）。*/
    fun logout(ctx: android.content.Context) {
        sp(ctx).edit()
            .remove(k(ctx, KEY_COOKIE))
            .remove(k(ctx, KEY_UID))
            .remove(k(ctx, KEY_NAME))
            .apply()
        AccountScope.purgeWebCookies()
    }

    /** 登录后查一次自己的 uid / 昵称，用来显示「已登录：xxx」。*/
    fun fetchAccount(ctx: android.content.Context): Pair<String, String>? {
        val ck = cookie(ctx)
        if (ck.isEmpty()) return null
        val r = post("/weapi/w/nuser/account/get", JSONObject().put("csrf_token", ""), ck)
        if (r.code !in 200..299) return null
        val o = runCatching { JSONObject(r.text) }.getOrNull() ?: return null
        val prof = o.optJSONObject("profile") ?: return null
        return prof.optString("userId") to prof.optString("nickname")
    }

    // ---------------- eapi（客户端直连，扫码用） ----------------

    private fun md5Hex(v: String): String {
        val d = java.security.MessageDigest.getInstance("MD5").digest(v.toByteArray(Charsets.UTF_8))
        return d.joinToString("") { "%02x".format(it) }
    }

    private fun eapi(path: String, params: JSONObject, cookie: String = ""): Resp {
        val now = System.currentTimeMillis()
        val header = JSONObject()
            .put("os", "android").put("appver", "8.20.20").put("osver", "14")
            .put("deviceId", "aevis-android").put("versioncode", "8200")
            .put("buildver", (now / 1000).toString()).put("resolution", "1080x2400")
            .put("requestId", "${now}_${(now % 1000).toString().padStart(4, '0')}")
            .put("channel", "xiaomi")
        params.put("header", header.toString())
        val text = params.toString()
        val digest = md5Hex("nobody" + path + "use" + text + "md5forencrypt")
        val payload = "$path-36cd479b6b5-$text-36cd479b6b5-$digest"
        val cipher = javax.crypto.Cipher.getInstance("AES/ECB/PKCS5Padding")
        cipher.init(javax.crypto.Cipher.ENCRYPT_MODE,
            javax.crypto.spec.SecretKeySpec("e82ckenh8dichen8".toByteArray(Charsets.US_ASCII), "AES"))
        val enc = cipher.doFinal(payload.toByteArray(Charsets.UTF_8)).joinToString("") { "%02X".format(it) }
        val body = "params=" + java.net.URLEncoder.encode(enc, "UTF-8")
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL("https://interface3.music.163.com/e" + path.removePrefix("/")).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 10000
                readTimeout = 15000
                doOutput = true
                setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
                setRequestProperty("User-Agent", "NeteaseMusic/8.20.20.240716 (Linux; Android 14)")
                setRequestProperty("Referer", "https://music.163.com/")
                setRequestProperty("Cookie", "os=android; appver=8.20.20; deviceId=aevis-android; channel=xiaomi" +
                    (if (cookie.isNotEmpty()) "; $cookie" else ""))
            }
            conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val txt = (if (code in 200..299) conn.inputStream else conn.errorStream)
                ?.bufferedReader()?.use { it.readText() } ?: ""
            val ck = conn.headerFields
                .filterKeys { it != null && it.equals("Set-Cookie", true) }
                .values.flatten()
                .mapNotNull { it.substringBefore(";").takeIf { s -> s.contains("=") } }
                .joinToString("; ")
            Resp(code, txt, ck)
        } catch (e: Exception) {
            Resp(-1, e.message ?: "网络异常", "")
        } finally {
            conn?.disconnect()
        }
    }

    /** 网易云头像地址（https）。 */
    fun fetchAvatar(ctx: android.content.Context): String {
        val ck = cookie(ctx)
        if (ck.isEmpty()) return ""
        val r = post("/weapi/w/nuser/account/get", JSONObject().put("csrf_token", ""), ck)
        if (r.code !in 200..299) return ""
        val o = runCatching { JSONObject(r.text) }.getOrNull() ?: return ""
        val prof = o.optJSONObject("profile") ?: return ""
        val u = prof.optString("avatarUrl")
        return if (u.startsWith("http://")) "https://" + u.removePrefix("http://") else u
    }

    // ---------------- 扫码登录 ----------------

    data class Qr(val key: String, val url: String)

    /** 要一个二维码。`url` 是要画成二维码的内容。*/
    fun qrKey(): Qr? {
        val r = eapi("/api/login/qrcode/unikey", JSONObject().put("type", "1"))
        if (r.code !in 200..299) return null
        val key = runCatching { JSONObject(r.text).optString("unikey") }.getOrNull()
        if (key.isNullOrEmpty()) return null
        return Qr(key, "https://music.163.com/login?codekey=" + key)
    }

    /**
     * 轮询。返回 (状态, cookie)。
     * 状态：wait（等扫）/ scanned（已扫待确认）/ ok（**cookie 非空就是成功**）/ expired / err
     */
    fun qrPoll(key: String): Pair<String, String> {
        val r = eapi("/api/login/qrcode/client/login",
                     JSONObject().put("key", key).put("type", "1"))
        if (r.code !in 200..299) return "err" to ""
        val obj = runCatching { JSONObject(r.text) }.getOrNull() ?: return "err" to ""
        val st = when (obj.optInt("code")) {
            800 -> "expired"
            801 -> "wait"
            802 -> "scanned"
            803 -> "ok"
            else -> "err"
        }
        // 803 那次响应里带 Set-Cookie（MUSIC_U），一定要顺手捞下来
        return st to r.cookie
    }
}
