package com.aevis.android.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.scaleIn
import androidx.compose.ui.graphics.asImageBitmap
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.SdkConsent
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 商城 / 充值页（2026-11-29 版式对齐 iOS ShopView）。
 *
 * 版式按 iOS ShopView 重做：顶部标题 + 余额卡 + 页内 tab 固定，商品区 2 列网格、
 * 选中描边、底部贴底购买栏（按钮高 50、不跟着滚）。
 *
 * 支付链路（2026-12-11 统一）：墨点走 `Api.rechargeOrder`（`POST /v1/points/recharge`），
 * 会员 / 额度 / 按次走 `Api.shopOrder`（`POST /v1/shop/order`）—— 后者与 iOS 同源。
 * 下单后抬起 `PayDialog`（2026-12-10 起只做外跳 + 订单状态轮询，不渲染二维码）：
 * `channel == "alipay"` 外跳支付宝 H5，`wxpay` 打开聚合短链。
 *
 * 老的 `Api.rechargeQr`（先打 `/points/recharge/qr` 再回退）和 `PaySheetHost`
 * 那套 `paySession` 收银台半窗已下线，见本文件末尾的说明。
 */
@Composable
fun RechargeScreen(onBack: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    var points by remember { mutableIntStateOf(-1) }
    var me by remember { mutableStateOf<Api.MeInfo?>(Api.cachedMe()) }

    // 页内 tab：iOS ShopView 用 SegmentedTabs 分品类；这里只保留真能买的墨点 / 会员
    var tab by remember { mutableIntStateOf(0) }

    // 墨点六档：与 PointPacks 的商品口径完全一致，不动任何接口结构
    val packs = defaultPointPacks
    var selectedPack by remember { mutableStateOf<UiPointPack?>(null) }
    var memberProducts by remember { mutableStateOf<List<Api.ShopProduct>>(emptyList()) }
    var selectedMember by remember { mutableStateOf<Api.ShopProduct?>(null) }

    var paying by remember { mutableStateOf(false) }
    var payInfo by remember { mutableStateOf<PayInfo?>(null) }

    // 2026-12-12（Phase 2）：回前台重拉。墨点/商品失败都保留旧值（-1 会让界面闪「—」）。
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch) {
        val b = withContext(Dispatchers.IO) { runCatching { Api.balance() }.getOrNull() }
        if (b != null && b >= 0) points = b
        runCatching { Api.me() }.getOrNull()?.let { me = it }
        val mp = withContext(Dispatchers.IO) {
            runCatching { Api.shopProducts() }.getOrNull()
        }?.filter { it.kind == "member" && it.priceCents > 0 }
        if (mp != null && mp.isNotEmpty()) memberProducts = mp
        if (selectedPack == null) selectedPack = packs.first()
        if (selectedMember == null) selectedMember = memberProducts.firstOrNull()
    }

    BackHandler { onBack() }

    payInfo?.let { info ->
        PayDialog(
            info = info,
            onClose = { payInfo = null },
            onPaid = { qty ->
                payInfo = null
                Toast.makeText(ctx, "到账 $qty", Toast.LENGTH_LONG).show()
                com.aevis.android.core.ChatPrefs.bumpUi()
            }
        )
    }

    // 2026-12-09 支付分链：点「立即支付」先问一句走哪条通道 ——
    // 微信 = 出码（老逻辑，一行没动）/ 支付宝 = 官方 H5 直接外跳（不出码）。
    var askChannel by remember { mutableStateOf<((String) -> Unit)?>(null) }
    askChannel?.let { pick ->
        PayChannelPicker(
            onDismiss = { askChannel = null },
            onPick = { ch -> askChannel = null; pick(ch) }
        )
    }

    // 底部购买栏触发：墨点走 /v1/points/recharge，会员走 /v1/shop/order（与 iOS 同源）
    fun checkout(ch: String = PAY_CH_WX) {
        if (paying) return
        if (tab == 0) {
            val p = selectedPack ?: return
            paying = true
            scope.launch(Dispatchers.IO) {
                // 2026-12-11：不再打老端点 `/points/recharge/qr`（后端已下线，每次都先吃一发
                // 404 再回退），直接走按 pay_type 分流的新契约。
                val o = runCatching { Api.rechargeOrder(p.code, ch) }.getOrNull()
                withContext(Dispatchers.Main) {
                    paying = false
                    if (o != null) {
                        payInfo = PayInfo(
                            o.orderNo, "Aevis 积分 ${o.points}",
                            o.amountYuan, "${o.points} 积分", o.qrContentForScan, "points",
                            channel = o.channel, payUrl = o.payUrl
                        )
                    } else {
                        Toast.makeText(
                            ctx, Api.lastPayError.ifBlank { "下单失败" }, Toast.LENGTH_LONG
                        ).show()
                    }
                }
            }
        } else {
            val p = selectedMember ?: return
            paying = true
            scope.launch(Dispatchers.IO) {
                val o = runCatching { Api.shopOrder(p.id, ch) }.getOrNull()
                withContext(Dispatchers.Main) {
                    paying = false
                    if (o == null) {
                        Toast.makeText(
                            ctx, Api.lastPayError.ifBlank { "下单失败" }, Toast.LENGTH_LONG
                        ).show()
                    } else {
                        payInfo = PayInfo(
                            orderNo = o.orderId,
                            title = p.title.ifBlank { "AEVIS 会员" },
                            amountYuan = "%.2f".format(java.util.Locale.US, p.priceCents / 100.0),
                            qty = "%d 天".format(if (o.days > 0) o.days else p.days),
                            qrContent = o.qrContent,
                            kind = "member", shop = true,
                            payUrl = o.payUrl.ifBlank { o.payLink },
                            channel = o.channel
                        )
                    }
                }
            }
        }
    }

    val enabled = if (tab == 0) selectedPack != null else selectedMember != null
    val payLabel = when {
        tab == 0 && selectedPack != null -> "立即充值 ${selectedPack?.label.orEmpty()}"
        tab == 1 && selectedMember != null ->
            "立即开通 ¥%.2f".format(java.util.Locale.US, (selectedMember?.priceCents ?: 0) / 100.0)
        else -> "请选择套餐"
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = "商城", onBack = onBack)

        // 余额卡：玻璃 V2Card，数字 26sp（对齐 iOS pointsTab），固定不滚
        V2Card(Modifier.padding(horizontal = V2.gutter, vertical = 6.dp)) {
            Row(verticalAlignment = Alignment.Bottom) {
                Column(Modifier.weight(1f)) {
                    Text(tr("当前余额"), fontSize = 12.sp, color = ink.copy(alpha = 0.45f))
                    Spacer(Modifier.height(4.dp))
                    Row(verticalAlignment = Alignment.Bottom) {
                        // 2026-12-11：「小鱼干」改「墨点」，数字左边挂小墨点标识
                        InkDot(20.dp)
                        Spacer(Modifier.width(6.dp))
                        Text(
                            if (points >= 0) "$points" else "—",
                            fontSize = 26.sp, fontWeight = FontWeight.Bold,
                            color = ink, letterSpacing = (-1).sp
                        )
                        Spacer(Modifier.width(5.dp))
                        Text(
                            com.aevis.android.core.HotConfig.shopUi()?.currency?.name
                                ?.takeIf { it.isNotBlank() } ?: tr("墨点"),
                            fontSize = 12.sp, color = ink.copy(alpha = 0.42f),
                            modifier = Modifier.padding(bottom = 5.dp)
                        )
                    }
                }
                Text(tr("1 元 = 100 墨点"), fontSize = 11.sp, color = ink.copy(alpha = 0.35f))
            }
        }

        Spacer(Modifier.height(10.dp))
        SegmentedTabs(tabs = listOf(tr("墨点"), tr("会员")), selected = tab, onSelect = { tab = it })

        // 内容区：tab 内滚动，不外包 ScrollView（iOS ShopView 同款）
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(V2.sectionGap))
            when (tab) {
                0 -> {
                    Text(tr("选择档位"), fontSize = V2.sub, fontWeight = FontWeight.Medium,
                        color = ink.copy(alpha = 0.5f),
                        modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp))
                    Spacer(Modifier.height(8.dp))
                    PointGrid(packs, selectedPack) { selectedPack = it }
                }
                else -> {
                    Text(tr("会员"), fontSize = V2.sub, fontWeight = FontWeight.Medium,
                        color = ink.copy(alpha = 0.5f),
                        modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp))
                    Spacer(Modifier.height(8.dp))
                    MemberGrid(memberProducts, selectedMember) { selectedMember = it }
                }
            }
            Spacer(Modifier.height(18.dp))
            Text(
                tr("点「立即支付」会在浏览器 / 微信 / 支付宝中打开付款页；付完自动到账。"),
                fontSize = 11.sp, color = ink.copy(alpha = 0.35f), lineHeight = 16.sp,
                modifier = Modifier.padding(horizontal = V2.gutter)
            )
            Spacer(Modifier.height(24.dp))
        }

        // 底部贴底购买栏：按钮不跟着滚（iOS safeAreaInset 同款），高 50 实底、禁用 alpha 0.45
        Box(
            Modifier.fillMaxWidth()
                .background(MaterialTheme.colorScheme.background)
                .padding(horizontal = V2.gutter, vertical = 10.dp)
                .navigationBarsPadding()
        ) {
            Box(
                Modifier.fillMaxWidth().height(50.dp)
                    .clip(squircle(25.dp))
                    .background(if (enabled) V2.accentDeep else V2.accentDeep.copy(alpha = 0.45f))
                    // 2026-12-09：先选支付方式（微信出码 / 支付宝外跳），选完再下单
                    .tapable(onClick = { if (enabled) askChannel = { ch -> checkout(ch) } }),
                contentAlignment = Alignment.Center
            ) {
                Text(payLabel, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    color = Color.White)
            }
        }
    }
}

