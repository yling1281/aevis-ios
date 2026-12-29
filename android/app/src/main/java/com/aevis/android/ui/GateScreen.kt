package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.Gate
import com.aevis.android.core.I18n.tr

/**
 * 门禁 / 维护拦截页（2026-11-29 建，2026-12-30 调整用途）。
 *
 * 冷启动首屏最多停 2.5 秒就自动放行，正常有本地签名缓存时根本不会显示这一页；
 * 它现在主要负责「服务端明确维护 / 封禁」时的整页拦截，以及首次安装极短的等待态。
 *
 * 四种态：
 * - [Gate.State.CHECKING]：转圈（首屏 ≤2.5 秒）
 * - [Gate.State.NEED_NETWORK]：断网 / 超时 → 重试（已进门时不会弹）
 * - [Gate.State.BLOCKED]：服务端明确 `allow=false`（封禁）→ 显示服务端原话
 * - [Gate.State.MAINTENANCE]：服务端 `maintenance=true` → **整页维修拦截**（2026-12-05）
 *
 * 维护页的三条硬规矩（对齐 iOS 2.37）：
 * 1. **不能返回** —— 消费系统返回键，退不出这一页（只能退出 App 本身）；
 * 2. **不能下拉关闭** —— 页面根本没有可关闭的手势，只有「重试」；
 * 3. **「我知道了」只换一句提示**，不退出、不放行；维护关掉之后点「重试」才进门。
 */
@Composable
fun GateScreen(
    state: Gate.State,
    message: String,
    onRetry: () -> Unit,
    title: String = "",
    endsAt: String = ""
) {
    val ink = MaterialTheme.colorScheme.onSurface

    // 维护页：吞掉返回键（不 return，系统就会去 finish 这个 Activity）。
    BackHandler(enabled = state == Gate.State.MAINTENANCE) { /* 维护期间不许退 */ }

    if (state == Gate.State.MAINTENANCE) {
        MaintenanceGate(title = title, message = message, endsAt = endsAt, onRetry = onRetry)
        return
    }

    val head = when (state) {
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
                head,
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
                        color = Color.White
                    )
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    tr("正在后台同步云端配置，断网时先使用本地缓存"),
                    fontSize = 11.sp,
                    color = ink.copy(alpha = 0.32f)
                )
            }
        }
    }
}

/**
 * 维修页（2026-12-05）。整页、不可关、只有「重试」。
 *
 * 「我知道了」点完只把下面那行灰字换成一句更硬的提示 —— 刻意**不退出**：
 * 维护期间放人进门只会让他在下单/发消息时结算失败，体验更差。
 */
@Composable
private fun MaintenanceGate(
    title: String,
    message: String,
    endsAt: String,
    onRetry: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    var acked by remember { mutableStateOf(false) }

    PageBackdrop {
        Column(
            Modifier.fillMaxSize().padding(horizontal = 32.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center
        ) {
            Box(
                Modifier.size(64.dp).clip(CircleShape).background(V2.alert.copy(alpha = 0.12f)),
                contentAlignment = Alignment.Center
            ) {
                Text("!", fontSize = 28.sp, fontWeight = FontWeight.Bold, color = V2.alert)
            }
            Spacer(Modifier.height(18.dp))
            Text(
                title.ifBlank { tr("服务器正在维修") },
                fontSize = 19.sp, fontWeight = FontWeight.SemiBold, color = ink,
                textAlign = TextAlign.Center
            )
            Spacer(Modifier.height(10.dp))

            // 公告可能很长：给一个带高度上限的滚动区，别把「重试」顶出屏幕。
            Box(Modifier.fillMaxWidth().heightIn(max = 300.dp)) {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    Text(
                        message.ifBlank { tr("我们正在升级服务，请稍后再来。") },
                        fontSize = V2.tiny, lineHeight = 19.sp,
                        textAlign = TextAlign.Center, color = ink.copy(alpha = 0.55f),
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            }
            if (endsAt.isNotBlank()) {
                Spacer(Modifier.height(8.dp))
                Text(
                    tr("预计恢复 %s", endsAt), fontSize = 11.sp, color = ink.copy(alpha = 0.35f)
                )
            }

            Spacer(Modifier.height(24.dp))
            Box(
                Modifier.widthIn(min = 140.dp)
                    .clip(squircle(13.dp))
                    .background(V2.accent)
                    .tapable { onRetry() }
                    .padding(horizontal = 28.dp, vertical = 11.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    tr("重试"), fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold, color = Color.White
                )
            }
            Spacer(Modifier.height(14.dp))
            // 「我知道了」——只换提示，不退出
            Box(
                Modifier.clip(squircle(11.dp))
                    .background(ink.copy(alpha = 0.05f))
                    .tapable { acked = true }
                    .padding(horizontal = 18.dp, vertical = 8.dp)
            ) {
                Text(
                    tr("我知道了"), fontSize = 12.5.sp,
                    color = ink.copy(alpha = 0.6f)
                )
            }
            Spacer(Modifier.height(10.dp))
            Text(
                if (acked) tr("维护期间无法进入，完成后点「重试」")
                else tr("维护结束后点「重试」即可进入"),
                fontSize = 11.sp, color = ink.copy(alpha = 0.32f), textAlign = TextAlign.Center
            )
        }
    }
}
