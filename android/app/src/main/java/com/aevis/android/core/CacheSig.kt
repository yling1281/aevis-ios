package com.aevis.android.core

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * 缓存签名 / 防篡改（2026-11-29，与 iOS `CacheSigner` 同口径）。
 *
 * ## 为什么要有这个
 * 空壳化之后，「服务端说了算」的东西（功能开关 / 线路 / 模型 / 广场）都会落到本地缓存里
 * 当骨架用。如果缓存能被随便改，改文件就能把「会员」「付费模型」这些开关打开 ——
 * 所以落盘的每一份缓存都自带 HMAC-SHA256 签名，**读的时候验，验不过就当没有**。
 *
 * ## 封装格式（和后端一致）
 * ```json
 * { "payload": "<业务 JSON 字符串>", "sig_at": 1764374400, "ttl": 600, "sig": "<hex>" }
 * ```
 * `sig = HMAC-SHA256(key, json.dumps(对象去掉 sig, sort_keys=True, separators=(",",":"),
 * ensure_ascii=False))`，小写十六进制。
 *
 * 因此「canonical JSON」必须和 Python 逐字节一致，见 [canonical]。
 *
 * ## 有效期
 * 读的时候校验 `now <= sig_at + ttl`；`ttl <= 0` 表示长期有效（比如更新日志）。
 * 过期 / 签名不符 / JSON 坏了 → 一律删掉并返回 null（**宁可空，不可脏**）。
 *
 * ## ⚠️ 这不是「防逆向」
 * 密钥在包里，能逆的人照样能签。它挡的是「改缓存文件开会员」这种最廉价的破解，
 * 真正的权限校验永远在服务端。密钥要与后端 `_sig_ref` **保持同一个值**。
 */
object CacheSig {

    /**
     * 密钥（XOR 0x5A + Base64 混淆，和线路常量同一套手法，只为不让人 `strings` 一眼看到）。
     * 明文：`aevis-shell-sig-v1-7Qm2Xk9Ld4Rz`
     * **后端 `_sig_ref` 必须与 [KEY_PLAIN] 完全一致**，否则所有缓存都会被判成篡改。
     */
    private const val KEY_OBFUSCATED = "Oz8sMyl3KTI/NjZ3KTM9dyxrd20LN2gCMWMWPm4IIA=="

    /** 明文密钥（只给联调 / 文档看，不参与计算）。*/
    const val KEY_PLAIN = "aevis-shell-sig-v1-7Qm2Xk9Ld4Rz"

    private val key: ByteArray by lazy {
        runCatching {
            android.util.Base64.decode(KEY_OBFUSCATED, android.util.Base64.DEFAULT)
                .map { (it.toInt() xor 0x5A).toByte() }
                .toByteArray()
        }.getOrElse { KEY_PLAIN.toByteArray(Charsets.UTF_8) }
    }

    // ---------------- 签名 ----------------