/** 墨点档位的 UI 表示（与 PointPacks 商品口径一致，不动任何接口结构）。*/
internal data class UiPointPack(val code: String, val label: String, val points: Int)

internal val defaultPointPacks = listOf(
    UiPointPack("pt_1", "1 元", 100),
    UiPointPack("pt_6", "6 元", 600),
    UiPointPack("pt_18", "18 元", 1800),
    UiPointPack("pt_30", "30 元", 3000),
    UiPointPack("pt_68", "68 元", 6800),
    UiPointPack("pt_128", "128 元", 12800)
)

/** 2 列商品网格：每行两个 weight 等宽的卡，避免 LazyVerticalGrid 嵌在 verticalScroll 里的嵌套滚动。*/
@Composable
internal fun PointGrid(
    packs: List<UiPointPack>,
    selected: UiPointPack?,
    onSelect: (UiPointPack) -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(
        Modifier.padding(horizontal = V2.gutter),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        packs.chunked(2).forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                row.forEach { p ->
                    Box(Modifier.weight(1f)) {
                        ShopPackCard(on = selected?.code == p.code, onClick = { onSelect(p) }) {
                            Text("${p.points} 墨点", fontSize = 17.sp,
                                fontWeight = FontWeight.Bold, color = ink)
                            Spacer(Modifier.height(3.dp))
                            Text(p.label, fontSize = 12.sp, color = ink.copy(alpha = 0.5f))
                            Spacer(Modifier.height(10.dp))
                            Text(
                                "¥%.0f".format(java.util.Locale.US,
                                    p.label.removeSuffix(" 元").toDoubleOrNull() ?: 0.0),
                                fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = V2.accent
                            )
                        }
                    }
                }
                if (row.size == 1) Spacer(Modifier.weight(1f))
            }
        }
    }
}

