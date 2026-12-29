package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.AvatarStore
import com.aevis.android.core.CloudSync
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import com.aevis.android.data.Http
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * 账号与安全（路由 `security`）= **个人信息 + 账号安全总览**。
 *
 * 用户原话：「那个绑定早关了，意义是什么？只要 QQ 绑定了个人账号，另一个绑定也取消，
 * 还有绑定手机号和邮箱那些个人资料。…你赶紧搞一下个人信息，
 * 那应该是『账号与安全』吧。」
 *
 * 因此这一页**彻底不出现已关闭的第三方绑定入口**，只做三块：
 *   · 顶部用户卡：头像 / 昵称 / UID / 账号状态，整卡点进 `profile`（头像、昵称编辑）；
 *   · 个人信息：手机号（绑定 / 更换，内嵌 [BindPhoneScreen]）、邮箱（绑定 / 更换，
 *     内嵌 [EmailBindScreen]）、昵称（进 `profile`）；
 *   · 登录与绑定：QQ 绑定→`qqbind`、合并账号→`merge`、个人账号→`account`。
 *
 * 数据口径与「个人资料」一致：**先读 `Api.cachedMe()` 本地缓存立即显示**，再后台拉
 * `Api.me()` 与 `Api.identities()`，检测到更新才写回 `Api.saveMe()` 并刷新界面。
 * 拉取失败时保留本机缓存，不把状态清空、不编造绑定结果。
 * 本页所有入口都是工程里真实存在的页面 / 路由。
 */