    /** HMAC-SHA256 → 小写 hex。*/
    fun hmacHex(text: String): String = runCatching {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        mac.doFinal(text.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }.getOrDefault("")

    /**
     * 校验一个「带 sig 字段」的 JSON 对象。
     *
     * 只在 `sig` 存在时才有意义 —— 调用方要先判断有没有 `sig`（老后端可能还没下发）。
     */
    fun verify(obj: JSONObject): Boolean {
        val sig = obj.optString("sig").trim()
        if (sig.isEmpty()) return false
        return hmacHex(canonical(withoutSig(obj))) == sig.lowercase()
    }

    /**
     * 时间窗校验（秒级）。
     * `sig_at` 缺失或 `ttl <= 0` → 视为长期有效；否则要求 `now <= sig_at + ttl`。
     */
    fun fresh(obj: JSONObject, nowSec: Long = System.currentTimeMillis() / 1000L): Boolean {
        val at = obj.optLong("sig_at", 0L)
        val ttl = obj.optLong("ttl", 0L)
        if (at <= 0L || ttl <= 0L) return true
        return nowSec <= at + ttl
    }

    /** 去掉 `sig` 字段的浅拷贝。*/
    private fun withoutSig(obj: JSONObject): JSONObject {
        val out = JSONObject()
        val it = obj.keys()
        while (it.hasNext()) {
            val k = it.next()
            if (k == "sig") continue
            out.put(k, obj.opt(k))
        }
        return out
    }

    // ---------------- canonical JSON（对齐 Python json.dumps）----------------

    /**
     * 生成**键排序、无空格、不转义非 ASCII**的规范 JSON。
     *
     * 对应 Python：`json.dumps(v, sort_keys=True, separators=(",", ":"), ensure_ascii=False)`。
     * 数值一律按「整数就是整数、浮点去掉多余 0」处理 —— 业务里金额单位是分（整型），
     * 不会有浮点误差问题。
     */
    fun canonical(v: Any?): String = when (v) {
        null, JSONObject.NULL -> "null"
        is String -> quote(v)
        is Boolean -> if (v) "true" else "false"
        is Int, is Long, is Short, is Byte -> v.toString()
        is Double -> number(v)
        is Float -> number(v.toDouble())
        is java.math.BigDecimal -> v.stripTrailingZeros().toPlainString()
        is JSONObject -> {
            val keys = ArrayList<String>()
            val it = v.keys()
            while (it.hasNext()) keys.add(it.next())
            keys.sort()
            keys.joinToString(",", "{", "}") { k -> quote(k) + ":" + canonical(v.opt(k)) }
        }
        is JSONArray -> {
            val sb = StringBuilder("[")
            for (i in 0 until v.length()) {
                if (i > 0) sb.append(',')
                sb.append(canonical(v.opt(i)))
            }
            sb.append(']').toString()
        }
        else -> quote(v.toString())
    }

    private fun number(d: Double): String {
        if (d.isNaN() || d.isInfinite()) return "0"
        if (d == Math.floor(d) && Math.abs(d) < 1e15) return d.toLong().toString()
        return java.math.BigDecimal.valueOf(d).stripTrailingZeros().toPlainString()
    }

    /** 字符串转义，规则对齐 Python 的 `json` 模块 + `ensure_ascii=False`。*/
    private fun quote(s: String): String {
        val sb = StringBuilder(s.length + 2)
        sb.append('"')
        for (ch in s) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                else ->
                    if (ch < ' ') sb.append("\\u%04x".format(ch.code))
                    else sb.append(ch)
            }
        }
        sb.append('"')
        return sb.toString()
    }

    // ---------------- 落盘（走 SecureCache：AES 加密 + 本节签名）----------------

    /**
     * 写一份带签名的缓存。
     *
     * @param key 缓存槽名（同一个 key 覆盖写）
     * @param payloadJson 业务 JSON 字符串
     * @param ttlSecs 有效期（秒）；`<= 0` = 长期
     */
    fun put(ctx: Context, key: String, payloadJson: String, ttlSecs: Long) {
        runCatching {
            val o = JSONObject()
                .put("payload", payloadJson)
                .put("sig_at", System.currentTimeMillis() / 1000L)
                .put("ttl", ttlSecs)
            o.put("sig", hmacHex(canonical(o)))
            SecureCache.putText(ctx, key, o.toString())
        }
    }

    /**
     * 读一份带签名的缓存。签名不符 / 过期 / 损坏 → **删掉并返回 null**。
     * 调用方拿到的永远是「服务端给过、且没被改过」的内容。
     */
    fun get(ctx: Context, key: String): String? {
        val raw = SecureCache.getText(ctx, key) ?: return null
        val ok = runCatching {
            val o = JSONObject(raw)
            verify(o) && fresh(o)
        }.getOrDefault(false)
        if (!ok) {
            drop(ctx, key)
            return null
        }
        return runCatching { JSONObject(raw).optString("payload").ifBlank { null } }.getOrNull()
    }

    fun drop(ctx: Context, key: String) {
        SecureCache.putText(ctx, key, "")
    }
}