/** 会员商品网格：服务端商品列表，2 列卡片，选中描边强调。*/
@Composable
private fun MemberGrid(
    products: List<Api.ShopProduct>,
    selected: Api.ShopProduct?,
    onSelect: (Api.ShopProduct) -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    if (products.isEmpty()) {
        Text(tr("会员档位加载中…"), fontSize = V2.tiny, color = ink.copy(alpha = 0.45f),
            modifier = Modifier.padding(horizontal = V2.gutter, vertical = 16.dp))
        return
    }
    Column(
        Modifier.padding(horizontal = V2.gutter),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        products.chunked(2).forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                row.forEach { p ->
                    Box(Modifier.weight(1f)) {
                        ShopPackCard(on = selected?.id == p.id, onClick = { onSelect(p) }) {
                            Text(
                                p.title.ifBlank { "AEVIS 会员" }, fontSize = 12.sp,
                                fontWeight = FontWeight.Medium, color = ink, maxLines = 1
                            )
                            Spacer(Modifier.height(6.dp))
                            Text(
                                "¥%.2f".format(java.util.Locale.US, p.priceCents / 100.0),
                                fontSize = 17.sp, fontWeight = FontWeight.Bold, color = V2.accent
                            )
                            Spacer(Modifier.height(3.dp))
                            Text("%d 天".format(p.days), fontSize = 11.5.sp,
                                color = ink.copy(alpha = 0.5f))
                            // 2026-12-05：三条权益拆成三行（立得墨点 / 本周额度 / 免费分钟），
                            // 和会员页的 2×2 卡一个口径；0 值写「—」保证每张卡高度一致。
                            Spacer(Modifier.height(6.dp))
                            TierLineSmall(
                                tr("立得墨点"),
                                if (p.grantPoints > 0) "${p.grantPoints}" else "—"
                            )
                            TierLineSmall(
                                tr("本周额度"),
                                if (p.weekTotal > 0) "${p.weekTotal} 点" else "—"
                            )
                            TierLineSmall(
                                tr("免费分钟"),
                                if (p.freeMinutes > 0) "${p.freeMinutes} 分钟" else "—"
                            )
                        }
                    }
                }
                if (row.size == 1) Spacer(Modifier.weight(1f))
            }
        }
    }
}

/**
 * 商品卡：圆角 14 玻璃底、选中 1.5dp V2.accent 描边（对齐 iOS packageCell）。
 *
 * 2026-12-05（1.1.118）：选中时右上角补一个对勾 —— iOS 2.37 会员卡就是这个反馈，
 * 只靠描边在浅色底上不够明显。
 */
@Composable
internal fun ShopPackCard(
    on: Boolean,
    onClick: () -> Unit,
    content: @Composable () -> Unit
) {
    val shape = squircle(14.dp)
    Box(
        Modifier
            .shadow(elevation = 3.dp, shape = shape,
                ambientColor = Color.Black.copy(alpha = 0.05f),
                spotColor = Color.Black.copy(alpha = 0.05f))
            .clip(shape)
            .background(MaterialTheme.colorScheme.surface)
            .then(if (on) Modifier.border(1.5.dp, V2.accent, shape) else Modifier)
            .tapable(onClick = onClick)
    ) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) { content() }
        if (on) {
            Icon(
                painterResource(R.drawable.ic_login_check), null,
                tint = V2.accent,
                modifier = Modifier.align(Alignment.TopEnd).padding(8.dp).size(14.dp)
            )
        }
    }
}

/** 会员卡里的一行小权益（标签左、值右，10sp）。*/
@Composable
private fun TierLineSmall(label: String, value: String) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 10.sp, color = ink.copy(alpha = 0.5f),
            modifier = Modifier.weight(1f))
        Text(value, fontSize = 10.sp, fontWeight = FontWeight.Medium,
            color = ink.copy(alpha = 0.8f))
    }
}

/**
 * 支付宝（`channel == "alipay"`）专用：`ACTION_VIEW` 直接交给支付宝 App / 系统浏览器。
 *
 * ⚠️ 硬要求（2026-12-09）：支付宝的 `https://openapi.alipay.com/gateway.do?...`
 * **只能外部打开**，绝对不能用 WebView 在 App 内加载 —— 支付宝会直接拒付。
 * 打不开（没浏览器 / `ActivityNotFoundException`）就退化成「复制链接 + toast」，
 * 让用户自己粘到支付宝/浏览器里，别留一个点了没反应的按钮。
 *
 * @return true = 已经成功抛给外部 App
 */
