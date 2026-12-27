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
 *
 * 2026-12-27（对齐 iOS `PayCashierView`）：点「立即支付」**直接下单**（`pay_type=wxpay`，
 * 与 iOS `startPay(.wxpay)` 同口径）→ 抬起全屏原生收银台 [PayCashier]（`PayDialog` 已改成
 * 直接委托它）：页面里再选微信（App 内出码）/ 支付宝（唤起 App），先弹「付款前请确认」，
 * 每 3 秒查 `/v1/shop/paylink/<oid>/state`，到账由宿主关页。
 * 旧的「先选支付方式再下单」小弹窗（`PayChannelPicker`）和「自动外跳 + 小 PayDialog」已删。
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

    // 2026-12-27：不再「先选支付方式再下单」—— 直接下单（pay_type=wxpay），进全屏收银台再选
    // 微信 / 支付宝（对齐 iOS startPay(.wxpay) → PayCashierView）。
    // 底部购买栏触发：墨点走 /v1/points/recharge，会员走 /v1/shop/order（与 iOS 同源）
    fun checkout() {
        if (paying) return
        if (tab == 0) {
            val p = selectedPack ?: return
            paying = true
            scope.launch(Dispatchers.IO) {
                // 2026-12-11：不再打老端点 `/points/recharge/qr`（后端已下线，每次都先吃一发
                // 404 再回退），直接走按 pay_type 分流的新契约。
                val o = runCatching { Api.rechargeOrder(p.code, PAY_CH_WX) }.getOrNull()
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
                val o = runCatching { Api.shopOrder(p.id, PAY_CH_WX) }.getOrNull()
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
                    // 2026-12-27：点「立即支付」直接下单 → 进全屏收银台再选微信 / 支付宝
                    .tapable(onClick = { if (enabled) checkout() }),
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

/** 支付通道码：`wxpay` = 微信出码（默认下单口径）/ `alipay` = 支付宝（唤起 App 或出码）。*/
internal const val PAY_CH_WX = "wxpay"
internal const val PAY_CH_ALI = "alipay"

// 2026-12-27：`PayChannelPicker` / `ChannelRow`（「先选支付方式再下单」的小弹窗）已删除 ——
// 用户要求对齐 iOS：下单后进全屏收银台 [PayCashier]，微信 / 支付宝在收银台的「支付方式」卡里选。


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
    // 2026-12-27（对齐 iOS）：点套餐直接下单 → 全屏收银台 [PayCashier] 里再选微信（出码）/ 支付宝。
    var paying by remember { mutableStateOf(false) }
    var payInfo by remember { mutableStateOf<PayInfo?>(null) }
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

    fun buy(pack: UiPointPack) {
        if (paying) return
        paying = true
        scope.launch(Dispatchers.IO) {
            // 2026-12-11：同 `checkout` —— 直接打新契约，不再先试 `/points/recharge/qr`
            val o = runCatching { Api.rechargeOrder(pack.code, PAY_CH_WX) }.getOrNull()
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
    // 2026-12-27：点卡片 = 直接下单（pay_type=wxpay）→ 全屏收银台（微信出码 / 支付宝唤起）。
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
                            // 2026-12-27：点卡片直接下单，不再先弹支付方式小窗
                            onClick = { selected = pack; buy(pack) }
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

    // 2026-12-27：直接下单（pay_type=wxpay），进全屏收银台再选微信 / 支付宝
    fun buyMember(p: Api.ShopProduct) {
        if (paying) return
        paying = true
        scope.launch(Dispatchers.IO) {
            val o = runCatching { Api.shopOrder(p.id, PAY_CH_WX) }.getOrNull()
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
                    // 2026-12-27：点整行 = 直接下单 → 全屏收银台
                    .tapable { buyMember(p) }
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

/** 弹层数据（积分/会员/额度共用）。下单成功后由 [PayDialog] → [PayCashier] 消费。*/
internal data class PayInfo(
    val orderNo: String, val title: String, val amountYuan: String,
    val qty: String, val qrContent: String, val kind: String,
    /// 2026-11-27：商城订单（/v1/shop/order）查单走 /v1/shop/orders/<id>，
    /// 墨点充值仍走 /v1/points/recharge/<no>。两个接口的 state 字段口径一致。
    val shop: Boolean = false,
    /// 2026-11-30：服务端给的收银台地址（`payurl` / `pay_link`）。2026-12-27 起全屏收银台
    /// 走 `/v1/shop/paylink/<单号>/pay` 现取现出，这个字段只透传留档，不再拿来外跳。
    val payUrl: String = "",
    /// 2026-12-09：服务端下发的支付通道（`alipay` / `epay` / `wxpay` / `wx_sjt` / 空）。
    /// 2026-12-27：收银台按它决定初始选中 —— `alipay` → 支付宝，否则微信。
    val channel: String = ""
) {
    val isAlipay: Boolean get() = channel.equals("alipay", ignoreCase = true)
}

/**
 * 支付弹层入口（2026-11-18，182；**2026-12-27 起直接委托全屏原生收银台**）。
 *
 * 用户口径：「商城点击购买后的选择界面，你也没有去搞。你要对齐一下苹果。」
 * 旧版这里是一个小弹层 + 自动外跳浏览器（先弹 `PayChannelPicker` 选通道、下单后自动
 * `Intent.ACTION_VIEW`）。现在函数签名保持不变、所有调用点不用动，但内容整体换成
 * iOS `PayCashierView` 同款的全屏收银台 [PayCashier]：选微信（App 内出码）/ 支付宝
 * （唤起 App）→ 付款前确认 → 出码 / 唤起 → 每 3 秒查 `/v1/shop/paylink/<oid>/state`
 * → 到账回调 `onPaid(info.qty)`，由宿主关页。
 */
@Composable
internal fun PayDialog(info: PayInfo, onClose: () -> Unit, onPaid: (String) -> Unit) {
    PayCashier(info = info, onClose = onClose, onPaid = onPaid)
}
