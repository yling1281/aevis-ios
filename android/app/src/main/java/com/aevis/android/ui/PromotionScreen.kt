package com.aevis.android.ui

import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 宣传活动 / 投稿（2026-12-12 从占位页做成真功能）。
 *
 * 用户口径：参与活动、把作品链接交给运营审核，审过发墨点。接口：
 *   · `GET  /v1/growth/config`                 → 每条最高多少墨点（后台配，没配就不编数字）
 *   · `GET  /v1/growth/activities`             → 可选活动（复用已有接口）
 *   · `POST /v1/growth/submission {activityId,url,note}` → 提交
 *   · `GET  /v1/growth/submission/mine`        → 我的投稿 + 审核状态
 *
 * 失败一律写在页面上（红字 + 可重试），不静默；没有活动就直说「后台还没开活动」。
 */
@Composable
fun PromotionScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()

    var maxReward by remember { mutableIntStateOf(0) }
    var activities by remember { mutableStateOf<List<Api.GrowthActivity>>(emptyList()) }
    var mine by remember { mutableStateOf<List<Api.GrowthSubmission>>(emptyList()) }
    var mineErr by remember { mutableStateOf("") }

    var loading by remember { mutableStateOf(true) }
    var loadErr by remember { mutableStateOf("") }
    var tick by remember { mutableIntStateOf(0) }

    var activityId by remember { mutableStateOf("") }
    var url by remember { mutableStateOf("") }
    var note by remember { mutableStateOf("") }
    var submitting by remember { mutableStateOf(false) }
    var submitErr by remember { mutableStateOf("") }

    fun toast(msg: String) {
        Toast.makeText(ctx, msg, Toast.LENGTH_SHORT).show()
    }

    // 2026-12-12（Phase 2）：回前台重拉；列表/我的投稿失败保留旧值
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch, tick) {
        loading = true
        val out = withContext(Dispatchers.IO) {
            val cfg = runCatching { Api.growthConfig() }.getOrNull()
            val acts = runCatching { Api.growthActivities() }.getOrNull()
            val m = runCatching { Api.growthSubmissionMine() }.getOrNull()
            Triple(cfg, acts, m)
        }
        val (cfg, acts, m) = out
        cfg?.submissionRewardMax?.let { maxReward = it }
        if (acts != null) activities = acts
        if (m != null) {
            mine = m.first
            mineErr = m.second
        } else if (mine.isEmpty()) {
            mineErr = "请求失败，稍后再试"
        }
        loadErr = when {
            cfg == null || !cfg.ok -> "连不上服务器，活动规则没拉到"
            else -> ""
        }
        if (activityId.isBlank()) activityId = activities.firstOrNull()?.id.orEmpty()
        loading = false
    }

    fun submit() {
        if (submitting) return
        submitting = true
        submitErr = ""
        scope.launch {
            val (ok, msg) = withContext(Dispatchers.IO) {
                runCatching { Api.growthSubmit(activityId, url, note) }
                    .getOrElse { false to "请求失败：${it.message ?: "未知错误"}" }
            }
            submitting = false
            if (ok) {
                toast(tr("已提交，等运营审核"))
                url = ""
                note = ""
                tick++
            } else {
                submitErr = msg.ifBlank { "提交失败" }
            }
        }
    }

    BackHandler { onBack() }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("宣传活动"), onBack = onBack)

        if (loading) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(tr("正在读取活动…"), fontSize = V2.tiny, color = ink.copy(alpha = 0.4f))
            }
            return@Column
        }

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            if (loadErr.isNotBlank()) {
                Text(
                    loadErr, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert,
                    modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)
                )
                Text(
                    tr("重试"), fontSize = V2.micro, fontWeight = FontWeight.Medium,
                    color = V2.accent,
                    modifier = Modifier.padding(horizontal = V2.gutter)
                        .tapable { tick++ }
                )
                Spacer(Modifier.height(8.dp))
            }

            // ---------- 规则卡 ----------
            V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("投稿拿墨点"), fontSize = V2.sectionTitle, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.weight(1f))
                    if (maxReward > 0) {
                        InkDot(16.dp)
                        Spacer(Modifier.width(4.dp))
                        Text(
                            tr("每条最高 %d", maxReward),
                            fontSize = V2.tiny, fontWeight = FontWeight.SemiBold, color = V2.accent
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
                Text(
                    tr("把你在小红书 / 抖音 / B站 等平台发的 Aevis 相关内容链接发过来，审核通过后按活动规则发墨点。"),
                    fontSize = V2.tiny, lineHeight = 18.sp, color = ink.copy(alpha = 0.6f)
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("同一个链接重复提交只算一次；内容要和 Aevis 有关，审核不通过会写原因。"),
                    fontSize = V2.micro, lineHeight = 17.sp, color = ink.copy(alpha = 0.38f)
                )
            }

            Spacer(Modifier.height(12.dp))

            // ---------- 提交表单 ----------
            V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Text(tr("参加哪个活动"), fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
                Spacer(Modifier.height(6.dp))
                if (activities.isEmpty()) {
                    Text(
                        tr("后台还没开出可投稿的活动，等运营上线后这里会出现。"),
                        fontSize = V2.tiny, lineHeight = 18.sp, color = ink.copy(alpha = 0.45f)
                    )
                } else {
                    Row(
                        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        activities.forEach { a ->
                            val on = a.id == activityId
                            Text(
                                a.title.ifBlank { tr("活动 %s", a.id) },
                                fontSize = V2.tiny,
                                fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                                color = if (on) V2.accent else ink.copy(alpha = 0.6f),
                                maxLines = 1,
                                modifier = Modifier
                                    .clip(squircle(10.dp))
                                    .background(
                                        if (on) V2.accent.copy(alpha = 0.14f) else ink.copy(alpha = 0.05f)
                                    )
                                    .tapable { activityId = a.id }
                                    .padding(horizontal = 12.dp, vertical = 7.dp)
                            )
                        }
                    }
                    val cur = activities.firstOrNull { it.id == activityId }
                    if (cur != null && cur.rewardPoints > 0) {
                        Spacer(Modifier.height(6.dp))
                        Text(
                            tr("这个活动每条 %d 墨点", cur.rewardPoints),
                            fontSize = V2.micro, color = ink.copy(alpha = 0.42f)
                        )
                    }
                }

                Spacer(Modifier.height(12.dp))
                Text(tr("作品链接"), fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
                Spacer(Modifier.height(6.dp))
                PromoField(
                    value = url, onChange = { url = it }, singleLine = true,
                    placeholder = tr("https://…")
                )

                Spacer(Modifier.height(10.dp))
                Text(tr("想说的话（可不填）"), fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
                Spacer(Modifier.height(6.dp))
                PromoField(
                    value = note, onChange = { note = it }, singleLine = false,
                    placeholder = tr("作品大概讲了什么、账号名，方便审核对得上")
                )

                Spacer(Modifier.height(12.dp))
                val canSubmit = !submitting && activityId.isNotBlank() && url.trim().isNotEmpty()
                Box(
                    Modifier.fillMaxWidth()
                        .clip(squircle(13.dp))
                        .background(if (canSubmit) V2.accent else ink.copy(alpha = 0.12f))
                        .tapable(enabled = canSubmit) { submit() }
                        .heightIn(min = 46.dp).padding(vertical = 13.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        if (submitting) tr("正在提交…") else tr("提交审核"),
                        fontSize = V2.sub, fontWeight = FontWeight.Medium,
                        color = if (canSubmit) Color.White else ink.copy(alpha = 0.35f)
                    )
                }
                if (submitErr.isNotBlank()) {
                    Spacer(Modifier.height(8.dp))
                    Text(submitErr, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert)
                }
            }

            // ---------- 我的投稿 ----------
            Spacer(Modifier.height(14.dp))
            Row(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(tr("我的投稿"), fontSize = V2.sub, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.weight(1f))
                val pending = mine.count { !promoApproved(it.status) && !promoRejected(it.status) }
                val passed = mine.count { promoApproved(it.status) }
                Text(
                    tr("共 %d 条 · 审核中 %d · 已通过 %d", mine.size, pending, passed),
                    fontSize = V2.micro, color = ink.copy(alpha = 0.42f)
                )
            }
            Spacer(Modifier.height(8.dp))

            when {
                mineErr.isNotBlank() -> Text(
                    mineErr, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert,
                    modifier = Modifier.padding(horizontal = V2.gutter)
                )

                mine.isEmpty() -> Box(
                    Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                        .clip(squircle(16.dp))
                        .background(ink.copy(alpha = 0.04f))
                        .padding(vertical = 26.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        tr("还没有投稿记录"), fontSize = V2.tiny, color = ink.copy(alpha = 0.42f)
                    )
                }

                else -> V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                    mine.forEachIndexed { i, s ->
                        if (i > 0) {
                            Box(
                                Modifier.fillMaxWidth().height(0.5.dp)
                                    .padding(start = 14.dp)
                                    .background(ink.copy(alpha = 0.07f))
                            )
                        }
                        PromoSubmissionRow(s)
                    }
                }
            }

            Spacer(Modifier.height(26.dp))
        }
    }
}