internal fun payJumpExternal(ctx: android.content.Context, url: String): Boolean {
    val u = url.trim()
    if (u.isBlank()) return false
    val ok = runCatching {
        val i = Intent(Intent.ACTION_VIEW, Uri.parse(u))
        // Compose 里偶尔拿到 application 上下文，必须带 NEW_TASK
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ctx.startActivity(i)
    }.isSuccess
    if (ok) return true
    // 兜底：复制到剪贴板 + 明确告诉用户（ActivityNotFoundException 也走这里）
    copyToClipboard(ctx, u, "未找到浏览器，链接已复制")
    return false
}

/** 把支付链接塞进剪贴板（外跳失败 / 用户手动付款时用）。*/
internal fun copyToClipboard(
    ctx: android.content.Context, url: String,
    toast: String = "链接已复制"
) {
    val u = url.trim()
    if (u.isBlank()) return
    runCatching {
        val cm = ctx.getSystemService(android.content.Context.CLIPBOARD_SERVICE)
                as android.content.ClipboardManager
        cm.setPrimaryClip(android.content.ClipData.newPlainText("pay", u))
    }
    Toast.makeText(ctx, toast, Toast.LENGTH_LONG).show()
}

/** 支付方式：`wxpay` = 聚合码（微信扫）/ `alipay` = 支付宝 H5 外跳。*/
internal const val PAY_CH_WX = "wxpay"
internal const val PAY_CH_ALI = "alipay"

/**
 * 「选择支付方式」半窗（2026-12-09，对齐 iOS ShopView 的 channelPicker）。
 *
 * 为什么要它：后端今天起按 `pay_type` 真分通道，支付宝必须**主动要**；不然只拿到
 * 聚合短链，支付宝扫出来只会提示「请用浏览器打开」。微信这条路（聚合码）原样不动。
 */
@Composable
internal fun PayChannelPicker(onDismiss: () -> Unit, onPick: (String) -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    // 2026-12-11：SDK 清单里关掉的渠道**不出现在这里**（关闭微信支付 → 没有微信那一行）。
    // 两个都关掉时只剩「取消」，用户回上一页就是 —— 不假装还能付。
    val ctx = LocalContext.current
    val wxOn = remember { SdkConsent.allowed(ctx, SdkConsent.WXPAY, "wechatpay") }
    val aliOn = remember { SdkConsent.allowed(ctx, SdkConsent.ALIPAY_PAY) }
    androidx.compose.ui.window.Dialog(onDismissRequest = onDismiss) {
        V2Card(Modifier.fillMaxWidth().padding(horizontal = 26.dp), pad = 18.dp) {
            Column(Modifier.fillMaxWidth()) {
                Text(tr("选择支付方式"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("付款完成后回到本页自动确认到账"),
                    fontSize = 11.sp, color = ink.copy(alpha = 0.45f)
                )
                Spacer(Modifier.height(14.dp))
                if (wxOn) {
                    ChannelRow(
                        name = tr("微信支付"), desc = tr("打开付款页，再用微信付"),
                        bg = Color(0xFF4AB85C), mark = "微"
                    ) { onPick(PAY_CH_WX) }
                    Spacer(Modifier.height(8.dp))
                }
                if (aliOn) {
                    ChannelRow(
                        name = tr("支付宝"), desc = tr("直接打开支付宝付款"),
                        bg = Color(0xFF1677FF), mark = "支"
                    ) { onPick(PAY_CH_ALI) }
                    Spacer(Modifier.height(8.dp))
                }
                if (!wxOn && !aliOn) {
                    Text(
                        tr("支付渠道已在「第三方 SDK 清单」里全部关闭，打开后才能付款。"),
                        fontSize = 11.sp, lineHeight = 16.sp, color = ink.copy(alpha = 0.45f)
                    )
                    Spacer(Modifier.height(8.dp))
                }
                Spacer(Modifier.height(4.dp))
                Box(
                    Modifier.fillMaxWidth().heightIn(min = 40.dp)
                        .clip(squircle(12.dp))
                        .background(ink.copy(alpha = 0.06f))
                        .tapable { onDismiss() },
                    contentAlignment = Alignment.Center
                ) { Text(tr("取消"), fontSize = 13.sp, color = ink.copy(alpha = 0.6f)) }
            }
        }
    }
}

@Composable
private fun ChannelRow(
    name: String, desc: String, bg: Color, mark: String, onClick: () -> Unit
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp)
            .clip(squircle(14.dp))
            .background(bg.copy(alpha = 0.12f))
            .tapable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            Modifier.size(30.dp).clip(squircle(9.dp)).background(bg),
            contentAlignment = Alignment.Center
        ) {
            Text(mark, fontSize = 15.sp, fontWeight = FontWeight.Bold, color = Color.White)
        }
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(name, fontSize = 14.sp, fontWeight = FontWeight.Medium)
            Spacer(Modifier.height(2.dp))
            Text(desc, fontSize = 10.5.sp,
                color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f))
        }
    }
}


/**
 * 全局支付半窗 —— **2026-12-11 下线，函数只留一个空壳**。
 *
 * 它服务的 `PayState` → `POST /v1/pay/session`（老收银台 `https://aevis.cn/pay/`）
 * 那条链路已经整条废弃：
 *   · 收银台只认写死的 `member_15 / member_29 / member_7d…`，按次商品
 *     （`ds_use_100`）根本报不出价；
 *   · 它从不返回 `pay_link` / `code_url`，客户端既没码可扫、也无可确认的订单号；
 *   · 支付宝在 `PAY_ALIPAY_ENABLED` 关闭时被 `4205` 直接拒掉。
 * 现在所有支付统一走 `PayDialog`（`shopOrder` / `rechargeOrder` + 外跳 + 查单轮询）。
 *
 * 保留空实现是因为调用点在 `ui/Screens.kt` 的 Shell 里（那一行暂时不动，
 * 免得和同一分支上正在改 Screens.kt 的同学打架）；它不再有任何可渲染的内容。
 */
