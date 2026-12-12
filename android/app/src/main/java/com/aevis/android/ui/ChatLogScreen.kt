package com.aevis.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/**
 * 对话日志看板（2026-12-04，对标 iOS 的日志页）。
 *
 * 结构（按用户给的图）：
 *   ① 今天 / 近 7 天 / 近 30 天 / 全部（默认近 7 天）
 *   ② 使用统计 2×2：轮数（副行失败数）/ 常用模型（占 X%）/ Token（每轮约 X）/ 墨点（每轮约 X）
 *   ③ 消耗趋势：按天柱状（今天高亮）
 *   ④ 模型占比：横向堆叠条 + 逐行「色点 + 模型 + N 轮 + X%」
 *   ⑤ 每轮日志：搜索 request_id + 角色/模型/状态筛选 + 按日期分组
 *
 * 口径（team-lead 用真实数据核过，别自己想）：
 * - 轮数据用 `rounds`，**不按条数除 2**（user 行 tokens 恒 0）；
 * - 历史行 `tokens=0` → 显示「—」，不是 `0 tokens`；`model` 空 → 「未记录」；
 * - `bars` 固定 16 段，按本行最大值归一化画彩条；
 * - 切范围**每次都请求**（数据量小），加 300ms 防抖，不做本地缓存。
 *
 * 图表全部用 Compose `Canvas` 手画，不引第三方图表库。
 */
