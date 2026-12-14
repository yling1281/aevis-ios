package com.aevis.android.ui

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.SdkConsent
import com.aevis.android.data.Api
import com.aevis.android.data.AuthResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 登录门 —— 视觉对齐 iOS `Views/LoginView.swift` 2026-11-22「去柔紫」改版。
 *
 * iOS 那一版的结构（数值 pt → dp）：
 * ```
 *                                          帮助            ← 12 次要色，右对齐
 * 登录发现更多精彩                                          ← 22 semibold
 * 验证码会发送到你的邮箱，未注册的邮箱自动创建账号。            ← 13 次要色
 * ┌────────────────────────────┐
 * │ ✉  请输入邮箱               │                        ← 白卡 + 1px 暖灰描边，16 圆角
 * └────────────────────────────┘
 * ⇄ 密码登录      没有账号，去注册                          ← 13
 * [        验证并登录        ]                            ← 12 圆角矩形，高 50，实底墨靛深，禁用 45% 透明
 * ○ 已阅读并同意 用户协议 和 隐私政策                       ← 12
 *   ⭕微信    ⭕QQ    ⭕扫码    (找回账号)
 * ```
 *
 * 唯一强调色是墨靛深（浅 #2F3A56 / 深 #A9B7D8）：没有柔紫、发光、渐变和胶囊按钮。
 * 三条不能破的（跟 iOS 一致）：强制登录没有跳过；协议必须自己勾；没勾点登录只提示。
 */
private enum class Mode { Code, Password, Register }

