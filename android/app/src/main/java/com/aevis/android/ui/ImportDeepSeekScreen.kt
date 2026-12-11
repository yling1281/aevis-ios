package com.aevis.android.ui

import androidx.compose.runtime.Composable
import com.aevis.android.R
import com.aevis.android.core.I18n.tr

/**
 * 导入 DeepSeek（2026-12-11，主页「服务」宫格新增入口）。
 *
 * 用户要的是「把 DeepSeek 那边的东西导过来」——**具体导什么（对话 / 提示词 /
 * 还是 API Key）还没定**，后台也没有对应接口，所以这一页只做占位：
 * 不摆一个能点的「选择文件」按钮（点下去没反应会被当成坏功能）。
 * 开关用 `chat`（跟聊天绑定：聊天关了，导入也没意义）。
 */
@Composable
fun ImportDeepSeekScreen(onBack: () -> Unit) {
    PlaceholderEntryScreen(
        title = tr("导入 DeepSeek"),
        icon = R.drawable.ic_import,
        onBack = onBack
    )
}
