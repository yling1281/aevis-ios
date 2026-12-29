package com.aevis.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.MusicSource
import com.aevis.android.core.MusicSourcePrefs
import com.aevis.android.core.MusicSourceRuntime
import com.aevis.android.core.NeteaseAuth
import com.aevis.android.core.QqMusicAuth

/**
 * 切换音源面板（对齐 iOS 音乐页「切换音源」sheet）。
 *
 * 苹果风底部浮卡：四家音源按 iOS 同款名称与标识色排列，逐条标明
 * 「已接入 / 曲库接入中」、是否支持「我的歌单」、是否需要自登。
 * 选中会真实写 `MusicSourcePrefs` 并通知音乐页重绘；未接入的音源不会伪装成已可播放。
 */
@Composable
internal fun MusicSourceSheet(
    onClose: () -> Unit,
    onChanged: (MusicSource) -> Unit
) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val current = MusicSourcePrefs.current
    // 订阅登录态，选中后能立刻看到「已登录 / 未登录」
    NeteaseAuth.version
    QqMusicAuth.version

    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            Modifier.fillMaxSize()
                .background(Color.Black.copy(alpha = 0.32f))
                .tapable(onClick = onClose),
            contentAlignment = Alignment.BottomCenter
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .motionAppear(fromBlur = 0.dp, fromScale = 1f,
                        fromOffsetYDp = 36f, durationMillis = 280)
                    .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                    .background(frostedSheetColor())
                    .tapable {}
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = V2.gutter, vertical = 18.dp)
                    .navigationBarsPadding()
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        tr("切换音源"), fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                        color = ink
                    )
                    Spacer(Modifier.weight(1f))
                    Text(
                        tr("完成"), fontSize = 13.5.sp, fontWeight = FontWeight.Medium,
                        color = V2.accent,
                        modifier = Modifier.tapable(onClick = onClose).padding(4.dp)
                    )
                }
                Spacer(Modifier.height(8.dp))
                Text(
                    tr("选择音乐内容的来源；未接入的音源会如实标注，不会拿别家的歌冒充。"),
                    fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f), lineHeight = 16.sp
                )
                Spacer(Modifier.height(14.dp))

                V2Card(pad = 0.dp) {
                    MusicSource.values().forEachIndexed { i, s ->
                        if (i > 0) {
                            Box(
                                Modifier.fillMaxWidth().padding(start = 52.dp).height(0.6.dp)
                                    .background(ink.copy(alpha = 0.07f))
                            )
                        }
                        val on = current == s
                        val acc = MusicSourceRuntime.account(ctx, s)
                        Row(
                            Modifier.fillMaxWidth()
                                .tapable {
                                    MusicSourcePrefs.currentKey = s.key
                                    onChanged(s)
                                }
                                .padding(horizontal = 14.dp, vertical = 13.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Box(
                                Modifier.size(30.dp).clip(squircle(10.dp))
                                    .background(Color(s.colorHex).copy(alpha = 0.14f)),
                                contentAlignment = Alignment.Center
                            ) {
                                Box(
                                    Modifier.size(12.dp).clip(androidx.compose.foundation.shape.CircleShape)
                                        .background(Color(s.colorHex))
                                )
                            }
                            Spacer(Modifier.width(10.dp))
                            Column(Modifier.weight(1f)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(s.title, fontSize = 14.sp,
                                        fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                                        color = ink)
                                    Spacer(Modifier.width(6.dp))
                                    Text(
                                        if (s.ready) tr("已接入") else tr("曲库接入中"),
                                        fontSize = 10.sp,
                                        color = if (s.ready) V2.accent else ink.copy(alpha = 0.4f)
                                    )
                                }
                                Spacer(Modifier.height(2.dp))
                                val loginPart = if (s.ready && s.needsLogin) {
                                    if (acc.loggedIn) " · 已登录${acc.nickname}" else " · 需自登"
                                } else ""
                                val minePart = if (s.supportsMine) "支持我的歌单" else "不支持我的歌单"
                                Text(
                                    s.note + loginPart + "（$minePart）",
                                    fontSize = 10.5.sp, color = ink.copy(alpha = 0.5f),
                                    lineHeight = 14.sp
                                )
                            }
                            if (on) {
                                Text("✓", fontSize = 16.sp, fontWeight = FontWeight.Bold,
                                    color = V2.accent)
                            }
                        }
                    }
                }
                Spacer(Modifier.height(10.dp))
                Text(
                    "登录态仅存本机；各音源只在公开可访问范围内使用，不绕过会员或版权限制。",
                    fontSize = 10.5.sp, color = ink.copy(alpha = 0.4f), lineHeight = 15.sp
                )
            }
        }
    }
}