@Composable
private fun PromoSubmissionRow(s: Api.GrowthSubmission) {
    val ink = MaterialTheme.colorScheme.onSurface
    val approved = promoApproved(s.status)
    val rejected = promoRejected(s.status)
    val (label, color) = when {
        approved -> tr("已通过") to Color(0xFF2E9E6B)
        rejected -> tr("未通过") to V2.alert
        else -> tr("审核中") to ink.copy(alpha = 0.55f)
    }
    Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 11.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                s.activityTitle.ifBlank { tr("活动") },
                fontSize = V2.sub, fontWeight = FontWeight.Medium,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false)
            )
            Spacer(Modifier.width(8.dp))
            Text(
                label, fontSize = 10.sp, fontWeight = FontWeight.Medium, color = color,
                modifier = Modifier.clip(CircleShape)
                    .background(color.copy(alpha = 0.12f))
                    .padding(horizontal = 7.dp, vertical = 2.dp)
            )
            Spacer(Modifier.weight(1f))
            if (approved && s.rewardPoints > 0) {
                InkDot(14.dp)
                Spacer(Modifier.width(3.dp))
                Text("+${s.rewardPoints}", fontSize = V2.micro, fontWeight = FontWeight.SemiBold, color = V2.accent)
            }
        }
        Spacer(Modifier.height(3.dp))
        Text(
            s.url, fontSize = V2.micro, color = ink.copy(alpha = 0.42f),
            maxLines = 1, overflow = TextOverflow.Ellipsis
        )
        if (s.createdAt.isNotBlank()) {
            Text(
                s.createdAt, fontSize = 10.sp, color = ink.copy(alpha = 0.32f)
            )
        }
        if (rejected && s.reason.isNotBlank()) {
            Spacer(Modifier.height(3.dp))
            Text(s.reason, fontSize = V2.micro, lineHeight = 16.sp, color = V2.alert)
        }
    }
}

