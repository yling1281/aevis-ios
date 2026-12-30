package com.aevis.android.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.SdkConsent
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 全屏原生收银台（2026-12-27，对齐 iOS `Views/PayCashierView.swift`）。
 *
 * 用户投诉第 4 条：「商城点击购买后的选择界面，你也没有去搞。你要对齐一下苹果。」
 * —— 以前安卓是「先弹小窗选支付方式 → 下单 → 再弹小窗自动外跳浏览器」，现在照 iOS：
 *   下单后直接进这一整页，选微信 / 支付宝、确认退款口径、出码（微信）或唤起支付宝，
 *   每 3 秒查一次 `/v1/shop/paylink/<oid>/state`，到账即关页回调 `onPaid`。
 *
 * 数据仍是同一套接口（订单号即凭证，免登录）：
 *   · 查单：GET  /v1/shop/paylink/<oid>/state              → 3 秒轮询 + 回前台立即补查
 *   · 出码：GET  /v1/shop/paylink/<oid>/pay?type=wxpay|alipay → 客户端 zxing 画二维码
 *   · 支付宝下单：POST /v1/shop/alipay/create {order_id, pc:false}
 *     → 优先 `pay_url` 走支付宝 H5 容器 `alipays://platformapi/startapp?appId=20000067&url=…`；
 *       唤起失败退回 App 内支付宝二维码；`order_str`（原生支付）只在无 pay_url 时兜底。
 *
 * 入口是 [PayDialog]（保留原签名，所有调用点不用动）；PaymentMode 由调用点的下单参数决定，
 * 这里只按服务端回传的 `info.channel` 落初始选中项（`alipay` → 支付宝，否则微信）。
 */