@Composable
fun LoginScreen(onDone: () -> Unit) {
    val ctx = LocalContext.current

    var mode by remember { mutableStateOf(Mode.Code) }

    // 验证码登录
    var email by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var codeSent by remember { mutableStateOf(false) }

    // 密码登录
    var account by remember { mutableStateOf("") }
    var pwd by remember { mutableStateOf("") }

    // 注册
    var invited by remember { mutableStateOf(false) }
    /// 推广码（选填，2026-12-14）：随注册请求提交 `promo_code`，注册成功即绑定并发奖
    var promo by remember { mutableStateOf("") }

    var agreed by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    var noteBad by remember { mutableStateOf(false) }
    /// 底部那两个圆圈（微信 / 扫码）点开时的说明弹窗
    var tip by remember { mutableStateOf<String?>(null) }
    /// 微信扫码登录弹窗（2026-11-14 真接上，不再是说明弹窗）
    var wxOpen by remember { mutableStateOf(false) }
    /// 小程序配对码登录整页（2026-12-10）：微信不让小程序跳 App，改成双端互相确认
    var pairOpen by remember { mutableStateOf(false) }
    /// 第三方登录（2026-12-09）：后端按机型下发的方式。空表 = 这排不出现（失败静默）。
    var socials by remember { mutableStateOf<List<Api.SocialProvider>>(emptyList()) }

    val scope = rememberCoroutineScope()
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val tertiary = ink.copy(alpha = 0.38f)
    // 唯一强调色：浅 V2.accent(#2F3A56) / 深 V2.accentDark(#A9B7D8)，对齐 iOS LK.accent。
    val accent = loginAccent()

    fun open(url: String) {
        runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
    }

    /**
     * 开第三方授权页：优先 Custom Tabs（真浏览器窗口，cookie 跟浏览器共用、
     * 平台不会按「内嵌 WebView」拦），没有支持的浏览器就直接 VIEW —— 那就是 QQ 那条
     * 已经验证过的老路。两条路 302 回 `aevis://login` 都由 MainActivity 接，格式一致。
     */
    fun openAuth(url: String) {
        val ok = runCatching {
            androidx.browser.customtabs.CustomTabsIntent.Builder()
                .setShowTitle(true)
                .build()
                .launchUrl(ctx, Uri.parse(url))
        }.isSuccess
        if (!ok) open(url)
    }

    /**
     * 进页面先问一次后端：**这台机器**能用哪些第三方登录方式。
     * 厂商判断全在后端（荣耀→华为、红米/POCO→小米），这里只如实上报
     * `Build.MANUFACTURER` / `Build.BRAND`。拉不到就静默：这排不显示，不弹错。
     */
    LaunchedEffect(Unit) {
        val list = withContext(Dispatchers.IO) {
            runCatching {
                Api.socialProviders("android", android.os.Build.MANUFACTURER.orEmpty(),
                                    android.os.Build.BRAND.orEmpty())
            }.getOrDefault(emptyList())
        }
        // 微信（2026-12-10 起走聚集中转，但入口仍是底部那个圆圈）、QQ（自家互联）底部
        // 本来就有圆圈入口，这排只补**新增的**（普通机型：微博/抖音；华为机 +华为；
        // 小米机 +小米），避免同一个入口出现两次。**抖音不过滤**。
        socials = list.filter { it.key != "wx" && it.key != "qq" }
    }

    /**
     * 微信入口（2026-12-10 改）：**走聚合中转**（login.uz6.cn）。
     *
     * 用户：「微信登录改成走聚合中转，抖音一并放开」。
     * 流程：`/v1/auth/social/start?type=wx` 拿 `url` → Custom Tabs 打开 → 微信里授权 →
     * 平台回调后端 → 后端 302 回 `aevis://login?src=wx&token=…`，由 MainActivity 接管。
     * **绝不内嵌 WebView**（微信在 WebView 里授权必失败）。
     *
     * 中转挂了（拿不到 url）才退回旧的扫码/小程序弹窗 —— 老路留着当兜底，不再当主路。
     */
    fun wxStart() {
        if (working) return
        note = null
        noteBad = false
        working = true
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.socialStart("wx") }.getOrElse {
                    Api.SocialStart(err = "网络异常，检查一下网络再试")
                }
            }
            working = false
            if (r.url.isNotEmpty()) {
                openAuth(r.url)
            } else {
                // 兜底：老的小程序码/二维码那条，至少还能登
                note = "微信中转暂时不可用（${r.err.ifEmpty { "没拿到授权地址" }}），已切到扫码登录。"
                noteBad = true
                wxOpen = true
            }
        }
    }

    /**
     * 点某个第三方入口的分流：
     * · `key == "qq"` / `own == true` → **不调** socialStart，走现有 QQ 登录流程（/v1/auth/qq/url）；
     * · 其余（微信 / 微博 / 抖音 / 华为 / 小米 …）→ /v1/auth/social/start 拿 url，Custom Tabs 打开。
     */
    fun socialTap(p: Api.SocialProvider) {
        if (working) return
        note = null
        noteBad = false
        if (p.key == "qq" || p.own) {
            working = true
            scope.launch {
                val (url, e) = withContext(Dispatchers.IO) { Api.qqAuthUrl() }
                working = false
                if (url.isEmpty()) {
                    note = e; noteBad = true
                } else {
                    openAuth(url)
                }
            }
            return
        }
        working = true
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.socialStart(p.key) }
                    .getOrElse { Api.SocialStart(err = "网络异常，检查一下网络再试") }
            }
            working = false
            if (r.url.isEmpty()) {
                // 错误按平台说清楚，别一律「登录失败」
                note = "「${p.name}」登录暂时不可用：${r.err.ifEmpty { "没拿到授权地址" }}"
                noteBad = true
            } else {
                openAuth(r.url)
            }
        }
    }

    val sendStep = (mode == Mode.Code && !codeSent) || (mode == Mode.Register && !invited)

    val title = when {
        working -> "处理中…"
        mode == Mode.Code -> if (codeSent) "登录" else "验证并登录"
        mode == Mode.Password -> "登录"
        else -> if (invited) "注册并登录" else "发送验证码"
    }

    val enabled = when (mode) {
        Mode.Code -> if (codeSent) code.isNotEmpty() else email.trim().isNotEmpty()
        Mode.Password -> account.trim().isNotEmpty() && pwd.isNotEmpty()
        Mode.Register ->
            if (invited) code.isNotEmpty() && pwd.length >= 8
            else email.trim().isNotEmpty() && pwd.length >= 8
    }

    fun primary() {
        if (working) return
        note = null
        noteBad = false
        // iOS：没勾协议点登录 → 标红提示，绝不替用户同意
        if (!agreed) {
            note = "请先阅读并同意用户协议和隐私政策。"
            noteBad = true
            return
        }
        working = true
        scope.launch {
            val r: AuthResult = withContext(Dispatchers.IO) {
                when (mode) {
                    Mode.Code ->
                        if (codeSent) Api.loginWithCode(email, code) else Api.sendLoginCode(email)
                    Mode.Password -> Api.loginPassword(account, pwd)
                    Mode.Register ->
                        if (invited) Api.register(email, pwd, code, promo) else Api.sendRegisterCode(email)
                }
            }
            working = false
            if (r.ok) {
                if (sendStep) {
                    // 发码成功：留在本页，把验证码输入框亮出来
                    if (mode == Mode.Code) codeSent = true else invited = true
                } else {
                    // 推广码结果：按服务端 promoApplied / promoMessage 给准确提示，不笼统说「失败」
                    if (mode == Mode.Register && promo.isNotBlank()) {
                        val applied = r.promoApplied
                        val msg = if (applied != null) {
                            if (applied) r.promoMessage.ifEmpty { "推广码已生效" }
                            else "注册成功，但推广码未生效：" + r.promoMessage.ifEmpty { "推广码无效" }
                        } else {
                            // 旧版后端没回 promoApplied：登录态已落盘，补绑一次
                            val b = withContext(Dispatchers.IO) {
                                runCatching { Api.bindInvite(promo) }.getOrNull()
                            }
                            when {
                                b == null -> "注册成功，但推广码未生效：网络异常，请稍后在「邀请」里补填"
                                b.ok -> "推广码已生效"
                                else -> "注册成功，但推广码未生效：" +
                                    b.message.ifEmpty { "请稍后在「邀请」里补填" }
                            }
                        }
                        Toast.makeText(ctx, msg, Toast.LENGTH_LONG).show()
                    }
                    onDone()
                }
            } else {
                note = if (r.code == 4113 || r.code == 4114 || r.code == 4115) {
                    r.msg
                } else {
                    r.msg.ifEmpty { "操作失败，请稍后再试" }
                }
                noteBad = true
            }
        }
    }

    // 小程序配对码登录：整页接管（返回就回到登录页，登录成功直接走 onDone）
    if (pairOpen) {
        PairLoginScreen(
            onBack = { pairOpen = false },
            onLoggedIn = {
                pairOpen = false
                onDone()
            }
        )
        return
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            // 2026-11-14：enableEdgeToEdge 下不加这个，顶部「帮助」会被状态栏压住
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 22.dp)
            .padding(top = 10.dp, bottom = 30.dp)
    ) {
        // —— 顶部：只有「帮助」（强制登录门禁，没有上一页可退）——
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            Text(tr("帮助"), fontSize = 15.sp, color = secondary,
                modifier = Modifier.padding(top = 4.dp)
                    .tapable { open("https://aevis.lingyan.cyou/support.html") })
        }
        Spacer(Modifier.height(26.dp))

        // —— 标题 ——
        Text(tr("登录发现更多精彩"), fontSize = 25.sp, fontWeight = FontWeight.SemiBold, color = ink)
        Spacer(Modifier.height(8.dp))
        Text(
            if (mode == Mode.Register) "邮箱 + 密码 + 验证码，注册即赠 30 天体验"
            else "验证码只发给已注册的邮箱；还没有账号就点「去注册」",
            fontSize = 12.5.sp, color = secondary, lineHeight = 19.sp
        )
        Spacer(Modifier.height(26.dp))

        // —— 输入区 ——
        when (mode) {
            Mode.Code -> {
                BigField(R.drawable.ic_login_mail, "请输入邮箱", email, { email = it })
                if (codeSent) {
                    Spacer(Modifier.height(14.dp))
                    BigField(R.drawable.ic_login_hash, "邮箱里那 6 位数字", code, { code = it },
                        number = true, imeDone = true)
                }
            }
            Mode.Password -> {
                BigField(R.drawable.ic_login_person, "邮箱或手机号", account, { account = it })
                Spacer(Modifier.height(14.dp))
                BigField(R.drawable.ic_login_lock, "密码", pwd, { pwd = it }, secret = true)
            }
            Mode.Register -> {
                BigField(R.drawable.ic_login_mail, "用来收验证码的邮箱", email, { email = it })
                Spacer(Modifier.height(14.dp))
                BigField(R.drawable.ic_login_lock, "密码：至少 8 位，含字母和数字", pwd,
                    { pwd = it }, secret = true, imeDone = !invited)
                Spacer(Modifier.height(14.dp))
                BigField(R.drawable.ic_login_hash, "推广码（选填）", promo, { promo = it },
                    imeDone = !invited)
                if (invited) {
                    Spacer(Modifier.height(14.dp))
                    BigField(R.drawable.ic_login_hash, "邮箱里那 6 位数字", code, { code = it },
                        number = true, imeDone = true)
                }
            }
        }
        Spacer(Modifier.height(14.dp))

        // —— 切换行 ——
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.tapable(enabled = !working) {
                    mode = if (mode == Mode.Code) Mode.Password else Mode.Code
                    codeSent = false
                }, verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(painterResource(R.drawable.ic_login_swap), null, tint = accent,
                    modifier = Modifier.size(13.dp))
                Spacer(Modifier.width(5.dp))
                Text(if (mode == Mode.Code) "密码登录" else "验证码登录",
                    fontSize = 13.5.sp, color = accent)
            }
            Spacer(Modifier.width(16.dp))
            Text(
                if (mode == Mode.Register) "已经有账号，去登录" else "没有账号，去注册",
                fontSize = 13.5.sp, color = secondary,
                modifier = Modifier.tapable(enabled = !working) {
                    mode = if (mode == Mode.Register) Mode.Code else Mode.Register
                    invited = false
                    promo = ""
                }
            )
        }
        Spacer(Modifier.height(22.dp))

        // —— 主按钮：整宽 12 圆角矩形，实底墨靛深（无发光/渐变），禁用态 45% 透明 ——
        Box(
            Modifier.fillMaxWidth()
                .height(50.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(if (enabled && !working) accent else accent.copy(alpha = 0.45f))
                .tapable(enabled = enabled && !working) { primary() },
            contentAlignment = Alignment.Center
        ) {
            Text(title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
        }

        Spacer(Modifier.height(14.dp))

        // —— 协议 ——
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
            Box(
                Modifier.padding(top = 2.dp).size(16.dp).clip(RoundedCornerShape(5.dp))
                    .then(
                        if (agreed) Modifier.background(accent)
                        else Modifier.border(1.5.dp, ink.copy(alpha = 0.30f), RoundedCornerShape(5.dp))
                    )
                    .tapable { agreed = !agreed },
                contentAlignment = Alignment.Center
            ) {
                if (agreed) {
                    Icon(painterResource(R.drawable.ic_login_check), null,
                        tint = Color.White, modifier = Modifier.size(11.dp))
                }
            }
            Spacer(Modifier.width(8.dp))
            Column {
                Row {
                    Text(tr("已阅读并同意 "), fontSize = 12.sp, color = secondary)
                    Text(tr("用户协议"), fontSize = 12.sp, color = accent,
                        modifier = Modifier.tapable { open("https://aevis.lingyan.cyou/terms.html") })
                    Text(tr(" 和 "), fontSize = 12.sp, color = secondary)
                    Text(tr("隐私政策"), fontSize = 12.sp, color = accent,
                        modifier = Modifier.tapable { open("https://aevis.lingyan.cyou/privacy.html") })
                }
                Spacer(Modifier.height(2.dp))
                Text(tr("未注册的邮箱验证通过后将自动创建账号。"),
                    fontSize = 11.sp, color = tertiary)
            }
        }

        if (note != null) {
            Spacer(Modifier.height(14.dp))
            Text(note ?: "", fontSize = 12.5.sp,
                color = if (noteBad) V2.alert else secondary, lineHeight = 19.sp)
        }

        // —— 小程序配对码登录（2026-12-10）——
        // 微信禁止小程序跳外部 App，所以改成「两端各出一个 6 位码、互相确认」。
        // 这里只放入口，整页逻辑在 PairLoginScreen。
        Spacer(Modifier.height(16.dp))
        Box(
            Modifier.clip(CircleShape)
                .border(1.dp, loginHairline(), CircleShape)
                .tapable(enabled = !working) {
                    note = null
                    noteBad = false
                    pairOpen = true
                }
                .padding(horizontal = 16.dp, vertical = 10.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(painterResource(R.drawable.ic_login_qr), null, tint = accent,
                    modifier = Modifier.size(14.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr("用小程序登录"), fontSize = 13.sp, color = accent)
            }
        }

        // 内容不满一屏时把圆圈那排顶到底部（抖音是贴着键盘上沿的）
        Spacer(Modifier.height(96.dp))

        // —— 底部：微信 / QQ / 扫码 / 找回账号 ——
        // 2026-11-28：微信/QQ 换成官方彩色图标（带底色、不再被 tint 染成单色），
        // 扫码这类线性图标继续用矢量 + tint。
        // 2026-12-11：SDK 清单里关掉「微信 / QQ」→ 对应入口**直接不显示**（不是点了才提示）。
        val wxAllowed = remember { SdkConsent.allowed(ctx, SdkConsent.WECHAT_LOGIN) }
        val qqAllowed = remember { SdkConsent.allowed(ctx, SdkConsent.QQ_LOGIN) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (wxAllowed) {
                CircleEntry("微信", R.drawable.brand_wechat,
                    Color(0xFF4AB85C), !working, brand = true) {
                    // 2026-12-10：**走聚合中转** —— 拿 url → Custom Tabs 开 → 微信授权 →
                    // 后端 302 回 aevis://login?src=wx，MainActivity 接完直接登录态。
                    // 老的小程序码弹窗只在「中转拿不到 url」时兜底拉起（见 wxStart）。
                    wxStart()
                }
                Spacer(Modifier.width(14.dp))
            }
            if (qqAllowed) {
                CircleEntry("QQ", R.drawable.brand_qq,
                    Color(0xFF428CF0), !working, brand = true) {
                    // 2026-11-16（103）：SDK 那条路放弃（点一次崩一次），
                    // 回退成服务端拼好的 authorize 地址 → 系统浏览器 → 服务端 302 回 aevis://login。
                    if (working) return@CircleEntry
                    working = true
                    scope.launch {
                        val (url, e) = withContext(Dispatchers.IO) { Api.qqAuthUrl() }
                        working = false
                        if (url.isEmpty()) {
                            note = e; noteBad = true
                        } else {
                            open(url)
                        }
                    }
                }
                Spacer(Modifier.width(14.dp))
            }
            CircleEntry("扫码", R.drawable.ic_login_qr,
                Color(0xFF6B708C), !working) {
                tip = "扫一扫是登录之后用的：「我 → 扫一扫」扫电脑上的登录码，给网页授权。"
            }
            Spacer(Modifier.width(14.dp))
            Text(tr("找回账号"), fontSize = 13.5.sp, color = secondary,
                modifier = Modifier.clip(CircleShape)
                    .border(0.8.dp, secondary.copy(alpha = 0.35f), CircleShape)
                    .tapable { open("https://aevis.lingyan.cyou/support.html") }
                    .padding(horizontal = 18.dp, vertical = 11.dp))
        }

        // —— 底部再往下：第三方登录（2026-12-09）——
        // 后端按这台机器的厂商下发（普通机：微博/抖音；华为机 +华为；小米机 +小米），
        // 拉不到就整排不显示。微信/QQ 上面已经有圆圈入口，这里不重复。
        // 2026-12-10：**不再过滤抖音** —— 抖音现在也统一 302 回 `aevis://login`，能接到回调；
        // 后端一次给多家时三列一行自动换行，不做数量截断（排不下不能把某家吞掉）。
        if (socials.isNotEmpty()) {
            Spacer(Modifier.height(22.dp))
            Text(tr("其他方式登录"), fontSize = 11.5.sp, color = tertiary)
            Spacer(Modifier.height(10.dp))
            socials.chunked(3).forEach { chunk ->
                Row(Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    chunk.forEach { p ->
                        SocialPill("${p.name}登录", !working,
                            Modifier.weight(1f)) { socialTap(p) }
                    }
                    // 不满一行时补空的 weight，别让最后两颗被拉成整宽
                    repeat(3 - chunk.size) { Spacer(Modifier.weight(1f)) }
                }
                Spacer(Modifier.height(8.dp))
            }
        }
    }

    if (tip != null) {
        AlertDialog(
            onDismissRequest = { tip = null },
            confirmButton = {
                TextButton(onClick = { tip = null }) { Text(tr("知道了")) }
            },
            text = { Text(tip ?: "", fontSize = 14.sp, lineHeight = 21.sp) }
        )
    }

    if (wxOpen) {
        WeChatLoginDialog(
            onClose = { wxOpen = false },
            onLoggedIn = {
                wxOpen = false
                note = "微信登录成功"
                noteBad = false
                onDone()
            }
        )
    }
}

