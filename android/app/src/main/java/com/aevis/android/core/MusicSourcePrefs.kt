package com.aevis.android.core

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue

/**
 * 音乐音源配置（对齐 iOS `MusicSource` / `MusicSourceCenter` 口径）。
 *
 * 四家音源的名称与标识色与 iOS 一致（网易云红 / QQ音乐黄 / 酷狗蓝 / 汽水绿），
 * 配置落本机 SharedPreferences，切换后音乐页立刻重绘并给出真实状态。
 *
 * 诚实口径：
 *  · 网易云 / QQ音乐已接真曲库与播放链路（用户自登，登录态只存本机）；
 *  · 酷狗 / 汽水尚未接入，仍标「曲库接入中」，绝不拿别家的歌冒充。
 */
enum class MusicSource(
    val key: String,
    val title: String,
    val colorHex: Long,
    val ready: Boolean,
    val needsLogin: Boolean = true,
    val supportsMine: Boolean = false,
    val note: String = ""
) {
    NETEASE(
        "netease", "网易云", 0xFFE5453C, true,
        needsLogin = true, supportsMine = true,
        note = "搜索 / 播放 / 我的歌单；需自登网易云"
    ),
    QQ(
        "qq", "QQ音乐", 0xFFFFC233, true,
        needsLogin = true, supportsMine = true,
        note = "搜索 / 播放 / 我的歌单；需自登 QQ 音乐"
    ),
    KUGOU(
        "kugou", "酷狗", 0xFF2F8BFF, false,
        needsLogin = true, supportsMine = false,
        note = "曲库接入中，暂不支持搜索与歌单"
    ),
    SODA(
        "soda", "汽水音乐", 0xFF2BCB6E, false,
        needsLogin = true, supportsMine = false,
        note = "曲库接入中，暂不支持搜索与歌单"
    );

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
            prefs().edit().putString("current", MusicSource.of(v).key).commit()
            version++
        }

    val current: MusicSource get() = MusicSource.of(currentKey)

    /** 多音源同时搜索（预留开关；当前仅已接入音源参与聚合）。*/
    var multiSearch: Boolean
        get() = prefs().getBoolean("multi", false)
        set(v) {
            prefs().edit().putBoolean("multi", v).apply()
            version++
        }
}