@Composable
internal fun PayCashier(info: PayInfo, onClose: () -> Unit, onPaid: (String) -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()

    // SDK 清单合规：清单里关掉的渠道**不出现**在支付方式卡里（两个都关 → 只给说明 + 禁按钮）。
    val wxOn = remember { SdkConsent.allowed(ctx, SdkConsent.WXPAY, "wechatpay") }
    val aliOn = remember { SdkConsent.allowed(ctx, SdkConsent.ALIPAY_PAY) }

    // 同一单号内只保留一份状态；换单号（重新下单）自动重置。
    var selected by remember(info.orderNo) {
        mutableStateOf(initialBrand(info.channel, wxOn, aliOn))
    }
    var noticeDone by remember(info.orderNo) { mutableStateOf(false) }
    var busy by remember(info.orderNo) { mutableStateOf(false) }
    var paidFired by remember(info.orderNo) { mutableStateOf(false) }
    var sheet by remember(info.orderNo) { mutableStateOf(CashierSheet.NONE) }
    var qrTitle by remember(info.orderNo) { mutableStateOf("扫码支付") }
    var qrContent by remember(info.orderNo) { mutableStateOf("") }
    /** 服务端直出的小程序码 / 静态码图 URL：非空时直接显示图片，不拿 zxing 再编码一遍。 */
    var qrImageUrl by remember(info.orderNo) { mutableStateOf("") }
    /** true = 已拉起微信 App，码面显示微信图标占位（区别于码图加载中）。 */
    var qrLaunched by remember(info.orderNo) { mutableStateOf(false) }
    var qrTip by remember(info.orderNo) { mutableStateOf("") }
    var errorText by remember(info.orderNo) { mutableStateOf("") }
    var hintText by remember(info.orderNo) { mutableStateOf("") }
    // 「我已完成支付」手动查单的进行态 / 结果提示（只在二维码 sheet 里显示，别让用户点了没反应）
    var checking by remember(info.orderNo) { mutableStateOf(false) }
    var checkHint by remember(info.orderNo) { mutableStateOf("") }
    // 每次切换 sheet 都清掉上一次的「我已完成支付」查单结论（重新出码不带着旧提示）
    LaunchedEffect(sheet) { checkHint = "" }

    // 订单信息里的用户名 / 邮箱：先用本地登录态；空的（QQ / 微信登录不一定写 email）再补拉 /v1/me。
    var userName by remember(info.orderNo) { mutableStateOf(Api.cachedMe()?.nickname.orEmpty()) }
    var userEmail by remember(info.orderNo) { mutableStateOf(Api.email()) }
    LaunchedEffect(info.orderNo) {
        if (userName.isNotBlank() && userEmail.isNotBlank()) return@LaunchedEffect
        val me = withContext(Dispatchers.IO) { runCatching { Api.me() }.getOrNull() }
            ?: return@LaunchedEffect
        if (userName.isBlank()) userName = me.nickname.ifBlank { me.email }
        if (userEmail.isBlank()) userEmail = me.email
    }

    // 宿主回调可能随重组换引用（外层 lambda 捕获了别的状态）→ 永远拿最新那个。
    val latestOnPaid by rememberUpdatedState(onPaid)

    fun fail(msg: String) {
        errorText = msg.ifBlank { tr("操作失败，请重试") }
    }

    /** 微信：`/pay?type=wxpay` 拿码。weixin:// → 直接拉起微信；否则 App 内画码。*/
    fun openWechat() {
        if (busy) return
        busy = true
        errorText = ""
        hintText = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.paylinkPay(info.orderNo, "wxpay") }.getOrNull()
            }
            busy = false
            if (r == null) { fail(tr("网络错误，请重试")); return@launch }
            if (!r.ok) { fail(r.msg.ifBlank { tr("暂时无法生成付款码，请稍后重试") }); return@launch }
            // 小程序码 / 码图：服务端直出图片（data:image 或 http 图），直接显示这张图，别当文本编码
            if (r.isImageQr && r.displayQr.isNotBlank()) {
                qrTitle = tr("微信扫码支付")
                qrImageUrl = r.displayQr.trim()
                qrContent = ""
                qrLaunched = false
                qrTip = tr("这是微信收款小程序码：点下方「保存到相册」或截图，再打开微信「扫一扫 → 相册」识别付款")
                sheet = CashierSheet.QR
                return@launch
            }
            val content = r.qrPayload.ifBlank { r.qrcode }.trim()
            if (content.startsWith("weixin:", ignoreCase = true)) {
                // 拉起微信成功 → 去微信付；没拉起（没装 / 被系统拦）也如实说，别谎称「已打开」
                val opened = tryOpenExternal(ctx, content)
                qrTitle = tr("微信扫码支付")
                qrContent = ""
                qrImageUrl = ""
                qrLaunched = opened
                qrTip = if (opened) tr("已在微信里为你打开付款页，付完回到这里会自动确认到账")
                        else tr("请打开微信继续付款，付完回到这里会自动确认到账")
                sheet = CashierSheet.QR
                return@launch
            }
            if (content.isNotEmpty()) {
                qrTitle = tr("微信扫码支付")
                qrContent = content
                qrImageUrl = ""
                qrLaunched = false
                qrTip = tr("截图后到微信「扫一扫 → 相册」识别，或用另一台手机扫这个码")
                sheet = CashierSheet.QR
                return@launch
            }
            val sch = r.scheme.trim()
            if (sch.isNotEmpty() && tryOpenExternal(ctx, sch)) {
                hintText = tr("已在微信里为你打开付款页，付完回到这里会自动确认到账")
                return@launch
            }
            fail(tr("付款码为空，请重试"))
        }
    }

    /** 支付宝：`/v1/shop/alipay/create` → pay_url 唤起支付宝；失败退回 App 内支付宝码。*/
    fun goAlipay() {
        if (busy) return
        busy = true
        errorText = ""
        hintText = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.alipayCreate(info.orderNo) }.getOrNull()
            }
            if (r == null) { busy = false; fail(tr("网络错误，请重试")); return@launch }
            if (!r.ok) {
                busy = false
                fail(r.msg.ifBlank { tr("支付宝通道暂不可用，可改用微信支付") })
                return@launch
            }
            // 手机端额度用完 → 电脑端额度出码
            if (r.fallback == "alipay_qr" && r.payUrl.isNotEmpty()) {
                busy = false
                qrTitle = tr("支付宝扫码支付")
                qrContent = r.payUrl
                qrImageUrl = ""
                qrLaunched = false
                qrTip = r.msg.ifBlank { tr("支付宝今日额度已用完，请扫码付款") }
                sheet = CashierSheet.QR
                return@launch
            }
            if (r.fallback == "copy_to_mobile" && r.mobileUrl.isNotEmpty()) {
                busy = false
                copyToClipboard(ctx, r.mobileUrl,
                    r.msg.ifBlank { tr("请复制链接到手机打开（链接已复制）") })
                fail(r.msg.ifBlank { tr("请复制链接到手机打开（链接已复制）") })
                return@launch
            }
            var opened = false
            if (r.payUrl.isNotEmpty()) {
                opened = openAlipayH5(ctx, r.payUrl)
            } else if (r.orderStr.isNotEmpty()) {
                opened = openAlipayNative(ctx, r.orderStr)
            }
            if (opened) {
                busy = false
                hintText = tr("已打开支付宝，完成付款后切回 App 会自动确认到账")
                return@launch
            }
            // 兜底：拿支付宝渠道的码在 App 内画出来（与 iOS fallbackAlipay 同口径）
            val fb = withContext(Dispatchers.IO) {
                runCatching { Api.paylinkPay(info.orderNo, "alipay") }.getOrNull()
            }
            busy = false
            val fbMsg = tr("没能唤起支付宝，已改用扫码")
            if (fb != null && fb.ok) {
                if (fb.isImageQr && fb.displayQr.isNotBlank()) {
                    qrTitle = tr("支付宝扫码支付")
                    qrImageUrl = fb.displayQr.trim()
                    qrContent = ""
                    qrLaunched = false
                    qrTip = fbMsg
                    sheet = CashierSheet.QR
                    return@launch
                }
                val content = fb.qrPayload.ifBlank { fb.qrcode }.trim()
                if (content.isNotEmpty()) {
                    qrTitle = tr("支付宝扫码支付")
                    qrContent = content
                    qrImageUrl = ""
                    qrLaunched = false
                    qrTip = fbMsg
                    sheet = CashierSheet.QR
                    return@launch
                }
                val sch = fb.scheme.trim()
                if (sch.isNotEmpty() && tryOpenExternal(ctx, sch)) return@launch
            }
            fail(tr("没能唤起支付宝，可改用微信支付或稍后重试"))
        }
    }

    fun proceed() {
        if (selected == PayBrand.ALIPAY) goAlipay() else openWechat()
    }

    fun continueTapped() {
        if (busy || paidFired || info.orderNo.isBlank()) return
        if (!wxOn && !aliOn) return
        if (noticeDone) proceed() else sheet = CashierSheet.NOTICE
    }

    /** 查一次单（免鉴权）。`manual = true` 是手动点刷新 / 「我已完成支付」。*/
    fun checkNow(manual: Boolean) {
        if (paidFired || info.orderNo.isBlank()) return
        if (manual && checking) return
        if (manual) {
            checking = true
            checkHint = tr("正在查询到账…")
        }
        scope.launch {
            val st = withContext(Dispatchers.IO) {
                runCatching { Api.paylinkState(info.orderNo) }.getOrNull()
            }
            if (manual) checking = false
            if (st != null && st.paid) {
                paidFired = true
                sheet = CashierSheet.NONE
                latestOnPaid(info.qty)
            } else if (manual) {
                // 没查到也要有回音：二维码 sheet 里就地显示，主页面 hint 同步写一份
                val msg = if (st == null) tr("网络开小差了，请稍后再试")
                          else tr("还没查到到账；付完会自动确认，也可以稍等几秒")
                checkHint = msg
                hintText = msg
            }
        }
    }

    // 轮询：每 3 秒查一次，到账即回调宿主（宿主关页 + 弹到账提示）。
    LaunchedEffect(info.orderNo) {
        if (info.orderNo.isBlank()) return@LaunchedEffect
        while (isActive && !paidFired) {
            val st = withContext(Dispatchers.IO) {
                runCatching { Api.paylinkState(info.orderNo) }.getOrNull()
            }
            if (st != null && st.paid) {
                paidFired = true
                sheet = CashierSheet.NONE
                latestOnPaid(info.qty)
                break
            }
            delay(3000)
        }
    }

    // 从支付宝 / 微信切回前台立刻补查一次（对应 iOS scenePhase == .active）。
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, info.orderNo) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) checkNow(false)
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    Dialog(
        onDismissRequest = {
            // 系统返回：先收当前 sheet，没有 sheet 才退出收银台（避免手滑把已下的单丢在后台）
            if (sheet != CashierSheet.NONE) sheet = CashierSheet.NONE else onClose()
        },
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        // 自定义背景也透出来（对齐 iOS `.appBackground()`）；default 模式下就是奶油底色。
        PageBackdrop {
            // 整页进场：从下往上托起（48dp → 0）+ 淡入 + 微缩放（0.965 → 1），对应 iOS 收银台
            // `.transition(.move(edge: .bottom).combined(with: .opacity))` 的观感。
            // Dialog 自带窗口动画不受控，可见的过渡全在页内做；页内卡片再由 staggerEnter 错峰上浮。
            Box(
                Modifier.fillMaxSize()
                    .motionAppear(
                        fromBlur = 0.dp, fromScale = 0.965f,
                        fromOffsetYDp = 48f, durationMillis = 340
                    )
                    .background(MaterialTheme.colorScheme.background)
                    .statusBarsPadding()
            ) {
                Column(Modifier.fillMaxSize()) {
                    // ---------- 顶栏：玻璃胶囊返回「收银台」+ 右侧刷新圆钮 ----------
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(start = V2.gutter, end = V2.gutter, top = 4.dp, bottom = 6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        CashierBackPill(tr("收银台")) { onClose() }
                        Spacer(Modifier.weight(1f))
                        RefreshCircle { checkNow(true) }
                    }

                    Column(
                        Modifier.fillMaxWidth().weight(1f)
                            .verticalScroll(rememberScrollState())
                    ) {
                        Spacer(Modifier.height(6.dp))
                        // 卡片错峰上浮（每级 55ms，14dp → 0，spring 几乎不弹）：金额 → 订单 → 支付方式 → 主按钮
                        AmountCard(
                            amount = info.amountYuan, title = info.title,
                            modifier = Modifier.staggerEnter(index = 0, stepMillis = 55)
                        )

                        Spacer(Modifier.height(20.dp))
                        Column(Modifier.staggerEnter(index = 1, stepMillis = 55)) {
                            SectionLabel(tr("订单信息"))
                            InfoCard(
                                userName = userName, userEmail = userEmail,
                                itemTitle = info.title, orderNo = info.orderNo, ctx = ctx
                            )
                        }

                        Spacer(Modifier.height(20.dp))
                        Column(Modifier.staggerEnter(index = 2, stepMillis = 55)) {
                            SectionLabel(tr("支付方式"))
                            MethodCard(
                                wxOn = wxOn, aliOn = aliOn, selected = selected, busy = busy,
                                onSelect = { brand ->
                                    if (!busy) {
                                        selected = brand
                                        errorText = ""
                                        hintText = ""
                                    }
                                }
                            )
                            Spacer(Modifier.height(8.dp))
                            Text(
                                tr("虚拟商品一经充值/开通即视为使用，不支持退款；付款前会再确认一次。"),
                                fontSize = 11.sp, lineHeight = 16.sp,
                                color = ink.copy(alpha = 0.45f),
                                modifier = Modifier.padding(horizontal = 6.dp)
                            )
                        }

                        // ---------- 继续支付（大胶囊，accentDeep 底白字）----------
                        Spacer(Modifier.height(24.dp))
                        val canPay = !busy && !paidFired && info.orderNo.isNotBlank() && (wxOn || aliOn)
                        CashierPrimaryPill(
                            text = if (busy) tr("处理中…") else tr("继续支付"),
                            enabled = canPay, busy = busy,
                            modifier = Modifier.staggerEnter(index = 3, stepMillis = 55)
                                .padding(horizontal = V2.gutter),
                            onClick = { continueTapped() }
                        )
                        if (hintText.isNotBlank()) {
                            Spacer(Modifier.height(12.dp))
                            Text(
                                hintText,
                                fontSize = 12.5.sp, lineHeight = 18.sp,
                                color = ink.copy(alpha = 0.55f),
                                textAlign = TextAlign.Center,
                                modifier = Modifier.fillMaxWidth()
                                    .padding(horizontal = V2.gutter + 8.dp)
                            )
                        }
                        if (errorText.isNotBlank()) {
                            Spacer(Modifier.height(10.dp))
                            Text(
                                errorText,
                                fontSize = 12.5.sp, lineHeight = 18.sp,
                                color = V2.alert,
                                textAlign = TextAlign.Center,
                                modifier = Modifier.fillMaxWidth()
                                    .padding(horizontal = V2.gutter + 8.dp)
                            )
                        }
                        Spacer(Modifier.height(28.dp))
                    }
                }

                // ---------- 遮罩：淡入淡出（任一 sheet 打开就显示，不再硬切出现）----------
                AnimatedVisibility(
                    visible = sheet != CashierSheet.NONE,
                    modifier = Modifier.matchParentSize(),
                    enter = fadeIn(animationSpec = tween<Float>(durationMillis = 220)),
                    exit = fadeOut(animationSpec = tween<Float>(durationMillis = 160, easing = Motion.easeIn))
                ) {
                    SheetScrim { if (sheet != CashierSheet.NONE) sheet = CashierSheet.NONE }
                }

                // ---------- 付款前请确认（notice sheet）：从下往上弹簧滑入 + 淡入 ----------
                AnimatedVisibility(
                    visible = sheet == CashierSheet.NOTICE,
                    modifier = Modifier.align(Alignment.BottomCenter),
                    enter = sheetEnter,
                    exit = sheetExit
                ) {
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp))
                            .background(frostedSheetColor())
                            .navigationBarsPadding()
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 20.dp)
                            .padding(top = 10.dp, bottom = 20.dp)
                    ) {
                        SheetGrip()
                        Spacer(Modifier.height(14.dp))
                        Text(
                            tr("付款前请确认"),
                            fontSize = 20.sp, fontWeight = FontWeight.SemiBold, color = ink
                        )
                        Spacer(Modifier.height(10.dp))
                        Text(
                            tr("您正在购买「%s」。", info.title.ifBlank { tr("虚拟商品") }),
                            fontSize = 14.sp, lineHeight = 20.sp, color = V2.textSecondary
                        )
                        Spacer(Modifier.height(14.dp))
                        NoticeBullet(
                            tr("虚拟商品一经充值 / 开通即视为已使用，**不支持无理由退款**。"), ink
                        )
                        Spacer(Modifier.height(7.dp))
                        NoticeBullet(
                            tr("充错、重复支付等情形，仅退**未使用的剩余按量**部分。"), ink
                        )
                        Spacer(Modifier.height(7.dp))
                        NoticeBullet(tr("如需申请，请在「帮助与反馈」提交订单号。"), ink)

                        Spacer(Modifier.height(24.dp))
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            // 整颗胶囊一起按压缩放：tapable 排最外层（底色跟着缩），不是只缩文字
                            Box(
                                Modifier.weight(1f).height(50.dp)
                                    .tapable { sheet = CashierSheet.NONE }
                                    .clip(squircle(25.dp))
                                    .background(V2.buttonPlain),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    tr("取消"), fontSize = 15.sp,
                                    fontWeight = FontWeight.Medium, color = V2.textSecondary
                                )
                            }
                            Box(
                                Modifier.weight(1f).height(50.dp)
                                    .tapable(enabled = !busy) {
                                        // 确认支付：先收确认 sheet，再按当前选中的渠道去出码 / 唤起支付宝
                                        sheet = CashierSheet.NONE
                                        noticeDone = true
                                        proceed()
                                    }
                                    .clip(squircle(25.dp))
                                    .background(
                                        if (busy) V2.accentDeep.copy(alpha = 0.55f) else V2.accentDeep
                                    ),
                                contentAlignment = Alignment.Center
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                                ) {
                                    if (busy) {
                                        CircularProgressIndicator(
                                            modifier = Modifier.size(18.dp),
                                            strokeWidth = 2.dp, color = Color.White
                                        )
                                    }
                                    Text(
                                        tr("同意并支付"), fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold, color = Color.White
                                    )
                                }
                            }
                        }
                    }
                }

                // ---------- 二维码 / 已唤起微信（qr sheet）：同上，从下往上弹簧滑入 ----------
                AnimatedVisibility(
                    visible = sheet == CashierSheet.QR,
                    modifier = Modifier.align(Alignment.BottomCenter),
                    enter = sheetEnter,
                    exit = sheetExit
                ) {
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp))
                            .background(frostedSheetColor())
                            .navigationBarsPadding()
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 20.dp)
                            .padding(top = 10.dp, bottom = 20.dp),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        SheetGrip()
                        Spacer(Modifier.height(12.dp))
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                qrTitle, fontSize = 17.sp,
                                fontWeight = FontWeight.SemiBold, color = ink
                            )
                            Spacer(Modifier.weight(1f))
                            Text(
                                tr("关闭"), fontSize = 14.sp, color = ink.copy(alpha = 0.6f),
                                modifier = Modifier.tapable { sheet = CashierSheet.NONE }
                                    .padding(horizontal = 10.dp, vertical = 6.dp)
                            )
                        }
                        Spacer(Modifier.height(16.dp))

                        // 码面：小程序码图片直出，或把真实码内容本地画成二维码
                        val qrKey = qrContent.ifBlank { qrImageUrl }
                        var bmp by remember(qrKey) {
                            mutableStateOf<android.graphics.Bitmap?>(null)
                        }
                        LaunchedEffect(qrKey) {
                            bmp = when {
                                qrImageUrl.isNotBlank() ->
                                    withContext(Dispatchers.IO) { Api.fetchImage(qrImageUrl, 640) }
                                qrContent.isNotBlank() ->
                                    withContext(Dispatchers.IO) { qrBitmap(qrContent, 640) }
                                else -> null
                            }
                        }
                        // 码面出图：0.9 倍 + 透明 → 1 倍淡入（弹簧收尾），别「啪」一下硬切出来
                        val qrIn = remember(qrKey) { Animatable(0f) }
                        LaunchedEffect(qrKey, bmp) {
                            if (bmp != null) qrIn.animateTo(1f, iosSpring(damping = 0.86f, response = 0.36f))
                        }
                        // 码面外托一层浅玻璃（与 iOS CashierQRSheet 同观感），码本身保持纯白底好扫
                        Box(
                            Modifier
                                .clip(squircle(26.dp))
                                .border(1.dp, V2.cardStroke, squircle(26.dp))
                                .background(Color.White.copy(alpha = 0.72f))
                                .padding(14.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            val b = bmp
                            if (b != null) {
                                Box(
                                    Modifier
                                        .graphicsLayer {
                                            val v = qrIn.value
                                            alpha = v.coerceIn(0f, 1f)
                                            val s = 0.90f + 0.10f * v
                                            scaleX = s; scaleY = s
                                        }
                                        .clip(squircle(18.dp)).background(Color.White)
                                        .padding(12.dp)
                                ) {
                                    Image(
                                        bitmap = b.asImageBitmap(),
                                        contentDescription = tr("支付二维码"),
                                        contentScale = ContentScale.Fit,
                                        modifier = Modifier.size(220.dp)
                                    )
                                }
                            } else if (qrKey.isNotBlank() || !qrLaunched) {
                                // 小程序码图片还在加载（或已拉起微信但未确认），别误显示成微信图标
                                Box(
                                    Modifier.size(220.dp).clip(squircle(18.dp))
                                        .background(V2.wellLight),
                                    contentAlignment = Alignment.Center
                                ) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(24.dp),
                                        strokeWidth = 2.dp, color = V2.accent
                                    )
                                }
                            } else {
                                Box(
                                    Modifier.size(220.dp).clip(squircle(18.dp))
                                        .background(V2.brandSoft),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Image(
                                        painter = painterResource(R.drawable.ic_brand_wechat),
                                        contentDescription = null,
                                        modifier = Modifier.size(84.dp)
                                    )
                                }
                            }
                        }

                        Spacer(Modifier.height(16.dp))
                        Text(
                            qrTip.ifBlank { tr("请使用微信扫一扫支付") },
                            fontSize = 14.sp, lineHeight = 20.sp,
                            color = V2.textSecondary, textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth()
                        )

                        // 2026-12-30：小程序码只能"用微信扫"——给「保存到相册」+「打开微信」两步，
                        // 不再只摆一张图让用户干瞪眼（跳不进微信、相册里也没图）。
                        if (qrImageUrl.isNotBlank()) {
                            Spacer(Modifier.height(12.dp))
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Box(
                                    Modifier.weight(1f).height(44.dp)
                                        .tapable(enabled = bmp != null) {
                                            val saved = bmp?.let {
                                                saveQrToGallery(ctx, it, "aevis_pay_" + info.orderNo + ".jpg")
                                            } ?: false
                                            android.widget.Toast.makeText(
                                                ctx,
                                                if (saved) "已保存到相册，去微信「扫一扫 → 相册」识别"
                                                else "保存失败，可直接截图后用微信扫一扫识别",
                                                android.widget.Toast.LENGTH_LONG
                                            ).show()
                                        }
                                        .clip(squircle(22.dp)).background(V2.wellLight),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(
                                        tr("保存到相册"), fontSize = 14.sp,
                                        fontWeight = FontWeight.Medium, color = ink
                                    )
                                }
                                Box(
                                    Modifier.weight(1f).height(44.dp)
                                        .tapable {
                                            val ok = openWeChatApp(ctx)
                                            android.widget.Toast.makeText(
                                                ctx,
                                                if (ok) "已打开微信：点「扫一扫 → 相册」选刚保存的码图"
                                                else "没能打开微信，请手动打开微信扫一扫",
                                                android.widget.Toast.LENGTH_LONG
                                            ).show()
                                        }
                                        .clip(squircle(22.dp)).background(V2.accentDeep),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(
                                        tr("打开微信"), fontSize = 14.sp,
                                        fontWeight = FontWeight.SemiBold, color = Color.White
                                    )
                                }
                            }
                        }

                        // 二维码倒计时（5 分钟），最后 1 分钟变红
                        var left by remember(qrKey, qrTitle) { mutableIntStateOf(300) }
                        LaunchedEffect(qrKey, qrTitle) {
                            while (left > 0) {
                                delay(1000)
                                left -= 1
                            }
                        }
                        Spacer(Modifier.height(10.dp))
                        Text(
                            tr("%02d:%02d 后二维码失效", left / 60, left % 60),
                            fontSize = 12.sp,
                            color = if (left <= 60) V2.alert else V2.textSecondary,
                            fontFamily = FontFamily.Monospace
                        )
                        Spacer(Modifier.height(14.dp))
                        Box(
                            Modifier.fillMaxWidth().height(50.dp)
                                .tapable(enabled = !checking) { checkNow(true) }
                                .clip(squircle(25.dp))
                                .background(
                                    if (checking) V2.accentDeep.copy(alpha = 0.7f) else V2.accentDeep
                                ),
                            contentAlignment = Alignment.Center
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                if (checking) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(18.dp),
                                        strokeWidth = 2.dp, color = Color.White
                                    )
                                }
                                Text(
                                    when {
                                        checking -> tr("正在查询…")
                                        left <= 0 -> tr("二维码已失效，刷新")
                                        else -> tr("我已完成支付")
                                    },
                                    fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                                    color = Color.White
                                )
                            }
                        }
                        // 手动查单的结果就地反馈（以前只写主页面 hint，被 sheet 盖住看不见）
                        if (checkHint.isNotBlank()) {
                            Spacer(Modifier.height(10.dp))
                            Text(
                                checkHint, fontSize = 12.sp, lineHeight = 17.sp,
                                color = V2.textSecondary, textAlign = TextAlign.Center,
                                modifier = Modifier.fillMaxWidth()
                            )
                        }
                    }
                }
            }
        }
    }
}

