package com.aevis.android.core

import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 「当前环境」—— 城市 / 天气 / 时间，喂给聊天 system 提示词（1.1.120）。
 *
 * 用户报的问题：「AI 读不到天气和位置」。查下来 `ChatSettingsSheet` 里只把天气
 * **显示成一行字**，`Api.chat()` 的 system 里根本没带 —— 模型当然不知道外面在下雨。
 *
 * 设计上的三条硬约束（都是踩过的坑）：
 *   · **绝不在发消息的线程上发网络请求**：天气在后台线程预热进 [Snapshot] 缓存，
 *     [envText] 只是拼字符串，微秒级；
 *   · **天气请求 ≤2s**：走 `Api.weather(quick = true)`（连接/读取/整体都是 2s 硬超时）；
 *   · **拿不到就兜底南昌并标注**：定位没授权 / 反查失败 → 按南昌估算，
 *     文案里写「按南昌估算」，**不装作知道用户在哪儿**（跟 iOS 同口径）。
 */
object RealityEnv {

    /** 定位/反查全挂时的兜底城市 —— 团队约定的默认（南昌）。*/
    private const val FALLBACK_CITY = "南昌"
    private const val FALLBACK_LAT = 28.6820
    private const val FALLBACK_LON = 115.8570

    /** 天气缓存 10 分钟：够新，又不会每发一条消息都打一次接口。*/
    private const val TTL_MS = 10 * 60 * 1000L

    private var ctxRef: Context? = null
    private val busy = AtomicBoolean(false)

    /** 最近一次环境快照。`null` = 还没成功预热过。*/
    @Volatile
    private var snap: Snapshot? = null

    data class Snapshot(
        val city: String,
        /** true = 没定位到，按南昌估算（文案里要标出来）。*/
        val guessed: Boolean,
        val desc: String,
        val temp: String,
        val at: Long
    )

    fun init(ctx: Context) {
        ctxRef = ctx.applicationContext
    }

    /** 现在时间（本地时区，`yyyy-MM-dd HH:mm`）。*/
    fun nowText(): String =
        runCatching { SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault()).format(Date()) }
            .getOrDefault("")

    /**
     * 拼「当前环境」那一行（**只读缓存，绝不出网**）。没有天气时也至少给城市和时间。
     * 现实感知关掉时返回空串（调用方拼进 system 前先判空）。
     */
    fun envText(): String {
        if (!ChatPrefs.realityAware) return ""
        val s = snap
        val city = s?.city?.takeIf { it.isNotBlank() } ?: run {
            ChatPrefs.city.trim().ifEmpty { FALLBACK_CITY }
        }
        val guessed = s?.guessed ?: ChatPrefs.city.isBlank()
        val sb = StringBuilder()
        sb.append("当前环境：")
        sb.append(city)
        if (guessed) sb.append("（按南昌估算）")
        val desc = s?.desc.orEmpty()
        val temp = s?.temp.orEmpty()
        if (desc.isNotBlank()) sb.append("，").append(desc)
        if (temp.isNotBlank()) sb.append("，").append(temp).append("℃")
        sb.append("。")
        val now = nowText()
        if (now.isNotBlank()) sb.append("现在时间：").append(now).append("。")
        return sb.toString()
    }

    /**
     * 2026-12-19：主页天气胶囊文案 —— 优先「天气 + 温度」（天气 API 的原始数据），
     * 没有天气就退回城市名；都拿不到返回空串（胶囊不显示，不编造）。
     */
    fun weatherChip(): String {
        val s = snap
        val desc = s?.desc.orEmpty().trim()
        val temp = s?.temp.orEmpty().trim()
        val city = s?.city?.takeIf { it.isNotBlank() } ?: ChatPrefs.city.trim()
        return when {
            desc.isNotEmpty() && temp.isNotEmpty() -> "$desc ${temp}℃"
            desc.isNotEmpty() -> "$desc $city".trim()
            temp.isNotEmpty() -> "$city ${temp}℃".trim()
            city.isNotEmpty() -> city
            else -> ""
        }
    }

    /**
     * 后台预热（在 IO 线程调）。过期才真发请求；已经在刷新就直接返回。
     * **永不抛异常、永不阻塞调用方**。
     */
    fun refreshIfStale() {
        val s = snap
        if (s != null && System.currentTimeMillis() - s.at < TTL_MS) return
        if (!busy.compareAndSet(false, true)) return
        try {
            val ctx = ctxRef ?: return
            val cityPref = ChatPrefs.city.trim()
            var city = cityPref
            var lat: Double? = null
            var lon: Double? = null
            var guessed = false

            if (city.isNotBlank()) {
                // 用户在设置里填过城市：用它（反查经纬度失败就按南昌，但仍标估算）
                val p = geocodeName(ctx, city)
                if (p != null) { lat = p.first; lon = p.second }
            } else {
                // 没填：试本机最后已知位置（没授权 / 没定位过 → 直接落兜底）
                val p = lastKnown(ctx)
                if (p != null) {
                    lat = p.first; lon = p.second
                    city = cityOf(ctx, p.first, p.second).ifBlank { "当前位置" }
                }
            }
            if (lat == null || lon == null) {
                lat = FALLBACK_LAT; lon = FALLBACK_LON
                if (city.isBlank()) { city = FALLBACK_CITY; guessed = true }
            }

            val w = runCatching { com.aevis.android.data.Api.weather(lat!!, lon!!, quick = true) }
                .getOrNull()
            val temp = when {
                w == null -> snap?.temp.orEmpty()
                w.temp == w.temp.toInt().toDouble() -> w.temp.toInt().toString()
                else -> "%.1f".format(Locale.US, w.temp)
            }
            snap = Snapshot(
                city = city.ifBlank { FALLBACK_CITY },
                guessed = guessed,
                desc = w?.desc ?: snap?.desc.orEmpty(),
                temp = temp,
                at = System.currentTimeMillis()
            )
        } catch (e: Throwable) {
            // 环境信息只是锦上添花，任何失败都不该影响聊天
        } finally {
            busy.set(false)
        }
    }

    private fun geocodeName(ctx: Context, name: String): Pair<Double, Double>? = runCatching {
        @Suppress("DEPRECATION")
        val list = android.location.Geocoder(ctx, Locale.getDefault()).getFromLocationName(name, 1)
        val a = list?.firstOrNull() ?: return@runCatching null
        a.latitude to a.longitude
    }.getOrNull()

    private fun cityOf(ctx: Context, lat: Double, lon: Double): String = runCatching {
        @Suppress("DEPRECATION")
        val list = android.location.Geocoder(ctx, Locale.getDefault()).getFromLocation(lat, lon, 1)
        val a = list?.firstOrNull() ?: return@runCatching ""
        // 中文地名优先市/区，安卓只给 locality / subAdminArea 这类字段
        a.locality ?: a.subAdminArea ?: a.adminArea ?: ""
    }.getOrDefault("")

    /** 本机最后已知坐标（不注册监听、不耗电）。没授权返回 null。*/
    private fun lastKnown(ctx: Context): Pair<Double, Double>? = runCatching {
        val ok = ctx.checkSelfPermission(android.Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            ctx.checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        if (!ok) return@runCatching null
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            ?: return@runCatching null
        val loc = listOf(
            LocationManager.NETWORK_PROVIDER,
            LocationManager.GPS_PROVIDER,
            LocationManager.PASSIVE_PROVIDER
        ).firstNotNullOfOrNull { p -> runCatching { lm.getLastKnownLocation(p) }.getOrNull() }
            ?: return@runCatching null
        loc.latitude to loc.longitude
    }.getOrNull()
}