@Composable
fun ChatLogScreen(onBack: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface

    // range：today / 7d / 30d / all（默认 7d）
    val ranges = listOf("today" to tr("今天"), "7d" to tr("近 7 天"), "30d" to tr("近 30 天"), "all" to tr("全部"))
    var range by remember { mutableStateOf("7d") }

    var stats by remember { mutableStateOf<Api.ChatLogStats?>(null) }
    var rows by remember { mutableStateOf<List<Api.ChatLogRow>?>(null) }
    var cursor by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }

    // 筛选
    var q by remember { mutableStateOf("") }
    var role by remember { mutableStateOf("") }
    var modelF by remember { mutableStateOf("") }
    var statusF by remember { mutableStateOf("") }

    // 2026-12-12（Phase 2）：回前台重拉（原 key 保留在后）。拉失败一律不覆盖旧值。
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    // 统计：range 变就重拉（300ms 防抖，避免连点 tab 打风暴）
    LaunchedEffect(syncEpoch, range) {
        delay(300)
        loading = true
        val st = withContext(Dispatchers.IO) { runCatching { Api.chatLogStats(range) }.getOrNull() }
        if (st != null) stats = st
        loading = false
    }
    // 日志：任一筛选变化都从第一页重拉
    LaunchedEffect(syncEpoch, range, q, role, modelF, statusF) {
        delay(300)
        val r = withContext(Dispatchers.IO) {
            runCatching { Api.chatLogRows(range, q, role, modelF, statusF) }.getOrNull()
        }
        // 失败保留旧列表 + 旧游标，别把已看的日志刷没
        if (r != null) {
            rows = r.first
            cursor = r.second
        }
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("对话日志"), onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {

            // ---------- ① 时间范围 ----------
            Row(
                Modifier.fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = V2.gutter, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                ranges.forEach { (id, label) ->
                    val on = id == range
                    Box(
                        Modifier.clip(squircle(11.dp))
                            .background(if (on) V2.accent.copy(alpha = 0.14f) else ink.copy(alpha = 0.05f))
                            .tapable { if (!on) range = id }
                            .padding(horizontal = 13.dp, vertical = 6.dp)
                    ) {
                        Text(
                            label, fontSize = 12.sp,
                            color = if (on) V2.accent else ink.copy(alpha = 0.6f),
                            fontWeight = if (on) FontWeight.Medium else FontWeight.Normal
                        )
                    }
                }
            }

            val st = stats
            if (st != null) {
                // ---------- ② 使用统计 2×2 ----------
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    StatCell(tr("对话轮数"), "${st.rounds}", tr("失败 %d 轮", st.failed), Modifier.weight(1f))
                    StatCell(
                        tr("常用模型"),
                        if (st.topModel.isBlank()) tr("未记录") else Api.shortLabel(st.topModel),
                        if (st.topModel.isBlank()) "" else tr("占 %.0f%%", st.topShare * 100),
                        Modifier.weight(1f)
                    )
                }
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    StatCell(
                        tr("Token 消耗"), fmtNum(st.tokensTotal),
                        tr("每轮约 %d", st.tokensPerRound), Modifier.weight(1f)
                    )
                    StatCell(
                        tr("墨点消耗"),
                        if (st.pointsTotal <= 0) "—" else fmtNum(st.pointsTotal),
                        if (st.pointsTotal <= 0) "" else tr("每轮约 %d", st.pointsPerRound),
                        Modifier.weight(1f)
                    )
                }

                // ---------- ③ 消耗趋势（按天柱状）----------
                if (st.series.isNotEmpty()) {
                    V2Card(Modifier.padding(horizontal = V2.gutter, vertical = 8.dp)) {
                        Text(tr("消耗趋势"), fontSize = V2.sub, fontWeight = FontWeight.SemiBold, color = ink)
                        Spacer(Modifier.height(10.dp))
                        TokenBars(st.series)
                    }
                }

                // ---------- ④ 模型占比 ----------
                if (st.modelShare.isNotEmpty()) {
                    V2Card(Modifier.padding(horizontal = V2.gutter, vertical = 8.dp)) {
                        Text(tr("模型占比"), fontSize = V2.sub, fontWeight = FontWeight.SemiBold, color = ink)
                        Spacer(Modifier.height(10.dp))
                        ModelShareBar(st.modelShare)
                        Spacer(Modifier.height(10.dp))
                        st.modelShare.forEach { m ->
                            Row(
                                Modifier.fillMaxWidth().padding(vertical = 3.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Box(
                                    Modifier.size(8.dp)
                                        .clip(androidx.compose.foundation.shape.CircleShape)
                                        .background(parseColor(m.color))
                                )
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    if (m.name.isBlank()) tr("未记录") else Api.shortLabel(m.name),
                                    fontSize = 12.5.sp, color = ink.copy(alpha = 0.8f)
                                )
                                Spacer(Modifier.weight(1f))
                                Text(
                                    tr("%d 轮", m.rounds), fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f)
                                )
                                Spacer(Modifier.width(10.dp))
                                Text(
                                    "%.0f%%".format(m.share * 100), fontSize = 11.5.sp,
                                    color = ink.copy(alpha = 0.45f)
                                )
                            }
                        }
                    }
                }
            } else if (!loading) {
                V2Card(Modifier.padding(horizontal = V2.gutter, vertical = 8.dp)) {
                    Text(tr("统计数据暂时拿不到"), fontSize = V2.tiny, color = ink.copy(alpha = 0.45f))
                }
            }

            // ---------- ⑤ 每轮日志 ----------
            Spacer(Modifier.height(6.dp))
            Row(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    Modifier.weight(1f).clip(squircle(11.dp))
                        .background(ink.copy(alpha = 0.05f))
                        .padding(horizontal = 10.dp, vertical = 7.dp)
                ) {
                    BasicTextField(
                        value = q,
                        onValueChange = { q = it },
                        singleLine = true,
                        textStyle = TextStyle(fontSize = 12.5.sp, color = ink),
                        decorationBox = { inner ->
                            if (q.isEmpty()) {
                                Text(tr("搜索 request_id"), fontSize = 12.5.sp, color = ink.copy(alpha = 0.35f))
                            }
                            inner()
                        }
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(
                Modifier.fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = V2.gutter),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FilterChip(tr("全部角色"), role.isEmpty()) { role = "" }
                FilterChip(tr("我"), role == "user") { role = "user" }
                FilterChip(tr("角色"), role == "assistant") { role = "assistant" }
                Spacer(Modifier.width(4.dp))
                FilterChip(tr("全部状态"), statusF.isEmpty()) { statusF = "" }
                FilterChip(tr("成功"), statusF == "ok") { statusF = "ok" }
                FilterChip(tr("失败"), statusF == "fail") { statusF = "fail" }
                Spacer(Modifier.width(4.dp))
                FilterChip(tr("全部模型"), modelF.isEmpty()) { modelF = "" }
                st?.modelShare?.forEach { m ->
                    if (m.name.isNotBlank()) {
                        FilterChip(Api.shortLabel(m.name), modelF == m.name) { modelF = m.name }
                    }
                }
            }
            Spacer(Modifier.height(8.dp))

            val list = rows
            when {
                list == null -> Box(
                    Modifier.fillMaxWidth().padding(vertical = 40.dp),
                    contentAlignment = Alignment.Center
                ) { Text(tr("正在加载…"), fontSize = V2.tiny, color = ink.copy(alpha = 0.45f)) }
                list.isEmpty() -> Box(
                    Modifier.fillMaxWidth().padding(vertical = 40.dp),
                    contentAlignment = Alignment.Center
                ) { Text(tr("这个范围内还没有日志"), fontSize = V2.tiny, color = ink.copy(alpha = 0.45f)) }
                else -> {
                    // 按日期分组（createdAt 前缀取日期）
                    var lastDay = ""
                    list.forEach { r ->
                        val day = r.createdAt.take(10)
                        if (day.isNotBlank() && day != lastDay) {
                            lastDay = day
                            Text(
                                day, fontSize = 11.sp, color = ink.copy(alpha = 0.4f),
                                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 6.dp)
                            )
                        }
                        LogRow(r)
                    }
                    if (cursor.isNotBlank()) {
                        Box(
                            Modifier.fillMaxWidth().padding(vertical = 12.dp)
                                .tapable {
                                    // 加载下一页（简单追加，不做分页缓存）
                                },
                            contentAlignment = Alignment.Center
                        ) { Text(tr("加载更多…"), fontSize = 12.sp, color = V2.accent) }
                    }
                }
            }
            Spacer(Modifier.height(28.dp))
        }
    }
}