// ------------------------------------------------------------------ 常量 / 小工具

/** 收银台里可选的两条渠道（与 iOS `PayBrand` 同口径）。*/
private enum class PayBrand { WECHAT, ALIPAY }

/** 同一时间只展示一个 sheet（notice / qr），避免互相顶掉（iOS `CashierSheet`）。*/
private enum class CashierSheet { NONE, NOTICE, QR }

/**
 * 底部 sheet 进场：从屏幕下方整块托起（iOS `.spring(response: 0.42, dampingFraction: 0.86)`）
 * + 同步淡入。用 spring 才有「托上来」的重量感，不再是 `if (...) Column` 那样硬切出现。
 */
private val sheetEnter: EnterTransition =
    slideInVertically(
        animationSpec = iosSpring<IntOffset>(damping = 0.86f, response = 0.42f)
    ) { it } + fadeIn(animationSpec = tween<Float>(durationMillis = 180))

/** 底部 sheet 退场：短促加速下滑 + 淡出（别拖泥带水）。*/
private val sheetExit: ExitTransition =
    slideOutVertically(
        animationSpec = tween<IntOffset>(durationMillis = 220, easing = Motion.easeIn)
    ) { it } + fadeOut(animationSpec = tween<Float>(durationMillis = 150))

/**
 * 收银台主按钮（深墨靛蓝大胶囊，白字 / 忙时转圈）。
 *
 * `tapable` 排最外层：按下时整颗胶囊（底 + 文案）一起缩到 0.94 再果冻回弹；
 * 放在 `background` 后面的话只有文字会缩、底色不动，看着像没按到。禁用态同时降透明度并禁点。
 */
