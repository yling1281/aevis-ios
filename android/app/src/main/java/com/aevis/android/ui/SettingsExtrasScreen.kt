package com.aevis.android.ui

import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.DrawableRes
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.MainActivity
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api

/**
 * 设置「更多功能」二级页（build288）。
 *
 * 主列表按 iOS `SettingsView.swift` 收成「账号 / 配置 / 系统」三组后，
 * 安卓独有与低频入口全部收进本页，**每一条都是现有真实路由或真能力**，不留死链：
 *   · 工具与内容：扫一扫（CameraScanActivity）、工具、模型、日记、音乐与音源
 *   · 账号与设备：合并账号、个人账号、锁 APP、资源库
 *   · 字体与合规：字体、帮助与文档、隐私政策、用户协议、第三方 SDK 清单
 */
@Composable
fun SettingsExtrasScreen(
    onBack: () -> Unit,
    onOpenPage: (String) -> Unit
) {
    BackHandler { onBack() }
    val ctx = LocalContext.current
    val scanLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        if (res.resultCode == android.app.Activity.RESULT_OK) {
            val raw = res.data?.getStringExtra("code").orEmpty()
            val ticket = extrasScanTicket(raw)
            if (ticket.isEmpty()) {
                android.widget.Toast.makeText(ctx, tr("这不是 Aevis 的登录码"), android.widget.Toast.LENGTH_LONG).show()
            } else {
                (ctx as? MainActivity)?.handleScanTicket(ticket)
            }
        }
    }

    Column(
        Modifier.fillMaxSize().statusBarsPadding().verticalScroll(rememberScrollState())
    ) {
        SubPageHeader(title = tr("更多功能"), onBack = onBack)

        Spacer(Modifier.height(6.dp))
        ExtraGroupLabel(tr("工具与内容"))
        ExtraCard {
            ExtraRow(R.drawable.ic_scan, tr("扫一扫")) {
                scanLauncher.launch(Intent(ctx, CameraScanActivity::class.java))
            }
            ExtraDivider()
            ExtraRow(R.drawable.ic_set_sliders, tr("工具")) { onOpenPage("tools") }
            if (Api.featureEnabled("modelStatus")) {
                ExtraDivider()
                ExtraRow(R.drawable.ic_cpu, tr("模型")) { onOpenPage("models") }
            }
            ExtraDivider()
            ExtraRow(R.drawable.ic_diary, tr("日记")) { onOpenPage("diary") }
            if (Api.featureEnabled("music")) {
                ExtraDivider()
                ExtraRow(R.drawable.ic_row_music, tr("音乐与音源")) { onOpenPage("music") }
            }
        }

        Spacer(Modifier.height(12.dp))
        ExtraGroupLabel(tr("账号与设备"))
        ExtraCard {
            ExtraRow(R.drawable.ic_login_swap, tr("合并账号")) { onOpenPage("merge") }
            ExtraDivider()
            ExtraRow(R.drawable.ic_set_person, tr("个人账号")) { onOpenPage("account") }
            ExtraDivider()
            ExtraRow(R.drawable.ic_login_lock, tr("锁 APP")) { onOpenPage("applock") }
            ExtraDivider()
            ExtraRow(R.drawable.ic_set_layers, tr("资源库")) { onOpenPage("library") }
        }

        Spacer(Modifier.height(12.dp))
        ExtraGroupLabel(tr("字体与合规"))
        ExtraCard {
            ExtraRow(R.drawable.ic_font, tr("字体")) { onOpenPage("font") }
            ExtraDivider()
            ExtraRow(R.drawable.ic_info, tr("帮助与文档")) { onOpenPage("help") }
            ExtraDivider()
            ExtraRow(R.drawable.ic_shield, tr("隐私政策")) { onOpenPage("legal:privacy") }
            ExtraDivider()
            ExtraRow(R.drawable.ic_shield, tr("用户协议")) { onOpenPage("legal:terms") }
            ExtraDivider()
            ExtraRow(R.drawable.ic_shield, tr("第三方 SDK 清单")) { onOpenPage("legal:sdk") }
        }

        Spacer(Modifier.height(96.dp))
    }
}

/** 与 Screens.kt `parseScanTicket` 同一套规则（四端扫同一张码都能认）。 */
private fun extrasScanTicket(raw: String): String {
    if (raw.isEmpty()) return ""
    return Regex("[?&]t=([0-9a-fA-F]{16,64})").find(raw)?.groupValues?.getOrNull(1) ?: ""
}

@Composable
private fun ExtraGroupLabel(text: String) {
    Text(
        tr(text), fontSize = 11.5.sp, fontWeight = androidx.compose.ui.text.font.FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.75f),
        modifier = Modifier.fillMaxWidth().padding(
            start = V2.gutter + 4.dp, end = V2.gutter, top = 4.dp, bottom = 2.dp
        )
    )
}

/** 与 MeCard 同口径：圆角 16、阴影 7%、玻璃底、左右 14dp。 */
@Composable
private fun ExtraCard(content: @Composable ColumnScope.() -> Unit) {
    val shape = squircle(16.dp)
    val skin = appSkin()
    Column(
        Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
            .shadow(
                3.dp, shape,
                ambientColor = Color.Black.copy(alpha = 0.07f),
                spotColor = Color.Black.copy(alpha = 0.07f)
            )
            .clip(shape)
            .background(skin?.cardFill ?: MaterialTheme.colorScheme.surface)
            .border(1.dp, skin?.cardStroke ?: V2.cardStroke.copy(alpha = 0.9f), shape)
            .padding(horizontal = 14.dp),
        content = content
    )
}

@Composable
private fun ExtraDivider() {
    Box(
        Modifier.fillMaxWidth().padding(start = 36.dp).height(0.7.dp)
            .background(MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.14f))
    )
}

/** 与 MeRow 同口径：24dp 图标框 + 15sp 标题 + 淡灰箭头，行高 52。 */
@Composable
private fun ExtraRow(
    @DrawableRes icon: Int,
    title: String,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val sec = MaterialTheme.colorScheme.onSurfaceVariant
    Row(
        Modifier.fillMaxWidth().height(52.dp).tapable { onClick() },
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.width(24.dp), contentAlignment = Alignment.CenterStart) {
            Icon(
                painterResource(icon), null, tint = V2.accent, modifier = Modifier.size(17.dp)
            )
        }
        Spacer(Modifier.width(12.dp))
        Text(
            tr(title), fontSize = 15.sp, color = ink, maxLines = 1,
            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        Spacer(Modifier.width(2.dp))
        Icon(
            painterResource(R.drawable.ic_chevron), null,
            tint = sec.copy(alpha = 0.42f), modifier = Modifier.size(13.dp)
        )
    }
}
