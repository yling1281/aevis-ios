package com.aevis.android.ui

import android.content.Context
import android.graphics.Bitmap
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * QQ 接入（2026-12-11 重做：官方扫码即绑，删掉手工填 AppID / AppSecret）。
 *
 * 链路（后端 2026-12-11 起）：
 *   `POST /v1/qqbot/bind/start` → 六位验证码 `code` + 服务端直出的 PNG 二维码 `qr`
 *   → 用户用手机 QQ 扫码进机器人，把六位码发给它
 *   → App 每 2 秒 `GET /v1/qqbot/bind/poll`，`done` 就刷新 `/v1/qqbot/status`。
 *
 * 二维码**不由客户端画**：`qr` 指向服务器现出的图，`Api.fetchQrBitmap` 只负责下载 + 解码。
 * 未绑定态的机器人 QQ 号取自 `bind/start` 的 `bot_uin`（此时 `/status` 里可能还没有）。
 *
 * 已绑定态的「可用工具」目前**只有本地开关**（SharedPreferences 按机器人分账号存 JSON），
 * 服务端工具接口还没上线，界面不做「已生效」的假承诺。
 */

/** QQ 工具开关的本地存储（`aevis_qq_tools`，键 `tools_<bot_uin 或 default>`，值是 JSON）。*/
private const val QQ_TOOLS_PREFS = "aevis_qq_tools"

/** 可用工具一项。[id] 即本地 JSON 的键，[on] 是首次安装时的默认值。*/
private class QqTool(val id: String, val name: String, val desc: String, val on: Boolean)

/** 用户 2026-12-11 明确保留的 10 项（画图 / 看图 / 语音 / 资源库 / 动态 / 红包 / 礼物已砍）。*/
private fun qqToolList(): List<QqTool> = listOf(
    QqTool("sticker", "表情包", "聊天时发表情包", true),
    QqTool("memory", "记忆检索", "想起你们以前聊过的事", true),
    QqTool("notebook", "笔记本", "把你说过的事记下来", true),
    QqTool("wake", "唤醒器", "该说话的时候主动找你", true),
    QqTool("quiet", "适时不回", "不方便的时候就先不说话", true),
    QqTool("persona_edit", "修改设定", "按你的要求改自己的设定", false),
    QqTool("emotion", "情绪控制", "更明确地表达情绪", true),
    QqTool("profile", "资料卡", "看你的资料和偏好", true),
    QqTool("diary", "日记与周记", "写日记、整理这一周", false),
    QqTool("web", "联网搜索", "查新闻、时事和网页", true)
)

private fun toolsSp(ctx: Context) =
    ctx.getSharedPreferences(QQ_TOOLS_PREFS, Context.MODE_PRIVATE)

private fun toolsKey(account: String) = "tools_" + account.ifBlank { "default" }

/** 读某个机器人（空 = default）的开关；JSON 里缺的键走默认值。`emoji` 是表情包总开关。*/
private fun loadTools(ctx: Context, account: String): Map<String, Boolean> {
    val raw = toolsSp(ctx).getString(toolsKey(account), "").orEmpty()
    val o = runCatching { if (raw.isBlank()) null else JSONObject(raw) }.getOrNull()
    val m = LinkedHashMap<String, Boolean>()
    qqToolList().forEach { t -> m[t.id] = o?.optBoolean(t.id, t.on) ?: t.on }
    m["emoji"] = o?.optBoolean("emoji", true) ?: true
    return m
}

private fun saveTools(ctx: Context, account: String, m: Map<String, Boolean>) {
    val o = JSONObject()
    m.forEach { (k, v) -> o.put(k, v) }
    toolsSp(ctx).edit().putString(toolsKey(account), o.toString()).apply()
}

