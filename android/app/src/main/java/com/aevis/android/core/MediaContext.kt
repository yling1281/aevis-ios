package com.aevis.android.core

/**
 * 一起听 / 一起看 的「共同媒体上下文」（2026-12-25）。
 *
 * 开始一起听 / 一起看时由页面写入当前内容摘要（不是标题+进度，是「大概在讲什么」）；
 * ChatScreenRebuild 发消息时把它拼进 system prompt，AI 就能以角色口吻一起聊。
 */
object MediaContext {

    @Volatile
    var kind: String = ""      // "listen" | "watch" | ""
    @Volatile
    var title: String = ""
    @Volatile
    var detail: String = ""    // 当前内容摘要（歌词/字幕/画面摘要）
    @Volatile
    var updatedAt: Long = 0L

    fun update(kind: String, title: String, detail: String) {
        this.kind = kind
        this.title = title
        this.detail = detail
        this.updatedAt = System.currentTimeMillis()
    }

    fun clear() {
        kind = ""
        title = ""
        detail = ""
        updatedAt = 0L
    }

    /** 拼进 system prompt 的一行；没有上下文时返回 null。 */
    fun promptLine(): String? {
        if (kind.isBlank()) return null
        val what = if (kind == "listen") "一起听音乐" else "一起看视频"
        val sb = StringBuilder("【你们此刻正在$what")
        if (title.isNotBlank()) sb.append("：《$title》")
        sb.append("。")
        if (detail.isNotBlank()) sb.append("你看到/听到的内容大概是：$detail ")
        sb.append("请以你的角色口吻、像情侣一样接着这个内容跟用户聊，不要假装不知道。】")
        return sb.toString()
    }
}