@Composable
private fun CashierPrimaryPill(
    text: String,
    enabled: Boolean,
    busy: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    Box(
        modifier
            .fillMaxWidth()
            .height(50.dp)
            .tapable(enabled = enabled) { onClick() }
            .clip(squircle(25.dp))
            .background(if (enabled) V2.accentDeep else V2.accentDeep.copy(alpha = 0.45f)),
        contentAlignment = Alignment.Center
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (busy) {
                CircularProgressIndicator(
                    modifier = Modifier.size(18.dp),
                    strokeWidth = 2.dp, color = Color.White
                )
            }
            Text(
                text, fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                color = Color.White
            )
        }
    }
}

/** iOS `.green` 的安卓近似（「安全支付」绿盾）。*/
private val SafeGreen = Color(0xFF34A853)

/**
 * 初始选中：服务端真实通道是 `alipay` 就落支付宝，否则微信（= iOS init 里的 `isAli`）；
 * 被 SDK 清单关掉的渠道不选（只剩另一条就自动落过去）。
 */
private fun initialBrand(channel: String, wxOn: Boolean, aliOn: Boolean): PayBrand {
    val wantAli = channel.trim().equals("alipay", ignoreCase = true)
    return when {
        wantAli && aliOn -> PayBrand.ALIPAY
        !wantAli && wxOn -> PayBrand.WECHAT
        aliOn -> PayBrand.ALIPAY
        wxOn -> PayBrand.WECHAT
        else -> if (wantAli) PayBrand.ALIPAY else PayBrand.WECHAT
    }
}

