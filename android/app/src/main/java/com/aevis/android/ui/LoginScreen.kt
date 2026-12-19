package com.aevis.android.ui

import android.content.Intent
import android.net.Uri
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
import androidx.compose.ui.draw.clip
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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 登录门（2026-12-19 用户要求精简）：
 * - **只留 QQ 扫码登录**：微信 / 微博 / 抖音 / 邮箱验证码 / 密码登录 / 小程序配对码全部撤掉；
 * - 去掉「找回账号」；
 * - 注册做成独立二级页（`RegisterScreen`）；
 * - 右上角「帮助」进真正的 App 内帮助页（`HelpScreen`），不再是浏览器外链。
 *
 * 三条不能破的（跟 iOS 一致）：强制登录没有跳过；协议必须自己勾；没勾点登录只提示。
 */
@Composable
fun LoginScreen(onDone: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val tertiary = ink.copy(alpha = 0.38f)
    val accent = V2.accent

    var agreed by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    var noteBad by remember { mutableStateOf(false) }
    var showRegister by remember { mutableStateOf(false) }
    var showHelp by remember { mutableStateOf(false) }
    var legal by remember { mutableStateOf<String?>(null) }
    val qqAllowed = remember { SdkConsent.allowed(ctx, SdkConsent.QQ_LOGIN) }
    val scope = rememberCoroutineScope()

    fun open(url: String) {
        runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
    }

    /** 开 QQ 授权页：优先 Custom Tabs（真浏览器窗口，Cookie 跟浏览器共用），没有就 ACTION_VIEW。*/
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
        working = true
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
    }

    if (legal != null) {
        val k = legal!!
        LegalScreen(
            key = k,
            title = when (k) {
                "privacy" -> tr("隐私政策")
                "sdk" -> tr("第三方 SDK 清单")
                else -> tr("用户协议")
            },
            onBack = { legal = null }
        )
        return
    }
    if (showHelp) {
        HelpScreen(onBack = { showHelp = false })
        return
    }
    if (showRegister) {
        RegisterScreen(onBack = { showRegister = false }, onDone = onDone)
        return
    }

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
        Text(tr("使用 QQ 扫码登录；还没有账号可以先注册。"), fontSize = 12.5.sp, color = secondary, lineHeight = 19.sp)
        Spacer(Modifier.height(30.dp))

        // —— 唯一的登录方式：QQ 扫码 ——
        Box(
            Modifier.fillMaxWidth()
                .height(52.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(if (!working) accent else accent.copy(alpha = 0.45f))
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
                    if (working) tr("处理中…") else tr("QQ 扫码登录"),
                    fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = Color.White
                )
            }
        }
        if (!qqAllowed) {
            Spacer(Modifier.height(8.dp))
            Text(tr("QQ 登录已在「第三方 SDK 清单」里关闭，可到系统设置里重新打开授权。"),
                fontSize = 11.5.sp, color = tertiary, lineHeight = 17.sp)
        }

        if (note != null) {
            Spacer(Modifier.height(14.dp))
            Text(note ?: "", fontSize = 12.5.sp,
                color = if (noteBad) V2.alert else secondary, lineHeight = 19.sp)
        }

        Spacer(Modifier.height(18.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(tr("还没有账号？"), fontSize = 13.5.sp, color = secondary)
            Text(
                tr("注册"), fontSize = 13.5.sp, color = accent,
                fontWeight = FontWeight.Medium,
                modifier = Modifier.tapable(enabled = !working) {
                    note = null
                    showRegister = true
                }
            )
        }

        Spacer(Modifier.height(40.dp))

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
                Text(tr("登录即表示你已了解并同意以上条款。"),
                    fontSize = 11.sp, color = tertiary)
            }
        }

        Spacer(Modifier.height(40.dp))
        Text(
            tr("登录遇到问题？点右上角「帮助」看常见问题和客服联系方式。"),
            fontSize = 11.5.sp, color = tertiary, lineHeight = 17.sp
        )
    }
}

/** 唯一强调色：深墨靛蓝（= iOS LK.accent）。 */
@Composable
fun loginAccent(): Color = V2.accent

/** 1px 细描边：浅暖灰 #E3DED4，对齐 iOS LK.hairline。 */
@Composable
fun loginHairline(): Color = V2.authFieldBorder

/**
 * 登录 / 注册共用的输入卡片：白底 + 1px 暖灰描边 + 16 圆角，左侧图标 18、正文 15.5。
 * 2026-12-19 从私有改 internal，注册页直接复用。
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
                    // 2026-12-13：邮箱框走通用文本键盘（部分国产 ROM 的邮箱键盘打不出 @）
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
