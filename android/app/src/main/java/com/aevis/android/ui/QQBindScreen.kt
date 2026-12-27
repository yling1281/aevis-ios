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
 * 2026-12-12：未绑定态**上面再加四步引导** —— QQ 开放平台只认机器人作者本人，
 * 用户得自己去 `q.qq.com` 把机器人建出来（创建/拿 AppID+AppSecret/沙箱加自己）。
 * 但绑定仍然只走扫码 → QQ 里确认，**不让他把 AppID / AppSecret 抄回 App**
 * （用户原话：「不是填回来直接扫码就是绑定确认」）。
 * 服务端 `need_verify=true`（扫码连上、还没发码）时切大字验证码卡片，那一态不能算已绑定。
 *
 * 已绑定态的「发言方式 / 表情包 / 模型 / 人设」都是**真的能改**（各自走自己的接口）；
 * 「可用工具」**不归这一页管** —— 用户 2026-12-11 明确：「工具是所有的、全局的」，
 * 所以那行只是跳到 `ToolsScreen`（全局一份，见 `ui/ToolsScreen.kt`）。
 */

@Composable
fun QQBindScreen(onBack: () -> Unit, onOpenTools: () -> Unit = {}) {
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
    // 已连上、但还没把验证码发进 QQ（服务端 need_verify / stage=verify）。
    // 这一态**不能算已绑定** —— 网关还不接 AI，显示成「已绑定」用户会以为好了。
    var needVerify by remember { mutableStateOf(false) }

    // ---- 扫码会话 ----
    var code by remember { mutableStateOf("") }
    // 官方扫码任务的 id（2026-12-12）：轮询必须带它，否则永远停在 pending。
    var taskId by remember { mutableStateOf("") }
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

    // ---- 发言方式 / 表情包（2026-12-11：都能真改，真值在服务端）----
    var speak by remember { mutableStateOf("split") }
    var speakSaving by remember { mutableStateOf(false) }
    // 表情包：null = 还没去取；空列表 = 云端确实没有
    var stickerPacks by remember { mutableStateOf<List<Api.QqStickerPack>?>(null) }
    var stickerLoading by remember { mutableStateOf(false) }
    var pickedPacks by remember { mutableStateOf<Set<String>>(emptySet()) }
    var stickerSaving by remember { mutableStateOf(false) }

    // ---- 全局工具（这一页只读个数，开关全在 ToolsScreen）----
    var toolCount by remember { mutableIntStateOf(globalToolsOnCount(ctx)) }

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
        needVerify = st.needVerify
        // 待验证不算「已绑定」：bound 只认真的能聊天的那一态
        bound = (st.boundMine || st.bound) && !st.needVerify
        if (st.botUin.isNotBlank()) botUin = st.botUin
        botName = st.botName.ifBlank { st.qqNick }
        linkState = st.state
        if (st.persona.isNotBlank()) persona = st.persona
        model = st.model
        // 发言方式：服务端没说就按分段（老行为）
        speak = st.speak.ifBlank { "split" }
        pickedPacks = st.stickerPacks.toSet()
        // 全局工具：服务端那份顺手写成本地缓存（工具页/未登录也能对得上）
        if (st.tools.isNotEmpty()) {
            val merged = LinkedHashMap<String, Boolean>()
            aevisTools().forEach { t -> merged[t.id] = st.tools[t.id] ?: true }
            saveGlobalTools(ctx, merged)
            toolCount = merged.count { it.value }
        }
    }

    /**
     * 把人设**连同正文**一起送上去（2026-12-12）。
     *
     * 本地人设的正文只在手机里（`PersonaLib.toPersona` 特意把它塞进 `tagline`），
     * 服务端 `qq_bot_bind.persona_prompt` 是空的；服务端 `_persona_from_pid` 拿不到正文
     * 就一路回退，最后用 `im_channel` 里那条 QQ 记录的昵称 —— 用户就投诉「机器人又自己
     * 跑去找到那个人设（霍书沉）」。云端人设传空串，走服务端自己那份正文。
     */
    suspend fun pushPersona() {
        val pid = persona
        if (pid.isBlank()) return
        val prompt = if (pid.startsWith("local-")) {
            persons.firstOrNull { it.id == pid }?.tagline ?: ""
        } else ""
        withContext(Dispatchers.IO) { runCatching { Api.qqSetPersona(pid, prompt) } }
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
        taskId = r.taskId
        if (r.botUin.isNotBlank()) botUin = r.botUin
        val bmp = withContext(Dispatchers.IO) { Api.fetchQrBitmap(r.qr) }
        qrBmp = bmp
        qrLoading = false
        if (bmp == null) qrErr = tr("二维码加载失败，点这里重试")
    }

    // 2026-12-12（Phase 2）：回前台重拉。角色/模型列表失败一律保留旧值，`ready` 只管首屏。
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch) {
        applyStatus()
        val ps = withContext(Dispatchers.IO) {
            runCatching { com.aevis.android.core.PersonaLib.localList() }.getOrNull()
        }
        if (ps != null) persons = ps
        if (persona.isBlank() && persons.isNotEmpty()) persona = persons.first().id
        val ms = withContext(Dispatchers.IO) {
            runCatching { Api.modelList() }.getOrNull()
        }
        if (ms != null && ms.isNotEmpty()) models = ms
        ready = true
    }

    // 表情包选项：只在真的打开那个面板时才去取（首屏不多打一次请求）
    LaunchedEffect(panel) {
        if (panel != "emoji" || stickerPacks != null) return@LaunchedEffect
        stickerLoading = true
        stickerPacks = withContext(Dispatchers.IO) {
            runCatching { Api.qqStickerOptions() }.getOrElse { emptyList() }
        }
        stickerLoading = false
    }

    // 出码：进页面 / 点了「重新获取」/ 解绑后回到扫码态
    LaunchedEffect(nonce, ready, bound, enabled, needVerify) {
        if (!ready || !enabled || bound || needVerify) return@LaunchedEffect
        startScan()
    }

    // 待验证态：码由服务端发，App 只负责摆出来 + 盯着服务端什么时候算真绑上
    LaunchedEffect(needVerify) {
        if (!needVerify) return@LaunchedEffect
        while (true) {
            val live = withContext(Dispatchers.IO) {
                runCatching { Api.qqBindCode() }.getOrNull()
            }
            if (!live.isNullOrBlank()) code = live
            val st = withContext(Dispatchers.IO) { runCatching { Api.qqStatus() }.getOrNull() }
            if (st != null && !st.needVerify && (st.boundMine || st.bound)) {
                needVerify = false
                bound = true
                justBound = true
                return@LaunchedEffect
            }
            delay(3000)
        }
    }

    // 轮询绑定结果（task_id 优先：官方扫码只有这条会返 done）
    LaunchedEffect(taskId, code, bound) {
        if (bound) return@LaunchedEffect
        if (taskId.isBlank() && code.isBlank()) return@LaunchedEffect
        while (true) {
            delay(2000)
            val st = withContext(Dispatchers.IO) {
                runCatching { Api.qqBindPoll(taskId, code) }.getOrNull()
            }
            when (st) {
                "done" -> {
                    applyStatus()
                    if (!bound) bound = true
                    justBound = true
                    return@LaunchedEffect
                }
                "cred" -> {
                    // 已连上、等用户把验证码发进 QQ：顺手对一次服务端当前活着的码，
                    // 免得后台也出过码把这一张顶掉了，用户抄到一张废码。
                    val live = withContext(Dispatchers.IO) {
                        runCatching { Api.qqBindCode() }.getOrNull()
                    }
                    if (!live.isNullOrBlank()) code = live
                }
                "expired" -> {
                    expired = true
                    return@LaunchedEffect
                }
            }
        }
    }

    // 人设正文同步（2026-12-12）：绑定成立的那一刻（bound false → true）以及之后每次换人设，
    // 都把本地人设正文补给服务端。首次进页面就已经绑着的老账号也会补一次 ——
    // 库里 persona_prompt 空着的那批（account=28 / local-F2E5EC42）就靠这一下修回来。
    LaunchedEffect(persona, bound) {
        if (!ready || !bound) return@LaunchedEffect
        pushPersona()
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
                                value = if (speak == "single") tr("整段回复") else tr("分段回复")
                            ) { panel = "speak" }
                            QqRow(
                                title = tr("模型"),
                                value = if (model.isBlank()) tr("跟随角色")
                                else Api.shortLabel(model)
                            ) { panel = "model" }
                            QqRow(
                                title = tr("表情包"),
                                value = if (pickedPacks.isEmpty()) tr("未选")
                                else tr("已选 %d 套", pickedPacks.size)
                            ) { panel = "emoji" }
                            // 2026-12-11：工具是**全局一份**，这行只跳转，不在这里存
                            QqRow(
                                title = tr("可用工具"),
                                value = tr("全局 · %d 项", toolCount)
                            ) { onOpenTools() }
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
                } else if (needVerify) {
                    // ---------------- 已连上，等验证码 ----------------
                    // 2026-12-12：这一态最容易让人误判。机器人已经绑到账号上了，
                    // 但用户没把 6 位码发进 QQ 之前，网关**根本不接 AI**。
                    // 所以这里不出二维码，只把码摆出来，提醒「去 QQ 里发这句话」。
                    GlassSurface(
                        dark = dark,
                        modifier = Modifier.padding(horizontal = V2.gutter),
                        corner = 18.dp
                    ) {
                        Column(
                            Modifier.fillMaxWidth().padding(20.dp),
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Text(
                                tr("最后一步：把验证码发进 QQ"), fontSize = 16.sp,
                                fontWeight = FontWeight.SemiBold, color = ink
                            )
                            Spacer(Modifier.height(8.dp))
                            Text(
                                tr("打开刚连上的那个 QQ 机器人，把下面这 6 位数发给它，发完就能正常聊天了"),
                                fontSize = 12.sp, color = ink.copy(alpha = 0.55f),
                                textAlign = TextAlign.Center
                            )
                            Spacer(Modifier.height(16.dp))
                            Text(
                                code.ifBlank { "——————" },
                                fontSize = 30.sp,
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.SemiBold,
                                letterSpacing = 6.sp,
                                color = V2.accent,
                                modifier = Modifier.tapable {
                                    if (code.isNotBlank()) copy(code, "QQ 验证码")
                                }
                            )
                            Spacer(Modifier.height(6.dp))
                            Text(
                                tr("点数字可复制"), fontSize = 10.5.sp,
                                color = ink.copy(alpha = 0.35f)
                            )
                            Spacer(Modifier.height(14.dp))
                            Text(
                                tr("码失效了？点这里换一张"), fontSize = 12.sp, color = V2.accent,
                                modifier = Modifier.tapable {
                                    scope.launch {
                                        val live = withContext(Dispatchers.IO) {
                                            runCatching { Api.qqBindCode() }.getOrNull()
                                        }
                                        if (!live.isNullOrBlank()) {
                                            code = live
                                            toast(tr("已换成最新验证码"))
                                        } else {
                                            toast(tr("没拿到新码，稍后再试"))
                                        }
                                    }
                                }
                            )
                        }
                    }
                    if (err.isNotBlank()) QqErrLine(err)
                } else {
                    // ---------------- 未绑定：四步自建机器人 + 扫码确认 ----------------
                    // 2026-12-12：四步引导照参考包（QQ 开放平台必须本人在自己号上建机器人，
                    // 谁都代不了）；但绑定**不手抄 AppID / AppSecret**，还是扫码 → QQ 里确认。
                    // 建完把这张码扫一下、再把下面的 6 位数发进 QQ，就真能聊了。
                    GlassSurface(
                        dark = dark,
                        modifier = Modifier.padding(horizontal = V2.gutter),
                        corner = 18.dp
                    ) {
                        Column(Modifier.fillMaxWidth().padding(16.dp)) {
                            Text(
                                tr("先把你的机器人建出来"), fontSize = 16.sp,
                                fontWeight = FontWeight.SemiBold, color = ink
                            )
                            Spacer(Modifier.height(6.dp))
                            Text(
                                tr("QQ 开放平台只认机器人作者本人，这一步只能你自己来，建完扫码就接上。"),
                                fontSize = 11.sp, lineHeight = 16.sp,
                                color = ink.copy(alpha = 0.45f)
                            )
                            Spacer(Modifier.height(14.dp))
                            QqStep(
                                1,
                                tr("用手机 QQ 扫 q.qq.com 登录，第一次按提示完成开发者认证（选「个人」）"),
                                ink
                            )
                            QqStep(
                                2,
                                tr("「应用管理」→「创建机器人」，名称、头像、简介随你填"),
                                ink
                            )
                            QqStep(
                                3,
                                tr("「开发设置」里记下 AppID，点「生成」拿到 AppSecret（只显示一次，不用抄到 App 里，等下扫码就行）"),
                                ink
                            )
                            QqStep(
                                4,
                                tr("「沙箱配置」→「添加成员」，填你自己的 QQ 号"),
                                ink
                            )
                            Spacer(Modifier.height(12.dp))
                            Text(
                                tr("打开 QQ 开放平台 →"),
                                fontSize = 12.5.sp, fontWeight = FontWeight.Medium,
                                color = V2.accent,
                                modifier = Modifier.tapable { openUrl(ctx, "https://q.qq.com") }
                            )
                            Spacer(Modifier.height(10.dp))
                            Text(
                                tr("沙箱阶段只有你自己能私聊机器人，别人加不了。"),
                                fontSize = 10.5.sp, lineHeight = 15.sp,
                                color = ink.copy(alpha = 0.35f)
                            )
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
                                tr("扫完码之后，把这 6 位数发给机器人，点它可复制"),
                                fontSize = 10.5.sp, textAlign = TextAlign.Center,
                                color = ink.copy(alpha = 0.35f)
                            )
                            Spacer(Modifier.height(6.dp))
                            Text(
                                tr("码失效了？点这里换一张"),
                                fontSize = 11.sp, color = V2.accent,
                                modifier = Modifier.tapable {
                                    scope.launch {
                                        val live = withContext(Dispatchers.IO) {
                                            runCatching { Api.qqBindCode() }.getOrNull()
                                        }
                                        if (!live.isNullOrBlank()) {
                                            code = live
                                            toast(tr("已换成最新验证码"))
                                        } else {
                                            startScan()
                                        }
                                    }
                                }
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
            "speak" -> QqPanel(
                dark, tr("发言方式"), { panel = null },
                sub = tr("只影响 QQ 里的回复")
            ) {
                listOf(
                    Triple("split", tr("分段回复"), tr("一句一条，像真人聊天")),
                    Triple("single", tr("整段回复"), tr("一次说完，不分条"))
                ).forEach { (id, name, desc) ->
                    QqPickRow(name = name, desc = desc, on = id == speak) {
                        if (speakSaving || id == speak) return@QqPickRow
                        val prev = speak
                        speak = id
                        speakSaving = true
                        scope.launch {
                            val ok = withContext(Dispatchers.IO) {
                                runCatching { Api.qqSetSpeak(id) }.getOrDefault(false)
                            }
                            speakSaving = false
                            if (ok) {
                                toast(tr("已切换发言方式"))
                                panel = null
                            } else {
                                speak = prev
                                toast(Api.lastQqError.ifBlank { tr("保存失败") })
                            }
                        }
                    }
                }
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

            // 2026-12-11：从「一个总开关」改成**挑具体哪几套**（用户：「表情包也是可以…」）
            "emoji" -> QqPanel(
                dark, tr("表情包"), { panel = null },
                sub = tr("挑几套给 TA 用，可多选")
            ) {
                val packs = stickerPacks
                when {
                    stickerLoading && packs == null ->
                        QqPanelLine(tr("读取中…"), ink)
                    packs == null || packs.isEmpty() ->
                        QqPanelLine(tr("云端还没有表情包"), ink)
                    else -> {
                        packs.forEach { p ->
                            QqStickerPickRow(
                                pack = p,
                                on = pickedPacks.contains(p.id)
                            ) {
                                pickedPacks = if (pickedPacks.contains(p.id))
                                    pickedPacks - p.id else pickedPacks + p.id
                            }
                        }
                        Spacer(Modifier.height(6.dp))
                        Box(
                            Modifier.fillMaxWidth().padding(horizontal = 16.dp)
                                .clip(squircle(14.dp))
                                .background(V2.accentDeep)
                                .tapable(enabled = !stickerSaving) {
                                    if (stickerSaving) return@tapable
                                    val want = pickedPacks.toList()
                                    stickerSaving = true
                                    scope.launch {
                                        val ok = withContext(Dispatchers.IO) {
                                            runCatching { Api.qqSetStickers(want) }
                                                .getOrDefault(false)
                                        }
                                        stickerSaving = false
                                        if (ok) {
                                            toast(
                                                if (want.isEmpty()) tr("已关闭表情包")
                                                else tr("已保存表情包")
                                            )
                                            panel = null
                                        } else {
                                            toast(
                                                Api.lastQqError.ifBlank { tr("保存失败") }
                                            )
                                        }
                                    }
                                }
                                .padding(vertical = 13.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                if (stickerSaving) tr("保存中…") else tr("保存"),
                                fontSize = 14.sp, fontWeight = FontWeight.Medium,
                                color = Color.White
                            )
                        }
                        Spacer(Modifier.height(6.dp))
                        QqPanelLine(tr("一套都不选 = 不发图片表情。"), ink)
                    }
                }
            }

            // 工具不在这里改：全局一份，跳到 ToolsScreen
            "persona" -> QqPanel(dark, tr("用哪个人设"), { panel = null }) {
                val cur = persona
                persons.forEach { p ->
                    QqPickRow(name = p.name, on = p.id == cur) {
                        if (p.id == cur || personaSaving) return@QqPickRow
                        personaSaving = true
                        scope.launch {
                            // 2026-12-12：本地人设把正文一起送，别让服务端回退成别人的名字
                            val prompt = if (p.id.startsWith("local-")) p.tagline else ""
                            val ok = withContext(Dispatchers.IO) {
                                runCatching { Api.qqSetPersona(p.id, prompt) }
                                    .getOrDefault(false)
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
                        tr("解绑后 QQ 里就找不到 TA 了，聊天记录仍留在 App 里，想再用要回来重新扫码绑定。"),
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

/** 面板里可选中的一行（人设 / 模型 / 发言方式）。[desc] 为空就只显示一行名字。*/
@Composable
private fun QqPickRow(name: String, on: Boolean, desc: String = "", onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = 16.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                name, fontSize = V2.body,
                fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                color = if (on) V2.accent else ink, maxLines = 1
            )
            if (desc.isNotBlank()) {
                Spacer(Modifier.height(2.dp))
                Text(
                    desc, fontSize = 10.5.sp, lineHeight = 15.sp,
                    color = ink.copy(alpha = 0.42f)
                )
            }
        }
        Spacer(Modifier.width(10.dp))
        if (on) {
            Text("✓", fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = V2.accent)
        }
    }
}

/**
 * 面板里的表情包一行：封面 + 名字 + 张数 + 勾选（2026-12-11）。
 *
 * 封面是远端图（`cover`），走 [QqRemoteImage] 下载；下不到就留灰底，
 * 不阻塞整行 —— 名字和张数永远看得见。
 */
@Composable
private fun QqStickerPickRow(pack: Api.QqStickerPack, on: Boolean, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = 16.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        QqRemoteImage(pack.cover, 42.dp)
        Spacer(Modifier.width(11.dp))
        Column(Modifier.weight(1f)) {
            Text(
                pack.name, fontSize = V2.body,
                fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                color = if (on) V2.accent else ink, maxLines = 1
            )
            Spacer(Modifier.height(2.dp))
            Text(
                if (pack.count > 0) tr("%d 张", pack.count) else tr("表情包"),
                fontSize = 10.5.sp, color = ink.copy(alpha = 0.42f)
            )
        }
        Spacer(Modifier.width(10.dp))
        // 勾选框：选中实底 + ✓，未选只描一圈淡边
        Box(
            Modifier.size(20.dp).clip(CircleShape)
                .background(if (on) V2.accent else ink.copy(alpha = 0.06f)),
            contentAlignment = Alignment.Center
        ) {
            if (on) {
                Text("✓", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = Color.White)
            }
        }
    }
}

/** 远端小图（表情包封面 / 二维码都能用）：下不到就留个灰块，不留空、不报错。*/
@Composable
private fun QqRemoteImage(url: String, size: androidx.compose.ui.unit.Dp) {
    val ink = MaterialTheme.colorScheme.onSurface
    var bmp by remember(url) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(url) {
        if (url.isBlank()) return@LaunchedEffect
        bmp = withContext(Dispatchers.IO) {
            runCatching {
                val bytes = Api.fetchImageRaw(url) ?: return@runCatching null
                if (bytes.isEmpty()) return@runCatching null
                android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            }.getOrNull()
        }
    }
    Box(
        Modifier.size(size).clip(squircle(10.dp)).background(ink.copy(alpha = 0.07f)),
        contentAlignment = Alignment.Center
    ) {
        val b = bmp
        if (b != null) {
            Image(
                bitmap = b.asImageBitmap(),
                contentDescription = null,
                contentScale = androidx.compose.ui.layout.ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        }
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

/** 引导里的一行：序号圆点 + 文案。*/
@Composable
private fun QqStep(n: Int, text: String, ink: Color) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 4.dp),
        verticalAlignment = Alignment.Top
    ) {
        Box(
            Modifier.padding(top = 1.dp).size(18.dp)
                .clip(CircleShape)
                .background(V2.accent.copy(alpha = 0.12f)),
            contentAlignment = Alignment.Center
        ) {
            Text(
                "$n", fontSize = 10.sp,
                fontWeight = FontWeight.SemiBold, color = V2.accent
            )
        }
        Spacer(Modifier.width(8.dp))
        Text(
            text, fontSize = 12.5.sp, lineHeight = 18.sp,
            color = ink.copy(alpha = 0.6f)
        )
    }
}