@Composable
internal fun PaySheetHost() {
    // 空：老收银台半窗已下线，见上面的说明。
}


// 2026-12-10：`payQrBitmap`（本地画支付二维码）已删除 —— 用户口径改成
// 「所有支付一律外跳系统浏览器/微信/支付宝」，支付链路里不再有任何二维码渲染。
// 扫码页 / 群二维码走各自页面自己的 zxing 调用，与本文件无关。

/**
 * 墨点六档套餐（2026-11-16 从 `RechargeScreen` 抽出来，商城页复用）。
 *
 * 自带 `V2Card` 和外层 gutter —— 两个页面的位置都一样，调用方只管插进去。
 */
@Composable
internal fun PointPacks() {
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    val packs = defaultPointPacks
    var selected by remember { mutableStateOf<UiPointPack?>(null) }

    // 2026-11-27 用户：聚合支付 —— 不再让用户选微信/支付宝，点套餐直接出同一张码，
    // 扫码的 App（微信/支付宝）由服务端按 UA 自动分流。
    // 2026-12-09 修正：支付宝扫聚合短链只会提示「请用浏览器打开」，改成主动选通道。
    // 2026-12-10 用户再改口径：**微信也不出码了**，一律外跳付款页（见 PayDialog）。
    var paying by remember { mutableStateOf(false) }
    var payInfo by remember { mutableStateOf<PayInfo?>(null) }
    var askChannel by remember { mutableStateOf<((String) -> Unit)?>(null) }
    askChannel?.let { pick ->
        PayChannelPicker(
            onDismiss = { askChannel = null },
            onPick = { ch -> askChannel = null; pick(ch) }
        )
    }
    payInfo?.let { info ->
        PayDialog(
            info = info,
            onClose = { payInfo = null },
            onPaid = { qty ->
                payInfo = null
                Toast.makeText(ctx, "充值到账 $qty", Toast.LENGTH_LONG).show()
                com.aevis.android.core.ChatPrefs.bumpUi()
            }
        )
    }

    fun buy(pack: UiPointPack, ch: String = PAY_CH_WX) {
        if (paying) return
        paying = true
        scope.launch(Dispatchers.IO) {
            // 2026-12-11：同 `checkout` —— 直接打新契约，不再先试 `/points/recharge/qr`
            val o = runCatching { Api.rechargeOrder(pack.code, ch) }.getOrNull()
            withContext(Dispatchers.Main) {
                paying = false
                if (o != null) {
                    payInfo = PayInfo(
                        o.orderNo, "Aevis 积分 ${o.points}",
                        o.amountYuan, "${o.points} 积分", o.qrContentForScan, "points",
                        channel = o.channel, payUrl = o.payUrl
                    )
                } else {
                    Toast.makeText(
                        ctx, Api.lastPayError.ifBlank { "下单失败" }, Toast.LENGTH_LONG
                    ).show()
                }
            }
        }
    }

    // 2026-11-29：按 iOS ShopView 的 2 列网格商品卡重做（原来是单列 list 行）。
    // 点卡片 = 选支付方式 → Api.rechargeOrder → PayDialog（外跳 + 查单轮询）。
    Column(
        Modifier.padding(horizontal = V2.gutter),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        packs.chunked(2).forEach { row ->
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                row.forEach { pack ->
                    Box(Modifier.weight(1f)) {
                        ShopPackCard(
                            on = selected == pack,
                            // 2026-12-09：点卡片先选支付方式（微信出码 / 支付宝外跳）
                            onClick = { selected = pack; askChannel = { ch -> buy(pack, ch) } }
                        ) {
                            Text(
                                pack.points.toString(),
                                fontSize = 22.sp, fontWeight = FontWeight.Bold,
                                color = ink, letterSpacing = (-0.6).sp
                            )
                            Spacer(Modifier.height(3.dp))
                            Text(tr("墨点"), fontSize = 11.sp, color = ink.copy(alpha = 0.42f))
                            Spacer(Modifier.height(9.dp))
                            Text(
                                pack.label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                                color = if (selected == pack) V2.accent else ink.copy(alpha = 0.75f)
                            )
                        }
                    }
                }
                if (row.size == 1) Spacer(Modifier.weight(1f))
            }
        }
        if (paying) {
            Text(
                tr("正在创建订单…"), fontSize = 11.5.sp,
                color = ink.copy(alpha = 0.45f),
                modifier = Modifier.padding(top = 2.dp)
            )
        }
    }
}


/**
 * AEVIS 会员（2026-11-27 重做）。
 *
 * 旧的 7/30/90 天三档已从服务端下架（`MEMBER_PRICE_CENTS` 只剩 `member_x` = 19.90/30 天），
 * 这里跟着收敛成服务端驱动：商品、价格、权益全读 `/v1/shop/products` 的 `kind=="member"`，
 * 下单走 `/v1/shop/order`（与 iOS 的 MemberView 同一条链路）。
 */
