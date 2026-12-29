package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.CloudSync
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * 账号与安全（路由 `security`，2026-12-27 新增）。
 *
 * 用户原话：「设置页的账号安全：点进去是微信绑定」—— 之前设置页这行直接跳 `wxbind`，
 * 等于把「账号与安全」做成了「微信绑定」一个子功能。现在它是真正的安全总览页：
 *   · 当前账号：头像 / 昵称 / 邮箱 / UID（先读 `Api.cachedMe()` 本地缓存，再拉 `/v1/me` 刷新）；
 *   · 登录与绑定入口：微信绑定→`wxbind`、QQ 接入→`qqbind`、合并账号→`merge`（都是现役真页面）；
 *   · 个人账号页：Aevis 号、第三方账号绑定管理、退出登录→`account`（AccountCardScreen）。
 * 本页自己不发任何绑定/解绑请求，只做入口与状态展示。
 */
@Composable
fun AccountSecurityScreen(onBack: () -> Unit, onOpen: (String) -> Unit) {
    BackHandler { onBack() }
    val ink = MaterialTheme.colorScheme.onSurface
    val sec = MaterialTheme.colorScheme.onSurfaceVariant
    val ctx = LocalContext.current.applicationContext

    // 先上本地缓存（头像 / 昵称 / 邮箱立刻有），再后台拉云端
    var me by remember { mutableStateOf<Api.MeInfo?>(Api.cachedMe()) }
    var ids by remember { mutableStateOf<List<Api.Identity>>(emptyList()) }
    val syncEpoch = CloudSync.epoch.intValue
    val idTick = Api.identitiesTick.intValue

    LaunchedEffect(syncEpoch, idTick) {
        val m = withContext(Dispatchers.IO) { runCatching { Api.me() }.getOrNull() }
        if (m != null) {
            me = m
            runCatching { Api.saveMe(m) }
        }
        // 绑定状态只是给右侧显示「已绑定 / 未绑定」用的，拿不到就不显示（不编状态）
        val r = withContext(Dispatchers.IO) { runCatching { Api.identities() }.getOrNull() }
        if (r != null) ids = r.platforms
    }

    // 头像只存本机（aevis_local_avatar/mine），云端不存；和「设置」页用户卡同一口径
    val localAvatar = mineLocalAvatar(ctx)
    val mail = me?.email?.takeIf { it.isNotBlank() } ?: Api.email()
    val uid = me?.uid?.takeIf { it.isNotBlank() } ?: Api.uid()
    val displayName = me?.nickname?.takeIf { it.isNotBlank() }
        ?: mail.substringBefore("@").ifEmpty { tr("未登录") }
    val wx = ids.firstOrNull {
        it.key.contains("wechat", true) || it.key.contains("wx", true) || it.name.contains("微信")
    }
    val qq = ids.firstOrNull { it.key.equals("qq", true) || it.name.contains("QQ", true) }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("账号与安全"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(6.dp))

            // ---------- 当前账号 ----------
            V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Avatar(localAvatar.ifBlank { me?.avatar.orEmpty() }, displayName, 52.dp)
                    Spacer(Modifier.width(14.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            displayName, fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                        )
                        Spacer(Modifier.height(3.dp))
                        Text(
                            if (mail.isNotBlank()) mail else tr("未绑定邮箱"),
                            fontSize = 12.sp, color = sec, maxLines = 1,
                            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                        )
                    }
                }
                Spacer(Modifier.height(12.dp))
                Box(
                    Modifier.fillMaxWidth().height(0.5.dp)
                        .background(ink.copy(alpha = 0.07f))
                )
                Spacer(Modifier.height(10.dp))
                Row(Modifier.fillMaxWidth()) {
                    Column(Modifier.weight(1f)) {
                        Text(tr("账号邮箱"), fontSize = 11.sp, color = ink.copy(alpha = 0.45f))
                        Spacer(Modifier.height(2.dp))
                        Text(
                            mail.ifBlank { "—" }, fontSize = 13.sp, color = ink, maxLines = 1,
                            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                        )
                    }
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text("UID", fontSize = 11.sp, color = ink.copy(alpha = 0.45f))
                        Spacer(Modifier.height(2.dp))
                        Text(
                            uid.ifBlank { "—" }, fontSize = 13.sp, color = ink, maxLines = 1,
                            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                        )
                    }
                }
            }

            Spacer(Modifier.height(12.dp))

            // ---------- 登录方式与第三方绑定 ----------
            SecurityLabel(tr("登录方式与绑定"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                SecurityRow(
                    icon = R.drawable.ic_login_wechat,
                    title = tr("微信绑定"),
                    sub = tr("绑定微信登录 / 微信 ClawBot 接入"),
                    value = when {
                        wx == null -> null
                        wx.bound -> tr("已绑定")
                        else -> tr("未绑定")
                    }
                ) { onOpen("wxbind") }
                SecurityDivider()
                SecurityRow(
                    icon = R.drawable.ic_brand_qq,
                    title = tr("QQ 接入"),
                    sub = tr("扫码绑定 QQ，在 QQ 里和 TA 聊"),
                    value = when {
                        qq == null -> null
                        qq.bound -> tr("已绑定")
                        else -> tr("未绑定")
                    }
                ) { onOpen("qqbind") }
                SecurityDivider()
                SecurityRow(
                    icon = R.drawable.ic_login_swap,
                    title = tr("合并账号"),
                    sub = tr("把旧账号的聊天记录并到当前账号"),
                    value = null
                ) { onOpen("merge") }
            }

            Spacer(Modifier.height(12.dp))

            // ---------- 账号管理 ----------
            SecurityLabel(tr("账号管理"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                SecurityRow(
                    icon = R.drawable.ic_brand_aevis,
                    title = tr("个人账号"),
                    sub = tr("Aevis 号、第三方账号绑定管理、退出登录"),
                    value = null
                ) { onOpen("account") }
                SecurityDivider()
                SecurityRow(
                    icon = R.drawable.ic_set_person,
                    title = tr("个人资料"),
                    sub = tr("头像、昵称、状态与简介"),
                    value = null
                ) { onOpen("profile") }
            }

            Spacer(Modifier.height(10.dp))
            Text(
                tr("忘记密码：在登录页点「忘记密码」，用绑定手机号收验证码重置。"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.38f),
                lineHeight = 17.sp,
                modifier = Modifier.padding(horizontal = V2.gutter)
            )
            Spacer(Modifier.height(28.dp))
        }
    }
}

