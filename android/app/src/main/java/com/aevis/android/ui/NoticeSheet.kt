package com.aevis.android.ui

import android.content.Context
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.aevis.android.data.Api
import kotlinx.coroutines.delay

/**
 * 「重要公告」底部卡片（2026-12-12）。
 *
 * 用户原话：「就是别人的 APP 的公告，人家还可以在后台限制一定要强制看多少秒才能关闭」
 * + 「人家这种磨砂玻璃你做不了吗？」—— 所以这里刻意**不是**黑幕 + 白卡片：
 *
 * 1. **背景是模糊后的页面**：Dialog 窗口是全屏透明的，铺的就是 [AppBackdropCache.blurred]
 *    （页面背景的预模糊版，1/8 缩放大回来，静态一次，滚动不掉帧），
 *    上面只压一层 alpha 0.12 的暗色（用户明确否掉了 0.5 的黑幕）。
 * 2. **卡片是 [GlassSurface]**：它按自己在屏幕上的位置偏移绘制同一张预模糊图，
 *    所以透出来的是「卡片背后那一块背景」，不是半透白 —— 这是工程里的真磨砂。
 * 3. **强制阅读**：`minReadSec > 0` 时「确定」按钮先灰着、每秒减一，归零才亮。
 *    计时器写在 `LaunchedEffect(version)` 里，弹窗一关协程就跟着取消，不用手动 stop。
 *
 * 已读判重在调用方（[noticeSeenVersion] / [markNoticeSeen]），这里只管画 + 倒计时。
 */
