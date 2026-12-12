package com.aevis.android.ui

import com.aevis.android.R
import androidx.compose.ui.res.painterResource
import androidx.compose.material3.Icon
import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 个人账号页（2026-11-16，92，路由 `account`）。
 *
 * 从「我」页那块头像+昵称点进来。核心是**平台 ID**（public_id）：
 * 别人凭这 9 位数字就能找到你，所以用等宽大字 + 一键复制。
 */
@Composable
fun AccountCardScreen(
    onBack: () -> Unit,
    onOpenCloud: () -> Unit,
    onOpenLang: () -> Unit,
    onSignOut: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var card by remember { mutableStateOf<Api.AccountCard?>(null) }
    var askSearch by remember { mutableStateOf(false) }
    var searchText by remember { mutableStateOf("") }
    var confirmOut by remember { mutableStateOf(false) }

    // ---------------- 第三方账号（2026-12-10，1.1.122）----------------
    /** 六个平台的绑定状态。**后端给什么就画什么**，本地不写死平台表。*/
    var platforms by remember { mutableStateOf<List<Api.Identity>>(emptyList()) }
    var idLoading by remember { mutableStateOf(true) }
    var idErr by remember { mutableStateOf("") }
    /** 手动「重试」计数器（加载失败时点一下 +1 触发重拉）。*/
    var idRetry by remember { mutableIntStateOf(0) }
    /** 正在跑请求的平台 key（按钮显示「处理中」并防连点）。*/
    var busyKey by remember { mutableStateOf("") }
    /** 待二次确认的解绑平台。null = 不弹窗。*/
    var confirmUnbind by remember { mutableStateOf<Api.Identity?>(null) }
    /** 后端要邮箱验证码（4045）时切到这一步的平台。null = 不弹窗。*/
    var codeFor by remember { mutableStateOf<Api.Identity?>(null) }
    var codeText by remember { mutableStateOf("") }
    var codeSending by remember { mutableStateOf(false) }

    /**
     * 拉一次 `/v1/me/identities`。
     *
     * key 里带 `Api.identitiesTick`：`aevis://bind` 回跳 / 解绑成功后在那里自增，
     * 这个页面（Activity 没重建、组合还在）会自己重拉，不用手动刷新。
     */
    // 2026-12-12（Phase 2）：回前台也重拉；原 key `identitiesTick` 保留在后。失败保留旧列表。
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch, Api.identitiesTick.intValue, idRetry) {
        idLoading = true
        val r = withContext(Dispatchers.IO) {
            runCatching { Api.identities() }.getOrNull()
        }
        // 拉不到就保留已有的绑定列表（置空会显示成「什么都没绑」）
        if (r != null) platforms = r.platforms
        idErr = when {
            r == null -> "网络异常，检查一下网络再试"
            r.err.isNotBlank() -> r.err
            else -> ""
        }
        idLoading = false
    }

    /** 去绑定：拿授权地址 → Custom Tabs 打开（没有支持的浏览器就退回系统浏览器）。*/
    fun startBind(p: Api.Identity) {
        if (busyKey.isNotEmpty()) return
        busyKey = p.key
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.socialBindStart(p.key) }.getOrNull()
            }
            busyKey = ""
            if (r == null) { toast(ctx, "网络异常，检查一下网络再试"); return@launch }
            if (r.url.isEmpty()) {
                toast(ctx, r.err.ifEmpty { "「${p.name}」暂时绑不了，稍后再试" })
                return@launch
            }
            // 必须真浏览器窗口：内嵌 WebView 里微信/抖音一律授权失败
            val opened = runCatching {
                androidx.browser.customtabs.CustomTabsIntent.Builder()
                    .setShowTitle(true)
                    .build()
                    .launchUrl(ctx, android.net.Uri.parse(r.url))
            }.isSuccess
            if (!opened) {
                runCatching {
                    ctx.startActivity(
                        android.content.Intent(
                            android.content.Intent.ACTION_VIEW, android.net.Uri.parse(r.url)
                        )
                    )
                }
            }
        }
    }

    /**
     * 真去解绑（二次确认之后）。业务错误码全在 body.code，Api 里已翻译成中文。
     * `4045` = 后端要邮箱验证码：先弹这一步，不把用户堵在「解绑失败」上。
     */
    fun doUnbind(p: Api.Identity, code: String) {
        if (busyKey.isNotEmpty()) return
        busyKey = p.key
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.unbind(p.provider, code) }.getOrNull()
            }
            busyKey = ""
            when {
                r == null -> toast(ctx, "网络异常，检查一下网络再试")
                r.ok -> {
                    confirmUnbind = null
                    codeFor = null
                    codeText = ""
                    toast(ctx, "已解绑${p.name}")
                    idRetry++
                }
                // 第一次（没带验证码）→ 切到「输验证码」那一步
                r.code == 4045 && code.isBlank() -> {
                    confirmUnbind = null
                    codeFor = p
                    codeText = ""
                }
                else -> {
                    toast(ctx, r.msg.ifEmpty { "解绑没成功，稍后再试" })
                    // 验证码不对：弹窗留着，让用户改一个字再试
                    if (r.code != 4045) confirmUnbind = null
                    idRetry++
                }
            }
        }
    }

    /** 发验证码到**当前账号自己的邮箱**（客户端只拿得到打码地址，拼不回去）。*/
    fun sendCode() {
        if (codeSending) return
        codeSending = true
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.sendEmailCodeSelf() }.getOrNull()
            }
            codeSending = false
            toast(ctx, when {
                r == null -> "网络异常，检查一下网络再试"
                r.ok -> "验证码已发到你的账号邮箱"
                else -> r.msg.ifEmpty { "验证码没发出去，稍后再试" }
            })
        }
    }

    LaunchedEffect(syncEpoch) {
        val next = withContext(Dispatchers.IO) {
            val c = runCatching { Api.accountCard() }.getOrNull()
            // #5（99）：accountCard 可能拿不到（未登录/接口抖动），
            // 这时用 `me()` / `cachedMe()` 把昵称头像补上，别整页空白。
            val m = runCatching { Api.me() }.getOrNull()
                ?: runCatching { Api.cachedMe() }.getOrNull()
            c?.copy(
                nickname = c.nickname.ifBlank { m?.nickname.orEmpty() },
                avatar = c.avatar.ifBlank { m?.avatar.orEmpty() },
                email = c.email.ifBlank { m?.email.orEmpty() }
            ) ?: m?.let {
                Api.AccountCard(
                    publicId = "",   // MeInfo 没有 public_id，只有 accountCard 才给；拿不到就显示 —
                    email = it.email.orEmpty(),
                    emailBound = it.email.isNotBlank(),
                    bindings = emptyList(),
                    nickname = it.nickname.orEmpty(),
                    avatar = it.avatar.orEmpty()
                )
            }
        }
        // 2026-12-12：全空（网络挂了且没有缓存的 me）就保留上一次的卡片，不刷成白页
        if (next != null) card = next
    }

    BackHandler { onBack() }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("个人账号"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {

            // ---------- 头部 ----------
            Column(
                Modifier.fillMaxWidth().padding(top = 18.dp, bottom = 14.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Avatar(card?.avatar.orEmpty(), card?.nickname.orEmpty(), 72.dp)
                Spacer(Modifier.height(10.dp))
                Text(
                    card?.nickname?.ifBlank { tr("未设置昵称") } ?: "—",
                    fontSize = 18.sp, fontWeight = FontWeight.SemiBold
                )
                Spacer(Modifier.height(3.dp))
                Text(
                    card?.email?.ifBlank { "—" } ?: "—",
                    fontSize = 12.sp, color = ink.copy(alpha = 0.45f)
                )
            }

            // ---------- 平台 ID ----------
            V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        tr("Aevis 号"), fontSize = 12.sp, color = ink.copy(alpha = 0.5f)
                    )
                    Spacer(Modifier.weight(1f))
                    Text(
                        tr("复制"), fontSize = 12.sp, color = V2.accent,
                        modifier = Modifier.clip(squircle(8.dp))
                            .background(V2.accent.copy(alpha = 0.12f))
                            .tapable {
                                val id = card?.publicId.orEmpty()
                                if (id.isNotBlank()) {
                                    copyToClipboard(ctx, id)
                                    android.widget.Toast.makeText(
                                        ctx, "已复制", android.widget.Toast.LENGTH_SHORT
                                    ).show()
                                }
                            }
                            .padding(horizontal = 10.dp, vertical = 4.dp)
                    )
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    card?.publicId?.ifBlank { "—" } ?: "—",
                    fontSize = 22.sp, fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Medium, letterSpacing = 2.sp
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("这是你的 Aevis 号，别人可以凭它找到你"),
                    fontSize = 10.5.sp, color = ink.copy(alpha = 0.4f)
                )
            }

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 第三方账号（绑定管理，2026-12-10）----------
            // 数据源 `/v1/me/identities`：六个平台一次给齐，每行自带 can_bind/can_unbind。
            Text(
                tr("第三方账号"),
                fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f),
                modifier = Modifier.padding(start = V2.gutter, bottom = 6.dp)
            )
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                if (idLoading && platforms.isEmpty()) {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 16.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(tr("正在读取绑定状态…"), fontSize = V2.sub, color = ink.copy(alpha = 0.45f))
                    }
                } else if (platforms.isEmpty()) {
                    // 加载失败：**给一句人话 + 可点的重试**，不许留一块空白
                    Row(
                        Modifier.fillMaxWidth()
                            .tapable { idRetry++ }
                            .padding(horizontal = V2.gutter, vertical = 16.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            tr("没拿到绑定状态"), fontSize = V2.sub, color = ink
                        )
                        Spacer(Modifier.weight(1f))
                        Text(
                            tr("点一下重试"), fontSize = 11.5.sp, color = V2.accent,
                            modifier = Modifier.clip(squircle(8.dp))
                                .background(V2.accent.copy(alpha = 0.12f))
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        )
                    }
                    if (idErr.isNotBlank()) {
                        AccountDivider()
                        Text(
                            idErr, fontSize = 11.sp, color = ink.copy(alpha = 0.4f),
                            modifier = Modifier.padding(
                                start = V2.gutter, end = V2.gutter, top = 8.dp, bottom = 10.dp
                            )
                        )
                    }
                } else {
                    platforms.forEachIndexed { i, p ->
                        if (i > 0) AccountDivider()
                        IdentityRow(
                            p = p,
                            busy = busyKey == p.key,
                            onBind = { startBind(p) },
                            onUnbind = { confirmUnbind = p }
                        )
                    }
                    // 有旧数据但这次刷新失败：底下挂一行可点的提示，别让人以为状态是新的
                    if (idErr.isNotBlank()) {
                        AccountDivider()
                        Text(
                            tr("%s · 点这里重试", idErr), fontSize = 11.sp,
                            color = V2.alert.copy(alpha = 0.8f),
                            modifier = Modifier.fillMaxWidth()
                                .tapable { idRetry++ }
                                .padding(horizontal = V2.gutter, vertical = 9.dp)
                        )
                    }
                }
                AccountDivider()
                // 云备份状态（复用 Api 里的同步结果，失败要看得见）
                Row(
                    Modifier.fillMaxWidth().tapable { onOpenCloud() }
                        .padding(horizontal = V2.gutter, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(tr("云备份"), fontSize = V2.body)
                    Spacer(Modifier.weight(1f))
                    val err = Api.lastBackupError
                    val at = Api.lastBackupOkAt
                    Text(
                        when {
                            err.isNotBlank() -> tr("失败：%s", err)
                            at > 0L -> tr("上次同步：%s",
                                java.text.SimpleDateFormat("MM-dd HH:mm", java.util.Locale.US)
                                    .format(java.util.Date(at)))
                            else -> tr("还没同步过")
                        },
                        fontSize = 11.5.sp,
                        color = if (err.isNotBlank()) V2.alert else ink.copy(alpha = 0.45f)
                    )
                    Spacer(Modifier.width(6.dp))
                    Text("›", fontSize = 18.sp, color = ink.copy(alpha = 0.3f))
                }
                AccountDivider()
                Row(
                    Modifier.fillMaxWidth().tapable { onOpenLang() }
                        .padding(horizontal = V2.gutter, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(tr("语言"), fontSize = V2.body)
                    Spacer(Modifier.weight(1f))
                    Text(
                        I18n.label(), fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f)
                    )
                    Spacer(Modifier.width(6.dp))
                    Text("›", fontSize = 18.sp, color = ink.copy(alpha = 0.3f))
                }
            }

            Spacer(Modifier.height(18.dp))

            // ---------- 退出登录 ----------
            Text(
                tr("退出登录"), fontSize = V2.body, color = V2.alert,
                modifier = Modifier.fillMaxWidth()
                    .tapable { confirmOut = true }
                    .padding(vertical = 12.dp),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center
            )

            Spacer(Modifier.height(30.dp))
        }
    }

    // 找人（这轮只做输入与提示）
    if (askSearch) {
        AlertDialog(
            onDismissRequest = { askSearch = false },
            title = { Text(tr("找人")) },
            text = {
                Column {
                    Text(
                        tr("输入 9 位 Aevis 号"), fontSize = 11.5.sp,
                        color = ink.copy(alpha = 0.45f)
                    )
                    Spacer(Modifier.height(8.dp))
                    BasicTextField(
                        value = searchText,
                        onValueChange = { searchText = it.filter { c -> c.isDigit() }.take(9) },
                        singleLine = true,
                        textStyle = androidx.compose.ui.text.TextStyle(
                            fontSize = 16.sp, color = ink, fontFamily = FontFamily.Monospace
                        )
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    askSearch = false
                    toast(ctx, "对方还没开通资料页")
                }) { Text(tr("查找"), color = V2.accent) }
            },
            dismissButton = {
                TextButton(onClick = { askSearch = false }) { Text(tr("取消")) }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }

    // ---------- 解绑二次确认（2026-12-10）----------
    confirmUnbind?.let { p ->
        AlertDialog(
            onDismissRequest = { confirmUnbind = null },
            title = { Text(tr("解绑%s？", p.name)) },
            text = {
                Text(
                    tr("解绑后就不能再用%s登录这个账号了。账号至少要留一种登录方式。", p.name),
                    fontSize = V2.sub, lineHeight = 20.sp
                )
            },
            confirmButton = {
                TextButton(onClick = { doUnbind(p, "") }) {
                    Text(tr("解绑"), color = V2.alert)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmUnbind = null }) { Text(tr("取消")) }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }

    // ---------- 邮箱验证码（后端 4045：解绑微信/QQ 要它）----------
    codeFor?.let { p ->
        AlertDialog(
            onDismissRequest = { codeFor = null },
            title = { Text(tr("验证邮箱")) },
            text = {
                Column {
                    Text(
                        tr("解绑%s需要邮箱验证码，为了确认是你本人。", p.name),
                        fontSize = V2.sub, lineHeight = 20.sp
                    )
                    Spacer(Modifier.height(6.dp))
                    Text(
                        tr("点下面的按钮发到你的账号邮箱。"),
                        fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f)
                    )
                    Spacer(Modifier.height(10.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        BasicTextField(
                            value = codeText,
                            onValueChange = { codeText = it.filter { c -> c.isDigit() }.take(6) },
                            singleLine = true,
                            textStyle = androidx.compose.ui.text.TextStyle(
                                fontSize = 17.sp, color = ink
                            ),
                            modifier = Modifier.weight(1f)
                        )
                        Text(
                            if (codeSending) tr("发送中…") else tr("发送验证码"),
                            fontSize = 11.5.sp,
                            color = if (codeSending) ink.copy(alpha = 0.3f) else V2.accent,
                            modifier = Modifier.clip(squircle(8.dp))
                                .background(V2.accent.copy(alpha = 0.12f))
                                .tapable(enabled = !codeSending) { sendCode() }
                                .padding(horizontal = 10.dp, vertical = 5.dp)
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    if (codeText.length >= 4) doUnbind(p, codeText) else toast(ctx, "先填验证码")
                }) { Text(tr("确认"), color = V2.accent) }
            },
            dismissButton = {
                TextButton(onClick = { codeFor = null; codeText = "" }) { Text(tr("取消")) }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }

    if (confirmOut) {
        AlertDialog(
            onDismissRequest = { confirmOut = false },
            title = { Text(tr("退出登录？")) },
            text = {
                Text(
                    tr("退出后聊天记录会先同步到云端，再清空这台设备上的本地记录。"),
                    fontSize = V2.sub, lineHeight = 20.sp
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmOut = false
                    scope.launch {
                        withContext(Dispatchers.IO) { runCatching { Api.signOut() } }
                        onSignOut()
                    }
                }) { Text(tr("退出"), color = V2.alert) }
            },
            dismissButton = {
                TextButton(onClick = { confirmOut = false }) { Text(tr("取消")) }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }
}

@Composable
private fun IdentityRow(
    p: Api.Identity,
    busy: Boolean,
    onBind: () -> Unit,
    onUnbind: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    // can_unbind=false 的已绑定行：置灰 + 副标题说清为什么（多半是「唯一登录方式」）
    val locked = p.bound && !p.canUnbind
    Row(
        Modifier.fillMaxWidth()
            .tapable {
                when {
                    busy -> Unit
                    p.bound -> if (p.canUnbind) onUnbind() else Unit
                    p.canBind -> onBind()
                    else -> Unit
                }
            }
            .padding(horizontal = V2.gutter, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                p.name, fontSize = V2.body,
                color = if (locked) ink.copy(alpha = 0.4f) else ink
            )
            val sub = when {
                busy -> tr("处理中…")
                p.bound && p.nickname.isNotBlank() -> p.nickname
                p.bound -> tr("已绑定")
                else -> tr("未绑定")
            }
            Text(
                sub, fontSize = 11.sp,
                color = if (locked) ink.copy(alpha = 0.3f) else ink.copy(alpha = 0.42f)
            )
            if (locked) {
                Text(
                    tr("唯一登录方式，不能解绑"), fontSize = 10.5.sp,
                    color = ink.copy(alpha = 0.32f)
                )
            }
            if (!p.bound && p.key == "qq") {
                // QQ 绑定要过 QQ 互联的授权页，后端 bind/start 回 4301（App 内走不通）
                Text(
                    tr("QQ 绑定暂不支持在 App 内完成"), fontSize = 10.5.sp,
                    color = ink.copy(alpha = 0.32f)
                )
            }
        }
        Spacer(Modifier.width(10.dp))
        val label = when {
            busy -> "…"
            p.bound -> tr("解绑")
            else -> tr("去绑定")
        }
        val canTap = !busy && if (p.bound) p.canUnbind else p.canBind
        val fg = when {
            !canTap -> ink.copy(alpha = 0.25f)
            p.bound -> V2.alert
            else -> V2.accent
        }
        Text(
            label, fontSize = 11.5.sp, color = fg,
            modifier = Modifier.clip(squircle(8.dp))
                .background(fg.copy(alpha = 0.10f))
                .tapable(enabled = canTap) { if (p.bound) onUnbind() else onBind() }
                .padding(horizontal = 11.dp, vertical = 5.dp)
        )
    }
}

@Composable
private fun AccountDivider() {
    Box(
        Modifier.fillMaxWidth().height(0.5.dp)
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.07f))
    )
}

private fun toast(ctx: android.content.Context, msg: String) =
    android.widget.Toast.makeText(ctx, msg, android.widget.Toast.LENGTH_SHORT).show()

/**
 * 语言切换页（2026-11-16，92，路由 `lang`）。
 *
 * 用户明确要求「不是点一下立刻切」：选完只是**选中态**，
 * 点底部「应用并重启界面」才写盘 + `activity.recreate()`。
 */
@Composable
fun LangScreen(onBack: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    var picked by remember { mutableStateOf(I18n.lang) }
    val dirty = picked != I18n.lang

    BackHandler { onBack() }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("语言"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(6.dp))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                LangRow("简体中文", picked == "zh") { picked = "zh" }
                AccountDivider()
                LangRow("English", picked == "en") { picked = "en" }
            }

            Spacer(Modifier.height(8.dp))
            Text(
                tr("只翻译界面文案，角色说的话保持原样。"),
                fontSize = 10.5.sp, color = ink.copy(alpha = 0.35f),
                modifier = Modifier.padding(horizontal = V2.gutter)
            )

            Spacer(Modifier.height(20.dp))
            Box(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .clip(squircle(14.dp))
                    .background(if (dirty) V2.accent else ink.copy(alpha = 0.06f))
                    .tapable(enabled = dirty) {
                        I18n.setLang(ctx, picked)
                        (ctx as? Activity)?.recreate()
                    }
                    .padding(vertical = 13.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    tr("应用并重启界面"), fontSize = V2.body, fontWeight = FontWeight.Medium,
                    color = if (dirty) Color.White else ink.copy(alpha = 0.3f)
                )
            }
            Spacer(Modifier.height(30.dp))
        }
    }
}

@Composable
private fun LangRow(label: String, on: Boolean, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = V2.gutter, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            label, fontSize = V2.body,
            color = if (on) V2.accent else ink
        )
        Spacer(Modifier.weight(1f))
        if (on) Icon(
            painterResource(R.drawable.ic_check), contentDescription = null,
            tint = V2.accent, modifier = Modifier.size(15.dp)
        )
    }
}
