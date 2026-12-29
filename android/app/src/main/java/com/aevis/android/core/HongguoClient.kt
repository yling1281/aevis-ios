package com.aevis.android.core

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.CookieManager
import com.aevis.android.data.Api
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.Collections
import java.util.LinkedHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * 红果短剧官网公开页面 + 官方网页版扫码登录客户端（2026-12-30，Android 对齐 iOS `HongguoClient.swift` / `HongguoOfficial`）。
 *
 * 硬边界：只访问红果短剧官方网页版 https://hongguoduanju.com 公开页面与官方网页登录接口：
 *   · 首页 `/?tab=home` → `loaderData.page.homeSections` + bannerList / mBannerList / mBannerSchedule
 *   · 热播榜 `/rank/hot-drama?page=N` → `rankList`（官网公开分页）
 *   · 详情 `/detail?series_id=` → `loaderData.detail_page.seriesDetail` + `seriesSocialInfo`
 *   · 试看视频 `/video/public/<vid>/360p.mp4`（由详情的 `vid_list` 拼出）
 *   · 官方网页版扫码登录 `/passport/web/get_qrcode/`、`/passport/web/check_qrconnect/`
 *     → 官方网页 Cookie 仅用于同一官方域名 `hongguoduanju.com` 的 SSR 与 `/api/pc/` 公开可读数据，
 *     绝不转换为 Aevis App 登录态，不模拟红果终端协议、不绕过试看或付费墙。
 *
 * 官网搜索接口有签名风控，这里不提供搜索请求也没有伪造结果。
 * 网页端只开放少量试看集，全集需到红果短剧官方 App。
 *
 * 所有方法都是**阻塞式网络调用**，调用方必须在 `Dispatchers.IO` 中执行。
 */
data class HongguoDrama(
    val id: String,
    val title: String,
    val cover: String,
    val episodeCount: Int,
    val episodeRightText: String,
    val intro: String,
    val tags: List<String>,
    val categoryName: String,
    val categoryKey: String
)

data class HongguoEpisode(
    val index: Int,
    val vid: String,
    val mp4: String,
    /** 官网实际开放试看的集才为 true；其余集如实标注「官方 App 全集 · 不可播」。 */
    val playable: Boolean = true
)

data class HongguoDramaDetail(
    val seriesID: String,
    val name: String,
    val cover: String,
    val intro: String,
    val tags: List<String>,
    val episodeCount: Int,
    val accessibleCount: Int,
    val episodes: List<HongguoEpisode>,
    val rating: String,
    val hotText: String,
    val rankLabel: String,
    val likeCount: Int = 0,
    val favoriteCount: Int = 0
)

/** 官方网页版登录二维码（data:image/png;base64 真码，非伪造）。 */
data class HongguoOfficialQr(
    val qrBitmap: Bitmap?,
    val qrDataUrl: String,
    val token: String,
    val expiresIn: Int,
    val title: String,
    val desc: String
)

data class HongguoMyItem(
    val id: String,
    val title: String,
    val cover: String,
    val subtitle: String,
    val kind: String
)

data class HongguoMyData(
    val nickname: String = "",
    val userId: String = "",
    val likes: List<HongguoMyItem> = emptyList(),
    val bookshelf: List<HongguoMyItem> = emptyList(),
    val history: List<HongguoMyItem> = emptyList(),
    val unavailableReason: String = ""
) {
    val loggedIn: Boolean get() = nickname.isNotEmpty() || userId.isNotEmpty() ||
        likes.isNotEmpty() || bookshelf.isNotEmpty() || history.isNotEmpty()
}

class HongguoException(message: String) : Exception(message)

object HongguoClient {
    const val BASE = "https://hongguoduanju.com"
    const val LOGIN_PAGE = "$BASE/"
    private const val HOST = "hongguoduanju.com"
    private const val AID = "513755"
    private const val COOKIE_PREFS = "aevis_hongguo_official"
    /** 移动 Safari UA —— 官网按 UA 返回手机版 SSR，结构更稳定（与 iOS 完全一致）。 */
    const val UA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 " +
            "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val cookieJar = LinkedHashMap<String, String>()

    init {
        runCatching { loadCookieJar() }
        runCatching { CookieManager.getInstance().setAcceptCookie(true) }
    }

    fun videoUrl(vid: String): String = "$BASE/video/public/$vid/360p.mp4"