@Composable
fun QQBindScreen(onBack: () -> Unit) {
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    var ready by remember { mutableStateOf(false) }
    var enabled by remember { mutableStateOf(true) }
    var bound by remember { mutableStateOf(false) }
    var botUin by remember { mutableStateOf("") }
    var botName by remember { mutableStateOf("") }
    var linkState by remember { mutableStateOf("") }
    var err by remember { mutableStateOf("") }
    var justBound by remember { mutableStateOf(false) }

    // ---- 扫码会话 ----
    var code by remember { mutableStateOf("") }
    var qrBmp by remember { mutableStateOf<Bitmap?>(null) }
    var qrLoading by remember { mutableStateOf(false) }
    var qrErr by remember { mutableStateOf("") }
    var expired by remember { mutableStateOf(false) }
    var nonce by remember { mutableIntStateOf(0) }

    // ---- 人设 / 模型 ----
    var persona by remember { mutableStateOf("") }
    var persons by remember { mutableStateOf<List<Api.Persona>>(emptyList()) }
    var model by remember { mutableStateOf("") }
    var models by remember { mutableStateOf<List<Api.ModelInfo>>(emptyList()) }
    var modelSaving by remember { mutableStateOf(false) }
    var personaSaving by remember { mutableStateOf(false) }

    // ---- 本地工具开关 ----
    var tools by remember { mutableStateOf<Map<String, Boolean>>(emptyMap()) }

    // ---- 面板 ----
    var panel by remember { mutableStateOf<String?>(null) }
    var askUnbind by remember { mutableStateOf(false) }

    fun toast(s: String) = Toast.makeText(ctx, s, Toast.LENGTH_SHORT).show()

    fun copy(text: String, tag: String) {
        val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
        cm.setPrimaryClip(android.content.ClipData.newPlainText(tag, text))
        toast(tr("已复制"))
    }

    suspend fun applyStatus() {
        val st = withContext(Dispatchers.IO) { runCatching { Api.qqStatus() }.getOrNull() }
        if (st == null) {
            if (Api.lastQqError.isNotBlank()) err = Api.lastQqError
            return
        }
        enabled = st.enabled
        bound = st.boundMine || st.bound
        if (st.botUin.isNotBlank()) botUin = st.botUin
        botName = st.botName.ifBlank { st.qqNick }
        linkState = st.state
        if (st.persona.isNotBlank()) persona = st.persona
        model = st.model
    }

    suspend fun startScan() {
        qrLoading = true
        qrErr = ""
        expired = false
        qrBmp = null
        val r = withContext(Dispatchers.IO) { runCatching { Api.qqBindStart(persona) }.getOrNull() }
        if (r == null) {
            qrLoading = false
            qrErr = Api.lastQqError.ifBlank { tr("没拿到二维码，检查网络后重试") }
            return
        }
        code = r.code
        if (r.botUin.isNotBlank()) botUin = r.botUin
        val bmp = withContext(Dispatchers.IO) { Api.fetchQrBitmap(r.qr) }
        qrBmp = bmp
        qrLoading = false
        if (bmp == null) qrErr = tr("二维码加载失败，点这里重试")
    }

    LaunchedEffect(Unit) {
        applyStatus()
        persons = withContext(Dispatchers.IO) {
            runCatching { com.aevis.android.core.PersonaLib.localList() }.getOrElse { emptyList() }
        }
        if (persona.isBlank() && persons.isNotEmpty()) persona = persons.first().id
        models = withContext(Dispatchers.IO) {
            runCatching { Api.modelList() }.getOrElse { emptyList() }
        }
        ready = true
    }

    // 工具开关：跟着机器人账号走（未绑定态用 default）
    LaunchedEffect(bound, botUin) {
        tools = withContext(Dispatchers.IO) { loadTools(ctx, botUin) }
    }

    // 出码：进页面 / 点了「重新获取」/ 解绑后回到扫码态
    LaunchedEffect(nonce, ready, bound, enabled) {
        if (!ready || !enabled || bound) return@LaunchedEffect
        startScan()
    }

    // 轮询绑定结果
    LaunchedEffect(code, bound) {
        if (code.isBlank() || bound) return@LaunchedEffect
        while (true) {
            delay(2000)
            val st = withContext(Dispatchers.IO) {
                runCatching { Api.qqBindPoll(code) }.getOrNull()
            }
            when (st) {
                "done" -> {
                    applyStatus()
                    if (!bound) bound = true
                    justBound = true
                    return@LaunchedEffect
                }
                "expired" -> {
                    expired = true
                    return@LaunchedEffect
                }
            }
        }
    }

    LaunchedEffect(justBound) {
        if (justBound) {
            toast(tr("绑定成功，去 QQ 里找 TA 吧"))
            justBound = false
        }
    }

    BackHandler {
        when {
            panel != null -> panel = null
            askUnbind -> askUnbind = false
            else -> onBack()
        }
    }

    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        AppBackdrop(Modifier.fillMaxSize())

        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            SubPageHeader(title = "QQ 接入", onBack = onBack)

            if (!ready) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(tr("读取中…"), fontSize = 13.sp, color = ink.copy(alpha = 0.4f))
                }
                return@Column
            }

            if (!enabled) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(tr("QQ 接入暂未开放"), fontSize = 15.sp)
                        Spacer(Modifier.height(6.dp))
                        Text(
                            tr("后台打开开关后这里就能用"),
                            fontSize = 12.sp, color = ink.copy(alpha = 0.42f)
                        )
                    }
                }
                return@Column
            }

            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                if (bound) {
                    // ---------------- 已绑定 ----------------
                    QqRobotCard(dark = dark, name = botName, linkState = linkState)
                    if (err.isNotBlank()) QqErrLine(err)

                    QqSectionTitle(tr("聊天"))
                    GlassSurface(
                        dark = dark,
                        modifier = Modifier.padding(horizontal = V2.gutter),
                        corner = 18.dp
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            QqRow(
                                title = tr("发言方式"),
                                value = tr("分段回复")
                            ) { panel = "speak" }
                            QqRow(
                                title = tr("模型"),
                                value = if (model.isBlank()) tr("跟随角色")
                                else Api.shortLabel(model)
                            ) { panel = "model" }
                            QqRow(
                                title = tr("表情包与语音"),
                                value = if (tools["emoji"] != false) tr("表情包") else tr("关闭")
                            ) { panel = "emoji" }
                            QqRow(
                                title = tr("可用工具"),
                                value = tr(
                                    "%d 项",
                                    qqToolList().count { tools[it.id] != false }
                                )
                            ) { panel = "tools" }
                            QqRow(
                                title = tr("人设"),
                                value = persons.firstOrNull { it.id == persona }?.name
                                    ?: tr("未选择"),
                                last = true
                            ) { panel = "persona" }
                        }
                    }

                    QqSectionTitle(tr("机器人"))
                    GlassSurface(
                        dark = dark,
                        modifier = Modifier.padding(horizontal = V2.gutter),
                        corner = 18.dp
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            QqRow(title = tr("切回软件")) {
                                toast(tr("QQ 侧与 App 侧共用同一份人设与记忆"))
                            }
                            QqRow(
                                title = tr("解绑 QQ"),
                                danger = true,
                                chevron = false,
                                last = true
                            ) { askUnbind = true }
                        }
                    }
                } else {
                    // ---------------- 未绑定：扫码 ----------------
                    GlassSurface(
                        dark = dark,
                        modifier = Modifier.padding(horizontal = V2.gutter),
                        corner = 18.dp
                    ) {
                        Column(Modifier.fillMaxWidth().padding(16.dp)) {
                            Text(
                                tr("用手机 QQ 扫码绑定"), fontSize = 16.sp,
                                fontWeight = FontWeight.SemiBold, color = ink
                            )
                            Spacer(Modifier.height(10.dp))
                            listOf(
                                tr("用手机 QQ 扫下面的码"),
                                tr("在 QQ 里打开机器人，把下面这 6 位验证码发给它"),
                                tr("发完自动绑定，不用回来点确认")
                            ).forEachIndexed { i, t ->
                                Row(
                                    Modifier.fillMaxWidth().padding(vertical = 3.dp),
                                    verticalAlignment = Alignment.Top
                                ) {
                                    Box(
                                        Modifier.padding(top = 1.dp).size(18.dp)
                                            .clip(CircleShape)
                                            .background(V2.accent.copy(alpha = 0.12f)),
                                        contentAlignment = Alignment.Center
                                    ) {
                                        Text(
                                            "${i + 1}", fontSize = 10.sp,
                                            fontWeight = FontWeight.SemiBold, color = V2.accent
                                        )
                                    }
                                    Spacer(Modifier.width(8.dp))
                                    Text(
                                        t, fontSize = 12.5.sp, lineHeight = 18.sp,
                                        color = ink.copy(alpha = 0.6f)
                                    )
                                }
                            }
                        }
                    }

                    Spacer(Modifier.height(12.dp))

                    // 二维码 + 六位验证码
                    GlassSurface(
                        dark = dark,
                        modifier = Modifier.padding(horizontal = V2.gutter),
                        corner = 18.dp
                    ) {
                        Column(
                            Modifier.fillMaxWidth().padding(16.dp),
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Box(
                                Modifier.size(220.dp).clip(squircle(16.dp))
                                    .background(Color.White),
                                contentAlignment = Alignment.Center
                            ) {
                                val bmp = qrBmp
                                when {
                                    bmp != null -> Image(
                                        bitmap = bmp.asImageBitmap(),
                                        contentDescription = tr("QQ 绑定二维码"),
                                        modifier = Modifier.fillMaxSize().padding(20.dp)
                                    )
                                    qrLoading -> QrSkeleton()
                                    else -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                        Text(
                                            qrErr.ifBlank { tr("二维码没出来") },
                                            fontSize = 12.sp, color = Color(0xFF6B6B6B),
                                            textAlign = TextAlign.Center,
                                            modifier = Modifier.padding(horizontal = 14.dp)
                                        )
                                        Spacer(Modifier.height(8.dp))
                                        Text(
                                            tr("点这里重试"), fontSize = 12.5.sp,
                                            fontWeight = FontWeight.Medium,
                                            color = V2.accent,
                                            modifier = Modifier.tapable {
                                                scope.launch { startScan() }
                                            }
                                        )
                                    }
                                }
                                if (expired) {
                                    Box(
                                        Modifier.fillMaxSize()
                                            .background(Color.White.copy(alpha = 0.94f)),
                                        contentAlignment = Alignment.Center
                                    ) {
                                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                            Text(
                                                tr("二维码过期"), fontSize = 13.sp,
                                                fontWeight = FontWeight.SemiBold,
                                                color = Color(0xFF1C2231)
                                            )
                                            Spacer(Modifier.height(10.dp))
                                            Box(
                                                Modifier.clip(squircle(11.dp))
                                                    .background(V2.accentDeep)
                                                    .tapable { scope.launch { startScan() } }
                                                    .padding(horizontal = 16.dp, vertical = 8.dp)
                                            ) {
                                                Text(
                                                    tr("重新获取"), fontSize = 12.5.sp,
                                                    color = Color.White,
                                                    fontWeight = FontWeight.Medium
                                                )
                                            }
                                        }
                                    }
                                }
                            }

                            Spacer(Modifier.height(14.dp))
                            Text(
                                tr("验证码"), fontSize = 11.sp, color = ink.copy(alpha = 0.42f)
                            )
                            Spacer(Modifier.height(2.dp))
                            Text(
                                code.ifBlank { "——————" },
                                fontSize = 26.sp,
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.SemiBold,
                                letterSpacing = 4.sp,
                                color = V2.accent,
                                modifier = Modifier.tapable(enabled = code.isNotBlank()) {
                                    copy(code, "QQ 验证码")
                                }
                            )
                            Spacer(Modifier.height(4.dp))
                            Text(
                                tr("点验证码可复制"), fontSize = 10.5.sp,
                                color = ink.copy(alpha = 0.35f)
                            )
                        }
                    }

                    if (botUin.isNotBlank()) {
                        Spacer(Modifier.height(12.dp))
                        GlassSurface(
                            dark = dark,
                            modifier = Modifier.padding(horizontal = V2.gutter),
                            corner = 18.dp
                        ) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .padding(horizontal = 14.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    tr("机器人 QQ：%s", botUin), fontSize = V2.sub,
                                    color = ink.copy(alpha = 0.75f), maxLines = 1
                                )
                                Spacer(Modifier.weight(1f))
                                Text(
                                    tr("复制"), fontSize = 12.5.sp,
                                    fontWeight = FontWeight.Medium, color = V2.accent,
                                    modifier = Modifier.tapable { copy(botUin, "QQ 机器人") }
                                )
                            }
                        }

                        Spacer(Modifier.height(12.dp))
                        Box(
                            Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                                .clip(squircle(14.dp))
                                .background(V2.accentDeep)
                                .tapable { openInQq(ctx, botUin) }
                                .padding(vertical = 15.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                tr("在 QQ 里打开"), fontSize = 15.sp,
                                fontWeight = FontWeight.Medium, color = Color.White
                            )
                        }
                    }

                    if (err.isNotBlank()) QqErrLine(err)

                    if (persons.isNotEmpty()) {
                        Spacer(Modifier.height(14.dp))
                        QqSectionTitle(tr("用哪个人设"))
                        Row(
                            Modifier.fillMaxWidth()
                                .horizontalScroll(rememberScrollState())
                                .padding(horizontal = V2.gutter, vertical = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            persons.take(20).forEach { p ->
                                val on = p.id == persona
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    modifier = Modifier
                                        .clip(squircle(12.dp))
                                        .background(
                                            if (on) V2.accent.copy(alpha = 0.10f)
                                            else ink.copy(alpha = 0.04f)
                                        )
                                        .tapable { persona = p.id }
                                        .padding(horizontal = 10.dp, vertical = 8.dp)
                                ) {
                                    PersonaAvatar(p.id, p.avatar, p.name, 38.dp)
                                    Spacer(Modifier.height(4.dp))
                                    Text(
                                        p.name, fontSize = 10.5.sp, maxLines = 1,
                                        color = if (on) V2.accent else ink.copy(alpha = 0.6f)
                                    )
                                }
                            }
                        }
                    }
                }

                Spacer(Modifier.height(10.dp))
                Text(
                    tr("一个账号只能绑一个机器人 · 换绑先解绑"),
                    fontSize = 11.sp, color = ink.copy(alpha = 0.36f),
                    modifier = Modifier.padding(horizontal = V2.gutter)
                )
                Spacer(Modifier.height(34.dp))
            }
        }

        // ---------------- 面板 ----------------
        when (panel) {
            "speak" -> QqPanel(dark, tr("发言方式"), { panel = null }) {
                QqPanelLine(tr("QQ 里的回复按分段发：一句一条，像真人聊天。"), ink)
                QqPanelLine(tr("这条和聊天页共用同一个设置，暂时不能在 QQ 侧单独改。"), ink)
            }

            "model" -> QqPanel(dark, tr("QQ 里用哪个模型回复"), { panel = null }) {
                val acct = botUin
                val options = listOf("" to tr("跟随角色")) +
                    models.map { it.id to it.label.ifBlank { Api.shortLabel(it.id) } }
                options.forEach { (id, name) ->
                    QqPickRow(name = name, on = id == model, onClick = {
                        if (modelSaving || id == model) return@QqPickRow
                        if (acct.isBlank()) {
                            toast(tr("还没拿到机器人账号，稍后再试"))
                            return@QqPickRow
                        }
                        modelSaving = true
                        scope.launch {
                            val ok = withContext(Dispatchers.IO) {
                                runCatching { Api.qqSetModel(acct, id) }.getOrDefault(false)
                            }
                            modelSaving = false
                            if (ok) {
                                model = id
                                toast(
                                    if (id.isEmpty()) tr("已跟随角色")
                                    else tr("已切换 QQ 回复模型")
                                )
                                panel = null
                            } else {
                                toast(Api.lastQqError.ifBlank { tr("保存失败") })
                            }
                        }
                    })
                }
                if (models.isEmpty()) {
                    QqPanelLine(tr("模型列表暂时拿不到，检查网络后重试。"), ink)
                }
            }

            "emoji" -> QqPanel(dark, tr("表情包与语音"), { panel = null }) {
                QqSwitchRow(
                    name = tr("表情包"),
                    desc = tr("让 TA 在 QQ 里发发表情"),
                    on = tools["emoji"] != false
                ) { v ->
                    tools = tools + ("emoji" to v)
                    saveTools(ctx, botUin, tools)
                }
                QqPanelLine(tr("QQ 里还不能发语音（没有 TTS），所以这里只有表情包。"), ink)
            }

            "tools" -> QqPanel(
                dark, tr("可用工具"), { panel = null },
                sub = tr("开关只记在这台手机上，服务端工具接口上线后才会真正生效")
            ) {
                qqToolList().forEach { t ->
                    QqSwitchRow(
                        name = tr(t.name), desc = tr(t.desc),
                        on = tools[t.id] != false
                    ) { v ->
                        tools = tools + (t.id to v)
                        saveTools(ctx, botUin, tools)
                    }
                }
            }

            "persona" -> QqPanel(dark, tr("用哪个人设"), { panel = null }) {
                val cur = persona
                persons.forEach { p ->
                    QqPickRow(name = p.name, on = p.id == cur) {
                        if (p.id == cur || personaSaving) return@QqPickRow
                        personaSaving = true
                        scope.launch {
                            val ok = withContext(Dispatchers.IO) {
                                runCatching { Api.qqSetPersona(p.id) }.getOrDefault(false)
                            }
                            personaSaving = false
                            if (ok) {
                                persona = p.id
                                toast(tr("已切换人设"))
                                panel = null
                            } else {
                                toast(Api.lastQqError.ifBlank { tr("保存失败") })
                            }
                        }
                    }
                }
            }
        }

        if (askUnbind) {
            androidx.compose.material3.AlertDialog(
                onDismissRequest = { askUnbind = false },
                title = { Text(tr("解绑 QQ？")) },
                text = {
                    Text(
                        tr("解绑后 QQ 里就找不到 TA 了，聊天记录仍留在 App 里。想再用要重新扫码绑定。"),
                        fontSize = 12.5.sp, color = ink.copy(alpha = 0.6f), lineHeight = 18.sp
                    )
                },
                confirmButton = {
                    androidx.compose.material3.TextButton(onClick = {
                        askUnbind = false
                        scope.launch {
                            withContext(Dispatchers.IO) { runCatching { Api.qqUnbind() } }
                            bound = false
                            botName = ""
                            linkState = ""
                            model = ""
                            code = ""
                            nonce++
                            applyStatus()
                            toast(tr("已解绑"))
                        }
                    }) {
                        Text(tr("解绑"), color = V2.alert)
                    }
                },
                dismissButton = {
                    androidx.compose.material3.TextButton(onClick = { askUnbind = false }) {
                        Text(tr("取消"))
                    }
                },
                containerColor = MaterialTheme.colorScheme.surface
            )
        }
    }
}

