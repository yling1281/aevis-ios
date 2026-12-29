package com.aevis.android.core

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/**
 * 红果短剧官网公开页面客户端（2026-12-30，与 iOS `HongguoView.swift` / `HongguoClient.swift` 同源同口径）。
 *
 * 数据源只有红果短剧官网 https://hongguoduanju.com 的服务端渲染页面 `_ROUTER_DATA`：
 *   · 首页 `/?tab=home` → `loaderData.page.homeSections`（推荐 / 热播真人剧 / 漫剧 / AI 剧）
 *   · 详情 `/detail?series_id=` → `loaderData.detail_page.seriesDetail` + `seriesSocialInfo`
 *   · 试看视频 `/video/public/<vid>/360p.mp4`（由详情的 `vid_list` 拼出）
 *
 * 不编数据、不伪造接口：官网搜索接口有签名风控，这里不提供搜索请求。
 * 官网网页端只开放少量试看集，全集需到红果短剧官方 App。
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
    val mp4: String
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

class HongguoException(message: String) : Exception(message)

object HongguoClient {
    const val BASE = "https://hongguoduanju.com"
    /** 移动 Safari UA —— 官网按 UA 返回手机版 SSR，结构更稳定（与 iOS 完全一致）。 */
    const val UA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 " +
            "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    fun videoUrl(vid: String): String = "$BASE/video/public/$vid/360p.mp4"

    /** 阻塞抓 HTML；仅接受 2xx，超时 15s / 25s。 */
    fun fetchHtml(url: String, referer: String = "$BASE/"): String {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 15_000
            readTimeout = 25_000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", UA)
            setRequestProperty("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
            setRequestProperty("Accept-Language", "zh-CN,zh;q=0.9")
            setRequestProperty("Referer", referer)
        }
        return try {
            val status = conn.responseCode
            if (status !in 200..299) {
                throw HongguoException("红果短剧暂时连不上：服务器返回 $status")
            }
            val stream = conn.inputStream ?: throw HongguoException("红果短剧暂时连不上：响应为空")
            stream.bufferedReader(Charsets.UTF_8).use { it.readText() }
        } catch (e: HongguoException) {
            throw e
        } catch (e: IOException) {
            throw HongguoException("红果短剧暂时连不上：${e.message ?: "网络异常"}")
        } finally {
            runCatching { conn.disconnect() }
        }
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

    /** 首页热播短剧（全部 / 真人 / 漫剧 / AI 剧四个分栏，与 iOS `fetchHome` 同口径）。 */
    fun fetchHome(): List<HongguoDrama> {
        val root = routerData(fetchHtml("$BASE/?tab=home", "$BASE/"))
        val sections = root.optJSONObject("loaderData")
            ?.optJSONObject("page")
            ?.optJSONArray("homeSections")
            ?: throw HongguoException("红果短剧页面解析失败：没找到首页推荐列表")
        val out = ArrayList<HongguoDrama>()
        val seen = HashSet<String>()
        for (s in 0 until sections.length()) {
            val sec = sections.optJSONObject(s) ?: continue
            val key = str(sec.opt("tab_type"))
            val name = str(sec.opt("tab_name"))
            val rows = sec.optJSONArray("video_list") ?: continue
            for (r in 0 until rows.length()) {
                val row = rows.optJSONObject(r) ?: continue
                val sid = str(row.opt("series_id"))
                if (sid.isEmpty()) continue
                if (!seen.add("$key|$sid")) continue
                val title = str(row.opt("series_title"))
                if (title.isEmpty()) continue
                val tags = ArrayList<String>()
                looseArray(row.opt("category_list"))?.let { arr ->
                    for (k in 0 until arr.length()) {
                        val t = str(arr.optJSONObject(k)?.opt("name"))
                        if (t.isNotEmpty()) tags.add(t)
                    }
                }
                out.add(
                    HongguoDrama(
                        id = sid,
                        title = title,
                        cover = str(row.opt("series_cover")),
                        episodeCount = intOf(row.opt("episode_cnt")),
                        episodeRightText = str(row.opt("episode_right_text")),
                        intro = str(row.opt("series_intro")),
                        tags = tags,
                        categoryName = if (name.isEmpty()) "热播短剧" else name,
                        categoryKey = if (key.isEmpty()) "all" else key
                    )
                )
            }
        }
        if (out.isEmpty()) throw HongguoException("红果短剧首页今天没返回剧目，稍后再试")
        return out
    }

    /** 详情 + 官网公开可试看集（与 iOS `fetchDetail` 同口径）。 */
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
        val episodes = ArrayList<HongguoEpisode>()
        looseArray(sd.opt("vid_list"))?.let { arr ->
            for (i in 0 until arr.length()) {
                val vid = str(arr.opt(i))
                if (vid.isNotEmpty()) {
                    episodes.add(HongguoEpisode(index = i + 1, vid = vid, mp4 = videoUrl(vid)))
                }
            }
        }
        return HongguoDramaDetail(
            seriesID = seriesID,
            name = str(sd.opt("series_name")),
            cover = str(sd.opt("series_cover")),
            intro = str(sd.opt("series_intro")),
            tags = tags,
            episodeCount = intOf(sd.opt("episode_cnt")),
            accessibleCount = intOf(sd.opt("accessible_episode_cnt")),
            episodes = episodes,
            rating = str(social.opt("rating")),
            hotText = str(hot.opt("text")),
            rankLabel = str(social.opt("rank_label")),
            likeCount = intOf(social.opt("series_like_count")),
            favoriteCount = intOf(social.opt("series_favorite_count"))
        )
    }
}