@Composable
private fun PromoField(
    value: String,
    onChange: (String) -> Unit,
    singleLine: Boolean,
    placeholder: String
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.fillMaxWidth()
            .clip(squircle(12.dp))
            .background(ink.copy(alpha = 0.05f))
            .padding(horizontal = 12.dp, vertical = 11.dp)
            .then(if (singleLine) Modifier else Modifier.heightIn(min = 68.dp))
    ) {
        if (value.isEmpty()) {
            Text(placeholder, fontSize = V2.sub, color = ink.copy(alpha = 0.3f))
        }
        BasicTextField(
            value = value,
            onValueChange = onChange,
            singleLine = singleLine,
            textStyle = TextStyle(fontSize = V2.sub, color = ink),
            modifier = Modifier.fillMaxWidth()
        )
    }
}

/** 审核状态归一：服务端可能是 `approved` / `1` / `已通过` 之类。*/
private fun promoApproved(status: String): Boolean {
    val s = status.trim().lowercase()
    if (promoRejected(s)) return false
    return s == "approved" || s == "pass" || s == "passed" || s == "1" ||
        s == "2" || s.contains("通过") || s.contains("pass")
}

private fun promoRejected(status: String): Boolean {
    val s = status.trim().lowercase()
    return s == "rejected" || s == "reject" || s == "failed" || s == "refused" ||
        s == "-1" || s == "3" || s.contains("未通过") || s.contains("不通过") || s.contains("驳回")
}