@Composable
fun AccountSecurityScreen(onBack: () -> Unit, onOpen: (String) -> Unit) {
    var bindPhone by remember { mutableStateOf(false) }
    var bindEmail by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }

    BackHandler {
        if (bindPhone) bindPhone = false
        else if (bindEmail) bindEmail = false
        else onBack()
    }

    if (bindPhone) {
        BindPhoneScreen(onBack = {
            bindPhone = false
            CloudSync.bump()
            reload += 1
        })
        return
    }

    // 先本地缓存，后云端：拉到新值才覆盖
    var me by remember { mutableStateOf<Api.MeInfo?>(Api.cachedMe()) }
    var ids by remember { mutableStateOf<List<Api.Identity>>(emptyList()) }
    var serverEmail by remember { mutableStateOf("") }
    var cloudOk by remember { mutableStateOf(false) }

    val mail = realEmail(serverEmail).ifBlank { maskLocalEmail(me?.email.orEmpty()) }
    val uid = me?.uid?.takeIf { it.isNotBlank() } ?: Api.uid()
    val displayName = me?.nickname?.takeIf { it.isNotBlank() }
        ?: mail.substringBefore("@").ifBlank { tr("未登录") }
    val qq = ids.firstOrNull {
        it.key.equals("qq", true) || it.provider.equals("qq", true) || it.name.contains("QQ", true)
    }

    if (bindEmail) {
        EmailBindScreen(curMail = mail, onBack = {
            bindEmail = false
            CloudSync.bump()
            reload += 1
        })
        return
    }

    val syncEpoch = CloudSync.epoch.intValue
    val idTick = Api.identitiesTick.intValue
    LaunchedEffect(syncEpoch, idTick, reload) {
        val m = withContext(Dispatchers.IO) { runCatching { Api.me() }.getOrNull() }
        if (m != null) {
            // 云端有更新才写回本机快照（昵称 / 头像 / 会员）
            val old = Api.cachedMe()
            if (old == null || old.nickname != m.nickname || old.avatar != m.avatar ||
                old.membership != m.membership
            ) {
                runCatching { Api.saveMe(m) }
            }
            me = m
            cloudOk = true
        }
        val r = withContext(Dispatchers.IO) { runCatching { Api.identities() }.getOrNull() }
        if (r != null && r.err.isBlank()) {
            ids = r.platforms
            if (r.email.isNotBlank()) serverEmail = r.email
        }
    }

    val ink = MaterialTheme.colorScheme.onSurface
    val sec = MaterialTheme.colorScheme.onSurfaceVariant

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
            .motionAppear(fromBlur = 8.dp, fromScale = 0.985f, fromOffsetYDp = 10f)
    ) {
        SubPageHeader(title = tr("账号与安全"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(8.dp))

            // ---------- 顶部用户卡：点进个人资料（头像 + 昵称） ----------
            val shape = squircle(V2.cardRadius)
            val skin = appSkin()
            Column(
                Modifier.padding(horizontal = V2.gutter)
                    .staggerEnter(index = 0)
                    .clip(shape)
                    .background(skin?.cardFill ?: MaterialTheme.colorScheme.surface)
                    .border(1.dp, skin?.cardStroke ?: V2.cardStroke, shape)
                    .tapable { onOpen("profile") }
                    .padding(horizontal = 14.dp, vertical = 15.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        Modifier.size(52.dp).clip(CircleShape)
                            .border(1.2.dp, Color.White.copy(alpha = 0.85f), CircleShape)
                    ) {
                        Avatar(
                            AvatarStore.displayOf("me", me?.avatar),
                            displayName,
                            52.dp,
                            seed = uid
                        )
                    }
                    Spacer(Modifier.width(14.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            displayName, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                            color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis
                        )
                        Spacer(Modifier.height(4.dp))
                        Text(
                            if (uid.isNotBlank()) "UID $uid" else tr("未登录"),
                            fontSize = V2.tiny, color = sec, maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    Icon(
                        painterResource(R.drawable.ic_chevron), null,
                        tint = V2.chevron, modifier = Modifier.size(13.dp)
                    )
                }
                Spacer(Modifier.height(12.dp))
                SecurityDivider(start = 0.dp)
                Spacer(Modifier.height(10.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        tr("账号状态"), fontSize = V2.micro,
                        color = ink.copy(alpha = 0.45f)
                    )
                    Spacer(Modifier.weight(1f))
                    Box(
                        Modifier.clip(CircleShape)
                            .background(V2.brandSoft)
                            .padding(horizontal = 9.dp, vertical = 3.dp)
                    ) {
                        Text(
                            when {
                                cloudOk -> tr("正常 · 已登录")
                                Api.signedIn() -> tr("已登录 · 本机缓存")
                                else -> tr("未登录")
                            },
                            fontSize = V2.micro, color = V2.accent
                        )
                    }
                }
            }

            Spacer(Modifier.height(14.dp))

            // ---------- 个人信息 ----------
            SecurityLabel(tr("个人信息"))
            V2Card(Modifier.staggerEnter(index = 1), pad = 0.dp) {
                SecurityRow(
                    icon = R.drawable.ic_set_person,
                    title = tr("昵称"),
                    value = displayName
                ) { onOpen("profile") }
                SecurityDivider()
                SecurityRow(
                    icon = R.drawable.ic_call_phone,
                    title = tr("手机号"),
                    value = tr("去绑定 / 更换")
                ) { bindPhone = true }
                SecurityDivider()
                SecurityRow(
                    icon = R.drawable.ic_login_mail,
                    title = tr("邮箱"),
                    value = mail.ifBlank { tr("去绑定 / 更换") }
                ) { bindEmail = true }
            }

            Spacer(Modifier.height(14.dp))

            // ---------- 登录与绑定 ----------
            SecurityLabel(tr("登录与绑定"))
            V2Card(Modifier.staggerEnter(index = 2), pad = 0.dp) {
                SecurityRow(
                    icon = R.drawable.ic_brand_qq,
                    title = tr("QQ 绑定"),
                    value = when {
                        qq == null -> null
                        qq.bound -> tr("已绑定")
                        else -> tr("未绑定")
                    }
                ) { onOpen("qqbind") }
                SecurityDivider()
                SecurityRow(
                    icon = R.drawable.ic_login_swap,
                    title = tr("合并账号"),
                    value = null
                ) { onOpen("merge") }
                SecurityDivider()
                SecurityRow(
                    icon = R.drawable.ic_brand_aevis,
                    title = tr("个人账号"),
                    value = tr("账号管理")
                ) { onOpen("account") }
            }

            Spacer(Modifier.height(10.dp))
            Text(
                tr("手机号和邮箱用于登录与找回密码；头像、昵称在「个人资料」中修改。"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.38f),
                lineHeight = 17.sp,
                modifier = Modifier.padding(horizontal = V2.gutter + 4.dp)
            )
            Spacer(Modifier.height(28.dp))
        }
    }
}

/** 去掉占位邮箱（`qq_xxx@aevis.qq` / `wx_xxx@aevis.wx` 收不到信，不算真邮箱）。*/
private fun realEmail(s: String): String {
    val v = s.trim()
    if (v.isEmpty() || !v.contains("@") || v.contains("@aevis.")) return ""
    return v
}

/** 本机登录账号打码展示，和云端 `/v1/me` 的脱敏口径一致。*/
private fun maskLocalEmail(s: String): String {
    val v = realEmail(s)
    val at = v.indexOf('@')
    if (at <= 0) return ""
    return v.substring(0, 1) + "***" + v.substring(at)
}

@Composable
private fun SecurityLabel(text: String) {
    Text(
        text, fontSize = 11.5.sp, fontWeight = FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.75f),
        modifier = Modifier.padding(start = V2.gutter + 4.dp, end = V2.gutter, top = 2.dp, bottom = 6.dp)
    )
}