@Composable
internal fun MemberPacks() {
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var products by remember { mutableStateOf<List<Api.ShopProduct>>(emptyList()) }
    var paying by remember { mutableStateOf(false) }
    var payInfo by remember { mutableStateOf<PayInfo?>(null) }
    // 2026-12-09：支付宝要主动要通道（官方 H5 外跳），微信仍走聚合码
    var askChannel by remember { mutableStateOf<((String) -> Unit)?>(null) }
    askChannel?.let { pick ->
        PayChannelPicker(
            onDismiss = { askChannel = null },
            onPick = { ch -> askChannel = null; pick(ch) }
        )
    }
    payInfo?.let { info ->
        PayDialog(
            info = info,
            onClose = { payInfo = null },
            onPaid = { qty ->
                payInfo = null
                Toast.makeText(ctx, "会员已开通 $qty", Toast.LENGTH_LONG).show()
                com.aevis.android.core.ChatPrefs.bumpUi()
            }
        )
    }
    // 2026-12-12（Phase 2）：这个 `Unit` 是会员档列表 —— 也接上回前台重拉
    val syncEpoch2 = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch2) {
        val ps = withContext(Dispatchers.IO) {
            runCatching { Api.shopProducts() }.getOrNull()
        }?.filter { it.kind == "member" && it.priceCents > 0 }
        if (ps != null && ps.isNotEmpty()) products = ps
    }

    // 2026-12-09：`ch` = 用户刚选的支付方式（微信聚合码 / 支付宝官方 H5 外跳）
    fun buyMember(p: Api.ShopProduct, ch: String) {
        if (paying) return
        paying = true
        scope.launch(Dispatchers.IO) {
            val o = runCatching { Api.shopOrder(p.id, ch) }.getOrNull()
            withContext(Dispatchers.Main) {
                paying = false
                if (o == null) {
                    Toast.makeText(
                        ctx, Api.lastPayError.ifBlank { "下单失败" }, Toast.LENGTH_LONG
                    ).show()
                } else {
                    payInfo = PayInfo(
                        orderNo = o.orderId,
                        title = p.title.ifBlank { "AEVIS 会员" },
                        amountYuan = "%.2f".format(
                            java.util.Locale.US, p.priceCents / 100.0
                        ),
                        qty = "%d 天".format(if (o.days > 0) o.days else p.days),
                        qrContent = o.qrContent,
                        kind = "member", shop = true,
                        payUrl = o.payUrl.ifBlank { o.payLink },
                        channel = o.channel
                    )
                }
            }
        }
    }

    V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
        if (products.isEmpty()) {
            Text(
                tr("会员档位加载中…"), fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 16.dp)
            )
            return@V2Card
        }
        products.forEachIndexed { i, p ->
            if (i > 0) Box(
                Modifier.fillMaxWidth().height(0.5.dp).background(ink.copy(alpha = 0.07f))
            )
            Column(
                Modifier.fillMaxWidth()
                    // 2026-12-09：先选支付方式（支付宝不再扫码，直接外跳）
                    .tapable { askChannel = { ch -> buyMember(p, ch) } }
                    .padding(horizontal = V2.gutter, vertical = 12.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            p.title.ifBlank { "AEVIS 会员" }, fontSize = V2.body,
                            fontWeight = FontWeight.Medium
                        )
                        Spacer(Modifier.height(2.dp))
                        Text(
                            "%d 天 · 固定期限，可续期".format(p.days),
                            fontSize = 11.sp, color = ink.copy(alpha = 0.42f)
                        )
                    }
                    Text(
                        "¥%.1f".format(java.util.Locale.US, p.priceCents / 100.0),
                        fontSize = 15.sp, fontWeight = FontWeight.SemiBold
                    )
                }
                if (p.benefits.isNotEmpty()) {
                    Spacer(Modifier.height(6.dp))
                    Text(
                        p.benefits.joinToString(" · "),
                        fontSize = 10.5.sp, color = ink.copy(alpha = 0.5f), lineHeight = 15.sp
                    )
                }
            }
        }
    }
}

/** 弹层数据（积分/会员/额度共用）。*/
internal data class PayInfo(
    val orderNo: String, val title: String, val amountYuan: String,
    val qty: String, val qrContent: String, val kind: String,
    /// 2026-11-27：商城订单（/v1/shop/order）查单走 /v1/shop/orders/<id>，
    /// 墨点充值仍走 /v1/points/recharge/<no>。两个接口的 state 字段口径一致。
    val shop: Boolean = false,
    /// 2026-11-30：服务端给的收银台地址（`payurl`）。2026-12-10 起是**唯一**付款入口
    /// （外跳系统浏览器 / 微信 / 支付宝），不再拿来画码。**不要**自己拼这个 URL。
    val payUrl: String = "",
    /// 2026-12-09：服务端下发的支付通道。`alipay` = 官方 H5 直跳；`epay` / 空 = 聚合短链。
    /// 2026-12-10：两者都不再出码，一律外跳。
    val channel: String = ""
) {
    val isAlipay: Boolean get() = channel.equals("alipay", ignoreCase = true)
}

/**
 * 支付弹层（2026-11-18，182；2026-12-10 全渠道外跳）。
 *
 * ⚠️ 2026-12-10 用户改口径：**客户端不再渲染任何二维码**（`payQrBitmap` 在这条链路上
 * 已经不用了）。原因：
 *   · 聚合短链画成码 → 微信扫完还要再跳一次浏览器；支付宝扫只会提示「请用浏览器打开」；
 *   · 直接 `Intent.ACTION_VIEW` 交出去，微信/支付宝/H5 各自接管，一步到位。
 * 弹层本身留着，只做三件事：**自动外跳一次** + 「打开微信/支付宝 / 浏览器 / 复制链接」
 * 兜底 + **查单轮询**（付完自动进成功态）。
 */