/** 已绑定态的机器人卡：圆形头像 + 名字 + 状态绿点。*/
@Composable
private fun QqRobotCard(dark: Boolean, name: String, linkState: String) {
    val ink = MaterialTheme.colorScheme.onSurface
    val warm = Color(0xFFD9903F)
    val show = name.ifBlank { "QQ 机器人" }
    GlassSurface(
        dark = dark,
        modifier = Modifier.padding(horizontal = V2.gutter),
        corner = 18.dp
    ) {
        Row(
            Modifier.fillMaxWidth().padding(14.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                Modifier.size(52.dp).clip(CircleShape).background(warm.copy(alpha = 0.18f)),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    show.take(1), fontSize = 22.sp,
                    fontWeight = FontWeight.SemiBold, color = warm
                )
            }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    show, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                    color = ink, maxLines = 1
                )
                Spacer(Modifier.height(4.dp))
                val (dot, label) = when (linkState) {
                    "error" -> V2.alert to tr("连接异常")
                    "pending" -> ink.copy(alpha = 0.3f) to tr("正在连接…")
                    else -> Color(0xFF34C759) to tr("在 QQ 里陪你")
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(6.dp).clip(CircleShape).background(dot))
                    Spacer(Modifier.width(5.dp))
                    Text(label, fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f))
                }
            }
        }
    }
}