@Composable
private fun SecurityDivider(start: androidx.compose.ui.unit.Dp = 36.dp) {
    Box(
        Modifier.fillMaxWidth().padding(start = start).height(0.7.dp)
            .background(MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.14f))
    )
}

/** iOS 设置页同款行：24dp 图标 + 15sp 标题 + 13sp 右值 + 淡灰箭头，行高 52。*/
@Composable
private fun SecurityRow(
    icon: Int,
    title: String,
    value: String? = null,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val sec = MaterialTheme.colorScheme.onSurfaceVariant
    Row(
        Modifier.fillMaxWidth().height(52.dp)
            .tapable(onClick = onClick)
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.width(24.dp), contentAlignment = Alignment.CenterStart) {
            Icon(
                painterResource(icon), null,
                tint = V2.accent, modifier = Modifier.size(17.dp)
            )
        }
        Spacer(Modifier.width(12.dp))
        Text(
            tr(title), fontSize = 15.sp, color = ink, maxLines = 1,
            overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f)
        )
        if (!value.isNullOrBlank()) {
            Spacer(Modifier.width(8.dp))
            Text(
                tr(value), fontSize = 13.sp, color = sec, maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
        Spacer(Modifier.width(2.dp))
        Icon(
            painterResource(R.drawable.ic_chevron), null,
            tint = V2.chevron, modifier = Modifier.size(13.dp)
        )
    }
}

/**
 * 绑定 / 换绑邮箱（对齐 iOS `BindEmailView` 与后端 `/v1/auth/email/bind` 契约）。
 *
 * · 新邮箱验证码：`Api.sendLoginCode(newEmail)` → `POST /v1/auth/email/code`；
 * · 原邮箱验证码（已有真邮箱时）：`Api.sendEmailCodeSelf()` → `{"self": true}`；
 * · 提交：`POST /v1/auth/email/bind`（Bearer），带 `email` + `code` + 可选 `old_code`。
 * 成功后写回本地登录账号并触发 CloudSync，让本机缓存和云端一致。
 */
