package com.aevis.android.core

import android.content.Context
import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import com.aevis.android.data.Api
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.max
import kotlin.random.Random

/**
 * QQ 音乐公开网页接口（用户自登，登录态只存本机），对齐 iOS `QQMusicProvider`。
 *
 * 能力：搜索 / 榜单与推荐歌单 / 歌单曲目 / 我的歌单 / 歌词 / 播放地址 / 官方扫码与 Cookie 登录。
 * 只走 c.y.qq.com / u.y.qq.com / y.gtimg.cn / ssl.ptlogin2.qq.com 等公开入口，
 * 不模拟客户端私有签名协议、不绕过版权或绿钻限制；拿不到地址就如实报错。
 */
object QqMusicAuth {

    private const val UA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/120.0 Safari/537.36"
    private const val REFERER = "https://c.y.qq.com/"
    private const val ALT_REFERER = "https://y.qq.com/"
    private const val PLAYER_REFERER = "https://y.qq.com/portal/player.html"

    private data class Resp(
        val code: Int, val text: String,
        val cookies: Map<String, String>, val location: String,
        val bytes: ByteArray
    )

    data class Qr(val token: String, val bitmap: android.graphics.Bitmap?)
    data class Profile(val uid: String, val nickname: String, val avatar: String)
    data class MinePlaylist(val id: String, val name: String, val cover: String, val count: Int)
    data class PollResult(val state: String, val message: String)

    // ---------------- 本机登录态（按 Aevis 账号隔离） ----------------

    private const val PREF = "aevis_qq_music"
    private const val K_COOKIE = "cookie"
    private const val K_UID = "uid"
    private const val K_NAME = "name"
    private const val K_AVATAR = "avatar"

    var version by mutableIntStateOf(0)
        private set

    private fun key(ctx: Context, base: String): String = AccountScope.pkey(ctx, base)
    private fun sp(ctx: Context) = ctx.getSharedPreferences(PREF, Context.MODE_PRIVATE)

    fun cookie(ctx: Context): String = sp(ctx).getString(key(ctx, K_COOKIE), "").orEmpty()
    fun uid(ctx: Context): String = sp(ctx).getString(key(ctx, K_UID), "").orEmpty()
    fun nickName(ctx: Context): String = sp(ctx).getString(key(ctx, K_NAME), "").orEmpty()
    fun avatar(ctx: Context): String = sp(ctx).getString(key(ctx, K_AVATAR), "").orEmpty()

    fun loggedIn(ctx: Context): Boolean {
        val f = fields(ctx)
        val id = f["uin"].orEmpty().filter { it.isDigit() }
        val k = f["qqmusic_key"].orEmpty()
        return id.isNotEmpty() && k.isNotEmpty()
    }

    fun saveLogin(ctx: Context, cookie: String, uid: String, name: String, avatar: String = "") {
        sp(ctx).edit()
            .putString(key(ctx, K_COOKIE), cookie)
            .putString(key(ctx, K_UID), uid)
            .putString(key(ctx, K_NAME), name)
            .putString(key(ctx, K_AVATAR), avatar)
            .commit()
        version++
    }

    fun logout(ctx: Context) {
        sp(ctx).edit()
            .remove(key(ctx, K_COOKIE))
            .remove(key(ctx, K_UID))
            .remove(key(ctx, K_NAME))
            .remove(key(ctx, K_AVATAR))
            .commit()
        version++
    }

    // ---------------- Cookie / 公共参数 ----------------