/** 分组标题（聊天 / 机器人）。*/
@Composable
private fun QqSectionTitle(text: String) {
    val ink = MaterialTheme.colorScheme.onSurface
    Text(
        text, fontSize = V2.sub, fontWeight = FontWeight.Medium,
        color = ink.copy(alpha = 0.5f),
        modifier = Modifier.padding(start = V2.gutter, top = 18.dp, bottom = 7.dp)
    )
}

/** 列表卡里的一行：标题 + 右值 + `›`。*/
@Composable
private fun QqRow(
    title: String,
    value: String = "",
    chevron: Boolean = true,
    danger: Boolean = false,
    last: Boolean = false,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().tapable { onClick() }
                .padding(horizontal = 14.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                title, fontSize = V2.body,
                color = if (danger) V2.alert else ink, maxLines = 1
            )
            Spacer(Modifier.weight(1f))
            if (value.isNotBlank()) {
                Text(
                    value, fontSize = V2.sub,
                    color = ink.copy(alpha = 0.42f), maxLines = 1
                )
                Spacer(Modifier.width(3.dp))
            }
            if (chevron) {
                Icon(
                    painterResource(R.drawable.ic_row_chevron), null,
                    tint = ink.copy(alpha = 0.22f),
                    modifier = Modifier.size(13.dp)
                )
            }
        }
        if (!last) {
            Box(
                Modifier.fillMaxWidth().height(0.7.dp)
                    .padding(start = 14.dp)
                    .background(ink.copy(alpha = 0.07f))
            )
        }
    }
}