@Composable
internal fun PayDialog(info: PayInfo, onClose: () -> Unit, onPaid: (String) -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val isAlipay = info.isAlipay
    // 2026-12-10：所有通道都外跳。支付宝 = 官方 H5（payUrl）；
    // 微信（epay）= 聚合短链（payUrl 后端就是短链）。两个都没有才提示下单失败。
    val openUrl = info.payUrl.trim().ifBlank {
        val q = info.qrContent.trim()
        if (q.startsWith("http")) q else ""
    }
    var secs by remember(info.orderNo) { mutableIntStateOf(120) }
    var paid by remember(info.orderNo) { mutableStateOf(false) }
    var tip by remember(info.orderNo) { mutableStateOf("") }
    // 进弹层自动外跳一次（用户已经选过支付方式了）
    var jumped by remember(info.orderNo) { mutableStateOf(false) }
    LaunchedEffect(info.orderNo) {
        if (!jumped && !paid) {
            jumped = true
            if (openUrl.isBlank()) tip = "支付链接为空，请重新下单"
            else payJumpExternal(ctx, openUrl)
        }
    }
    val created = remember(info.orderNo) {
        java.text.SimpleDateFormat("yyyy-MM-dd HH:mm:ss", java.util.Locale.US)
            .format(java.util.Date())
    }

    // 查单分流（2026-11-27）：商城订单 → /v1/shop/orders/<id>；墨点充值 → /v1/points/recharge/<no>
    val poll: (PayInfo) -> Pair<String, Int> = { i ->
        if (i.shop) Api.shopOrderStatus(i.orderNo) else Api.rechargeStatus(i.orderNo)
    }

    LaunchedEffect(info.orderNo) {
        launch {
            while (secs > 0) {
                kotlinx.coroutines.delay(1000)
                secs -= 1
            }
        }
        while (kotlin.coroutines.coroutineContext[kotlinx.coroutines.Job]?.isActive != false) {
            kotlinx.coroutines.delay(2000)
            if (paid) break
            val (st, _) = withContext(Dispatchers.IO) {
                runCatching { poll(info) }.getOrDefault("" to 0)
            }
            if (st == "paid") { paid = true; onPaid(info.qty); break }
            if (st == "closed" || secs <= 0) break
        }
    }

    androidx.compose.ui.window.Dialog(onDismissRequest = onClose) {
        V2Card(Modifier.fillMaxWidth().padding(horizontal = 22.dp), pad = 18.dp) {
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(
                    // 2026-11-30：标题与成功态按类型分开 —— 额度不是「充值」，
                    // 按次更不是墨点。三套单位混用是用户投诉的原点。
                    if (paid) when (info.kind) {
                        "quota" -> tr("聊天额度已到账")
                        "uses" -> tr("按次次数已到账")
                        else -> tr("充值成功")
                    }
                    else when (info.kind) {
                        "member" -> if (isAlipay) tr("支付宝开通会员")
                                    else tr("微信/支付宝扫码开通会员")
                        "quota" -> if (isAlipay) tr("支付宝购买聊天额度")
                                   else tr("微信/支付宝扫码购买聊天额度")
                        "uses" -> if (isAlipay) tr("支付宝购买按次次数")
                                  else tr("微信/支付宝扫码购买按次次数")
                        else -> if (isAlipay) tr("支付宝付款")
                                else tr("微信/支付宝扫码支付")
                    },
                    fontSize = 15.sp, fontWeight = FontWeight.SemiBold
                )
                Spacer(Modifier.height(8.dp))
                Text("¥${info.amountYuan}", fontSize = 34.sp, fontWeight = FontWeight.Bold)
                Text(info.qty, fontSize = 12.sp, color = ink.copy(alpha = 0.5f))
                if (paid && info.kind == "quota") {
                    Spacer(Modifier.height(3.dp))
                    Text(
                        tr("聊天额度已加满 · 不占每周额度"),
                        fontSize = 11.sp, color = ink.copy(alpha = 0.45f)
                    )
                }
                Spacer(Modifier.height(10.dp))
                if (paid) {
                    Icon(
                        painterResource(R.drawable.ic_check), contentDescription = "已支付",
                        tint = Color.Unspecified, modifier = Modifier.size(52.dp)
                    )
                } else if (isAlipay) {
                    // 2026-12-09 用户投诉的那个坑：支付宝单**不再画码**。
                    // 留给用户的是一条确定的路：已跳出去了 + 一个「打开支付宝」的回头键。
                    Text(
                        tr("已在支付宝中打开"),
                        fontSize = 15.sp, fontWeight = FontWeight.Medium,
                        modifier = Modifier.padding(top = 6.dp)
                    )
                    Spacer(Modifier.height(5.dp))
                    Text(
                        tr("付款完成后自动到账；没跳过去就点下面重新打开"),
                        fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f),
                        lineHeight = 17.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center
                    )
                    Spacer(Modifier.height(12.dp))
                    Box(
                        Modifier.fillMaxWidth(0.7f).heightIn(min = 42.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(Color(0xFF1677FF))
                            .tapable { payJumpExternal(ctx, openUrl) },
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            tr("打开支付宝"), fontSize = 13.5.sp,
                            color = Color.White, fontWeight = FontWeight.Medium
                        )
                    }
                    Spacer(Modifier.height(6.dp))
                } else {
                    // 2026-12-10：微信（epay）也不再出二维码 —— 一样外跳聚合短链。
                    Text(
                        tr("已打开浏览器付款"),
                        fontSize = 15.sp, fontWeight = FontWeight.Medium,
                        modifier = Modifier.padding(top = 6.dp)
                    )
                    Spacer(Modifier.height(5.dp))
                    Text(
                        tr("付款完成后自动到账；没跳过去就点下面重新打开"),
                        fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f),
                        lineHeight = 17.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center
                    )
                    if (openUrl.isBlank()) {
                        Spacer(Modifier.height(8.dp))
                        Text(
                            tr("支付链接为空，请重新下单"),
                            fontSize = 12.sp, color = V2.alert
                        )
                    }
                    Spacer(Modifier.height(12.dp))
                    Box(
                        Modifier.fillMaxWidth(0.7f).heightIn(min = 42.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(Color(0xFF4AB85C))
                            .tapable {
                                // 先试着直达微信（聚合短链在微信内才出微信码），
                                // 没装微信 / 打不开就退化到系统浏览器
                                val ok = openUrl.isNotBlank() && runCatching {
                                    ctx.startActivity(
                                        Intent(Intent.ACTION_VIEW, Uri.parse(openUrl))
                                            .setPackage("com.tencent.mm")
                                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    )
                                }.isSuccess
                                if (!ok) payJumpExternal(ctx, openUrl)
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            tr("打开微信"), fontSize = 13.5.sp,
                            color = Color.White, fontWeight = FontWeight.Medium
                        )
                    }
                    Spacer(Modifier.height(6.dp))
                }
                Spacer(Modifier.height(8.dp))
                if (!paid) {
                    Text(
                        if (secs > 0) "%d:%02d 内有效，付完自动到账".format(secs / 60, secs % 60)
                        else "链接已过期，请重新下单",
                        fontSize = 11.sp,
                        color = if (secs > 0) ink.copy(alpha = 0.45f) else V2.alert
                    )
                }
                Spacer(Modifier.height(10.dp))
                InfoRow("订单号", info.orderNo, copyable = true, ctx = ctx)
                InfoRow("商品", info.title)
                InfoRow("金额", "¥${info.amountYuan}")
                InfoRow(
                    "状态",
                    if (paid) "已支付" else "等待支付",
                    iconRes = if (paid) R.drawable.ic_check else R.drawable.ic_hourglass
                )
                InfoRow("创建时间", created)
                if (tip.isNotBlank()) {
                    Spacer(Modifier.height(6.dp))
                    Text(tip, fontSize = 11.sp, color = V2.alert)
                }
                if (!paid && info.qrContent.contains("wxjspay")) {
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "若打开后无法支付，请点「复制链接」到微信中打开",
                        fontSize = 10.5.sp, color = ink.copy(alpha = 0.45f)
                    )
                }
                Spacer(Modifier.height(12.dp))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (!paid) {
                        Box(
                            Modifier.weight(1f).heightIn(min = 42.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(Color(0xFF4AB85C))
                                .tapable {
                                    kotlinx.coroutines.MainScope().launch {
                                        val (st, _) = withContext(Dispatchers.IO) {
                                            runCatching { poll(info) }
                                                .getOrDefault("" to 0)
                                        }
                                        if (st == "paid") { paid = true; onPaid(info.qty) }
                                        else tip = "还没收到支付结果，请稍候再试"
                                    }
                                },
                            contentAlignment = Alignment.Center
                        ) { Text("我已完成支付", fontSize = 13.sp, color = Color.White) }
                    }
                    if (openUrl.isNotBlank()) {
                        Box(
                            Modifier.weight(1f).heightIn(min = 42.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(V2.accent.copy(alpha = 0.12f))
                                .tapable {
                                    // 2026-12-10 兜底按钮：外跳失败 / 用户想自己粘到微信里
                                    copyToClipboard(ctx, openUrl)
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                tr("复制链接"),
                                fontSize = 13.sp, color = V2.accent
                            )
                        }
                    }
                    Box(
                        Modifier.weight(1f).heightIn(min = 42.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(ink.copy(alpha = 0.06f))
                            .tapable { onClose() },
                        contentAlignment = Alignment.Center
                    ) { Text("关闭", fontSize = 13.sp, color = ink.copy(alpha = 0.6f)) }
                }
            }
        }
    }
}

