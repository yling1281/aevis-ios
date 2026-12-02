package com.aevis.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.Gate
import com.aevis.android.core.I18n.tr

/**
 * 启动门禁占位页（2026-11-29，空壳 App 第一屏）。
 *
 * 只要 [Gate.check] 没给出 `ALLOW`，用户就停在这里 —— **进不去任何业务页**：
 * 没有缓存直进、没有离线兜底、没有 deep link 旁路。
 *
 * 三种态：
 * - [Gate.State.CHECKING]：转圈（冷启动那 0.2–2 秒）
 * - [Gate.State.NEED_NETWORK]：断网 / 超时 / 签名不过 → 「需要联网」+ 重试
 * - [Gate.State.BLOCKED]：服务端明确 `allow=false`（维护 / 封禁）→ 显示服务端原话
 *
 * 为什么不留「先进去再说」：门禁的意义就是**没有旁路**。留一条，这套空壳就白做了。
 */
@Composable
fun GateScreen(
    state: Gate.State,
    message: String,
    onRetry: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val title = when (state) {
        Gate.State.BLOCKED -> tr("暂时无法使用")
        Gate.State.NEED_NETWORK -> tr("需要联网")
        else -> tr("正在连接")
    }
    val hint = when (state) {
        Gate.State.BLOCKED -> message.ifBlank { tr("服务正在维护，请稍后再试") }
        Gate.State.NEED_NETWORK ->
            message.ifBlank { tr("连不上服务器，请检查网络后重试") }
        else -> tr("正在校验版本与配置…")
    }

    PageBackdrop {
        Column(
            Modifier.fillMaxSize().padding(horizontal = 34.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center
        ) {
            // 图标位：一个很淡的圆 + 状态字，不引入新资源，免得又漏打包
            Box(
                Modifier.size(64.dp).clip(CircleShape)
                    .background(ink.copy(alpha = 0.05f)),
                contentAlignment = Alignment.Center
            ) {
                if (state == Gate.State.CHECKING) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(22.dp),
                        strokeWidth = 2.dp,
                        color = V2.accent
                    )
                } else {
                    Text(
                        if (state == Gate.State.BLOCKED) "!" else "…",
                        fontSize = 26.sp,
                        fontWeight = FontWeight.Medium,
                        color = ink.copy(alpha = 0.35f)
                    )
                }
            }

            Spacer(Modifier.height(18.dp))
            Text(
                title,
                fontSize = 19.sp,
                fontWeight = FontWeight.SemiBold,
                color = ink
            )
            Spacer(Modifier.height(8.dp))
            Text(
                hint,
                fontSize = V2.tiny,
                lineHeight = 19.sp,
                textAlign = TextAlign.Center,
                color = ink.copy(alpha = 0.5f)
            )

            if (state != Gate.State.CHECKING) {
                Spacer(Modifier.height(22.dp))
                Box(
                    Modifier
                        .widthIn(min = 120.dp)
                        .clip(squircle(13.dp))
                        .background(V2.accent)
                        .tapable { onRetry() }
                        .padding(horizontal = 26.dp, vertical = 11.dp)
                ) {
                    Text(
                        tr("重试"),
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = androidx.compose.ui.graphics.Color.White
                    )
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    tr("启动需要联网校验，断网时无法进入"),
                    fontSize = 11.sp,
                    color = ink.copy(alpha = 0.32f)
                )
            }
        }
    }
}
