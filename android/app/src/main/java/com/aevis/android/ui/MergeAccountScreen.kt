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
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 合并账号（2026-12-19）：QQ 换了互联应用后 openid 变了，老绑定匹配不上 → 会新建账号。
 * 这里让用户输入老账号的手机号/邮箱 + 密码，把当前账号的 QQ 绑定并到老账号，
 * 以后 QQ 登录就进老账号（/v1/auth/account/merge）。
 */
@Composable
fun MergeAccountScreen(onBack: () -> Unit, onDone: () -> Unit) {
    BackHandler { onBack() }
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val accent = V2.accent
    var ident by remember { mutableStateOf("") }
    var pwd by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    var noteBad by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val canSubmit = ident.trim().isNotEmpty() && pwd.isNotEmpty() && !working

    fun submit() {
        if (!canSubmit) return
        note = null
        noteBad = false
        working = true
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.mergeAccount(ident, pwd) }
                    .getOrElse { AuthResult(ok = false, msg = "网络异常，检查一下网络再试") }
            }
            working = false
            if (r.ok) onDone() else {
                note = r.msg.ifEmpty { "合并失败，请稍后再试" }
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
        SubPageHeader(tr("合并账号"), onBack)
        Spacer(Modifier.height(4.dp))
        Text(
            tr("当前这个账号可能是用新 QQ 登录时新建的。输入你原来的账号（手机号或邮箱）+ 密码，把 QQ 绑定并到老账号；以后 QQ 登录就直接进老账号。"),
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
            AuthField(R.drawable.ic_login_mail, tr("老账号：手机号或邮箱"), ident, { ident = it })
            Spacer(Modifier.height(10.dp))
            AuthField(R.drawable.ic_login_lock, tr("老账号密码"), pwd, { pwd = it }, secret = true, imeDone = true)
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
                if (working) tr("处理中…") else tr("合并并登录老账号"),
                fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = Color.White
            )
        }
        Spacer(Modifier.height(14.dp))
        Text(
            tr("合并后，当前这个多余的账号会被停用；它的聊天记录不会带过去。"),
            fontSize = 11.5.sp, color = V2.hint, lineHeight = 17.sp
        )
    }
}