/** 无水波纹点击（遮罩用；`tapable` 带按压缩放，大面积遮罩不适合）。*/
@Composable
private fun noRippleClick(onClick: () -> Unit): Modifier {
    val src = remember { MutableInteractionSource() }
    return Modifier.clickable(interactionSource = src, indication = null, onClick = onClick)
}

/** 整页遮罩：点一下关掉当前 sheet。（不带 BoxScope 接收者：要在 AnimatedVisibility 里也能直接调）*/
@Composable
private fun SheetScrim(onDismiss: () -> Unit) {
    Box(
        Modifier.fillMaxSize()
            .background(Color.Black.copy(alpha = 0.30f))
            .then(noRippleClick(onDismiss))
    )
}

/** 把外部链接 / scheme 交给系统打开（`alipays://` / `weixin://` / `https://`）。*/
private fun tryOpenExternal(ctx: Context, url: String): Boolean {
    val u = url.trim()
    if (u.isBlank()) return false
    return runCatching {
        ctx.startActivity(
            Intent(Intent.ACTION_VIEW, Uri.parse(u)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }.isSuccess
}

/** 2026-12-30：打开微信 App（收款单小程序码要用户去微信扫一扫 → 相册）。*/
private fun openWeChatApp(ctx: Context): Boolean {
    val byPkg = runCatching {
        val it = ctx.packageManager.getLaunchIntentForPackage("com.tencent.mm")
            ?: return@runCatching false
        it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ctx.startActivity(it)
        true
    }.getOrDefault(false)
    if (byPkg) return true
    return tryOpenExternal(ctx, "weixin://")
}

/** 2026-12-30：把收款码图存进相册（MediaStore；Android 9 及以下退公共 Pictures 目录）。*/
private fun saveQrToGallery(ctx: Context, bmp: android.graphics.Bitmap, name: String): Boolean = runCatching {
    if (android.os.Build.VERSION.SDK_INT >= 29) {
        val values = android.content.ContentValues().apply {
            put(android.provider.MediaStore.Images.Media.DISPLAY_NAME, name)
            put(android.provider.MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            put(
                android.provider.MediaStore.Images.Media.RELATIVE_PATH,
                android.os.Environment.DIRECTORY_PICTURES + "/Aevis"
            )
        }
        val uri = ctx.contentResolver.insert(
            android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values
        ) ?: return false
        ctx.contentResolver.openOutputStream(uri)?.use { out ->
            bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 95, out)
        } ?: return false
        true
    } else {
        val dir = java.io.File(
            android.os.Environment.getExternalStoragePublicDirectory(
                android.os.Environment.DIRECTORY_PICTURES
            ), "Aevis"
        ).apply { mkdirs() }
        val f = java.io.File(dir, name)
        java.io.FileOutputStream(f).use { out ->
            bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 95, out)
        }
        android.media.MediaScannerConnection.scanFile(
            ctx, arrayOf(f.absolutePath), arrayOf("image/jpeg"), null
        )
        true
    }
}.getOrDefault(false)

/**
 * RFC3986 unreserved 编码（只留 `A-Za-z0-9-._~`）—— 与 iOS `openAlipayApp` 同一套口径。
 * 支付宝的 `url=` / `orderStr=` 参数里 `?` `&` `=` `:` `/` 必须全部百分号编码，否则被截断。
 */
private fun rfc3986(s: String): String {
    val sb = StringBuilder(s.length + 32)
    for (b in s.toByteArray(Charsets.UTF_8)) {
        val v = b.toInt() and 0xFF
        val c = v.toChar()
        if (c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' ||
            c == '-' || c == '.' || c == '_' || c == '~') {
            sb.append(c)
        } else {
            sb.append('%').append("%02X".format(v))
        }
    }
    return sb.toString()
}

/**
 * 唤起支付宝 App 打开 H5 收银台（官方 `alipays://` H5 容器）：
 * `alipays://platformapi/startapp?appId=20000067&url=<编码>&fromAppUrlScheme=aevis`。
 * 和 iOS `openAlipayApp` 一致；`appId=20000000` 是已停服的「天猫同城购」，不要用。
 * 打不开（没装支付宝）返回 false，调用方退回 App 内支付宝码。
 */
private fun openAlipayH5(ctx: Context, payUrl: String): Boolean {
    val u = payUrl.trim()
    if (!u.lowercase().startsWith("http")) return false
    val q = "appId=20000067&url=${rfc3986(u)}&fromAppUrlScheme=aevis"
    if (tryOpenExternal(ctx, "alipays://platformapi/startapp?$q")) return true
    return tryOpenExternal(ctx, "alipay://platformapi/startapp?$q")
}

/** 支付宝 APP 支付（`alipay.trade.app.pay`）原生唤起 —— 只在服务端没给 pay_url 时兜底。*/
private fun openAlipayNative(ctx: Context, orderStr: String): Boolean {
    val s = orderStr.trim()
    if (s.isEmpty()) return false
    val q = "appId=20000000&appSeq=${System.currentTimeMillis()}&orderStr=${rfc3986(s)}"
    if (tryOpenExternal(ctx, "alipays://platformapi/startapp?$q")) return true
    return tryOpenExternal(ctx, "alipay://platformapi/startapp?$q")
}

/** 把内容画成二维码位图（与 `Pages.kt` 的 qrBitmap / 开单码同一条 zxing 路径）。*/
private fun qrBitmap(text: String, size: Int): android.graphics.Bitmap? = runCatching {
    val m = com.google.zxing.qrcode.QRCodeWriter()
        .encode(text, com.google.zxing.BarcodeFormat.QR_CODE, size, size)
    val bmp = android.graphics.Bitmap.createBitmap(
        size, size, android.graphics.Bitmap.Config.ARGB_8888
    )
    for (x in 0 until size) {
        for (y in 0 until size) {
            bmp.setPixel(x, y, if (m[x, y]) android.graphics.Color.BLACK else android.graphics.Color.WHITE)
        }
    }
    bmp
}.getOrNull()

/** 订单号太长就中间截断（对应 iOS `.truncationMode(.middle)`；Compose 1.7 没有 MiddleEllipsis）。*/
private fun middleShort(s: String, max: Int = 22): String =
    if (s.length <= max) s else s.take(8) + "…" + s.takeLast(8)

// ------------------------------------------------------------------ 顶栏 / 卡片 / 小部件

/** 左上玻璃胶囊返回键：箭头 + 标题（`AEBackPill` 的安卓版）。*/
@Composable
private fun CashierBackPill(title: String, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val shape = squircle(20.dp)
    Row(
        Modifier.height(40.dp)
            // tapable 排 clip 前面：整颗玻璃胶囊跟着按压一起缩（iOS 胶囊返回键手感）
            .tapable(onClick = onClick)
            .clip(shape)
            .background(V2.cardLight.copy(alpha = 0.92f))
            .border(1.dp, V2.cardStroke, shape)
            .padding(start = 10.dp, end = 16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            painterResource(R.drawable.ic_row_chevron), contentDescription = null,
            tint = ink.copy(alpha = 0.75f),
            modifier = Modifier.size(16.dp).rotate(180f)
        )
        Spacer(Modifier.width(4.dp))
        Text(
            title, fontSize = 15.sp, fontWeight = FontWeight.Medium, color = ink,
            maxLines = 1
        )
    }
}

/** 右上刷新圆钮：点一下立即查一次单（`AEGlassCircleButton(arrow.clockwise)` 的安卓版）。*/
@Composable
private fun RefreshCircle(onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.size(40.dp)
            .tapable(onClick = onClick)
            .clip(CircleShape)
            .background(V2.cardLight.copy(alpha = 0.92f))
            .border(1.dp, V2.cardStroke, CircleShape),
        contentAlignment = Alignment.Center
    ) {
        RefreshGlyph(ink.copy(alpha = 0.75f), 18.dp)
    }
}