@Composable
private fun SecurityLabel(text: String) {
    Text(
        text, fontSize = V2.sub, fontWeight = FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f),
        modifier = Modifier.padding(start = V2.gutter, end = V2.gutter, top = 6.dp, bottom = 8.dp)
    )
}

@Composable
private fun SecurityDivider() {
    Box(
        Modifier.fillMaxWidth().padding(start = 52.dp).height(0.5.dp)
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.07f))
    )
}

@Composable
private fun SecurityRow(
    icon: Int,
    title: String,
    sub: String,
    value: String?,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val sec = MaterialTheme.colorScheme.onSurfaceVariant
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = V2.gutter, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            Modifier.size(32.dp).clip(squircle(10.dp)).background(V2.brandSoft),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                painterResource(icon), null,
                tint = V2.accent, modifier = Modifier.size(17.dp)
            )
        }
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = V2.body, fontWeight = FontWeight.Medium, color = ink)
            Spacer(Modifier.height(2.dp))
            Text(
                sub, fontSize = V2.micro, color = ink.copy(alpha = 0.45f),
                maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
            )
        }
        if (!value.isNullOrBlank()) {
            Spacer(Modifier.width(8.dp))
            Text(value, fontSize = V2.tiny, color = sec, maxLines = 1)
        }
        Spacer(Modifier.width(4.dp))
        Icon(
            painterResource(R.drawable.ic_chevron), null,
            tint = sec.copy(alpha = 0.42f), modifier = Modifier.size(13.dp)
        )
    }
}