    /** 官方网页版登录入口 URL（官网登录弹窗由官网自己提供，这里只打开官网首页）。 */
    fun officialLoginUrl(): String = LOGIN_PAGE

    private fun appCtx(): Context? = runCatching { Api.appCtx }.getOrNull()

    private fun loadCookieJar() {
        val ctx = appCtx() ?: return
        val sp = ctx.getSharedPreferences(COOKIE_PREFS, Context.MODE_PRIVATE)
        val raw = sp.getString("cookies", "") ?: ""
        parseCookieHeader(raw).forEach { (k, v) -> cookieJar[k] = v }
    }

    private fun saveCookieJar() {
        val ctx = appCtx() ?: return
        val header = cookieJar.entries.joinToString("; ") { "${it.key}=${it.value}" }
        ctx.getSharedPreferences(COOKIE_PREFS, Context.MODE_PRIVATE)
            .edit().putString("cookies", header).apply()
    }

    private fun parseCookieHeader(header: String): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        header.split(";").forEach { part ->
            val idx = part.indexOf('=')
            if (idx <= 0) return@forEach
            val k = part.substring(0, idx).trim()
            val v = part.substring(idx + 1).trim()
            if (k.isNotEmpty() && v.isNotEmpty()) out[k] = v
        }
        return out
    }

    /** CookieManager 必须在主线程访问；IO 线程用阻塞等待切回主线程。 */
    private fun readWebViewCookies(): Map<String, String> {
        val result = java.util.concurrent.atomic.AtomicReference<Map<String, String>>(emptyMap())
        val latch = CountDownLatch(1)
        mainHandler.post {
            runCatching {
                val cm = CookieManager.getInstance()
                cm.setAcceptCookie(true)
                val raw = cm.getCookie(BASE) ?: ""
                result.set(parseCookieHeader(raw))
                runCatching { cm.flush() }
            }
            latch.countDown()
        }
        runCatching { latch.await(1, TimeUnit.SECONDS) }
        return result.get()
    }

    /** 把官方网页 Cookie 同步给 WebView（同域 hongguoduanju.com）。 */
    private fun syncCookiesToWebView(cookies: Map<String, String>) {
        if (cookies.isEmpty()) return
        mainHandler.post {
            runCatching {
                val cm = CookieManager.getInstance()
                cm.setAcceptCookie(true)
                cookies.forEach { (k, v) ->
                    cm.setCookie(BASE, "$k=$v; Domain=$HOST; Path=/")
                }
                runCatching { cm.flush() }
            }
        }
    }

    /** 合并 HTTP Set-Cookie（只保存官方域名的 cookie）。 */
    private fun storeSetCookies(lines: List<String>): Map<String, String> {
        val added = LinkedHashMap<String, String>()
        for (line in lines) {
            val parts = line.split(";")
            val first = parts.firstOrNull() ?: continue
            val idx = first.indexOf('=')
            if (idx <= 0) continue
            val name = first.substring(0, idx).trim()
            val value = first.substring(idx + 1).trim()
            val domainAttr = parts.firstOrNull { it.trim().startsWith("domain=", ignoreCase = true) }
            val domain = domainAttr?.substringAfter('=', "")?.trim()?.trimStart('.') ?: HOST
            if (!domain.equals(HOST, ignoreCase = true) && !domain.endsWith(".$HOST", ignoreCase = true)) continue
            val expired = parts.any {
                it.trim().startsWith("max-age=0", ignoreCase = true) ||
                    it.trim().equals("expires=Thu, 01 Jan 1970 00:00:00 GMT", ignoreCase = true)
            }
            synchronized(cookieJar) {
                if (expired) cookieJar.remove(name) else cookieJar[name] = value
                added[name] = value
            }
        }
        if (added.isNotEmpty()) {
            saveCookieJar()
            syncCookiesToWebView(added)
        }
        return added
    }

    /** 官方网页 Cookie 请求头：仅用于同一官方域名 hongguoduanju.com 的请求。 */
    private fun officialCookieHeader(): String {
        val merged = LinkedHashMap<String, String>()
        synchronized(cookieJar) { merged.putAll(cookieJar) }
        merged.putAll(readWebViewCookies())
        synchronized(cookieJar) {
            cookieJar.clear()
            cookieJar.putAll(merged)
        }
        saveCookieJar()
        return merged.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }

    /** 退出官方网页版登录态（仅清 hongguoduanju.com 的 cookie，不动其它站点）。 */
    fun clearOfficialSession() {
        synchronized(cookieJar) { cookieJar.clear() }
        appCtx()?.getSharedPreferences(COOKIE_PREFS, Context.MODE_PRIVATE)
            ?.edit()?.remove("cookies")?.apply()
        mainHandler.post {
            runCatching {
                val cm = CookieManager.getInstance()
                runCatching { cm.getCookie(BASE)?.split(";")?.forEach { part ->
                    val name = part.substringBefore('=').trim()
                    if (name.isNotEmpty()) cm.setCookie(BASE, "$name=; Domain=$HOST; Path=/; Max-Age=0")
                } }
                runCatching { cm.flush() }
            }
        }
    }

    private data class OfficialResp(val body: String, val setCookies: List<String>, val status: Int)

    private fun requestOfficial(
        url: String,
        method: String = "GET",
        cookie: String? = null,
        body: String? = null,
        contentType: String? = null,
        timeoutMs: Int = 15_000
    ): OfficialResp {
        val target = URL(url)
        if (!target.host.equals(HOST, ignoreCase = true)) {
            throw HongguoException("只允许访问红果短剧官方网页域名")
        }
        val conn = (target.openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = minOf(timeoutMs, 15_000)
            readTimeout = timeoutMs
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", UA)
            setRequestProperty("Accept", "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8")
            setRequestProperty("Accept-Language", "zh-CN,zh;q=0.9")
            setRequestProperty("Referer", "$BASE/")
            val c = cookie ?: officialCookieHeader()
            if (c.isNotEmpty()) setRequestProperty("Cookie", c)
            if (body != null) {
                doOutput = true
                setRequestProperty("Content-Type", contentType ?: "application/x-www-form-urlencoded")
            }
        }
        return try {
            if (body != null) conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val status = conn.responseCode
            val setCookies = conn.headerFields.filterKeys { it?.equals("Set-Cookie", ignoreCase = true) == true }
                .values.flatten()
            if (status !in 200..299) {
                throw HongguoException("红果短剧暂时连不上：服务器返回 $status")
            }
            val stream = conn.inputStream ?: throw HongguoException("红果短剧暂时连不上：响应为空")
            val text = stream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            if (setCookies.isNotEmpty() && cookie == null) storeSetCookies(setCookies)
            OfficialResp(text, setCookies, status)
        } catch (e: HongguoException) {
            throw e
        } catch (e: IOException) {
            throw HongguoException("红果短剧暂时连不上：${e.message ?: "网络异常"}")
        } finally {
            runCatching { conn.disconnect() }
        }
    }

    /** 阻塞抓 HTML；仅接受 2xx，官方同域请求自动带官方网页 Cookie。 */
    fun fetchHtml(url: String, referer: String = "$BASE/"): String {
        val resp = requestOfficial(url)
        return resp.body
    }

    private fun fetchJson(url: String, cookie: String? = null): JSONObject {
        val body = requestOfficial(url, cookie = cookie).body
        return runCatching { JSONObject(body) }
            .getOrElse { throw HongguoException("红果短剧官方接口返回了无法解析的内容") }
    }

    /**
     * 从 HTML 抠出 `_ROUTER_DATA = {...}` 这段 JSON（花括号配对，跳过字符串里的括号）。
     * 与 iOS `HongguoAPI.routerData(from:)` 同一算法。
     */
    fun routerData(html: String): JSONObject {
        val marker = when {
            html.contains("_ROUTER_DATA = ") -> "_ROUTER_DATA = "
            html.contains("_ROUTER_DATA=") -> "_ROUTER_DATA="
            else -> throw HongguoException("红果短剧页面解析失败：页面里没有数据段")
        }
        val start = html.indexOf(marker) + marker.length
        var depth = 0
        var inString = false
        var escaped = false
        var end = -1
        var i = start
        while (i < html.length) {
            val ch = html[i]
            if (inString) {
                if (escaped) escaped = false
                else when (ch) {
                    '\\' -> escaped = true
                    '"' -> inString = false
                }
            } else {
                when (ch) {
                    '"' -> inString = true
                    '{' -> depth++
                    '}' -> {
                        depth--
                        if (depth == 0) {
                            end = i + 1
                            break
                        }
                    }
                }
            }
            i++
        }
        if (end < 0) throw HongguoException("红果短剧页面解析失败：数据段不完整")
        return runCatching { JSONObject(html.substring(start, end)) }
            .getOrElse { throw HongguoException("红果短剧页面解析失败：数据段不是合法 JSON") }
    }

    private fun str(v: Any?): String = when (v) {
        null, JSONObject.NULL -> ""
        is String -> v.trim()
        is Number -> v.toString()
        else -> ""
    }

    private fun intOf(v: Any?): Int = when (v) {
        is Number -> v.toInt()
        is String -> v.trim().toIntOrNull() ?: 0
        else -> 0
    }

    /** 官网某些字段是「字符串里塞数组 / Python 字面量」（如 category_list），宽松解析。 */
    private fun looseArray(v: Any?): JSONArray? {
        if (v is JSONArray) return v
        val text = str(v)
        if (text.isEmpty()) return null
        val normalized = text.replace("'", "\"")
            .replace("None", "null")
            .replace("True", "true")
            .replace("False", "false")
        return runCatching { JSONArray(normalized) }.getOrNull()
    }

    private fun firstNonEmpty(vararg values: Any?): String {
        for (v in values) {
            val s = str(v)
            if (s.isNotEmpty()) return s
        }
        return ""
    }

    /** 从官网任意公开列表行里抽一部剧；返回 null 表示不是剧目行。 */
    private fun dramaFromRow(row: JSONObject, key: String, name: String, fallbackTags: List<String> = emptyList()): HongguoDrama? {
        val sid = firstNonEmpty(row.opt("series_id"), row.opt("seriesId"), row.opt("item_id"), row.opt("id"))
        if (sid.isEmpty()) return null
        val title = firstNonEmpty(row.opt("series_title"), row.opt("series_name"), row.opt("title"))
        if (title.isEmpty()) return null
        val tags = ArrayList<String>()
        looseArray(row.opt("category_list"))?.let { arr ->
            for (k in 0 until arr.length()) {
                val t = str(arr.optJSONObject(k)?.opt("name"))
                if (t.isNotEmpty()) tags.add(t)
            }
        }
        looseArray(row.opt("tags"))?.let { arr ->
            for (k in 0 until arr.length()) {
                val t = str(arr.opt(k))
                if (t.isNotEmpty() && !tags.contains(t)) tags.add(t)
            }
        }
        fallbackTags.forEach { if (!tags.contains(it)) tags.add(it) }
        return HongguoDrama(
            id = sid,
            title = title,
            cover = firstNonEmpty(row.opt("series_cover"), row.opt("series_cover_url"), row.opt("cover")),
            episodeCount = intOf(firstNonEmpty(row.opt("episode_cnt"), row.opt("episodeCount"))),
            episodeRightText = firstNonEmpty(row.opt("episode_right_text"), row.opt("primaryMetricText"), row.opt("heatText")),
            intro = firstNonEmpty(row.opt("series_intro"), row.opt("intro")),
            tags = tags,
            categoryName = if (name.isEmpty()) "热播短剧" else name,
            categoryKey = if (key.isEmpty()) "all" else key
        )
    }

    /** 首页全部公开剧目：homeSections + 各组 banner + 官网热播榜公开分页，按 categoryKey 去重。 */
    fun fetchHome(): List<HongguoDrama> {
        val page = routerData(fetchHtml("$BASE/?tab=home", "$BASE/"))
            .optJSONObject("loaderData")?.optJSONObject("page")
            ?: throw HongguoException("红果短剧页面解析失败：没找到首页推荐列表")
        val out = ArrayList<HongguoDrama>()
        val seen = HashSet<String>()

        fun addRows(rows: JSONArray?, key: String, name: String, extraTags: List<String> = emptyList()) {
            if (rows == null) return
            for (r in 0 until rows.length()) {
                val row = rows.optJSONObject(r)
                    ?: runCatching { if (rows.opt(r) is String) JSONObject(rows.optString(r)) else null }.getOrNull()
                    ?: continue
                val d = dramaFromRow(row, key, name, extraTags) ?: continue
                // 按 categoryKey + seriesID 去重；先出现的 homeSections 字段最全，优先保留
                if (!seen.add("${d.categoryKey}|${d.id}")) continue
                out.add(d)
            }
        }

        val sections = page.optJSONArray("homeSections")
        if (sections != null) {
            for (s in 0 until sections.length()) {
                val sec = sections.optJSONObject(s) ?: continue
                val key = str(sec.opt("tab_type"))
                val name = str(sec.opt("tab_name"))
                addRows(sec.optJSONArray("video_list"), key, name)
            }
        }
        listOf("bannerList", "mBannerList", "mBannerSchedule").forEach { field ->
            addRows(page.optJSONArray(field), "all", "热播短剧")
        }
        // 官网热播榜公开分页（每页 20 部，最多 5 页），拿更多官网公开剧目
        runCatching { addHotRankPages(out, seen) }

        if (out.isEmpty()) throw HongguoException("红果短剧首页今天没返回剧目，稍后再试")
        return out
    }

    private fun addHotRankPages(out: MutableList<HongguoDrama>, seen: MutableSet<String>) {
        for (pageNo in 1..5) {
            val suffix = if (pageNo == 1) "" else "?page=$pageNo"
            val root = runCatching {
                routerData(requestOfficial("$BASE/rank/hot-drama$suffix", timeoutMs = 12_000).body)
            }.getOrNull() ?: break
            val content = root.optJSONObject("loaderData")?.optJSONObject("rank_hot-drama/page")?.optJSONObject("content")
                ?: break
            val rows = content.optJSONArray("rankList") ?: break
            for (r in 0 until rows.length()) {
                val row = rows.optJSONObject(r) ?: continue
                val d = dramaFromRow(row, "all", "热播榜", listOf("热播榜")) ?: continue
                if (!seen.add("all|${d.id}")) continue
                out.add(d)
            }
            val totalPages = intOf(content.optJSONObject("pagination")?.opt("totalPages"))
            if (totalPages in 1..5 && pageNo >= totalPages) break
            if (rows.length() == 0) break
        }
    }

    /** 详情 + 官网公开可试看集 + 未开放集（如实标注不可播，不隐藏）。 */
    fun fetchDetail(seriesID: String): HongguoDramaDetail {
        val enc = URLEncoder.encode(seriesID, "UTF-8")
        val root = routerData(fetchHtml("$BASE/detail?series_id=$enc", "$BASE/"))
        val page = root.optJSONObject("loaderData")?.optJSONObject("detail_page")
            ?: throw HongguoException("红果短剧页面解析失败：没找到这部剧的资料")
        val sd = page.optJSONObject("seriesDetail")
            ?: throw HongguoException("红果短剧页面解析失败：没找到这部剧的资料")
        val social = page.optJSONObject("seriesSocialInfo") ?: JSONObject()
        val hot = social.optJSONObject("hot_score_data") ?: JSONObject()
        val tags = ArrayList<String>()
        sd.optJSONArray("tags")?.let { arr ->
            for (i in 0 until arr.length()) {
                val t = str(arr.opt(i))
                if (t.isNotEmpty()) tags.add(t)
            }
        }
        val vidList = ArrayList<String>()
        looseArray(sd.opt("vid_list"))?.let { arr ->
            for (i in 0 until arr.length()) {
                val vid = str(arr.opt(i))
                if (vid.isNotEmpty()) vidList.add(vid)
            }
        }
        val declared = intOf(sd.opt("episode_cnt"))
        val accessible = intOf(sd.opt("accessible_episode_cnt"))
        val total = maxOf(declared, accessible, vidList.size).coerceAtMost(5000)
        val episodes = ArrayList<HongguoEpisode>(total)
        for (i in 1..total) {
            val vid = vidList.getOrNull(i - 1) ?: ""
            val playable = vid.isNotEmpty() && (accessible <= 0 || i <= accessible)
            episodes.add(
                HongguoEpisode(
                    index = i,
                    vid = vid,
                    mp4 = if (playable) videoUrl(vid) else "",
                    playable = playable
                )
            )
        }
        return HongguoDramaDetail(
            seriesID = seriesID,
            name = str(sd.opt("series_name")),
            cover = str(sd.opt("series_cover")),
            intro = str(sd.opt("series_intro")),
            tags = tags,
            episodeCount = declared,
            accessibleCount = accessible,
            episodes = episodes,
            rating = str(social.opt("rating")),
            hotText = str(hot.opt("text")),
            rankLabel = str(social.opt("rank_label")),
            likeCount = intOf(social.opt("series_like_count")),
            favoriteCount = intOf(social.opt("series_favorite_count"))
        )
    }

    // ─────────────────────────────────────────────────────────────────────
    // 官方网页版扫码登录（官方公开 passport 网页接口，登录态只留在官方网页域名）
    // ─────────────────────────────────────────────────────────────────────

    private fun iid(): String {
        val ctx = appCtx() ?: return "7123456789012345"
        val sp = ctx.getSharedPreferences(COOKIE_PREFS, Context.MODE_PRIVATE)
        val saved = sp.getString("iid", "") ?: ""
        if (saved.length >= 10) return saved
        val generated = "7" + (0 until 15).joinToString("") { (0..9).random().toString() }
        sp.edit().putString("iid", generated).apply()
        return generated
    }

    private fun passportQuery(): String =
        "?aid=$AID&passport_jssdk_version=2.4.13&passport_jssdk_type=normal&is_from_ttaccountsdk=1" +
            "&next=${URLEncoder.encode(BASE, "UTF-8")}&need_logo=false&need_short_url=false" +
            "&is_frontier=true&is_new_login=1&iid=${iid()}"

    /** 获取红果短剧官方网页版登录二维码（官网 get_qrcode 返回的真实 PNG data URL）。 */
    fun qrStart(): HongguoOfficialQr {
        val resp = requestOfficial("$BASE/passport/web/get_qrcode/${passportQuery()}", cookie = "")
        storeSetCookies(resp.setCookies)
        val root = runCatching { JSONObject(resp.body) }
            .getOrElse { throw HongguoException("官方扫码接口返回异常，请在官网页面内扫码登录") }
        val data = root.optJSONObject("data") ?: throw HongguoException("官方扫码接口没返回二维码，请在官网页面内扫码登录")
        val qr = str(data.opt("qrcode"))
        val token = str(data.opt("token"))
        if (!qr.startsWith("data:image/") || token.isEmpty()) {
            throw HongguoException("官方扫码接口没返回二维码，请在官网页面内扫码登录")
        }
        val comma = qr.indexOf(',')
        val bitmap = runCatching {
            val bytes = Base64.decode(qr.substring(comma + 1), Base64.DEFAULT)
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        }.getOrNull()
        val expireAt = intOf(data.opt("expire_time"))
        val ttl = if (expireAt > 0) (expireAt - (System.currentTimeMillis() / 1000L).toInt()).coerceAtLeast(0) else 300
        val copy = runCatching { JSONObject(str(data.opt("copywriting"))) }.getOrNull()
        return HongguoOfficialQr(
            qrBitmap = bitmap,
            qrDataUrl = qr,
            token = token,
            expiresIn = ttl,
            title = str(copy?.opt("title")).ifEmpty { "请使用已登录账号的设备扫码" },
            desc = str(copy?.opt("desc")).ifEmpty { "请使用「抖音 APP」扫码验证" }
        )
    }

    /** 轮询官方扫码状态：new / scanned / confirmed / expired。confirmed 时官方已下发 sessionid。 */
    fun qrPoll(qr: HongguoOfficialQr): String {
        val body = "need_logo=false&need_short_url=false&is_frontier=true" +
            "&token=${URLEncoder.encode(qr.token, "UTF-8")}&is_new_login=1" +
            "&next=${URLEncoder.encode(BASE, "UTF-8")}"
        val resp = requestOfficial(
            "$BASE/passport/web/check_qrconnect/${passportQuery()}",
            method = "POST",
            cookie = officialCookieHeader(),
            body = body
        )
        val added = storeSetCookies(resp.setCookies)
        val data = runCatching { JSONObject(resp.body).optJSONObject("data") }.getOrNull() ?: JSONObject()
        var status = str(data.opt("status")).lowercase()
        if (added.containsKey("sessionid") && added["sessionid"]!!.isNotEmpty()) status = "confirmed"
        if (status.isEmpty()) status = when (str(data.opt("status_code"))) {
            "1" -> "confirmed"
            "2" -> "scanned"
            "3" -> "expired"
            else -> str(data.opt("status_code")).lowercase()
        }
        return status
    }

    /** 用官方网页 Cookie 校验登录态（/passport/account/info/v2/）。 */
    fun isLoggedIn(): Boolean {
        val cookie = officialCookieHeader()
        if (!cookie.contains("sessionid=")) return false
        return runCatching {
            val data = fetchJson("$BASE/passport/account/info/v2/?aid=$AID", cookie = cookie)
                .optJSONObject("data") ?: return false
            intOf(data.opt("error_code")) == 0 &&
                str(data.opt("user_id")).let { it.isNotEmpty() && it != "0" }
        }.getOrDefault(false)
    }

    /** 官方网页版「我的」：资料 / 喜欢 / 书架（追剧）/ 观看记录；拿不到如实说明。 */
    fun fetchMyData(): HongguoMyData {
        val cookie = officialCookieHeader()
        if (!cookie.contains("sessionid=")) {
            return HongguoMyData(unavailableReason = "需在红果官方网页版登录后查看")
        }
        val problems = ArrayList<String>()
        var nickname = ""
        var userId = ""
        runCatching {
            val p = fetchJson("$BASE/api/pc/profile", cookie = cookie).optJSONObject("profile") ?: JSONObject()
            nickname = firstNonEmpty(p.opt("nickname"), p.opt("nickName"), p.opt("name"))
            userId = firstNonEmpty(p.opt("userId"), p.opt("user_id"))
            if (nickname.isEmpty() && userId.isEmpty()) {
                val acc = fetchJson("$BASE/passport/account/info/v2/?aid=$AID", cookie = cookie)
                    .optJSONObject("data") ?: JSONObject()
                nickname = firstNonEmpty(acc.opt("name"))
                userId = firstNonEmpty(acc.opt("user_id"))
            }
        }.onFailure { problems += "官方资料暂不可用" }

        fun loadList(path: String, label: String, kind: String): List<HongguoMyItem> {
            val root = runCatching { fetchJson("$BASE$path?offset=0&count=50", cookie = cookie) }
                .getOrElse { problems += "$label 暂不可用"; return emptyList() }
            if (!root.optBoolean("isSuccess", true)) {
                problems += if (str(root.opt("reason")).contains("unauthenticated")) "官方登录态已过期，请重新扫码" else "$label 暂不可用"
                return emptyList()
            }
            val data = root.optJSONObject("data") ?: root
            val arr = data.optJSONArray("items")
                ?: data.optJSONArray("list")
                ?: data.optJSONArray("history")
                ?: root.optJSONArray("items")
                ?: return emptyList()
            val out = ArrayList<HongguoMyItem>()
            for (i in 0 until arr.length()) {
                val it = arr.optJSONObject(i) ?: continue
                val detail = it.optJSONObject("series_detail") ?: it.optJSONObject("series") ?: it
                val sid = firstNonEmpty(it.opt("item_id"), detail.opt("series_id"), detail.opt("seriesId"), it.opt("series_id"))
                val title = firstNonEmpty(detail.opt("series_name"), detail.opt("series_title"), it.opt("title"), it.opt("series_title"))
                if (sid.isEmpty() || title.isEmpty()) continue
                out.add(
                    HongguoMyItem(
                        id = sid,
                        title = title,
                        cover = firstNonEmpty(detail.opt("series_cover"), detail.opt("series_cover_url"), it.opt("series_cover"), it.opt("cover")),
                        subtitle = firstNonEmpty(detail.opt("episode_right_text"), it.opt("episode_right_text"), it.opt("episode"), it.opt("subtitle")),
                        kind = kind
                    )
                )
            }
            return out
        }

        val likes = loadList("/api/pc/liked-list", "我喜欢的", "喜欢")
        val bookshelf = loadList("/api/pc/bookshelf-list", "我的书架", "追剧")
        val history = loadList("/api/pc/watch-history", "观看记录", "看过")
        val seen = HashSet<String>()
        val dedupLikes = likes.filter { seen.add(it.id) }
        val seen2 = HashSet<String>()
        val dedupShelf = bookshelf.filter { seen2.add(it.id) }
        val seen3 = HashSet<String>()
        val dedupHistory = history.filter { seen3.add(it.id) }
        val reason = if (problems.isEmpty() && nickname.isEmpty() && userId.isEmpty() &&
            dedupLikes.isEmpty() && dedupShelf.isEmpty() && dedupHistory.isEmpty()
        ) "官方网页版未返回藏品与观看记录；完整收藏/历史需到红果官方 App 查看" else problems.distinct().joinToString("；")
        return HongguoMyData(nickname, userId, dedupLikes, dedupShelf, dedupHistory, reason)
    }
}