/** 顺时针刷新箭头（Canvas 自绘，免得依赖一个不存在的 refresh drawable）。*/
@Composable
private fun RefreshGlyph(color: Color, dim: Dp = 18.dp) {
    Canvas(Modifier.size(dim)) {
        val w = size.width
        val c = Offset(w / 2f, w / 2f)
        val r = w * 0.33f
        val sw = w * 0.11f
        val start = -55f
        val sweep = 285f
        drawArc(
            color = color, startAngle = start, sweepAngle = sweep, useCenter = false,
            topLeft = Offset(c.x - r, c.y - r), size = Size(r * 2f, r * 2f),
            style = Stroke(width = sw, cap = StrokeCap.Round)
        )
        val endRad = Math.toRadians((start + sweep).toDouble())
        val cosE = kotlin.math.cos(endRad).toFloat()
        val sinE = kotlin.math.sin(endRad).toFloat()
        val px = c.x + r * cosE
        val py = c.y + r * sinE
        // 顺时针切线方向 = (-sin, cos)
        val tx = -sinE
        val ty = cosE
        val head = w * 0.27f
        val half = w * 0.13f
        val p = Path().apply {
            moveTo(px + tx * head, py + ty * head)
            lineTo(px + cosE * half, py + sinE * half)
            lineTo(px - cosE * half, py - sinE * half)
            close()
        }
        drawPath(p, color, style = Fill)
    }
}