@Composable
private fun InfoRow(
    k: String, v: String,
    copyable: Boolean = false,
    ctx: android.content.Context? = null,
    @androidx.annotation.DrawableRes iconRes: Int = 0
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().padding(vertical = 3.dp)
            .then(
                if (copyable && ctx != null) Modifier.tapable {
                    runCatching {
                        val cm = ctx.getSystemService(android.content.Context.CLIPBOARD_SERVICE)
                                as android.content.ClipboardManager
                        cm.setPrimaryClip(android.content.ClipData.newPlainText("order", v))
                        Toast.makeText(ctx, "订单号已复制", Toast.LENGTH_SHORT).show()
                    }
                } else Modifier
            ),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(k, fontSize = 11.sp, color = ink.copy(alpha = 0.45f))
        Spacer(Modifier.weight(1f))
        if (iconRes != 0) {
            Icon(
                painterResource(iconRes), contentDescription = null,
                tint = Color.Unspecified, modifier = Modifier.size(14.dp)
            )
            Spacer(Modifier.width(4.dp))
        }
        Text(
            v, fontSize = 11.5.sp, color = if (copyable) V2.accent else ink.copy(alpha = 0.75f),
            fontFamily = if (copyable) androidx.compose.ui.text.font.FontFamily.Monospace else null
        )
    }
}
