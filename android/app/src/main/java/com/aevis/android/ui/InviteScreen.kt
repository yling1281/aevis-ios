package com.aevis.android.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.GrowthCache
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 邀请好友（2026-12-12 从占位页做成真功能）。
 *
 * 数据：`GET /v1/growth/promo` → `{ok, code, invited, rewardPoints, earned}`。
 *   · 大号推广码 + 复制（系统剪贴板）+ 分享（系统分享面板）；
 *   · 「已邀请 N 人 / 已获得 M 墨点」两个数都**照接口回显**，接口没给就显示 0，不编。
 *   · 奖励文案用服务端回的 `rewardPoints`（缺省按 50 墨点说），被邀请人 25 墨点。
 *
 * 未登录 / 拉取失败：页面直接写原因 + 「重试」，不留空白。
 */
@Composable
fun InviteScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()

    var promo by remember { mutableStateOf<Api.PromoInfo?>(null) }
    var loading by remember { mutableStateOf(false) }
    var err by remember { mutableStateOf("") }
    var tick by remember { mutableIntStateOf(0) }

    // 2026-12-12（Phase 2）：回前台重拉（原 key `tick` 保留在后）
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch, tick) {
        loading = true
        err = ""
        // 2026-12-12：拿不到就**不覆盖**（保留上次的推广码），只写一句错误提示。
        // 只有首次加载（promo 还是 null）才会露出「没数据」的空态。
        val r = withContext(Dispatchers.IO) { runCatching { Api.growthPromo() }.getOrNull() }
        if (r != null) {
            promo = r
            if (!r.ok) err = r.err.ifBlank { "没能拿到推广码" }
        } else {
            err = "请求失败，稍后再试"
        }
        loading = false
    }

    fun toast(msg: String) {
        Toast.makeText(ctx, msg, Toast.LENGTH_SHORT).show()
    }

    fun copyCode(code: String) {
        if (code.isBlank()) return
        runCatching {
            val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("Aevis 推广码", code))
            toast(tr("推广码已复制"))
        }.onFailure { toast(tr("复制失败：%s", it.message ?: "剪贴板不可用")) }
    }

    fun share(code: String, reward: Int) {
        val base = runCatching { GrowthCache.load(ctx).inviteBaseUrl }.getOrNull().orEmpty()
        val link = when {
            base.isBlank() -> ""
            base.contains("%s") -> base.replace("%s", code)
            else -> base.trimEnd('/') + "/" + code
        }
        val text = buildString {
            append(tr("我在用 Aevis，注册时填我的推广码「%s」", code))
            if (link.isNotBlank()) append("：" + link)
            append("\n")
            append(tr("填了你能拿 %d 墨点，我也能拿 %d 墨点。", 25, reward))
        }
        runCatching {
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
            }
            ctx.startActivity(
                Intent.createChooser(send, tr("分享给朋友"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }.onFailure { toast(tr("没有可用的分享方式")) }
    }

    BackHandler { onBack() }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("邀请好友"), onBack = onBack)

        if (loading && promo == null) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(tr("正在读取推广码…"), fontSize = V2.tiny, color = ink.copy(alpha = 0.4f))
            }
            return@Column
        }

        val p = promo
        if (p == null || !p.ok) {
            Box(
                Modifier.fillMaxSize().padding(horizontal = V2.gutter),
                contentAlignment = Alignment.Center
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        err.ifBlank { tr("没能拿到推广码") },
                        fontSize = V2.tiny, lineHeight = 18.sp,
                        color = V2.alert, textAlign = TextAlign.Center
                    )
                    Spacer(Modifier.height(12.dp))
                    Text(
                        tr("重试"), fontSize = V2.tiny, fontWeight = FontWeight.Medium,
                        color = Color.White,
                        modifier = Modifier.clip(squircle(12.dp)).background(V2.accent)
                            .tapable { tick++ }
                            .padding(horizontal = 20.dp, vertical = 9.dp)
                    )
                }
            }
            return@Column
        }

        // 服务端没给单笔奖励额就按 50 说（跟活动规则一致），不显示 0 墨点这种怪话
        val reward = if (p.rewardPoints > 0) p.rewardPoints else 50

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(6.dp))

            // ---------- 推广码大卡 ----------
            V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Text(
                    tr("我的推广码"), fontSize = V2.micro,
                    color = ink.copy(alpha = 0.45f)
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    p.code.ifBlank { "—" },
                    fontSize = 30.sp, fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace,
                    color = ink, maxLines = 1,
                    modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center
                )
                Spacer(Modifier.height(12.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    InviteButton(
                        text = tr("复制推广码"),
                        enabled = p.code.isNotBlank(),
                        modifier = Modifier.weight(1f)
                    ) { copyCode(p.code) }
                    InviteButton(
                        text = tr("分享给朋友"),
                        enabled = p.code.isNotBlank(),
                        modifier = Modifier.weight(1f),
                        solid = false
                    ) { share(p.code, reward) }
                }
                if (p.code.isBlank()) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        tr("后台还没给你生成推广码，稍后再看看。"),
                        fontSize = V2.micro, color = ink.copy(alpha = 0.45f)
                    )
                }
            }

            // ---------- 已邀请 / 已获得 ----------
            Spacer(Modifier.height(12.dp))
            V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
                    Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            tr("已邀请 %d 人", p.invited),
                            fontSize = 17.sp, fontWeight = FontWeight.Bold, color = ink
                        )
                        Spacer(Modifier.height(2.dp))
                        Text(tr("对方注册时填了你的码"), fontSize = V2.micro, color = ink.copy(alpha = 0.4f))
                    }
                    Box(Modifier.width(1.dp).height(38.dp).background(ink.copy(alpha = 0.08f)))
                    Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            InkDot(16.dp)
                            Spacer(Modifier.width(4.dp))
                            Text(
                                tr("已获得 %d 墨点", p.earned),
                                fontSize = 17.sp, fontWeight = FontWeight.Bold, color = ink
                            )
                        }
                        Spacer(Modifier.height(2.dp))
                        Text(tr("到账后直接进余额"), fontSize = V2.micro, color = ink.copy(alpha = 0.4f))
                    }
                }
            }

            // ---------- 规则 ----------
            Spacer(Modifier.height(12.dp))
            V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Text(tr("怎么算"), fontSize = V2.sub, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(8.dp))
                InviteRule(tr("每邀请 1 人，你得 %d 墨点、对方得 25 墨点", reward))
                InviteRule(tr("对方注册时在「邀请码」里填你的码才算数"))
                InviteRule(tr("墨点到账后可以在商城兑换会员或额度"))
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("墨点只能在 Aevis 内使用，不能提现。"),
                    fontSize = V2.micro, lineHeight = 17.sp, color = ink.copy(alpha = 0.38f)
                )
            }

            Spacer(Modifier.height(26.dp))
        }
    }
}

@Composable
private fun InviteRule(text: String) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(Modifier.fillMaxWidth().padding(vertical = 3.dp), verticalAlignment = Alignment.Top) {
        Box(
            Modifier.padding(top = 6.dp).size(4.dp).clip(squircle(2.dp))
                .background(V2.accent.copy(alpha = 0.5f))
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text, fontSize = V2.tiny, lineHeight = 18.sp, color = ink.copy(alpha = 0.62f),
            modifier = Modifier.weight(1f)
        )
    }
}

@Composable
private fun InviteButton(
    text: String,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    solid: Boolean = true,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val bg = when {
        !solid -> ink.copy(alpha = 0.05f)
        enabled -> V2.accent
        else -> ink.copy(alpha = 0.12f)
    }
    val fg = when {
        !solid -> if (enabled) V2.accent else ink.copy(alpha = 0.35f)
        enabled -> Color.White
        else -> ink.copy(alpha = 0.35f)
    }
    Box(
        modifier.clip(squircle(13.dp)).background(bg)
            .tapable(enabled = enabled) { onClick() }
            .heightIn(min = 44.dp).padding(vertical = 12.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(text, fontSize = V2.sub, fontWeight = FontWeight.Medium, color = fg, textAlign = TextAlign.Center)
    }
}
