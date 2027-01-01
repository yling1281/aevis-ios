package com.aevis.android.ui

import android.content.Intent
import androidx.activity.compose.BackHandler
import android.net.Uri
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.BlurredEdgeTreatment
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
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
 * 登录门（2026-12-19 用户口径修正）：
 * - **第三方只留 QQ 扫码**（微信 / 微博 / 抖音 / 小程序配对码全部撤掉，也去掉「找回账号」）；
 * - **邮箱密码登录保留**（并保留验证码登录切换）—— 用户问「邮箱密码呢」；
 * - 注册是独立二级页（`RegisterScreen`）；
 * - 右上角「帮助」进 App 内帮助页（`HelpScreen`），不再跳浏览器。
 *
 * 三条不能破的（跟 iOS 一致）：强制登录没有跳过；协议必须自己勾；没勾点登录只提示。
 */
private enum class LoginMode { Code, Password }

@Composable
fun LoginScreen(onDone: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val tertiary = ink.copy(alpha = 0.38f)
    val accent = V2.accent

    var mode by remember { mutableStateOf(LoginMode.Password) }
    var phoneMode by remember { mutableStateOf(false) }
    var showReset by remember { mutableStateOf(false) }
    var email by remember { mutableStateOf("") }
    var pwd by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var codeSent by remember { mutableStateOf(false) }
    var agreed by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    var noteBad by remember { mutableStateOf(false) }
    var showRegister by remember { mutableStateOf(false) }
    var showSmsLogin by remember { mutableStateOf(false) }
    var showHelp by remember { mutableStateOf(false) }
    var legal by remember { mutableStateOf<String?>(null) }
    val qqAllowed = remember { SdkConsent.allowed(ctx, SdkConsent.QQ_LOGIN) }
    val scope = rememberCoroutineScope()

    fun open(url: String) {
        runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
    }

    /** 开 QQ 授权页：优先 Custom Tabs，没有就 ACTION_VIEW。*/
    fun openAuth(url: String) {
        val ok = runCatching {
            androidx.browser.customtabs.CustomTabsIntent.Builder()
                .setShowTitle(true)
                .build()
                .launchUrl(ctx, Uri.parse(url))
        }.isSuccess
        if (!ok) open(url)
    }

    fun qqLogin() {
        if (working) return
        if (!agreed) {
            note = "请先阅读并同意用户协议和隐私政策。"
            noteBad = true
            return
        }
        if (!qqAllowed) {
            note = "QQ 登录已在 SDK 清单里关闭"
            noteBad = true
            return
        }
        note = null
        noteBad = false
        val act = ctx.findActivityOrNull()
        if (act == null) {
            note = "当前页面不能拉起 QQ 登录"
            noteBad = true
            return
        }
        working = true
        // 2026-12-19：手机上 QQ 不支持 SSO（SDK 只会弹「请下载最新版 QQ」）→ 回退网页授权
        if (!com.aevis.android.core.QQAuth.isSsoSupported(act)) {
            scope.launch {
                val (url, e) = withContext(Dispatchers.IO) { Api.qqAuthUrl() }
                working = false
                if (url.isEmpty()) {
                    note = e.ifEmpty { "暂时拿不到 QQ 登录地址，请稍后再试" }
                    noteBad = true
                } else {
                    openAuth(url)
                }
            }
            return
        }
        // 2026-12-19：原生 QQ SDK 直跳 QQ（不再走浏览器）；没装 QQ 时 SDK 自弹网页登录
        val started = com.aevis.android.core.QQAuth.login(act) { res ->
            if (res.accessToken.isNotEmpty()) {
                scope.launch {
                    val r = withContext(Dispatchers.IO) {
                        runCatching { Api.qqLogin(res.accessToken, res.openid) }
                            .getOrElse { AuthResult(false, "网络异常，检查一下网络再试") }
                    }
                    working = false
                    if (r.ok) onDone() else {
                        note = r.msg.ifEmpty { "QQ 登录失败" }
                        noteBad = true
                    }
                }
            } else {
                working = false
                if (res.cancelled) {
                    note = "已取消 QQ 登录"
                    noteBad = false
                } else {
                    note = res.error.ifEmpty { "QQ 登录失败，请稍后再试" }
                    noteBad = true
                }
            }
        }
        if (!started) {
            working = false
            note = "QQ 登录组件不可用，请稍后再试"
            noteBad = true
        }
    }

    /**
     * 2027-01-01：微信扫码（云授权）。
     *
     * 跟现有 QQ 网页授权同一模式：把云服务登录页丢给 **Custom Tabs / 系统浏览器**
     * （不塞内嵌 WebView）。用户在网页上完成微信扫码 / 邮箱 / 手机号验证后，
     * 服务端 302 回 `aevis://login?src=gate&provider=…&gate=…&payload=…`，
     * 由 MainActivity 接 → `Api.gateExchange` 换 token → 进主界面。
     */
    fun gateWechatLogin() {
        if (working) return
        if (!agreed) {
            note = "请先阅读并同意用户协议和隐私政策。"
            noteBad = true
            return
        }
        if (!SdkConsent.allowed(ctx, SdkConsent.WECHAT_LOGIN)) {
            note = "微信登录已在 SDK 清单里关闭"
            noteBad = true
            return
        }
        note = null
        noteBad = false
        openAuth("https://aevis.app.workbuddy.host/login.html?sharecode=5UDCJIXNTF&platform=android")
    }

    /** 2027-01-01：手机短信验证码登录（前置检查：必须已勾选协议）；通过后进 App 内短信登录页。*/
    fun gateSmsLogin(): Boolean {
        if (working) return false
        if (!agreed) {
            note = "请先阅读并同意用户协议和隐私政策。"
            noteBad = true
            return false
        }
        note = null
        noteBad = false
        return true
    }

    val sendStep = mode == LoginMode.Code && !codeSent
    val enabled = when (mode) {
        LoginMode.Code -> if (codeSent) code.isNotEmpty() else email.trim().isNotEmpty()
        LoginMode.Password -> email.trim().isNotEmpty() && pwd.isNotEmpty()
    }
    val buttonTitle = when {
        working -> "处理中…"
        mode == LoginMode.Code -> if (codeSent) "登录" else "发送验证码"
        else -> "验证并登录"
    }

    fun primary() {
        if (working) return
        note = null
        noteBad = false
        if (!agreed) {
            note = "请先阅读并同意用户协议和隐私政策。"
            noteBad = true
            return
        }
        if (!enabled || sendStep && email.trim().isEmpty()) return
        working = true
        scope.launch {
            val r: AuthResult = withContext(Dispatchers.IO) {
                runCatching {
                    when (mode) {
                        LoginMode.Code ->
                            if (codeSent) Api.loginWithCode(email.trim(), code) else Api.sendLoginCode(email.trim())
                        LoginMode.Password -> {
                            val id = email.trim()
                            if (id.contains("@")) Api.loginPassword(id, pwd) else Api.loginPhone(id, pwd)
                        }
                    }
                }.getOrElse { AuthResult(ok = false, msg = "网络异常，检查一下网络再试") }
            }
            working = false
            if (r.ok) {
                if (sendStep) {
                    codeSent = true
                    note = "验证码已发送，请查收邮箱"
                    noteBad = false
                } else {
                    onDone()
                }
            } else {
                note = r.msg.ifEmpty { "操作失败，请稍后再试" }
                noteBad = true
            }
        }
    }

    // 2026-12-19：登录 / 帮助 / 注册 / 找回密码 / 协议 之间用 模糊 + 弹跳 过渡，不再硬切
    val page = when {
        legal != null -> "legal"
        showHelp -> "help"
        showReset -> "reset"
        showRegister -> "register"
        showSmsLogin -> "sms"
        else -> "login"
    }
    // 2026-12-19 系统返回：二级页（帮助/注册/找回/协议）先返回上一层，不再无反应
    BackHandler(enabled = page != "login") {
        when (page) {
            "legal" -> legal = null
            "help" -> showHelp = false
            "reset" -> showReset = false
            "register" -> showRegister = false
            "sms" -> showSmsLogin = false
            else -> { /* login 根页：不拦系统返回 */ }
        }
    }
    AnimatedContent(
        targetState = page,
        transitionSpec = {
            (fadeIn(tween(240)) + scaleIn(
                initialScale = 0.92f,
                animationSpec = spring(dampingRatio = 0.62f, stiffness = 380f)
            )).togetherWith(
                fadeOut(tween(150)) + scaleOut(targetScale = 1.04f, animationSpec = tween(160))
            )
        },
        label = "authNav"
    ) { target ->
        when (target) {
            "legal" -> AuthNavPage {
                val k = legal ?: "terms"
                LegalScreen(
                    key = k,
                    title = when (k) {
                        "privacy" -> tr("隐私政策")
                        "sdk" -> tr("第三方 SDK 清单")
                        else -> tr("用户协议")
                    },
                    onBack = { legal = null }
                )
            }
            "help" -> AuthNavPage {
                HelpScreen(
                    onBack = { showHelp = false },
                    onOpenRegister = { showHelp = false; showRegister = true },
                    onOpenReset = { showHelp = false; showReset = true }
                )
            }
            "reset" -> AuthNavPage {
                ResetPasswordScreen(onBack = { showReset = false }, onDone = { showReset = false; onDone() })
            }
            "register" -> AuthNavPage {
                RegisterScreen(onBack = { showRegister = false }, onDone = onDone)
            }
            "sms" -> AuthNavPage {
                SmsLoginScreen(onBack = { showSmsLogin = false }, onDone = onDone)
            }
            else -> AuthNavPage {
                Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 22.dp)
            .padding(top = 10.dp, bottom = 30.dp)
    ) {
        // —— 顶部：帮助（App 内帮助页）——
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            Text(
                tr("帮助"), fontSize = 15.sp, color = secondary,
                modifier = Modifier.padding(top = 4.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .tapable { showHelp = true }
                    .padding(horizontal = 6.dp, vertical = 2.dp)
            )
        }
        Spacer(Modifier.height(26.dp))

        // —— 标题 ——
        Text(tr("登录发现更多精彩"), fontSize = 25.sp, fontWeight = FontWeight.SemiBold, color = ink)
        Spacer(Modifier.height(8.dp))
        Text(
            tr("输入手机号或邮箱 + 密码登录；没有账号可以注册。"),
            fontSize = 12.5.sp, color = secondary, lineHeight = 19.sp
        )
        Spacer(Modifier.height(26.dp))

        // —— 输入区：手机号 / 邮箱 + 密码（2026-12-19：验证码不能登录）——
        AuthField(R.drawable.ic_login_mail, tr("手机号或邮箱"), email, { email = it })
        Spacer(Modifier.height(14.dp))
        AuthField(R.drawable.ic_login_lock, tr("密码"), pwd, { pwd = it }, secret = true, imeDone = true)
        Spacer(Modifier.height(14.dp))

        // —— 去注册 + 忘记密码（不切换：输入框直接支持手机号或邮箱）——
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                tr("没有账号，去注册"),
                fontSize = 13.5.sp, color = secondary,
                modifier = Modifier.tapable(enabled = !working) {
                    note = null
                    showRegister = true
                }
            )
        }
        Spacer(Modifier.height(10.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            Text(
                tr("忘记密码？"),
                fontSize = 13.sp, color = accent,
                modifier = Modifier.tapable(enabled = !working) {
                    note = null
                    showReset = true
                }
            )
        }
        Spacer(Modifier.height(22.dp))

        // —— 主按钮 ——
        Box(
            Modifier.fillMaxWidth()
                .height(50.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(if (enabled && !working) accent else accent.copy(alpha = 0.45f))
                .tapable(enabled = enabled && !working) { primary() },
            contentAlignment = Alignment.Center
        ) {
            Text(buttonTitle, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
        }
        if (note != null) {
            Spacer(Modifier.height(14.dp))
            Text(note ?: "", fontSize = 12.5.sp,
                color = if (noteBad) V2.alert else secondary, lineHeight = 19.sp)
        }

        Spacer(Modifier.height(28.dp))

        // —— 第三方：只留 QQ 扫码 ——
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f).height(1.dp).background(V2.cardStroke))
            Text(
                "  其他登录方式  ", fontSize = 11.5.sp, color = tertiary
            )
            Box(Modifier.weight(1f).height(1.dp).background(V2.cardStroke))
        }
        Spacer(Modifier.height(16.dp))
        if (qqAllowed) {
            Box(
                Modifier.fillMaxWidth()
                    .height(52.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(MaterialTheme.colorScheme.surface)
                    .border(1.dp, loginHairline(), RoundedCornerShape(14.dp))
                    .tapable(enabled = !working) { qqLogin() },
                contentAlignment = Alignment.Center
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Image(
                        painterResource(R.drawable.brand_qq), null,
                        modifier = Modifier.size(26.dp).clip(RoundedCornerShape(7.dp))
                    )
                    Spacer(Modifier.width(10.dp))
                    Text(
                        if (working) tr("处理中…") else tr("QQ 登录"),
                        fontSize = 15.5.sp, fontWeight = FontWeight.SemiBold, color = ink
                    )
                }
            }
        } else {
            Text(tr("QQ 登录已在「第三方 SDK 清单」里关闭，可到系统设置里重新打开授权。"),
                fontSize = 11.5.sp, color = tertiary, lineHeight = 17.sp)
        }

        // —— 微信扫码（云授权，2027-01-01）：云服务网页扫码，回跳换 token ——
        Spacer(Modifier.height(12.dp))
        Box(
            Modifier.fillMaxWidth()
                .height(52.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(MaterialTheme.colorScheme.surface)
                .border(1.dp, loginHairline(), RoundedCornerShape(14.dp))
                .tapable(enabled = !working) { gateWechatLogin() },
            contentAlignment = Alignment.Center
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Image(
                    painterResource(R.drawable.brand_wechat), null,
                    modifier = Modifier.size(26.dp).clip(RoundedCornerShape(7.dp))
                )
                Spacer(Modifier.width(10.dp))
                Text(
                    tr("微信登录"),
                    fontSize = 15.5.sp, fontWeight = FontWeight.SemiBold, color = ink
                )
            }
        }

        // —— 短信验证码登录（云授权）：同一条 gate 回跳链路，登录页落在「手机登录」tab ——
        Spacer(Modifier.height(12.dp))
        Box(
            Modifier.fillMaxWidth()
                .height(52.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(MaterialTheme.colorScheme.surface)
                .border(1.dp, loginHairline(), RoundedCornerShape(14.dp))
                .tapable(enabled = !working) { if (gateSmsLogin()) showSmsLogin = true },
            contentAlignment = Alignment.Center
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Image(
                    painterResource(R.drawable.ic_call_phone), null,
                    modifier = Modifier.size(24.dp)
                )
                Spacer(Modifier.width(10.dp))
                Text(
                    tr("短信验证码登录"),
                    fontSize = 15.5.sp, fontWeight = FontWeight.SemiBold, color = ink
                )
            }
        }

        Spacer(Modifier.height(24.dp))

        // —— 协议（同 iOS：必须自己勾）——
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
                        modifier = Modifier.tapable { legal = "terms" })
                    Text(tr(" 和 "), fontSize = 12.sp, color = secondary)
                    Text(tr("隐私政策"), fontSize = 12.sp, color = accent,
                        modifier = Modifier.tapable { legal = "privacy" })
                }
                Spacer(Modifier.height(2.dp))
                Text(tr("未注册的邮箱验证通过后将自动创建账号。"),
                    fontSize = 11.sp, color = tertiary)
            }
        }

        Spacer(Modifier.height(30.dp))
        Text(
            tr("登录遇到问题？点右上角「帮助」看常见问题和客服联系方式。"),
            fontSize = 11.5.sp, color = tertiary, lineHeight = 17.sp
        )
                }
            }
        }
    }
}

