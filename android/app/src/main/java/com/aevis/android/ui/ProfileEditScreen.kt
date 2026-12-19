package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 个人资料编辑（2026-12-19）：头像 + 昵称，保存走 POST /v1/me/profile。
 * 之前设置页「个人信息 / 个人资料」都只跳到只读的账号信息页，改不了东西 —— 用户反馈后补上。
 */
@Composable
fun ProfileEditScreen(onBack: () -> Unit) {
    BackHandler { onBack() }
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val accent = V2.accent
    val scope = rememberCoroutineScope()
    var nick by remember { mutableStateOf("") }
    var avatar by remember { mutableStateOf("") }
    var loaded by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    var noteBad by remember { mutableStateOf(false) }
    val avatarPrefs = remember { ctx.getSharedPreferences("aevis_local_avatar", 0) }

    LaunchedEffect(Unit) {
        val m = withContext(Dispatchers.IO) { runCatching { Api.me() }.getOrNull() }
        if (m != null) nick = m.nickname
        // 2026-12-19：头像只存本机（local://<name>），云端不存
        avatar = avatarPrefs.getString("mine", "") ?: ""
        loaded = true
    }

    val pickAvatar = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            scope.launch {
                working = true
                note = null
                // 2026-12-19：头像不再上传云端 —— 复制到本机 files/personas/user-<ts>.jpg，记 local://
                val path = withContext(Dispatchers.IO) {
                    runCatching {
                        val name = "user-" + System.currentTimeMillis() + ".jpg"
                        val dir = java.io.File(ctx.filesDir, "personas").apply { mkdirs() }
                        val f = java.io.File(dir, name)
                        ctx.contentResolver.openInputStream(uri)!!.use { inp ->
                            java.io.FileOutputStream(f).use { out -> inp.copyTo(out) }
                        }
                        "local://" + name
                    }.getOrNull()
                }
                working = false
                if (path.isNullOrBlank()) {
                    note = "头像上传失败，请重试"
                    noteBad = true
                } else {
                    avatar = path
                    avatarPrefs.edit().putString("mine", path).apply()
                    note = "头像已选好，点下面的「保存」生效"
                    noteBad = false
                }
            }
        }
    }

    fun save() {
        if (working) return
        note = null
        noteBad = false
        working = true
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                // 云端不存头像：local:// 只留本机，发给服务端的 avatar 置空（同 iOS）
                val wireAvatar = if (avatar.startsWith("local://")) "" else avatar
                runCatching { Api.saveProfile(nick.trim(), wireAvatar) }
                    .getOrElse { com.aevis.android.data.AuthResult(ok = false, msg = "网络异常，检查一下网络再试") }
            }
            working = false
            if (r.ok) {
                note = "已保存"
                noteBad = false
            } else {
                note = r.msg.ifEmpty { "保存失败，请稍后再试" }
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
        SubPageHeader(tr("个人资料"), onBack)
        Spacer(Modifier.height(6.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
            Box(
                Modifier.size(88.dp).clip(CircleShape)
                    .background(V2.brandSoft)
                    .border(1.dp, loginHairline(), CircleShape)
                    .tapable(enabled = !working) { pickAvatar.launch("image/*") },
                contentAlignment = Alignment.Center
            ) {
                Text(
                    if (avatar.isBlank()) tr("选头像") else tr("换头像"),
                    fontSize = 12.sp, color = accent, fontWeight = FontWeight.SemiBold
                )
            }
        }
        Spacer(Modifier.height(6.dp))
        Text(
            tr("点头像从相册选一张（当前头像：%s）", if (avatar.isBlank()) "未设置" else "已设置"),
            fontSize = 11.sp, color = V2.hint,
            modifier = Modifier.fillMaxWidth()
        )
        Spacer(Modifier.height(16.dp))
        AuthField(R.drawable.ic_set_person, tr("昵称"), nick, { nick = it }, imeDone = true)
        if (!loaded) {
            Spacer(Modifier.height(8.dp))
            Text(tr("正在读取当前资料…"), fontSize = 11.5.sp, color = V2.hint)
        }
        if (note != null) {
            Spacer(Modifier.height(12.dp))
            Text(
                note ?: "", fontSize = 12.5.sp,
                color = if (noteBad) V2.alert else secondary, lineHeight = 19.sp
            )
        }
        Spacer(Modifier.height(18.dp))
        Box(
            Modifier.fillMaxWidth().height(50.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(if (!working && loaded) accent else accent.copy(alpha = 0.45f))
                .tapable(enabled = !working && loaded) { save() },
            contentAlignment = Alignment.Center
        ) {
            Text(
                if (working) tr("处理中…") else tr("保存"),
                fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = Color.White
            )
        }
    }
}
