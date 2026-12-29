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
import androidx.compose.foundation.text.BasicTextField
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
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.AccountScope
import com.aevis.android.core.CloudSync
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 个人资料编辑（2026-12-19 起：头像 + 昵称；2026-12-27 补「本地优先 + 云端有更新再拉」以及更多可编辑项）。
 *
 * 用户原话：「个人资料只能换头像和名称。…你的数据都是从云端获取的，你应该本地储存一份，
 * 检测到更新再从云端拉取一份最新的。」
 *
 * 现在的读写顺序（对齐首页/人设的 HardCache 口径）：
 *   1. 进页面先读**本机缓存**（`aevis_profile_local`，按账号分键 + 本机头像 `aevis_local_avatar/mine`）立刻显示；
 *   2. 再请求 `Api.me()`：把云端字段拼成签名和上次缓存比对，**只有变了才覆盖本地缓存并刷新界面**；
 *      用户已经开始改字（touched）时不覆盖输入框，只更新缓存；
 *   3. 保存：`Api.saveProfile(昵称, 云端头像位)`，成功后同步写本地缓存 + 签名；
 *      云端接口 `/v1/me/profile` 目前只收 nickname / avatar，所以「用户状态 / 个性签名」「我的人设（简介）」
 *      只存本机（页面里如实写明），不假装上云。
 *   4. 头像只存本机（`local://` 复制到 files/personas），云端不存 —— 和原来一致。
 */
