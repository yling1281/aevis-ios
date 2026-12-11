package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr

/**
 * 表情包（2026-12-11，主页「服务」宫格新增入口）。
 *
 * 用户：「有些功能可以在主页那个服务那里去加」。这一页**还没有内容**，
 * 所以故意只画图标 + 一句「正在接入，稍后开放」：
 *   · 不给假的表情包网格（假数据点下去是死按钮，比空页面更糟）；
 *   · 不给假按钮（"立即下载"点了没反应会被当成 bug）。
 * 真正的表情包列表在广场「表情包」段（`/v1/emoji/list`），这里等后端出独立接口再接。
 */
@Composable
fun EmojiPackScreen(onBack: () -> Unit) {
    PlaceholderEntryScreen(
        title = tr("表情包"),
        icon = R.drawable.ic_row_emoji,
        onBack = onBack
    )
}

/**
 * 占位页骨架（表情包 / 邀请好友 / 宣传活动 / 导入 DeepSeek 共用）。
 *
 * 只做三件事：能进、能返回（含系统返回键）、说明白「还没接」。
 * 不放任何假数据 / 假按钮。`icon` 用现有 `res/drawable` 里的线性图标。
 */
@Composable
internal fun PlaceholderEntryScreen(
    title: String,
    icon: Int,
    onBack: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    BackHandler { onBack() }
    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        Row(
            Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                Modifier.size(44.dp).clip(CircleShape).tapable { onBack() },
                contentAlignment = Alignment.Center
            ) {
                Text("‹", fontSize = 26.sp, color = ink.copy(alpha = 0.75f))
            }
            Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = ink)
        }
        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Box(
                    Modifier.size(64.dp).clip(squircle(20.dp))
                        .background(ink.copy(alpha = 0.05f)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        painterResource(icon), null,
                        tint = ink.copy(alpha = 0.55f), modifier = Modifier.size(28.dp)
                    )
                }
                Spacer(Modifier.height(14.dp))
                Text(
                    tr("正在接入，稍后开放"),
                    fontSize = 14.sp, fontWeight = FontWeight.Medium,
                    color = ink.copy(alpha = 0.6f)
                )
            }
        }
    }
}