/** 分组标题（iOS `Section("订单信息")` 的灰色小字）。*/
@Composable
private fun SectionLabel(text: String) {
    Text(
        text, fontSize = 13.sp, fontWeight = FontWeight.Medium, color = V2.textSecondary,
        modifier = Modifier.padding(start = V2.gutter + 6.dp, bottom = 7.dp)
    )
}

/** 金额区：`待支付总额` + ¥ 46sp 粗圆体金额 + 商品标题（accent）+ 安全支付（绿盾）。*/
@Composable
private fun AmountCard(amount: String, title: String, modifier: Modifier = Modifier) {
    val ink = MaterialTheme.colorScheme.onSurface
    V2Card(modifier.padding(horizontal = V2.gutter), pad = 18.dp) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(tr("待支付总额"), fontSize = 13.sp, color = V2.textSecondary)
            Spacer(Modifier.height(2.dp))
            Row(verticalAlignment = Alignment.Bottom) {
                Text(
                    "¥", fontSize = 22.sp, fontWeight = FontWeight.SemiBold, color = ink,
                    modifier = Modifier.alignByBaseline()
                )
                Spacer(Modifier.width(2.dp))
                Text(
                    amount.trim().ifBlank { "—" },
                    fontSize = 46.sp, fontWeight = FontWeight.Bold, color = ink,
                    letterSpacing = (-1).sp,
                    modifier = Modifier.alignByBaseline()
                )
            }
            if (title.isNotBlank()) {
                Spacer(Modifier.height(4.dp))
                Text(
                    title, fontSize = 13.5.sp, fontWeight = FontWeight.Medium,
                    color = V2.accent, textAlign = TextAlign.Center
                )
            }
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    painterResource(R.drawable.ic_shield), contentDescription = null,
                    tint = SafeGreen, modifier = Modifier.size(13.dp)
                )
                Spacer(Modifier.width(4.dp))
                Text(
                    tr("安全支付"), fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium, color = SafeGreen
                )
            }
        }
    }
}

/** 订单信息卡：用户名 / 邮箱 / 购买项目 / 订单号（订单号等宽，点一下复制）。*/
@Composable
private fun InfoCard(
    userName: String, userEmail: String, itemTitle: String, orderNo: String, ctx: Context
) {
    V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
        InfoLine(tr("用户名"), userName.ifBlank { "—" })
        InfoDivider()
        InfoLine(tr("邮箱"), userEmail.ifBlank { "—" })
        InfoDivider()
        InfoLine(tr("购买项目"), itemTitle.ifBlank { "—" })
        InfoDivider()
        InfoLine(
            tr("订单号"),
            value = middleShort(orderNo.ifBlank { "—" }),
            mono = true, dim = true,
            onClick = if (orderNo.isNotBlank()) {
                {
                    runCatching {
                        val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE)
                                as android.content.ClipboardManager
                        cm.setPrimaryClip(android.content.ClipData.newPlainText("order", orderNo))
                    }
                    Toast.makeText(ctx, tr("订单号已复制"), Toast.LENGTH_SHORT).show()
                }
            } else null
        )
    }
}

@Composable
private fun InfoDivider() {
    Box(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp)
            .height(0.5.dp).background(V2.lineLight)
    )
}

