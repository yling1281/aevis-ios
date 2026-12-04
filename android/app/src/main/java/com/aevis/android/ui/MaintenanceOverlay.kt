package com.aevis.android.ui

import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api

/**
 * 维护遮罩（2026-12-04）。
 *
 * 启动时读 `GET /v1/app/maintenance`，`enabled=true` 就**全屏盖住**（比弹窗更强的阻断，
 * 避免用户在维护期下单/发消息却结算失败）。
 *
 * 两个刻意的设计：
 * 1. **允许暂时关闭** —— 用户可能只是想看本地的历史记录；硬锁死会被骂。
 * 2. 关掉之后**留一个悬浮按钮**（[MaintenanceFab]）能再打开 —— 否则关掉就再也看不到公告，
 *    用户会以为「什么都没发生」。
 */
@Composable
fun MaintenanceOverlay(m: Api.Maintenance, onDismiss: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            // 2026-12-04：**吞掉所有触摸** —— 维护时底下任何东西都不能点。
            // 这里不是 Dialog/AlertDialog/BottomSheet，就是一个全屏 Composable 盖在最上层，
            // 连状态栏区域一起盖（MainActivity 已 enableEdgeToEdge）。
            .pointerInput(Unit) {
                awaitPointerEventScope {
                    while (true) {
                        awaitPointerEvent()
                    }
                }
            },
        contentAlignment = Alignment.Center
    ) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 34.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Box(
                Modifier.size(60.dp).clip(CircleShape).background(V2.alert.copy(alpha = 0.12f)),
                contentAlignment = Alignment.Center
            ) {
                Text("!", fontSize = 26.sp, fontWeight = FontWeight.Bold, color = V2.alert)
            }
            Spacer(Modifier.height(16.dp))
            Text(
                m.title.ifBlank { tr("服务器正在维修") },
                fontSize = 19.sp, fontWeight = FontWeight.SemiBold, color = ink,
                textAlign = TextAlign.Center
            )
            Spacer(Modifier.height(8.dp))
            Text(
                m.message.ifBlank { tr("我们正在升级服务，请稍后再来。历史记录与本地功能不受影响。") },
                fontSize = V2.tiny, lineHeight = 19.sp, textAlign = TextAlign.Center,
                color = ink.copy(alpha = 0.5f)
            )
            // 正文可能很长：给滚动，别让长公告把按钮顶出屏幕
            Spacer(Modifier.height(10.dp))
            Box(Modifier.fillMaxWidth().heightIn(max = 260.dp)) {
                Column(Modifier.verticalScroll(androidx.compose.foundation.rememberScrollState())) {
                    Text(
                        m.message.ifBlank {
                            tr("我们正在升级服务，请稍后再来。历史记录与本地功能不受影响。")
                        },
                        fontSize = V2.tiny, lineHeight = 19.sp,
                        color = ink.copy(alpha = 0.55f)
                    )
                }
            }
            if (m.endsAt.isNotBlank()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    tr("预计恢复 %s", m.endsAt), fontSize = 11.sp, color = ink.copy(alpha = 0.35f)
                )
            }
            Spacer(Modifier.height(22.dp))
            Box(
                Modifier.clip(squircle(13.dp))
                    .background(ink.copy(alpha = 0.06f))
                    .tapable { onDismiss() }
                    .padding(horizontal = 22.dp, vertical = 10.dp)
            ) {
                Text(
                    tr("我知道了"), fontSize = 13.sp, fontWeight = FontWeight.Medium,
                    color = ink.copy(alpha = 0.7f)
                )
            }
        }
    }
}

/** 关闭遮罩后残留的悬浮按钮：随时能再把维护公告打开。*/
@Composable
fun MaintenanceFab(onClick: () -> Unit) {
    Box(
        Modifier.padding(14.dp)
            .clip(CircleShape)
            .background(V2.alert.copy(alpha = 0.92f))
            .tapable { onClick() }
            .padding(horizontal = 12.dp, vertical = 8.dp)
    ) {
        Text(
            tr("维修公告"), fontSize = 11.sp, fontWeight = FontWeight.Medium, color = Color.White
        )
    }
}