/** 错误行（服务端原话）。*/
@Composable
private fun QqErrLine(msg: String) {
    Text(
        msg, fontSize = 12.sp, color = V2.alert, lineHeight = 17.sp,
        modifier = Modifier.padding(horizontal = V2.gutter, vertical = 8.dp)
    )
}

/** 二维码加载中的骨架（灰格子，不做动画，省电）。*/
@Composable
private fun QrSkeleton() {
    Column(
        Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        repeat(6) { r ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                repeat(6) { c ->
                    Box(
                        Modifier.weight(1f).aspectRatio(1f)
                            .clip(squircle(3.dp))
                            .background(
                                if ((r + c) % 3 == 0) Color(0x14000000)
                                else Color(0x08000000)
                            )
                    )
                }
            }
        }
    }
}

/** 底部面板：遮罩 + 玻璃卡，点遮罩关。*/
@Composable
private fun QqPanel(
    dark: Boolean,
    title: String,
    onClose: () -> Unit,
    sub: String? = null,
    content: @Composable ColumnScope.() -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.fillMaxSize()
            .background(Color.Black.copy(alpha = 0.28f))
            .tapable { onClose() },
        contentAlignment = Alignment.BottomCenter
    ) {
        GlassSurface(
            dark = dark,
            modifier = Modifier.fillMaxWidth()
                .padding(horizontal = 10.dp)
                .navigationBarsPadding()
                .padding(bottom = 8.dp)
                .pointerInput(Unit) { detectTapGestures { } },
            corner = 22.dp
        ) {
            Column(Modifier.fillMaxWidth().heightIn(max = 540.dp)) {
                Row(
                    Modifier.fillMaxWidth().padding(start = 16.dp, end = 10.dp, top = 14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                            color = ink, maxLines = 1
                        )
                        if (sub != null) {
                            Spacer(Modifier.height(2.dp))
                            Text(
                                sub, fontSize = 10.5.sp, lineHeight = 15.sp,
                                color = ink.copy(alpha = 0.42f)
                            )
                        }
                    }
                    Text(
                        tr("完成"), fontSize = 13.sp, fontWeight = FontWeight.Medium,
                        color = V2.accent,
                        modifier = Modifier.tapable { onClose() }
                            .padding(horizontal = 6.dp, vertical = 6.dp)
                    )
                }
                Spacer(Modifier.height(8.dp))
                Column(
                    Modifier.fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(bottom = 12.dp),
                    content = content
                )
            }
        }
    }
}