@Composable
private fun InfoLine(
    label: String, value: String,
    mono: Boolean = false, dim: Boolean = false,
    onClick: (() -> Unit)? = null
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth()
            .then(if (onClick != null) Modifier.tapable(onClick = onClick) else Modifier)
            .padding(horizontal = 16.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, fontSize = 14.sp, color = ink.copy(alpha = 0.55f))
        Spacer(Modifier.width(12.dp))
        Text(
            value,
            fontSize = if (mono) 12.5.sp else 14.sp,
            fontFamily = if (mono) FontFamily.Monospace else null,
            color = if (dim) ink.copy(alpha = 0.55f) else ink.copy(alpha = 0.9f),
            maxLines = 1, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.End,
            modifier = Modifier.weight(1f)
        )
    }
}

/** 支付方式卡：微信 / 支付宝两行，SDK 清单里关掉的渠道不出现。*/
@Composable
private fun MethodCard(
    wxOn: Boolean, aliOn: Boolean, selected: PayBrand, busy: Boolean,
    onSelect: (PayBrand) -> Unit
) {
    V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
        if (wxOn) {
            BrandRow(PayBrand.WECHAT, on = selected == PayBrand.WECHAT, enabled = !busy) {
                onSelect(PayBrand.WECHAT)
            }
        }
        if (wxOn && aliOn) {
            Box(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp)
                    .height(0.5.dp).background(V2.lineLight)
            )
        }
        if (aliOn) {
            BrandRow(PayBrand.ALIPAY, on = selected == PayBrand.ALIPAY, enabled = !busy) {
                onSelect(PayBrand.ALIPAY)
            }
        }
        if (!wxOn && !aliOn) {
            Text(
                tr("支付渠道已在「第三方 SDK 清单」里全部关闭，打开后才能付款。"),
                fontSize = 12.5.sp, lineHeight = 18.sp, color = V2.textSecondary,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 16.dp)
            )
        }
    }
}

/** 支付方式一行：品牌标 34dp + 标题 + 说明 + 右侧单选（选中 accent 实心对勾 / 未选空心圆）。*/
@Composable
private fun BrandRow(brand: PayBrand, on: Boolean, enabled: Boolean, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val isAli = brand == PayBrand.ALIPAY
    Row(
        Modifier.fillMaxWidth()
            .tapable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Image(
            painter = painterResource(if (isAli) R.drawable.ic_alipay else R.drawable.ic_wx),
            contentDescription = null,
            modifier = Modifier.size(34.dp).clip(squircle(9.dp))
        )
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(
                if (isAli) tr("支付宝") else tr("微信支付"),
                fontSize = 15.sp, fontWeight = FontWeight.Medium, color = ink
            )
            Spacer(Modifier.height(2.dp))
            Text(
                if (isAli) tr("直接唤起支付宝 App 付款，付完自动回来")
                else tr("App 内出码 · 截图扫码 / 另一台手机扫"),
                fontSize = 11.5.sp, lineHeight = 15.sp,
                color = ink.copy(alpha = 0.5f), maxLines = 2
            )
        }
        Spacer(Modifier.width(8.dp))
        SelectMark(on = on, accent = V2.accent, idle = ink.copy(alpha = 0.28f))
    }
}

/** 单选圆点：选中 = accent 实心圆 + 白色对勾；未选 = 空心圆（`checkmark.circle.fill` / `circle`）。*/
@Composable
private fun SelectMark(on: Boolean, accent: Color, idle: Color) {
    // 切换渠道：空心圆淡出，实心圆 + 对勾从小到大弹出来（spring 轻微过冲）
    val p by animateFloatAsState(
        targetValue = if (on) 1f else 0f,
        animationSpec = iosSpring(damping = 0.7f, response = 0.28f),
        label = "selectMark"
    )
    Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) {
        // 未选：空心圆
        Canvas(
            Modifier.size(24.dp).graphicsLayer { alpha = (1f - p).coerceIn(0f, 1f) }
        ) {
            val w = size.width
            drawCircle(
                color = idle, radius = w * 0.42f, center = Offset(w / 2f, w / 2f),
                style = Stroke(width = w * 0.075f)
            )
        }
        // 选中：实心圆 + 白勾（整体从 0.6 倍弹到 1）
        Canvas(
            Modifier.size(24.dp).graphicsLayer {
                alpha = p.coerceIn(0f, 1f)
                val s = 0.6f + 0.4f * p
                scaleX = s; scaleY = s
            }
        ) {
            val w = size.width
            val c = Offset(w / 2f, w / 2f)
            drawCircle(color = accent, radius = w * 0.46f, center = c)
            val check = Path().apply {
                moveTo(w * 0.28f, w * 0.52f)
                lineTo(w * 0.44f, w * 0.68f)
                lineTo(w * 0.72f, w * 0.36f)
            }
            drawPath(
                check, Color.White,
                style = Stroke(width = w * 0.105f, cap = StrokeCap.Round, join = StrokeJoin.Round)
            )
        }
    }
}

/** sheet 顶部那条短横线（拖拽指示，只做视觉暗示）。*/
@Composable
private fun SheetGrip() {
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Box(
            Modifier.width(36.dp).height(4.dp)
                .clip(squircle(2.dp)).background(V2.sheetGrip)
        )
    }
}

/**
 * 确认 sheet 里的一条说明：`**加粗**` 部分用主文字色加粗，其余次级色。
 * （对应 iOS `Text(.init("…**不支持无理由退款**…"))` 的 markdown 强调。）
 */
@Composable
private fun NoticeBullet(text: String, ink: Color) {
    Row(Modifier.fillMaxWidth()) {
        Text(
            "·", fontSize = 12.5.sp, lineHeight = 18.sp, color = V2.textSecondary,
            modifier = Modifier.width(12.dp)
        )
        Text(
            markdownBold(text, ink),
            fontSize = 12.5.sp, lineHeight = 18.sp, color = V2.textSecondary
        )
    }
}

/** 极简 `**加粗**` → SpanStyle 解析（只给收银台确认文案用）。*/
private fun markdownBold(src: String, strong: Color): AnnotatedString =
    buildAnnotatedString {
        var i = 0
        while (i < src.length) {
            val a = src.indexOf("**", i)
            if (a < 0) { append(src.substring(i)); break }
            if (a > i) append(src.substring(i, a))
            val b = src.indexOf("**", a + 2)
            if (b < 0) { append(src.substring(a)); break }
            pushStyle(SpanStyle(fontWeight = FontWeight.SemiBold, color = strong))
            append(src.substring(a + 2, b))
            pop()
            i = b + 2
        }
    }