@Composable
fun NoticeSheet(notice: Api.AppNotice, onDismiss: () -> Unit) {
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val minRead = notice.minReadSec.coerceAtLeast(0)

    // 剩余秒：随公告版本重置；0 = 可以立刻关
    var remain by remember(notice.version) { mutableIntStateOf(minRead) }
    // 归零后点击 / 返回键才放行
    val canClose = remain <= 0

    LaunchedEffect(notice.version) {
        for (i in minRead downTo 1) {
            delay(1000)
            remain = i - 1
        }
    }

    Dialog(
        // 只有倒计时结束才允许「返回键/点外部」关掉 —— 强制阅读就得真强制
        onDismissRequest = { if (canClose) onDismiss() },
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            dismissOnBackPress = canClose,
            dismissOnClickOutside = false
        )
    ) {
        Box(Modifier.fillMaxSize()) {
            // ── 背景层：模糊后的页面（没有自定义背景时退回主题底色，别透出对话框后的黑）
            val blurred = AppBackdropCache.blurred
            if (blurred != null) {
                Image(
                    bitmap = blurred.asImageBitmap(),
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize()
                )
            } else {
                Box(
                    Modifier.fillMaxSize()
                        .background(if (dark) Color(0xFF16151A) else Color(0xFFFAF7F1))
                )
            }
            // 很淡的一层暗色：够分出层次，又看得见后面的色块（用户要的就是"透出来"）
            // 2026-12-12：不再是「啪一下黑」—— 从 0 压到 0.12 用 180ms。
            // 用 graphicsLayer.alpha 承载（deferred read），不因每帧改 alpha 而重组。
            val scrim = remember { Animatable(0f) }
            LaunchedEffect(Unit) {
                scrim.animateTo(0.12f, tween(180, easing = Motion.easeOut))
            }
            Box(
                Modifier.fillMaxSize()
                    .graphicsLayer { alpha = scrim.value }
                    .background(Color.Black.copy(alpha = 0.12f))
            )

            // ── 卡片：从底部升起的一整块，上方留出约 1/3 看背景
            Column(
                Modifier.fillMaxSize()
                    .padding(horizontal = 14.dp)
                    .navigationBarsPadding(),
                verticalArrangement = Arrangement.Bottom
            ) {
                GlassSurface(
                    dark = dark,
                    corner = 28.dp,
                    // 2026-12-12：进场统一「糊 → 清」+ 轻微上浮 / 放大，
                    // 弹层整体像从背景里对焦出来，而不是硬贴上。
                    modifier = Modifier.fillMaxWidth().motionAppear(
                        fromBlur = 18.dp, fromScale = 0.96f,
                        fromOffsetYDp = 16f, durationMillis = 280
                    )
                ) {
                    Column(Modifier.padding(horizontal = 20.dp, vertical = 18.dp)) {
                        // 顶部中间那条短横线（sheet 的手柄，只做视觉暗示，不拖拽）
                        Box(
                            Modifier.align(Alignment.CenterHorizontally)
                                .width(36.dp).height(4.dp)
                                .background(ink.copy(alpha = 0.18f), squircle(2.dp))
                        )
                        Spacer(Modifier.height(16.dp))

                        // ① 猫头线稿  ② 标题 + 时间
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            AevisMascotMark(
                                size = 40.dp,
                                tint = ink.copy(alpha = 0.80f)
                            )
                            Spacer(Modifier.width(12.dp))
                            Column(Modifier.weight(1f)) {
                                Text(
                                    notice.title.ifBlank { "重要公告" },
                                    fontSize = 17.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = ink
                                )
                                Spacer(Modifier.height(3.dp))
                                Text(
                                    noticeTime(notice.updatedAt),
                                    fontSize = 11.5.sp,
                                    color = ink.copy(alpha = 0.42f)
                                )
                            }
                        }

                        Spacer(Modifier.height(14.dp))

                        // ③ 正文（纯文本；`\n\n` 分段，段间空 10dp；太长就滚动）
                        Column(
                            Modifier.fillMaxWidth()
                                .heightIn(max = 360.dp)
                                .verticalScroll(rememberScrollState())
                        ) {
                            val paras = notice.body
                                .split(Regex("\\n\\s*\\n"))
                                .map { it.trim() }
                                .filter { it.isNotEmpty() }
                            if (paras.isEmpty()) {
                                Text(
                                    notice.body.trim(),
                                    fontSize = 14.5.sp, lineHeight = 22.sp,
                                    color = ink.copy(alpha = 0.72f)
                                )
                            } else {
                                paras.forEachIndexed { i, p ->
                                    if (i > 0) Spacer(Modifier.height(10.dp))
                                    Text(
                                        p,
                                        fontSize = 14.5.sp, lineHeight = 22.sp,
                                        color = ink.copy(alpha = 0.72f)
                                    )
                                }
                            }
                        }

                        Spacer(Modifier.height(18.dp))

                        // ④ 通栏按钮：倒计时没走完就灰着，文字带上剩余秒数
                        Box(
                            Modifier.fillMaxWidth()
                                .height(50.dp)
                                .background(
                                    V2.accentDeep.copy(alpha = if (canClose) 1f else 0.35f),
                                    squircle(14.dp)
                                )
                                .tapable(enabled = canClose) { onDismiss() },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                if (canClose) "确定" else "确定（${remain}s）",
                                fontSize = 15.sp,
                                fontWeight = FontWeight.Medium,
                                color = Color.White
                            )
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
            }
        }
    }
}

/** 公告时间的小灰字：`2026-12-12T10:00:00Z` → `2026-12-12 10:00`；认不出来就原样返回。*/
private fun noticeTime(raw: String): String {
    val s = raw.trim()
    if (s.isEmpty()) return ""
    val t = s.replace('T', ' ')
    return if (t.length >= 16) t.substring(0, 16) else t
}

/**
 * 上次看过的公告版本（`SharedPreferences` 键 `aevis_notice_seen_version`）。
 * 跟着 Api 的 `aevis` prefs 文件走，卸载/清数据一起清。
 */
fun noticeSeenVersion(ctx: Context): String =
    ctx.getSharedPreferences("aevis", Context.MODE_PRIVATE)
        .getString("aevis_notice_seen_version", "").orEmpty()

/** 记下已读版本。传空 = 什么都没记（调用方用 version，空了退回 id）。*/
fun markNoticeSeen(ctx: Context, version: String) {
    if (version.isBlank()) return
    ctx.getSharedPreferences("aevis", Context.MODE_PRIVATE)
        .edit().putString("aevis_notice_seen_version", version).apply()
}