/** 面板里的一段说明文字。*/
@Composable
private fun QqPanelLine(text: String, ink: Color) {
    Text(
        text, fontSize = 12.sp, lineHeight = 18.sp, color = ink.copy(alpha = 0.5f),
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 5.dp)
    )
}

/** 面板里可选中的一行（人设 / 模型）。*/
@Composable
private fun QqPickRow(name: String, on: Boolean, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = 16.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            name, fontSize = V2.body,
            fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
            color = if (on) V2.accent else ink, maxLines = 1
        )
        Spacer(Modifier.weight(1f))
        if (on) {
            Text("✓", fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = V2.accent)
        }
    }
}

/** 面板里带开关的一行（工具 / 表情包）。*/
@Composable
private fun QqSwitchRow(name: String, desc: String, on: Boolean, onChange: (Boolean) -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onChange(!on) }
            .padding(horizontal = 16.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text(name, fontSize = V2.body, color = ink, maxLines = 1)
            Spacer(Modifier.height(2.dp))
            Text(
                desc, fontSize = 10.5.sp, lineHeight = 15.sp,
                color = ink.copy(alpha = 0.42f)
            )
        }
        Spacer(Modifier.width(10.dp))
        QqSwitch(on = on, onChange = onChange)
    }
}

/** 小开关（38×22，跟设置页同尺寸）。*/
@Composable
private fun QqSwitch(on: Boolean, onChange: (Boolean) -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.size(width = 38.dp, height = 22.dp)
            .clip(CircleShape)
            .background(if (on) V2.accent else ink.copy(alpha = 0.15f))
            .tapable { onChange(!on) },
        contentAlignment = if (on) Alignment.CenterEnd else Alignment.CenterStart
    ) {
        Box(
            Modifier.padding(horizontal = 2.dp).size(18.dp)
                .clip(CircleShape).background(Color.White)
        )
    }
}

/** 拉起手机 QQ 的资料卡（没装 QQ 就给一句能照做的话）。*/
private fun openInQq(ctx: Context, uin: String) {
    if (uin.isBlank()) {
        Toast.makeText(ctx, tr("还没拿到机器人 QQ 号，稍等再看"), Toast.LENGTH_SHORT).show()
        return
    }
    val uri = android.net.Uri.parse(
        "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=$uin&card_type=person&source=qrcode"
    )
    try {
        ctx.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, uri))
    } catch (e: android.content.ActivityNotFoundException) {
        Toast.makeText(
            ctx, tr("没装 QQ 或版本不支持，直接搜上面的号"), Toast.LENGTH_LONG
        ).show()
    } catch (e: Exception) {
        Toast.makeText(
            ctx, tr("没装 QQ 或版本不支持，直接搜上面的号"), Toast.LENGTH_LONG
        ).show()
    }
}
