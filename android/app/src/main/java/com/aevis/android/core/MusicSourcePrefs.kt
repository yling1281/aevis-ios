package com.aevis.android.core

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue

/**
 * 音乐音源配置（2026-12-27 新增，对齐 iOS `MusicSource` / `MusicSourceCenter` 口径）。
 *
 * 四家音源的名称与标识色与 iOS 一致（网易云红 / QQ音乐黄 / 酷狗蓝 / 汽水绿），
 * 配置落本机 SharedPreferences，切换后音乐页立刻重绘并给出真实状态。
 *
 * ⚠️ 诚实口径：安卓端目前**只接入了网易云曲库与播放链路**。选择其它三家时配置会真实保存，
 * 但页面会明确提示「该音源曲库尚未接入，当前仍展示网易云内容」—— 不把网易云的歌伪装成别家。
 */
enum class MusicSource(val key: String, val title: String, val colorHex: Long, val ready: Boolean) {
    NETEASE("netease", "网易云", 0xFFE5453C, true),
    QQ("qq", "QQ音乐", 0xFFFFC233, false),
    KUGOU("kugou", "酷狗", 0xFF2F8BFF, false),
    SODA("soda", "汽水音乐", 0xFF2BCB6E, false);

    companion object {
        fun of(key: String): MusicSource = values().firstOrNull { it.key == key } ?: NETEASE
    }
}

object MusicSourcePrefs {
    private const val P = "aevis_music_source"

    /** 供 Compose 订阅的版本号，改完配置界面立刻重组。*/
    var version by mutableIntStateOf(0)
        private set

    private fun prefs() = ChatPrefs.appCtx.getSharedPreferences(P, Context.MODE_PRIVATE)

    var currentKey: String
        get() = prefs().getString("current", MusicSource.NETEASE.key) ?: MusicSource.NETEASE.key
        set(v) {
            prefs().edit().putString("current", MusicSource.of(v).key).apply()
            version++
        }

    val current: MusicSource get() = MusicSource.of(currentKey)

    /** 多音源同时搜索（iOS 同款开关；安卓端曲库未接入前不启用聚合，仅保存用户偏好）。*/
    var multiSearch: Boolean
        get() = prefs().getBoolean("multi", false)
        set(v) {
            prefs().edit().putBoolean("multi", v).apply()
            version++
        }
}