/** 唯一强调色：浅 V2.accent(#2F3A56) / 深 V2.accentDark(#A9B7D8)，对齐 iOS LK.accent。 */
@Composable
private fun loginAccent(): Color =
    if (MaterialTheme.colorScheme.surface.luminance() < 0.5f) V2.accentDark else V2.accent

/** 1px 细描边：浅暖灰 #E3DED4 / 深低透明白，对齐 iOS LK.hairline。 */
@Composable
private fun loginHairline(): Color =
    if (MaterialTheme.colorScheme.surface.luminance() < 0.5f) Color.White.copy(alpha = 0.14f)
    else Color(0xFFE3DED4)

/** 输入卡片：白底 + 1px 暖灰描边 + 16 圆角，左侧图标 18、正文 15.5（对齐 iOS formCard）。 */
@Composable
private fun BigField(icon: Int, placeholder: String, value: String,
                     onChange: (String) -> Unit,
                     secret: Boolean = false, number: Boolean = false,
                     imeDone: Boolean = false) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(1.dp, loginHairline(), RoundedCornerShape(16.dp))
            .padding(horizontal = 16.dp, vertical = 16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(painterResource(icon), null, tint = ink.copy(alpha = 0.5f),
            modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(10.dp))
        BasicTextField(
            value = value,
            onValueChange = onChange,
            singleLine = true,
            textStyle = MaterialTheme.typography.bodyMedium.copy(
                fontSize = 15.5.sp, color = ink
            ),
            cursorBrush = SolidColor(loginAccent()),
            visualTransformation =
                if (secret) PasswordVisualTransformation() else VisualTransformation.None,
            keyboardOptions = KeyboardOptions(
                keyboardType = when {
                    secret -> KeyboardType.Password
                    number -> KeyboardType.Number
                    // 2026-12-13：注册/登录邮箱框不能输 @ 和标点的根因修复。
                    // 原先 else 走 KeyboardType.Email → Android TYPE_TEXT_VARIATION_EMAIL_ADDRESS，
                    // 在部分国产 ROM + 中文输入法下该键盘不提供 @ 与标点键，用户注册被阻断。
                    // 改走通用文本键盘，任何输入法下都能输入 a@b.com 及 . _ - + 等字符。
                    // 验证码框仍走上面的 number 分支（6 位数字），不受影响。
                    else -> KeyboardType.Text
                },
                imeAction = if (imeDone) ImeAction.Done else ImeAction.Next
            ),
            modifier = Modifier.weight(1f),
            decorationBox = { inner ->
                Box {
                    if (value.isEmpty()) {
                        Text(placeholder, fontSize = 15.5.sp, color = ink.copy(alpha = 0.35f))
                    }
                    inner()
                }
            }
        )
    }
}