/**
 * 每个二级页的入场：0.94 缩放 + 透明 + 10dp 模糊 → 弹簧（带轻微回弹）弹到原尺寸（2026-12-19）。
 */
@Composable
private fun AuthNavPage(content: @Composable () -> Unit) {
    var entered by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { entered = true }
    val scale by animateFloatAsState(
        targetValue = if (entered) 1f else 0.94f,
        animationSpec = spring(dampingRatio = 0.6f, stiffness = 420f),
        label = "authNavScale"
    )
    val alpha by animateFloatAsState(
        targetValue = if (entered) 1f else 0f,
        animationSpec = tween(200), label = "authNavAlpha"
    )
    val blur by animateDpAsState(
        targetValue = if (entered) 0.dp else 10.dp,
        animationSpec = tween(240), label = "authNavBlur"
    )
    Box(
        Modifier.fillMaxSize()
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
                this.alpha = alpha
            }
            .blur(blur, BlurredEdgeTreatment.Unbounded)
    ) { content() }
}

/** 唯一强调色：深墨靛蓝（= iOS LK.accent）。 */
@Composable
fun loginAccent(): Color = V2.accent

/** 1px 细描边：浅暖灰 #E3DED4，对齐 iOS LK.hairline。 */
@Composable
fun loginHairline(): Color = V2.authFieldBorder

/**
 * 登录 / 注册共用的输入卡片：白底 + 1px 暖灰描边 + 16 圆角，左侧图标 18、正文 15.5。
 */
@Composable
internal fun AuthField(
    icon: Int, placeholder: String, value: String,
    onChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    secret: Boolean = false, number: Boolean = false,
    imeDone: Boolean = false
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        modifier.fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(1.dp, loginHairline(), RoundedCornerShape(16.dp))
            .padding(horizontal = 16.dp, vertical = 14.dp),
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
            cursorBrush = SolidColor(V2.accent),
            visualTransformation =
                if (secret) PasswordVisualTransformation() else VisualTransformation.None,
            keyboardOptions = KeyboardOptions(
                keyboardType = when {
                    secret -> KeyboardType.Password
                    number -> KeyboardType.Number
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


/** Context → Activity（Compose 里拿 Activity 用）。 */
private fun android.content.Context.findActivityOrNull(): android.app.Activity? {
    var c: android.content.Context? = this
    while (c != null) {
        if (c is android.app.Activity) return c
        c = (c as? android.content.ContextWrapper)?.baseContext
    }
    return null
}