@Composable
fun ProfileEditScreen(onBack: () -> Unit) {
    BackHandler { onBack() }
    val ctx = LocalContext.current
    val app = ctx.applicationContext
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val accent = V2.accent
    val scope = rememberCoroutineScope()

    var nick by remember { mutableStateOf("") }
    var avatar by remember { mutableStateOf("") }
    var status by remember { mutableStateOf("") }
    var bio by remember { mutableStateOf("") }
    var loaded by remember { mutableStateOf(false) }
    var cloudReady by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    var noteBad by remember { mutableStateOf(false) }
    // 用户是否动过输入框（动过就不让迟到的云端结果把正在打的字冲掉）
    var touched by remember { mutableStateOf(false) }

    val avatarPrefs = remember { app.getSharedPreferences("aevis_local_avatar", 0) }
    // 个人资料本地缓存（按账号分键，见 AccountScope.pkey）
    val localPrefs = remember { app.getSharedPreferences("aevis_profile_local", 0) }
    fun lk(base: String): String = AccountScope.pkey(app, base)

    LaunchedEffect(Unit) {
        val lp = localPrefs
        // 1) 本地缓存优先：头像 + 上次同步的昵称 + 仅本机的状态 / 简介
        avatar = avatarPrefs.getString("mine", "") ?: ""
        nick = lp.getString(lk("nick"), "") ?: ""
        status = lp.getString(lk("status"), "") ?: ""
        bio = lp.getString(lk("bio"), "") ?: ""
        loaded = true

        // 2) 再拉云端：有变化才覆盖本地缓存 + 界面
        val m = withContext(Dispatchers.IO) {
            runCatching { Api.me() }.getOrNull()?.also { runCatching { Api.saveMe(it) } }
        }
        if (m != null) {
            cloudReady = true
            val sig = profileCloudSig(m.nickname, m.avatar, m.email, m.uid, m.voice)
            val oldSig = lp.getString(lk("cloud_sig"), "") ?: ""
            if (sig != oldSig) {
                // 云端有更新（或首次缓存）：覆盖本地快照
                lp.edit()
                    .putString(lk("nick"), m.nickname)
                    .putString(lk("email"), m.email)
                    .putString(lk("uid"), m.uid)
                    .putString(lk("cloud_avatar"), m.avatar)
                    .putString(lk("voice"), m.voice)
                    .putString(lk("sync_at"), System.currentTimeMillis().toString())
                    .putString(lk("cloud_sig"), sig)
                    .apply()
                if (!touched) nick = m.nickname
                if (oldSig.isNotEmpty()) {
                    note = "已同步云端最新资料"
                    noteBad = false
                }
            }
            if (nick.isBlank() && !touched) nick = m.nickname
        } else if (nick.isBlank() && status.isBlank() && bio.isBlank() && avatar.isBlank()) {
            note = "本机还没有缓存，云端暂时连不上；先检查一下网络"
            noteBad = true
        } else {
            note = "当前显示的是本机缓存（云端暂时连不上）"
            noteBad = false
        }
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
                        val dir = java.io.File(app.filesDir, "personas").apply { mkdirs() }
                        val f = java.io.File(dir, name)
                        app.contentResolver.openInputStream(uri)!!.use { inp ->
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
        val newNick = nick.trim()
        val newStatus = status.trim()
        val newBio = bio.trim()
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                // 云端不存头像：local:// 只留本机，发给服务端的 avatar 置空（同 iOS）
                val wireAvatar = if (avatar.startsWith("local://")) "" else avatar
                runCatching { Api.saveProfile(newNick, wireAvatar) }
                    .getOrElse { com.aevis.android.data.AuthResult(ok = false, msg = "网络异常，检查一下网络再试") }
            }
            working = false
            if (r.ok) {
                // 保存成功：同步写本地缓存（按账号分键），下次进来本地优先也能看到新值
                touched = false
                val lp = localPrefs
                val wireAvatar = if (avatar.startsWith("local://")) "" else avatar
                val email = lp.getString(lk("email"), "") ?: ""
                val uid = lp.getString(lk("uid"), "") ?: ""
                val voice = lp.getString(lk("voice"), "") ?: ""
                val sig = profileCloudSig(newNick, wireAvatar, email, uid, voice)
                lp.edit()
                    .putString(lk("nick"), newNick)
                    .putString(lk("cloud_avatar"), wireAvatar)
                    .putString(lk("status"), newStatus)
                    .putString(lk("bio"), newBio)
                    .putString(lk("sync_at"), System.currentTimeMillis().toString())
                    .putString(lk("cloud_sig"), sig)
                    .apply()
                nick = newNick
                status = newStatus
                bio = newBio
                // 让设置页用户卡 / 首页问候 / 账号与安全 重新读一次最新资料
                runCatching { CloudSync.bump() }
                note = "已保存：昵称与头像已同步云端；状态和简介保存在本机"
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
                if (avatar.isNotBlank()) {
                    // 有本地头像就真显示出来（点一下换一张）
                    Avatar(avatar, nick.ifBlank { "我" }, 88.dp)
                } else {
                    Text(
                        tr("选头像"), fontSize = 12.sp, color = accent,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }
        Spacer(Modifier.height(6.dp))
        Text(
            tr("点头像从相册换一张（只存本机，当前：%s）", if (avatar.isBlank()) "未设置" else "已设置"),
            fontSize = 11.sp, color = V2.hint,
            modifier = Modifier.fillMaxWidth()
        )
        Spacer(Modifier.height(16.dp))
        AuthField(R.drawable.ic_set_person, tr("昵称"), nick, { nick = it; touched = true }, imeDone = true)
        Spacer(Modifier.height(8.dp))
        Text(
            tr("昵称与头像会同步到云端账号。"),
            fontSize = 11.sp, color = V2.hint,
            modifier = Modifier.fillMaxWidth()
        )
        Spacer(Modifier.height(14.dp))
        AuthField(
            R.drawable.ic_row_status,
            tr("用户状态 / 个性签名（保存在本机）"),
            status,
            { if (it.length <= 40) { status = it; touched = true } },
            imeDone = true
        )
        Spacer(Modifier.height(14.dp))
        ProfileBioField(bio) { if (it.length <= 200) { bio = it; touched = true } }
        Spacer(Modifier.height(8.dp))
        Text(
            tr("状态与简介保存在本机，并随本机备份一起导出；云端资料接口目前只收昵称和头像。"),
            fontSize = 11.sp, color = V2.hint, lineHeight = 16.sp,
            modifier = Modifier.fillMaxWidth()
        )
        if (!loaded) {
            Spacer(Modifier.height(8.dp))
            Text(tr("正在读取当前资料…"), fontSize = 11.5.sp, color = V2.hint)
        } else {
            Spacer(Modifier.height(8.dp))
            Text(
                if (cloudReady) tr("已连接云端 · 本机已缓存一份资料")
                else tr("离线中 · 当前显示本机缓存"),
                fontSize = 11.sp, color = V2.hint
            )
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
                .background(V2.accent.copy(alpha = if (!working && loaded) 1f else 0.45f))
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

/** 云端资料快照签名：云端任一字段变了就换签名 → 覆盖本地缓存。*/
private fun profileCloudSig(
    nickname: String, avatar: String, email: String, uid: String, voice: String
): String = listOf(nickname, avatar, email, uid, voice).joinToString("\u0001")

/** 「我的人设（简介）」：多行输入（AuthField 是单行输入框，放不下简介）。*/
@Composable
private fun ProfileBioField(value: String, onChange: (String) -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(1.dp, loginHairline(), RoundedCornerShape(16.dp))
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.Top
    ) {
        Icon(
            painterResource(R.drawable.ic_diary), null,
            tint = ink.copy(alpha = 0.5f),
            modifier = Modifier.padding(top = 2.dp).size(18.dp)
        )
        Spacer(Modifier.width(10.dp))
        Box(Modifier.weight(1f)) {
            if (value.isEmpty()) {
                Text(
                    tr("我的人设 / 简介（保存在本机）"),
                    fontSize = 15.5.sp, color = ink.copy(alpha = 0.35f)
                )
            }
            BasicTextField(
                value = value,
                onValueChange = onChange,
                textStyle = MaterialTheme.typography.bodyMedium.copy(
                    fontSize = 15.5.sp, color = ink, lineHeight = 22.sp
                ),
                cursorBrush = SolidColor(V2.accent),
                modifier = Modifier.fillMaxWidth().heightIn(min = 64.dp)
            )
        }
    }
}