/**
 * 第三方登录的一颗胶囊按钮（2026-12-09）：白底 + 1px 暖灰描边 + 全圆角，跟输入卡同一套材质。
 * 文字不用品牌色 —— 这一版整个登录页只有墨靛深一个强调色。
 */
@Composable
private fun SocialPill(title: String, enabled: Boolean, modifier: Modifier = Modifier,
                      onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        modifier.height(40.dp).clip(CircleShape)
            .background(MaterialTheme.colorScheme.surface)
            .border(1.dp, loginHairline(), CircleShape)
            .tapable(enabled = enabled) { onClick() }
            .padding(horizontal = 8.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(title, fontSize = 12.5.sp, maxLines = 1,
            color = ink.copy(alpha = if (enabled) 0.72f else 0.3f))
    }
}

/** 一个圆形入口：52 圆底（13% 色）+ 图标 20，下面 11 字。 */
@Composable
private fun CircleEntry(title: String, icon: Int, color: Color,
                        enabled: Boolean, brand: Boolean = false,
                        onClick: () -> Unit) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.tapable(enabled = enabled) { onClick() }
            .then(if (enabled) Modifier else Modifier.padding(0.dp))
    ) {
        Box(
            Modifier.size(56.dp).clip(CircleShape)
                .background(if (brand) Color.White else color.copy(alpha = 0.13f)),
            contentAlignment = Alignment.Center
        ) {
            if (brand) {
                // 官方彩色图标：自带底色和描边，不要再 tint
                Image(
                    painterResource(icon), null,
                    modifier = Modifier.size(34.dp).clip(RoundedCornerShape(9.dp))
                )
            } else {
                Icon(painterResource(icon), null, tint = color, modifier = Modifier.size(26.dp))
            }
        }
        Spacer(Modifier.height(7.dp))
        Text(title, fontSize = 11.5.sp,
            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f), maxLines = 1)
    }
}