@Composable
private fun EmailBindScreen(curMail: String, onBack: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val sec = MaterialTheme.colorScheme.onSurfaceVariant
    val scope = rememberCoroutineScope()
    val needsOld = curMail.isNotBlank()

    var email by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var oldCode by remember { mutableStateOf("") }
    var note by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var cool by remember { mutableStateOf(0) }
    var oldCool by remember { mutableStateOf(0) }
    var newSent by remember { mutableStateOf(false) }
    var oldSent by remember { mutableStateOf(false) }

    fun tick(target: String) {
        scope.launch {
            var left = 60
            while (left > 0) {
                delay(1000)
                left -= 1
                if (target == "new") cool = left else oldCool = left
            }
        }
    }

    fun sendNew() {
        val e = email.trim().lowercase()
        if (!Regex("^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$").matches(e)) {
            note = tr("请输入正确的邮箱地址"); return
        }
        if (busy || cool > 0) return
        busy = true; note = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.sendLoginCode(e) }.getOrNull()
            }
            busy = false
            if (r != null && r.ok) {
                newSent = true; tick("new"); note = tr("验证码已发送到新邮箱")
            } else {
                note = r?.msg?.takeIf { it.isNotBlank() } ?: tr("发送失败，请稍后再试")
            }
        }
    }

    fun sendOld() {
        if (busy || oldCool > 0) return
        busy = true; note = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.sendEmailCodeSelf() }.getOrNull()
            }
            busy = false
            if (r != null && r.ok) {
                oldSent = true; tick("old"); note = tr("验证码已发送到原邮箱")
            } else {
                note = r?.msg?.takeIf { it.isNotBlank() } ?: tr("发送失败，请稍后再试")
            }
        }
    }

    fun submit() {
        val e = email.trim().lowercase()
        val c = code.trim()
        val oc = oldCode.trim()
        if (!Regex("^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$").matches(e)) {
            note = tr("请输入正确的邮箱地址"); return
        }
        if (c.length != 6) { note = tr("请输入 6 位新邮箱验证码"); return }
        if (needsOld && oc.length != 6) { note = tr("请输入 6 位原邮箱验证码"); return }
        if (busy) return
        busy = true; note = ""
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                val tok = Api.token().orEmpty()
                if (tok.isEmpty()) return@withContext false to tr("请先登录")
                val body = JSONObject().put("email", e).put("code", c)
                if (needsOld) body.put("old_code", oc)
                val r = Http.exec(
                    "POST", Api.baseUrl() + "/v1/auth/email/bind",
                    body.toString(), mapOf("Authorization" to "Bearer $tok")
                )
                val j = runCatching { JSONObject(r.body) }.getOrNull()
                val d = j?.optJSONObject("data")
                val good = r.code in 200..299 && d?.optBoolean("ok") == true
                if (good) {
                    Api.save(tok, e, Api.uid())
                    true to ""
                } else {
                    false to (d?.optString("msg").orEmpty()
                        .ifBlank { j?.optString("msg").orEmpty() }
                        .ifBlank { tr("绑定失败，请稍后再试") })
                }
            }
            busy = false
            if (ok.first) onBack() else note = ok.second
        }
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
            .navigationBarsPadding()
            .motionAppear(fromBlur = 8.dp, fromScale = 0.985f, fromOffsetYDp = 10f)
    ) {
        SubPageHeader(title = tr("绑定邮箱"), onBack = onBack)
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(horizontal = V2.gutter)
        ) {
            Spacer(Modifier.height(12.dp))
            Text(
                tr("邮箱是账号的登录凭证，只支持绑定或换绑，不能解绑。"),
                fontSize = V2.sub, color = sec, lineHeight = 19.sp
            )
            if (needsOld) {
                Spacer(Modifier.height(10.dp))
                V2Card {
                    Text(
                        tr("当前邮箱：%s，换绑需同时验证原邮箱与新邮箱。", curMail),
                        fontSize = V2.tiny, color = ink.copy(alpha = 0.65f), lineHeight = 17.sp
                    )
                }
            }

            Spacer(Modifier.height(16.dp))
            SecurityLabel(tr("新邮箱"))
            BindField(email, tr("请输入要绑定的邮箱")) { email = it.trim() }
            Spacer(Modifier.height(10.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    BindField(code, tr("6 位验证码"), number = true) { code = it }
                }
                Spacer(Modifier.width(8.dp))
                Box(
                    Modifier.clip(squircle(12.dp))
                        .background(if (busy || cool > 0) V2.accent.copy(alpha = 0.45f) else V2.accent)
                        .tapable { sendNew() }
                        .padding(horizontal = 14.dp, vertical = 13.dp)
                ) {
                    Text(
                        when {
                            cool > 0 -> "${cool}s"
                            newSent -> tr("重新发送")
                            else -> tr("发送验证码")
                        },
                        fontSize = V2.tiny, color = Color.White, fontWeight = FontWeight.Medium
                    )
                }
            }

            if (needsOld) {
                Spacer(Modifier.height(16.dp))
                SecurityLabel(tr("原邮箱验证码"))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) {
                        BindField(oldCode, tr("6 位原邮箱验证码"), number = true) { oldCode = it }
                    }
                    Spacer(Modifier.width(8.dp))
                    Box(
                        Modifier.clip(squircle(12.dp))
                            .background(if (busy || oldCool > 0) V2.accent.copy(alpha = 0.45f) else V2.accent)
                            .tapable { sendOld() }
                            .padding(horizontal = 14.dp, vertical = 13.dp)
                    ) {
                        Text(
                            when {
                                oldCool > 0 -> "${oldCool}s"
                                oldSent -> tr("重新发送")
                                else -> tr("获取验证码")
                            },
                            fontSize = V2.tiny, color = Color.White, fontWeight = FontWeight.Medium
                        )
                    }
                }
            }

            if (note.isNotBlank()) {
                Spacer(Modifier.height(12.dp))
                Text(note, fontSize = V2.tiny, color = V2.accent)
            }

            Spacer(Modifier.height(20.dp))
            Box(
                Modifier.fillMaxWidth().clip(squircle(14.dp))
                    .background(V2.accent)
                    .tapable { submit() }
                    .padding(vertical = 14.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    if (busy) tr("请稍候…") else tr("确认绑定"),
                    fontSize = V2.body, color = Color.White, fontWeight = FontWeight.SemiBold
                )
            }
            Spacer(Modifier.height(28.dp))
        }
    }
}

@Composable
private fun BindField(
    value: String,
    hint: String,
    number: Boolean = false,
    onChange: (String) -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.fillMaxWidth()
            .clip(squircle(12.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .padding(horizontal = 14.dp, vertical = 13.dp)
    ) {
        if (value.isEmpty()) {
            Text(hint, fontSize = 14.sp, color = ink.copy(alpha = 0.38f))
        }
        BasicTextField(
            value,
            { raw -> onChange(if (number) raw.filter { it.isDigit() }.take(6) else raw) },
            textStyle = TextStyle(fontSize = 14.sp, color = ink),
            singleLine = true,
            modifier = Modifier.fillMaxWidth()
        )
    }
}