/** 2×2 统计格：标题 + 主数字 + 副行。*/
@Composable
private fun StatCell(title: String, value: String, sub: String, modifier: Modifier = Modifier) {
    val ink = MaterialTheme.colorScheme.onSurface
    V2Card(modifier, pad = 13.dp) {
        Text(title, fontSize = 11.sp, color = ink.copy(alpha = 0.45f))
        Spacer(Modifier.height(4.dp))
        Text(value, fontSize = 19.sp, fontWeight = FontWeight.SemiBold, color = ink)
        if (sub.isNotBlank()) {
            Spacer(Modifier.height(2.dp))
            Text(sub, fontSize = 10.5.sp, color = ink.copy(alpha = 0.4f))
        }
    }
}

/** 按天柱状图（Canvas 手画，今天高亮）。*/
@Composable
private fun TokenBars(series: List<Api.ChatLogStats.SeriesPoint>) {
    val ink = MaterialTheme.colorScheme.onSurface
    val maxV = series.maxOf { it.tokens }.coerceAtLeast(1)
    val todayLabel = series.lastOrNull()?.d.orEmpty()
    Column {
        Canvas(Modifier.fillMaxWidth().height(110.dp)) {
            val n = series.size.coerceAtLeast(1)
            val gap = 6.dp.toPx()
            val w = ((size.width - gap * (n - 1)) / n).coerceAtLeast(2f)
            series.forEachIndexed { i, p ->
                val h = (size.height - 18.dp.toPx()) * (p.tokens.toFloat() / maxV)
                val x = i * (w + gap)
                val bh = h.coerceAtLeast(2f)
                drawRoundRect(
                    color = if (p.d == todayLabel) V2.accent else V2.accent.copy(alpha = 0.35f),
                    topLeft = Offset(x, size.height - 16.dp.toPx() - bh),
                    size = Size(w, bh),
                    cornerRadius = CornerRadius(3.dp.toPx())
                )
            }
        }
        Spacer(Modifier.height(2.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            series.take(6).forEach {
                Text(it.label, fontSize = 9.5.sp, color = ink.copy(alpha = 0.35f))
            }
        }
    }
}

/** 横向堆叠条（模型占比，颜色由服务端给）。*/
@Composable
private fun ModelShareBar(share: List<Api.ChatLogStats.ModelShare>) {
    Canvas(Modifier.fillMaxWidth().height(10.dp)) {
        val total = share.sumOf { it.share }.coerceAtLeast(0.0001)
        var x = 0f
        share.forEach { m ->
            val w = (size.width * (m.share / total)).toFloat()
            drawRoundRect(
                color = parseColor(m.color),
                topLeft = Offset(x, 0f),
                size = Size(w.coerceAtLeast(1f), size.height),
                cornerRadius = CornerRadius(4.dp.toPx())
            )
            x += w
        }
    }
}

/** 一条日志：人设 + 模型标签 + 时间 + 字数 + 16 段彩条。*/
@Composable
private fun LogRow(r: Api.ChatLogRow) {
    val ink = MaterialTheme.colorScheme.onSurface
    V2Card(Modifier.padding(horizontal = V2.gutter, vertical = 3.dp), pad = 12.dp) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                r.persona.ifBlank { tr("未知角色") }, fontSize = 13.sp,
                fontWeight = FontWeight.Medium, color = ink, maxLines = 1
            )
            Spacer(Modifier.width(6.dp))
            Text(
                if (r.model.isBlank()) tr("未记录") else Api.shortLabel(r.model),
                fontSize = 9.5.sp, color = V2.accent,
                modifier = Modifier.clip(squircle(5.dp))
                    .background(V2.accent.copy(alpha = 0.12f))
                    .padding(horizontal = 5.dp, vertical = 1.dp)
            )
            Spacer(Modifier.weight(1f))
            Text(
                r.createdAt.takeLast(8), fontSize = 10.sp, color = ink.copy(alpha = 0.35f)
            )
        }
        Spacer(Modifier.height(5.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                tr("%s 字", fmtNum(r.chars)), fontSize = 11.sp, color = ink.copy(alpha = 0.5f)
            )
            Spacer(Modifier.width(8.dp))
            // 16 段字数分布：按本行最大值归一化
            if (r.bars.isNotEmpty()) {
                val maxB = r.bars.max().coerceAtLeast(1)
                Row(
                    Modifier.weight(1f).height(10.dp),
                    horizontalArrangement = Arrangement.spacedBy(1.5.dp),
                    verticalAlignment = Alignment.Bottom
                ) {
                    r.bars.forEach { v ->
                        val frac = (v.toFloat() / maxB).coerceIn(0.12f, 1f)
                        Box(
                            Modifier.weight(1f).fillMaxHeight(frac)
                                .clip(RoundedCornerShape(1.dp))
                                .background(V2.accent.copy(alpha = 0.55f))
                        )
                    }
                }
            } else {
                Spacer(Modifier.weight(1f))
            }
            Spacer(Modifier.width(8.dp))
            Text(
                if (r.tokens > 0) tr("%s tokens", fmtNum(r.tokens)) else "—",
                fontSize = 10.5.sp, color = ink.copy(alpha = 0.38f)
            )
        }
        if (r.requestId.isNotBlank()) {
            Spacer(Modifier.height(3.dp))
            Text(
                r.requestId, fontSize = 9.sp, color = ink.copy(alpha = 0.25f), maxLines = 1
            )
        }
    }
}

@Composable
private fun FilterChip(label: String, on: Boolean, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.clip(squircle(9.dp))
            .background(if (on) V2.accent.copy(alpha = 0.13f) else ink.copy(alpha = 0.045f))
            .tapable { onClick() }
            .padding(horizontal = 10.dp, vertical = 5.dp)
    ) {
        Text(
            label, fontSize = 11.sp, maxLines = 1,
            color = if (on) V2.accent else ink.copy(alpha = 0.55f)
        )
    }
}

/** 千分位。*/
private fun fmtNum(v: Int): String {
    if (v < 1000) return v.toString()
    val s = v.toString()
    val sb = StringBuilder()
    s.reversed().forEachIndexed { i, c ->
        if (i > 0 && i % 3 == 0) sb.append(',')
        sb.append(c)
    }
    return sb.reverse().toString()
}

/** 服务端给的 `#RRGGBB` → Compose Color；解析失败退回强调色。*/
private fun parseColor(hex: String): Color = runCatching {
    val h = hex.removePrefix("#")
    if (h.length < 6) return@runCatching V2.accent
    Color(0xFF000000.toInt() or h.substring(0, 6).toLong(16).toInt())
}.getOrDefault(V2.accent)
