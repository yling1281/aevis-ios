package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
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
 * 2027-01-01：App 内短信验证码登录（登录页「短信验证码登录」→ 本页）。
 *
 * 版式照 RegisterScreen / ResetPasswordScreen：胶囊返回 + 说明 → 白卡表单
 * （手机号 / 6 位验证码 + 获取验证码 60s 倒计时）→「登录」。
 * 接口：发码 `POST /v1/auth/sms/send`（scene=login），登录 `POST /v1/auth/sms/login`。
 */
@Composable
fun SmsLoginScreen(onBack: () -> Unit, onDone: () -> Unit) {
    BackHandler { onBack() }
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val accent = V2.accent
    var phone by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    var sending by remember { mutableStateOf(false) }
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
    val phoneOk = phone.trim().length == 11 && phone.trim().startsWith("1")
    val canSend = phoneOk && countdown == 0 && !working && !sending
    val canSubmit = phoneOk && code.trim().length >= 4 && !working && !sending

    fun sendCode() {
        if (!canSend) return
        note = null
        noteBad = false
        sending = true
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.sendSmsCode(phone.trim(), "login") }
                    .getOrElse { AuthResult(ok = false, msg = "网络异常，检查一下网络再试") }
            }
            sending = false
            if (r.ok) {
                note = tr("验证码已发送，请查收短信")
                noteBad = false
                countdown = 60
            } else {
                note = r.msg.ifEmpty { tr("验证码发送失败，请稍后再试") }
                noteBad = true
            }
        }
    }

    fun submit() {
        if (!canSubmit) return
        note = null
        noteBad = false
        working = true
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.loginBySmsCode(phone.trim(), code.trim()) }
                    .getOrElse { AuthResult(ok = false, msg = "网络异常，检查一下网络再试") }
            }
            working = false
            if (r.ok) {
                onDone()
            } else {
                note = r.msg.ifEmpty { tr("登录失败，请稍后再试") }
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
        SubPageHeader(tr("短信验证码登录"), onBack)
        Spacer(Modifier.height(4.dp))
        Text(
            tr("用手机号收验证码，没注册过的手机号验证通过后自动创建账号。"),
            fontSize = 13.sp, color = secondary, lineHeight = 20.sp
        )
        Spacer(Modifier.height(20.dp))
        Column(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(16.dp))
                .background(MaterialTheme.colorScheme.surface)
                .border(1.dp, loginHairline(), RoundedCornerShape(16.dp))
                .padding(12.dp)
        ) {
            AuthField(R.drawable.ic_login_mail, tr("手机号"), phone, { phone = it }, number = true)
            Spacer(Modifier.height(10.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                AuthField(R.drawable.ic_login_hash, tr("6 位验证码"), code, { code = it },
                    number = true, imeDone = true, modifier = Modifier.weight(1f))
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
                        if (sending) tr("发送中")
                        else if (countdown > 0) tr("重新发送 %ds", countdown)
                        else tr("获取验证码"),
                        fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                        color = if (canSend) ink else secondary, maxLines = 1
                    )
                }
            }
        }
        if (note != null) {
            Spacer(Modifier.height(12.dp))
            Text(
                note ?: "", fontSize = 12.5.sp,
                color = if (noteBad) V2.alert else secondary, lineHeight = 19.sp
            )
        }
        Spacer(Modifier.height(16.dp))
        Box(
            Modifier.fillMaxWidth()
                .height(50.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(if (canSubmit) accent else accent.copy(alpha = 0.45f))
                .tapable(enabled = canSubmit) { submit() },
            contentAlignment = Alignment.Center
        ) {
            Text(
                if (working) tr("处理中…") else tr("登录"),
                fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = Color.White
            )
        }
        Spacer(Modifier.height(20.dp))
        Text(
            tr("收不到验证码？请检查手机号是否正确、信号是否正常，稍后再试。"),
            fontSize = 11.5.sp, color = secondary.copy(alpha = 0.7f), lineHeight = 17.sp
        )
    }
}
