package com.aevis.android.ui

import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import com.aevis.android.data.AuthResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 注册页（2026-12-19 新增，用户要求「做一下注册界面」）。
 *
 * 照 iOS `RegisterView.swift`：创建账号胶囊 + 说明 → 白卡表单（邮箱 / 密码 / 6 位验证码 + 发送验证码
 * 60s 倒计时 / 推广码选填）→「注册并登录」→ 协议勾选。
 * 后端接口沿用 `/v1/auth/email/code` + `/v1/auth/register`（和邮箱密码登录同源）。
 */
@Composable
fun RegisterScreen(onBack: () -> Unit, onDone: () -> Unit) {
    val ctx = LocalContext.current
    BackHandler { onBack() }
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val tertiary = ink.copy(alpha = 0.38f)
    val accent = V2.accent

    var email by remember { mutableStateOf("") }
    var pwd by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var promo by remember { mutableStateOf("") }
    var agreed by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    var noteBad by remember { mutableStateOf(false) }
    var countdown by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(countdown) {
        if (countdown > 0) {
            delay(1000L)
            countdown -= 1
        }
    }

    val canSend = (email.trim().length == 11 && email.trim().startsWith("1")) && countdown == 0 && !working
    val canSubmit = email.trim().length == 11 && email.trim().startsWith("1") && pwd.length >= 8 &&
        code.trim().length >= 4 && agreed && !working

    fun sendCode() {
        if (!canSend) return
        note = null
        noteBad = false
        working = true
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.sendSmsCode(email.trim(), "register") }
                    .getOrElse { AuthResult(ok = false, msg = "网络异常，检查一下网络再试") }
            }
            working = false
            if (r.ok) {
                note = "验证码已发送，请查收短信"
                noteBad = false
                countdown = 60
            } else {
                note = r.msg.ifEmpty { "验证码发送失败，请稍后再试" }
                noteBad = true
            }
        }
    }

    fun submit() {
        if (working) return
        if (!agreed) {
            note = "请先阅读并同意用户协议和隐私政策。"
            noteBad = true
            return
        }
        if (!canSubmit) return
        note = null
        noteBad = false
        working = true
        scope.launch {
            val r: AuthResult = withContext(Dispatchers.IO) {
                runCatching { Api.registerPhone(email.trim(), pwd, code.trim(), promo) }
                    .getOrElse { AuthResult(ok = false, msg = "网络异常，检查一下网络再试") }
            }
            working = false
            if (r.ok) {
                if (promo.isNotBlank()) {
                    // 推广码结果照旧逻辑给准确提示（成功与否都不拦注册）
                    val applied = r.promoApplied
                    val msg = if (applied != null) {
                        if (applied) r.promoMessage.ifEmpty { "推广码已生效" }
                        else "注册成功，但推广码未生效：" + r.promoMessage.ifEmpty { "推广码无效" }
                    } else {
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
            } else {
                note = r.msg.ifEmpty { "注册失败，请稍后再试" }
                noteBad = true
            }
        }
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 22.dp)
            .padding(top = 6.dp, bottom = 30.dp)
    ) {
        SubPageHeader(tr("创建账号"), onBack)
        Spacer(Modifier.height(4.dp))
        Text(
            tr("设置密码后，用手机号验证码完成注册。"),
            fontSize = 13.sp, color = secondary, lineHeight = 20.sp
        )
        Spacer(Modifier.height(20.dp))

        // —— 表单卡 ——
        Column(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(16.dp))
                .background(MaterialTheme.colorScheme.surface)
                .border(1.dp, loginHairline(), RoundedCornerShape(16.dp))
                .padding(12.dp)
        ) {
            AuthField(R.drawable.ic_login_mail, tr("手机号"), email, { email = it }, number = true)
            Spacer(Modifier.height(10.dp))
            AuthField(R.drawable.ic_login_lock, tr("密码（至少 8 位，含字母和数字）"), pwd,
                { pwd = it }, secret = true)
            Spacer(Modifier.height(10.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                AuthField(R.drawable.ic_login_hash, tr("6 位验证码"), code,
                    { code = it }, number = true, modifier = Modifier.weight(1f))
                Spacer(Modifier.width(8.dp))
                Box(
                    Modifier.height(48.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(if (canSend) V2.brandSoft else Color.Transparent)
                        .border(1.dp, loginHairline(), RoundedCornerShape(12.dp))
                        .tapable(enabled = canSend) { sendCode() }
                        .padding(horizontal = 10.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        if (working) tr("发送中")
                        else if (countdown > 0) tr("重新发送 %ds", countdown)
                        else tr("发送验证码"),
                        fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                        color = if (canSend) ink else secondary, maxLines = 1
                    )
                }
            }
            Spacer(Modifier.height(10.dp))
            AuthField(R.drawable.ic_login_hash, tr("推广码（选填）"), promo, { promo = it },
                imeDone = true)
        }

        if (note != null) {
            Spacer(Modifier.height(12.dp))
            Text(
                note ?: "", fontSize = 12.5.sp,
                color = if (noteBad) V2.alert else secondary, lineHeight = 19.sp
            )
        }

        Spacer(Modifier.height(16.dp))

        // —— 提交 ——
        Box(
            Modifier.fillMaxWidth()
                .height(50.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(if (canSubmit) accent else accent.copy(alpha = 0.45f))
                .tapable(enabled = canSubmit) { submit() },
            contentAlignment = Alignment.Center
        ) {
            Text(
                if (working) tr("处理中…") else tr("注册并登录"),
                fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                color = if (canSubmit) Color.White else Color.White.copy(alpha = 0.7f)
            )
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
                        modifier = Modifier.tapable {
                            runCatching {
                                ctx.startActivity(android.content.Intent(
                                    android.content.Intent.ACTION_VIEW,
                                    android.net.Uri.parse("https://aevis.cn/terms")
                                ))
                            }
                        })
                    Text(tr(" 和 "), fontSize = 12.sp, color = secondary)
                    Text(tr("隐私政策"), fontSize = 12.sp, color = accent,
                        modifier = Modifier.tapable {
                            runCatching {
                                ctx.startActivity(android.content.Intent(
                                    android.content.Intent.ACTION_VIEW,
                                    android.net.Uri.parse("https://aevis.cn/privacy")
                                ))
                            }
                        })
                }
                Spacer(Modifier.height(2.dp))
                Text(tr("注册即代表你同意以上条款，且未满 14 周岁请勿注册。"),
                    fontSize = 11.sp, color = tertiary)
            }
        }

        Spacer(Modifier.height(20.dp))
        Text(
            tr("已有账号？返回登录页登录。"),
            fontSize = 11.5.sp, color = tertiary, lineHeight = 17.sp
        )
    }
}