    fun parseCookie(raw: String): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        raw.split(";").forEach { part ->
            val eq = part.indexOf('=')
            if (eq > 0) {
                val k = part.substring(0, eq).trim()
                val v = part.substring(eq + 1).trim()
                if (k.isNotEmpty()) out[k] = v
            }
        }
        return out
    }

    private fun fields(ctx: Context): Map<String, String> {
        val raw = cookie(ctx)
        if (raw.isEmpty()) return emptyMap()
        val f = parseCookie(raw).toMutableMap()
        // 兼容只给 qm_keyst 的旧 Cookie
        if (f["qqmusic_key"].isNullOrEmpty()) f["qqmusic_key"] = f["qm_keyst"].orEmpty()
        val rawUin = f["uin"] ?: f["p_uin"] ?: ""
        val digits = rawUin.filter { it.isDigit() }
        if (digits.isNotEmpty()) f["uin"] = digits
        return f
    }

    private fun cookieHeader(ctx: Context): String {
        val f = fields(ctx)
        return listOf("uin", "qqmusic_key", "p_skey", "skey")
            .mapNotNull { k -> f[k]?.takeIf { it.isNotEmpty() }?.let { "$k=$it" } }
            .joinToString("; ")
    }

    /** 播放地址上游还会校验 qm_keyst / psrf_*，所以整串转发并补全规范化键。 */
    private fun playbackCookie(ctx: Context): String {
        val raw = cookie(ctx)
        if (raw.isEmpty()) return ""
        val merged = parseCookie(raw).toMutableMap()
        val f = fields(ctx)
        for (k in listOf("uin", "qqmusic_key", "p_skey", "skey")) {
            val v = f[k].orEmpty()
            if (v.isNotEmpty()) merged[k] = v
        }
        return merged.entries.sortedBy { it.key }.joinToString("; ") { "${it.key}=${it.value}" }
    }

    private fun uin(ctx: Context): String = fields(ctx)["uin"].orEmpty().ifEmpty { "0" }
    private fun authst(ctx: Context): String = fields(ctx)["qqmusic_key"].orEmpty()

    /** g_tk 用初值 5381；ptqrtoken 用初值 0（两者不可混用）。 */
    fun hash33(text: String, init: Int = 5381): Long {
        var h = init.toLong()
        for (ch in text) h = (((h shl 5) + h) + ch.code) and 0x7fffffffL
        return h
    }

    private fun gtK(ctx: Context): String {
        val pskey = fields(ctx)["p_skey"].orEmpty()
        return if (pskey.isEmpty()) "1124214810" else hash33(pskey).toString()
    }

    private fun commonParams(ctx: Context): Map<String, String> = mapOf(
        "g_tk" to gtK(ctx), "loginUin" to uin(ctx), "hostUin" to "0",
        "inCharset" to "utf8", "outCharset" to "utf-8", "notice" to "0",
        "platform" to "yqq.json", "needNewCode" to "0"
    )

    private fun queryString(params: Map<String, String>): String =
        params.entries.sortedBy { it.key }.joinToString("&") { (k, v) ->
            URLEncoder.encode(k, "UTF-8") + "=" + URLEncoder.encode(v, "UTF-8")
        }

    // ---------------- HTTP ----------------

    private fun extractCookies(headers: Map<String?, List<String>>): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        headers.forEach { (name, values) ->
            if (name != null && name.equals("Set-Cookie", true)) {
                values.forEach { v ->
                    // 逗号后跟「cookie名=」才切，避免把 Expires=Wed, 21 Oct 拆坏
                    v.split(Regex(",\\s*(?=[A-Za-z0-9_.-]+=[^;]+)")).forEach { part ->
                        val first = part.substringBefore(";").trim()
                        val eq = first.indexOf('=')
                        if (eq > 0) out[first.substring(0, eq).trim()] = first.substring(eq + 1).trim()
                    }
                }
            }
        }
        return out
    }

    private fun raw(
        url: String,
        method: String = "GET",
        headers: Map<String, String> = emptyMap(),
        body: String? = null,
        followRedirects: Boolean = true,
        timeout: Int = 15000
    ): Resp {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                instanceFollowRedirects = followRedirects
                connectTimeout = 10000
                readTimeout = timeout
                headers.forEach { (k, v) -> if (v.isNotEmpty()) setRequestProperty(k, v) }
                if (body != null) doOutput = true
            }
            if (body != null) conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val bytes = stream?.use { it.readBytes() } ?: ByteArray(0)
            Resp(code, String(bytes, Charsets.UTF_8), extractCookies(conn.headerFields),
                conn.getHeaderField("Location").orEmpty(), bytes)
        } catch (e: Exception) {
            Resp(-1, e.message ?: "网络异常", emptyMap(), "", ByteArray(0))
        } finally {
            conn?.disconnect()
        }
    }

    private fun baseHeaders(ctx: Context, referer: String = REFERER): Map<String, String> {
        val ck = cookieHeader(ctx)
        return mapOf("User-Agent" to UA, "Referer" to referer) + (if (ck.isEmpty()) emptyMap() else mapOf("Cookie" to ck))
    }

    private fun musicu(ctx: Context, payload: JSONObject): JSONObject {
        val url = "https://u.y.qq.com/cgi-bin/musicu.fcg?format=json&data=" +
            URLEncoder.encode(payload.toString(), "UTF-8")
        val r = raw(url, headers = baseHeaders(ctx, "https://y.qq.com/portal/player.html"))
        if (r.code !in 200..299) throw IllegalStateException("QQ音乐请求失败（HTTP ${r.code}）")
        val json = runCatching { JSONObject(r.text) }.getOrNull()
            ?: throw IllegalStateException("QQ音乐返回了无法解析的数据")
        val req = json.optJSONObject("req_0")
            ?: throw IllegalStateException("QQ音乐接口没有返回数据（${json.optString("msg")}）")
        val code = req.optInt("code", -1)
        if (code != 0) {
            val msg = req.optString("msg").ifBlank { req.optString("tip") }
                .ifBlank { req.optString("message") }
            throw IllegalStateException(msg.ifBlank { "QQ音乐请求失败（code $code）" })
        }
        return req.optJSONObject("data") ?: JSONObject()
    }

    private fun firstString(o: JSONObject, vararg keys: String): String {
        for (k in keys) {
            val v = o.optString(k)
            if (v.isNotEmpty() && v != "null") return v
        }
        return ""
    }

    private fun firstInt(o: JSONObject, vararg keys: String): Int {
        for (k in keys) {
            val v = o.optInt(k, 0)
            if (v > 0) return v
        }
        return 0
    }

    private fun https(url: String): String = when {
        url.startsWith("//") -> "https:$url"
        url.startsWith("http://") -> "https://" + url.removePrefix("http://")
        else -> url
    }

    private fun qqTrack(o: JSONObject): Api.Track? {
        val mid = firstString(o, "songmid", "mid")
        val name = firstString(o, "name", "songname")
        if (mid.isEmpty() || name.isEmpty()) return null
        val singers = ArrayList<String>()
        o.optJSONArray("singer")?.let { arr ->
            for (i in 0 until arr.length()) {
                val n = arr.optJSONObject(i)?.optString("name").orEmpty()
                if (n.isNotEmpty()) singers.add(n)
            }
        }
        if (singers.isEmpty()) {
            val one = o.optString("singerName")
            if (one.isNotEmpty()) singers.add(one)
        }
        val album = o.optJSONObject("album")
        val albumName = firstString(o, "albumname").ifEmpty { album?.optString("name").orEmpty() }
        val albumMid = firstString(o, "albummid").ifEmpty { album?.optString("mid").orEmpty() }
        val pic = album?.optString("pic").orEmpty()
        val cover = pic.ifEmpty {
            if (albumMid.isEmpty()) "" else "https://y.gtimg.cn/music/photo_new/T002R300x300M000$albumMid.jpg"
        }
        return Api.Track(mid, name, singers.joinToString(" / "), albumName, cover,
            o.optInt("interval", 0) * 1000, MusicSource.QQ)
    }

    private fun parseTracks(arr: JSONArray?): List<Api.Track> {
        if (arr == null) return emptyList()
        val out = ArrayList<Api.Track>()
        for (i in 0 until arr.length()) qqTrack(arr.optJSONObject(i))?.let { out.add(it) }
        return out
    }

    // ---------------- 搜索 ----------------

    fun search(ctx: Context, keyword: String, limit: Int = 20): List<Api.Track> {
        val q = keyword.trim()
        if (q.isEmpty()) return emptyList()
        val params = commonParams(ctx).toMutableMap().apply {
            put("ct", "24"); put("qqmusic_ver", "1298"); put("remoteplace", "txt.yqq.song")
            put("t", "0"); put("aggr", "1"); put("cr", "1"); put("lossless", "0")
            put("flag_qc", "0"); put("format", "json"); put("catZhida", "1")
            put("w", q); put("n", max(limit, 1).toString()); put("p", "1")
        }
        val url = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?" + queryString(params)
        val r = raw(url, headers = baseHeaders(ctx))
        if (r.code in 200..299) {
            val json = runCatching { JSONObject(r.text) }.getOrNull()
            if (json != null && json.optInt("code", -1) == 0) {
                val list = json.optJSONObject("data")?.optJSONObject("song")?.optJSONArray("list")
                val rows = parseTracks(list)
                if (rows.isNotEmpty()) return rows
            }
        }
        // 主搜索失败兜底 smartbox
        val sb = commonParams(ctx).toMutableMap().apply {
            put("format", "json"); put("key", q); put("p", "1"); put("n", max(limit, 1).toString())
        }
        val sbUrl = "https://c.y.qq.com/smartbox/search_smartbox_web?" + queryString(sb)
        val r2 = raw(sbUrl, headers = baseHeaders(ctx, ALT_REFERER))
        if (r2.code !in 200..299) throw IllegalStateException("QQ音乐搜索失败（HTTP ${r2.code}），检查一下网络")
        val j2 = runCatching { JSONObject(r2.text) }.getOrNull()
            ?: throw IllegalStateException("QQ音乐搜索返回异常")
        val resp = j2.optJSONObject("response") ?: j2
        val data = resp.optJSONObject("data") ?: resp
        val list = data.optJSONObject("song")?.optJSONArray("itemlist")
            ?: data.optJSONArray("itemlist")
        val rows = parseTracks(list)
        if (rows.isEmpty()) throw IllegalStateException("QQ音乐搜索没有返回结果（${j2.optString("msg")}）")
        return rows
    }

    // ---------------- 推荐 / 榜单 / 歌单曲目 ----------------

    private fun topDetail(ctx: Context, topId: Int, num: Int): List<Api.Track> {
        val payload = JSONObject().apply {
            put("comm", JSONObject().put("ct", 24).put("cv", 0))
            put("req_0", JSONObject()
                .put("module", "musicToplist.ToplistInfoServer")
                .put("method", "GetDetail")
                .put("param", JSONObject().put("topId", topId).put("offset", 0).put("num", num)))
        }
        val data = musicu(ctx, payload)
        return parseTracks(data.optJSONArray("songInfoList"))
    }

    fun recommendSongs(ctx: Context, limit: Int = 12): List<Api.Track> =
        topDetail(ctx, 26, max(limit, 30)).take(max(limit, 1))

    fun recommendPlaylists(ctx: Context, limit: Int = 12): List<MinePlaylist> {
        val payload = JSONObject().apply {
            put("comm", JSONObject().put("ct", 24).put("cv", 0))
            put("req_0", JSONObject()
                .put("module", "playlist.HotRecommendServer")
                .put("method", "get_hot_recommend")
                .put("param", JSONObject().put("async", 1).put("cmd", 2)))
        }
        val data = musicu(ctx, payload)
        val arr = data.optJSONArray("v_hot") ?: return emptyList()
        val out = ArrayList<MinePlaylist>()
        for (i in 0 until arr.length()) {
            val row = arr.optJSONObject(i) ?: continue
            val sid = firstString(row, "content_id")
            val name = firstString(row, "title")
            if (sid.isEmpty() || name.isEmpty()) continue
            out.add(MinePlaylist(sid, name, https(firstString(row, "cover")), 0))
            if (out.size >= max(limit, 1)) break
        }
        return out
    }

    fun playlistTracks(ctx: Context, id: String): List<Api.Track> {
        if (id.startsWith("top|")) {
            val topId = id.removePrefix("top|").toIntOrNull() ?: throw IllegalStateException("QQ音乐榜单 id 无效")
            return topDetail(ctx, topId, 30)
        }
        val params = mapOf(
            "type" to "1", "json" to "1", "utf8" to "1", "onlyplaylist" to "1",
            "disstid" to id, "format" to "json", "inCharset" to "utf8",
            "outCharset" to "utf-8", "notice" to "0", "platform" to "yqq.json", "needNewCode" to "0"
        )
        val url = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?" + queryString(params)
        val r = raw(url, headers = baseHeaders(ctx, ALT_REFERER))
        if (r.code !in 200..299) throw IllegalStateException("QQ音乐歌单曲目失败（HTTP ${r.code}）")
        val json = runCatching { JSONObject(r.text) }.getOrNull()
            ?: throw IllegalStateException("QQ音乐歌单曲目返回异常")
        val code = json.optInt("code", -1)
        if (code != 0) {
            val msg = json.optString("msg").ifBlank { json.optString("message") }
            throw IllegalStateException(msg.ifBlank { "QQ音乐歌单曲目失败（code $code）" })
        }
        val cd = json.optJSONArray("cdlist")?.optJSONObject(0) ?: return emptyList()
        return parseTracks(cd.optJSONArray("songlist"))
    }

    // ---------------- 我的资料 / 我的歌单 ----------------

    private fun minePayload(ctx: Context): JSONObject {
        val u = uin(ctx)
        if (u == "0" || !loggedIn(ctx)) throw IllegalStateException("QQ音乐还没登录，请先登录 QQ音乐")
        val params = commonParams(ctx).toMutableMap().apply {
            put("_", System.currentTimeMillis().toString())
            put("cv", "4747474"); put("ct", "24"); put("format", "json")
            put("inCharset", "utf-8"); put("outCharset", "utf-8")
            put("notice", "0"); put("platform", "yqq.json"); put("needNewCode", "0")
            put("uin", u); put("userid", u); put("loginUin", u); put("hostUin", "0")
            put("g_tk_new_20200303", "0"); put("g_tk", "0")
            put("cid", "205360838"); put("reqfrom", "1"); put("reqtype", "0")
        }
        val url = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?" + queryString(params)
        val r = raw(url, headers = baseHeaders(ctx, "https://y.qq.com/portal/profile.html?uin=$u"))
        if (r.code !in 200..299) throw IllegalStateException("QQ音乐我的主页失败（HTTP ${r.code}）")
        val json = runCatching { JSONObject(r.text) }.getOrNull()
            ?: throw IllegalStateException("QQ音乐我的主页返回异常")
        val code = json.optInt("code", -1)
        if (code != 0) {
            val msg = firstString(json, "msg", "message")
            throw IllegalStateException(
                if (code == 1000) "QQ音乐登录态已失效或未授权（1000），请重新登录 QQ音乐"
                else msg.ifBlank { "QQ音乐我的主页失败（code $code）" }
            )
        }
        val data = json.optJSONObject("data")
            ?: throw IllegalStateException("QQ音乐没有返回账号资料，请重新登录 QQ音乐后再试")
        if (data.length() == 0) throw IllegalStateException("QQ音乐没有返回账号资料，请重新登录 QQ音乐后再试")
        return data
    }

    fun mineProfile(ctx: Context): Profile {
        val data = minePayload(ctx)
        val creator = data.optJSONObject("creator") ?: data.optJSONObject("myinfo") ?: JSONObject()
        val nick = firstString(creator, "nick", "nickname", "name")
            .ifEmpty { firstString(data, "nickname", "nick") }
        val av = firstString(creator, "headpic", "avatar", "logo", "head")
        val u = uin(ctx)
        return Profile(u, nick, https(av).ifEmpty { "https://q.qlogo.cn/g?b=qq&nk=$u&s=100" })
    }

    fun minePlaylists(ctx: Context): List<MinePlaylist> {
        val payload = minePayload(ctx)
        val out = ArrayList<MinePlaylist>()
        val seen = HashSet<String>()
        val liked = payload.optJSONArray("mymusic")
        if (liked != null) for (i in 0 until liked.length()) {
            val row = liked.optJSONObject(i) ?: continue
            val id = firstString(row, "id", "dissid").ifEmpty { uin(ctx) }
            if (!seen.add(id)) continue
            var name = firstString(row, "title", "name", "diss_name", "dissname")
            if (name.isEmpty()) name = "我喜欢的音乐"
            out.add(MinePlaylist(id, name, https(firstString(row, "pic", "logo", "diss_cover", "cover", "imgurl")),
                firstInt(row, "num0", "songnum", "song_cnt", "songcount", "count", "total", "song_num")))
        }
        val mydiss = payload.optJSONObject("mydiss")
        var created = mydiss?.optJSONArray("list")
        if (created == null || created.length() == 0) created = payload.optJSONArray("createdDissList")
        if (created == null || created.length() == 0) created = payload.optJSONArray("mydiss")
        if (created != null) for (i in 0 until created.length()) {
            val row = created.optJSONObject(i) ?: continue
            val id = firstString(row, "dissid", "id")
            val name = firstString(row, "dissname", "diss_name", "title", "name")
            if (id.isEmpty() || name.isEmpty() || !seen.add(id)) continue
            out.add(MinePlaylist(id, name, https(firstString(row, "pic", "logo", "diss_cover", "cover", "imgurl")),
                firstInt(row, "songnum", "num0", "song_cnt", "songcount", "count", "total", "song_num")))
        }
        return out
    }

    // ---------------- 歌词 / 播放地址 ----------------

    private fun decodeMaybeBase64(text: String): String {
        if (text.startsWith("[")) return text
        return runCatching {
            val b = Base64.decode(text, Base64.DEFAULT)
            val s = String(b, Charsets.UTF_8)
            if (s.isNotEmpty()) s else text
        }.getOrDefault(text)
    }

    fun lyric(ctx: Context, mid: String): String {
        val payload = JSONObject().apply {
            put("req_0", JSONObject()
                .put("module", "QQMusic.MusicInfoServer")
                .put("method", "GetLyric")
                .put("param", JSONObject().put("songmid", mid).put("isFormat", 1)))
            put("comm", JSONObject().put("ct", 24).put("cv", 0).put("uin", uin(ctx)))
        }
        val url = "https://u.y.qq.com/cgi-bin/musicu.fcg?format=json&data=" +
            URLEncoder.encode(payload.toString(), "UTF-8")
        val r = raw(url, headers = baseHeaders(ctx, PLAYER_REFERER))
        if (r.code !in 200..299) return ""
        val json = runCatching { JSONObject(r.text) }.getOrNull() ?: return ""
        val req = json.optJSONObject("req_0") ?: return ""
        val lrc = req.optJSONObject("data")?.optString("lyric").orEmpty()
        if (lrc.isNotEmpty()) return decodeMaybeBase64(lrc)
        // 备选明文歌词接口
        val params = commonParams(ctx).toMutableMap().apply {
            put("songmid", mid); put("format", "json"); put("nobase64", "1")
        }
        val r2 = raw("https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?" + queryString(params),
            headers = baseHeaders(ctx))
        if (r2.code !in 200..299) return ""
        val j2 = runCatching { JSONObject(r2.text) }.getOrNull() ?: return ""
        return decodeMaybeBase64(j2.optString("lyric"))
    }

    private fun secureSip(rawSip: String): String {
        var s = rawSip.trim()
        if (s.isEmpty()) return ""
        if (s.startsWith("http://")) {
            val host = s.removePrefix("http://").substringBefore("/").lowercase(Locale.ROOT)
            if (host == "qq.com" || host.endsWith(".qq.com")) s = "https://" + s.removePrefix("http://")
        } else if (!s.startsWith("https://")) s = "https://$s"
        return s
    }

    fun songUrl(ctx: Context, mid: String): String? {
        val key = authst(ctx)
        if (key.isEmpty()) throw IllegalStateException("QQ音乐播放需要登录 Cookie（uin / qqmusic_key / p_skey），请先登录 QQ音乐")
        val u = uin(ctx)
        val filename = "M500$mid$mid.mp3"
        val guid = (Random.nextLong(2147483647L) * System.currentTimeMillis() % 10_000_000_000L).toString()
        val payload = JSONObject().apply {
            put("req_0", JSONObject()
                .put("module", "vkey.GetVkeyServer")
                .put("method", "CgiGetVkey")
                .put("param", JSONObject()
                    .put("filename", JSONArray().put(filename))
                    .put("guid", guid)
                    .put("songmid", JSONArray().put(mid))
                    .put("songtype", JSONArray().put(0))
                    .put("uin", u).put("loginflag", 1)
                    .put("platform", "20").put("authst", key)))
            put("loginUin", u)
            put("comm", JSONObject().put("uin", u).put("format", "json").put("ct", 24).put("cv", 0))
        }
        val url = "https://u.y.qq.com/cgi-bin/musicu.fcg?format=json&data=" +
            URLEncoder.encode(payload.toString(), "UTF-8")
        val ck = playbackCookie(ctx)
        val headers = mapOf("User-Agent" to UA, "Referer" to PLAYER_REFERER) +
            (if (ck.isEmpty()) emptyMap() else mapOf("Cookie" to ck))
        val r = raw(url, headers = headers)
        if (r.code !in 200..299) throw IllegalStateException("QQ音乐播放地址请求失败（HTTP ${r.code}）")
        val json = runCatching { JSONObject(r.text) }.getOrNull()
            ?: throw IllegalStateException("QQ音乐播放地址返回异常")
        val req = json.optJSONObject("req_0") ?: throw IllegalStateException("QQ音乐没有返回播放信息")
        val code = req.optInt("code", -1)
        val data = req.optJSONObject("data")
        if (code < 0 || data == null || data.length() == 0) {
            val msg = firstString(req, "tip", "msg").ifEmpty { firstString(json, "msg") }
            throw IllegalStateException(msg.ifBlank { "QQ音乐没有返回播放地址：需要有效登录态（或该歌曲需要绿钻）" })
        }
        val sips = data.optJSONArray("sip")
        var domain = ""
        if (sips != null) {
            for (i in 0 until sips.length()) {
                val s = secureSip(sips.optString(i))
                if (s.startsWith("https://") && !s.contains("ws.stream")) { domain = s; break }
            }
            if (domain.isEmpty()) for (i in 0 until sips.length()) {
                val s = secureSip(sips.optString(i))
                if (s.startsWith("https://")) { domain = s; break }
            }
            if (domain.isEmpty() && sips.length() > 0) domain = secureSip(sips.optString(0))
        }
        if (domain.isEmpty()) domain = "https://ws.stream.qqmusic.qq.com/"
        val info = data.optJSONArray("midurlinfo")?.optJSONObject(0) ?: JSONObject()
        val purl = info.optString("purl")
        if (purl.isNotEmpty()) {
            val full = if (purl.startsWith("http")) purl
            else domain.trimEnd('/') + "/" + purl
            return secureSip(full).takeIf { it.startsWith("http") }
        }
        val vkey = info.optString("vkey")
        if (vkey.isNotEmpty()) {
            return domain.trimEnd('/') + "/" + filename + "?vkey=$vkey&guid=$guid&fromtag=66"
        }
        throw IllegalStateException("QQ音乐没有返回播放地址：需要有效的登录 Cookie（或该歌曲需要绿钻）")
    }

    // ---------------- 官方扫码登录 / Cookie 登录 ----------------

    fun qrStart(): Qr {
        val u1 = URLEncoder.encode("https://graph.qq.com/oauth2.0/login_jump", "UTF-8")
        val t = String.format(Locale.US, "%.6f", System.currentTimeMillis() / 1000.0)
        val url = "https://ssl.ptlogin2.qq.com/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4" +
            "&daid=383&pt_3rd_aid=100497308&u1=$u1&t=$t"
        val r = raw(url, headers = mapOf("User-Agent" to UA), followRedirects = false)
        if (r.code !in 200..299 || r.bytes.size <= 100) {
            throw IllegalStateException("QQ音乐二维码返回异常（HTTP ${r.code}）")
        }
        val qrsig = r.cookies["qrsig"] ?: throw IllegalStateException("QQ音乐扫码没拿到 qrsig，请改用粘贴 Cookie 登录")
        val bmp = runCatching { BitmapFactory.decodeByteArray(r.bytes, 0, r.bytes.size) }.getOrNull()
        return Qr(qrsig, bmp)
    }

    private fun ptuiArg(text: String, index: Int): String {
        val parts = text.split("'")
        val pos = index * 2 + 1
        return if (parts.size > pos) parts[pos] else ""
    }

    fun qrPoll(ctx: Context, token: String): PollResult {
        val ptqrtoken = hash33(token, 0) // 初值必须是 0，否则 ptqrlogin 403
        val u1 = URLEncoder.encode("https://graph.qq.com/oauth2.0/login_jump", "UTF-8")
        val url = "https://ssl.ptlogin2.qq.com/ptqrlogin?u1=$u1&ptqrtoken=$ptqrtoken" +
            "&ptredirect=1&h=1&t=1&g=1&from_ui=1&ptlang=2052" +
            "&action=0-0-${System.currentTimeMillis()}&js_type=1&login_sig=&pt_uistyle=40" +
            "&aid=716027609&daid=383&pt_3rd_aid=100497308&"
        val r = raw(url, headers = mapOf(
            "User-Agent" to UA, "Cookie" to "qrsig=$token",
            "Referer" to "https://xui.ptlogin2.qq.com/"
        ), followRedirects = false)
        if (r.code !in 200..299) return PollResult("err", "QQ音乐扫码轮询失败（HTTP ${r.code}）")
        val text = r.text
        return when {
            text.contains("ptuiCB('65'") -> PollResult("expired", "二维码已失效，点「换一张」重试")
            text.contains("ptuiCB('66'") -> PollResult("wait", "用手机 QQ 扫码登录（仅授权公开账号信息）")
            text.contains("ptuiCB('67'") -> PollResult("scanned", "已扫码，请在手机上点确认")
            text.contains("ptuiCB('0'") -> {
                val res = runCatching { completeQQLogin(ctx, ptuiArg(text, 2), token) }.getOrNull()
                if (res != null) {
                    saveLogin(ctx, res.first, res.second, res.third, res.fourth)
                    PollResult("ok", "已登录 QQ音乐")
                } else PollResult("err", "QQ音乐换票失败，请重试或改用粘贴 Cookie 登录")
            }
            else -> PollResult("wait", "等待扫码…")
        }
    }

    /** 换票链：check_sig → graph.qq.com/oauth2.0/authorize → musicu QQLogin（三跳都不跟随重定向）。 */
    private fun completeQQLogin(
        ctx: Context, checkSigURL: String, qrsig: String
    ): Quadruple<String, String, String, String> {
        if (checkSigURL.isEmpty()) throw IllegalStateException("QQ 扫码确认了但没拿到跳转地址")
        val jar = LinkedHashMap<String, String>().apply { put("qrsig", qrsig) }
        fun cookie(): String = jar.entries.sortedBy { it.key }.joinToString("; ") { "${it.key}=${it.value}" }
        fun absorb(r: Resp) = r.cookies.forEach { (k, v) -> if (v.isNotEmpty()) jar[k] = v }

        // ① check_sig
        val r1 = raw(checkSigURL, headers = mapOf(
            "User-Agent" to UA, "Cookie" to cookie(), "Referer" to "https://xui.ptlogin2.qq.com/"
        ), followRedirects = false)
        absorb(r1)
        val pskey = jar["p_skey"].orEmpty()
        if (pskey.isEmpty()) throw IllegalStateException("没换到登录票据（p_skey）")
        val gtk = hash33(pskey).toString()

        // ② graph.qq.com/oauth2.0/authorize
        val authTime = SimpleDateFormat("EEE MMM d HH:mm:ss yyyy", Locale.US).format(Date())
        val redirectURI = "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/"
        val form = mapOf(
            "response_type" to "code", "client_id" to "100497308",
            "redirect_uri" to redirectURI, "scope" to "get_user_info,get_app_friends",
            "state" to "state", "switch" to "", "from_ptlogin" to "1", "src" to "1",
            "update_auth" to "1", "openapi" to "1010_1030", "g_tk" to gtk,
            "auth_time" to authTime, "ui" to java.util.UUID.randomUUID().toString()
        )
        val r2 = raw("https://graph.qq.com/oauth2.0/authorize", method = "POST",
            headers = mapOf(
                "User-Agent" to UA, "Cookie" to cookie(),
                "Content-Type" to "application/x-www-form-urlencoded",
                "Referer" to "https://graph.qq.com/oauth2.0/show?which=Login&display=pc&client_id=100497308"
            ),
            body = queryString(form), followRedirects = false)
        absorb(r2)
        val loc = r2.location
        val code = if (loc.contains("code=")) loc.substringAfter("code=").substringBefore("&").let {
            runCatching { java.net.URLDecoder.decode(it, "UTF-8") }.getOrDefault(it)
        } else ""
        if (code.isEmpty()) throw IllegalStateException("QQ 授权没有返回 code，请重试或改用粘贴 Cookie 登录")

        // ③ musicu QQLogin
        val body = JSONObject().apply {
            put("comm", JSONObject().put("g_tk", gtk.toIntOrNull() ?: 0)
                .put("platform", "yqq").put("ct", 24).put("cv", 0))
            put("req", JSONObject()
                .put("module", "QQConnectLogin.LoginServer")
                .put("method", "QQLogin")
                .put("param", JSONObject().put("code", code)))
        }.toString()
        val r3 = raw("https://u.y.qq.com/cgi-bin/musicu.fcg", method = "POST",
            headers = mapOf(
                "User-Agent" to UA, "Cookie" to cookie(),
                "Content-Type" to "application/x-www-form-urlencoded",
                "Referer" to ALT_REFERER
            ), body = body, followRedirects = false)
        absorb(r3)
        val json = runCatching { JSONObject(r3.text) }.getOrNull()
            ?: throw IllegalStateException("QQ音乐换取播放密钥失败")
        val req = json.optJSONObject("req") ?: throw IllegalStateException("QQ音乐换取播放密钥失败")
        val reqCode = req.optInt("code", -1)
        val data = req.optJSONObject("data") ?: JSONObject()
        val musicKey = data.optString("musickey")
        if (reqCode != 0 || musicKey.isEmpty()) {
            throw IllegalStateException("QQ音乐换取播放密钥失败（$reqCode），请重试或改用粘贴 Cookie 登录")
        }
        val digits = (jar["uin"] ?: jar["p_uin"] ?: "").filter { it.isDigit() }
        val finalUid = firstString(data, "str_musicid").ifEmpty { digits }
        val nick = data.optString("nick")
        val avatar = data.optString("logo").ifEmpty {
            if (digits.isEmpty()) "" else "https://q.qlogo.cn/g?b=qq&nk=$digits&s=100"
        }
        if (digits.isNotEmpty()) jar["uin"] = digits
        jar["qqmusic_key"] = musicKey
        jar["qm_keyst"] = musicKey
        return Quadruple(cookie(), finalUid, nick, avatar)
    }

    /** 手动粘贴 Cookie：校验 uin / qqmusic_key 后存本机。 */
    fun submitCookie(ctx: Context, rawCookie: String): Profile {
        val trimmed = rawCookie.trim()
        if (trimmed.isEmpty()) throw IllegalStateException("Cookie 不能为空")
        val f = parseCookie(trimmed)
        val uid = (f["uin"] ?: f["p_uin"] ?: "").filter { it.isDigit() }
        val key = f["qqmusic_key"] ?: f["qm_keyst"] ?: ""
        if (uid.isEmpty() || key.isEmpty()) {
            throw IllegalStateException("QQ音乐 Cookie 需要包含 uin 和 qqmusic_key，请从登录后的请求里完整复制")
        }
        val params = commonParams(ctx).toMutableMap().apply {
            put("ct", "24"); put("qqmusic_ver", "1298"); put("remoteplace", "txt.yqq.song")
            put("t", "0"); put("aggr", "1"); put("cr", "1"); put("lossless", "0")
            put("flag_qc", "0"); put("format", "json"); put("catZhida", "1")
            put("w", "周杰伦"); put("n", "1"); put("p", "1")
        }
        val ck = listOf("uin=$uid", "qqmusic_key=$key") +
            (f["p_skey"]?.let { listOf("p_skey=$it") } ?: emptyList()) +
            (f["skey"]?.let { listOf("skey=$it") } ?: emptyList())
        val r = raw("https://c.y.qq.com/soso/fcgi-bin/client_search_cp?" + queryString(params),
            headers = mapOf("User-Agent" to UA, "Referer" to REFERER, "Cookie" to ck.joinToString("; ")))
        val json = runCatching { JSONObject(r.text) }.getOrNull()
            ?: throw IllegalStateException("QQ音乐 Cookie 校验失败（HTTP ${r.code}）")
        if (json.optInt("code", -1) != 0) {
            throw IllegalStateException(firstString(json, "msg", "message").ifBlank { "QQ音乐 Cookie 校验失败" })
        }
        val normalized = parseCookie(trimmed).toMutableMap().apply {
            put("uin", uid); put("qqmusic_key", key); put("qm_keyst", key)
        }
        val cookieStr = normalized.entries.sortedBy { it.key }.joinToString("; ") { "${it.key}=${it.value}" }
        saveLogin(ctx, cookieStr, uid, "", "https://q.qlogo.cn/g?b=qq&nk=$uid&s=100")
        return Profile(uid, "", "https://q.qlogo.cn/g?b=qq&nk=$uid&s=100")
    }

    private data class Quadruple<A, B, C, D>(val first: A, val second: B, val third: C, val fourth: D)
}
