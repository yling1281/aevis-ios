package com.aevis.android.ui

import androidx.compose.runtime.Composable
import com.aevis.android.R
import com.aevis.android.core.I18n.tr

/**
 * 宣传活动（2026-12-11，主页「服务」宫格新增入口）。
 *
 * 跟增长页（`growth`）是两个东西：增长页是签到 / 客服 / 群链接这类「日常入口」，
 * 这里是**运营活动**（限时折扣、节日活动）。活动列表要走后台配置，
 * 目前没有接口，所以先占位 —— 不写假活动、不给假倒计时。
 * 开关沿用 `growth`（活动与增长同属运营侧，后台关掉增长就一起收起来）。
 */
@Composable
fun PromotionScreen(onBack: () -> Unit) {
    PlaceholderEntryScreen(
        title = tr("宣传活动"),
        icon = R.drawable.ic_row_bolt,
        onBack = onBack
    )
}
