package com.aevis.android.ui

import androidx.compose.runtime.Composable
import com.aevis.android.R
import com.aevis.android.core.I18n.tr

/**
 * 邀请好友（2026-12-11，主页「服务」宫格新增入口）。
 *
 * 后端**已经有**邀请码活动（`backend-growth`：邀请码注册校验 + 活动配置），
 * 但端上还没有一个「我的邀请码 / 已邀请几人 / 奖励到账」的接口，
 * 所以这里先落占位页（[PlaceholderEntryScreen]）：
 * 不编邀请码、不编奖励数字。开关注册中心开关 `invite` 关掉时入口整格不出现。
 * 接上接口后把 `PlaceholderEntryScreen` 换成真实页面即可。
 */
@Composable
fun InviteScreen(onBack: () -> Unit) {
    PlaceholderEntryScreen(
        title = tr("邀请好友"),
        icon = R.drawable.ic_row_addfriend,
        onBack = onBack
    )
}
