package com.aevis.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 绑定/更换手机号（2026-12-26）：+86 + 短信验证码 + 60s 倒计时。手机号只能换绑不能解绑。 */
@Composable
fun BindPhoneScreen(onBack: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    var phone by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var sent by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf("") }
    var cool by remember { mutableStateOf(0) }
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current

    fun startCountdown() {
        cool = 60
        scope.launch {
            while (cool > 0) {
                kotlinx.coroutines.delay(1000)
                cool -= 1
            }
        }
    }

    fun send() {
        val p = phone.trim()
        if (!Regex("^1[3-9]\\d{9}$").matches(p)) { note = tr("请输入 11 位中国大陆手机号"); return }
        if (busy || cool > 0) return
        busy = true; note = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) { runCatching { Api.sendSmsCode(p, "bind") }.getOrNull() }
            busy = false
            if (r != null && r.ok) {
                sent = true; startCountdown(); note = tr("验证码已发送")
            } else {
                note = r?.msg?.takeIf { it.isNotBlank() } ?: tr("发送失败，请稍后再试")
            }
        }
    }

    fun submit() {
        val p = phone.trim()
        val c = code.trim()
        if (!Regex("^1[3-9]\\d{9}$").matches(p)) { note = tr("请输入 11 位中国大陆手机号"); return }
        if (c.length != 6) { note = tr("请输入 6 位验证码"); return }
        if (busy) return
        busy = true; note = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) { runCatching { Api.bindPhone(p, c) }.getOrNull() }
            busy = false
            if (r != null && r.first) {
                com.aevis.android.core.CloudSync.bump()
                onBack()
            } else {
                note = r?.second?.takeIf { it.isNotBlank() } ?: tr("绑定失败")
            }
        }
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        SubPageHeader(title = tr("绑定手机号"), onBack = onBack)
        Column(Modifier.padding(horizontal = 22.dp)) {
            Spacer(Modifier.height(10.dp))
            Text(
                tr("仅支持中国大陆手机号（+86）；手机号只能更换，不能解绑"),
                fontSize = 12.5.sp, color = ink.copy(alpha = 0.55f)
            )
            Spacer(Modifier.height(16.dp))
            Box(
                Modifier.fillMaxWidth()
                    .background(V2.accent.copy(alpha = 0.06f), CircleShape)
                    .padding(horizontal = 16.dp, vertical = 14.dp)
            ) {
                if (phone.isEmpty()) Text("+86  11 位手机号", fontSize = 14.sp, color = ink.copy(alpha = 0.35f))
                BasicTextField(
                    phone, { phone = it.filter { ch -> ch.isDigit() }.take(11) },
                    textStyle = TextStyle(fontSize = 14.sp, color = ink),
                    singleLine = true, modifier = Modifier.fillMaxWidth()
                )
            }
            Spacer(Modifier.height(12.dp))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box(
                    Modifier.weight(1f)
                        .background(V2.accent.copy(alpha = 0.06f), CircleShape)
                        .padding(horizontal = 16.dp, vertical = 14.dp)
                ) {
                    if (code.isEmpty()) Text("6 位验证码", fontSize = 14.sp, color = ink.copy(alpha = 0.35f))
                    BasicTextField(
                        code, { code = it.filter { ch -> ch.isDigit() }.take(6) },
                        textStyle = TextStyle(fontSize = 14.sp, color = ink),
                        singleLine = true, modifier = Modifier.fillMaxWidth()
                    )
                }
                Box(
                    Modifier.background(
                        if (cool > 0 || busy) V2.accent.copy(alpha = 0.35f) else V2.accent, CircleShape
                    ).tapable { send() }.padding(horizontal = 16.dp, vertical = 14.dp)
                ) {
                    Text(
                        when { cool > 0 -> "${cool}s"; sent -> tr("重新发送"); else -> tr("发送验证码") },
                        fontSize = 13.sp, color = Color.White, fontWeight = FontWeight.SemiBold
                    )
                }
            }
            if (note.isNotBlank()) {
                Spacer(Modifier.height(10.dp))
                Text(note, fontSize = 12.5.sp, color = V2.accent.copy(alpha = 0.8f))
            }
            Spacer(Modifier.height(20.dp))
            Box(
                Modifier.fillMaxWidth().background(V2.accent, CircleShape).tapable { submit() }
                    .padding(vertical = 14.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    if (busy) tr("请稍候…") else tr("确认绑定"),
                    fontSize = 15.sp, color = Color.White, fontWeight = FontWeight.SemiBold
                )
            }
        }
    }
}
