package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.annotation.DrawableRes
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.AvatarStore
import com.aevis.android.core.ChatPrefs
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.core.ModelPrefs
import com.aevis.android.core.PersonaLib
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 角色设置页（2026-12-11 按参考图重做成**中心页**，路由 `roleset:<pid>`）。
 *
 * 版式（照 iOS `CharacterSettingsView`，别自己发明）：
 *   搜索聊天记录 → 角色卡（头像 / 名字 + 模型胶囊 / 简介 / 编辑）→ 认识天数 · 消息 →
 *   常用 2×2（聊天模式 / 记忆中心 / 对话历史 / 主动唤醒）→ 设置（对话历史 / 清空）→ 危险（删除好友）
 *
 * 旧的「模型卡 / 温度卡 / 风格卡 / 清空卡」清单**已整段删掉**，这里只留一套中心页。
 * 参考图里没有数据源的东西（我的人设 / 气泡 / 头像框 / 猫粮 / 画像 / 日记 / 资源库 /
 * 导入聊天记录 / 拉黑）一个都不摆 —— 悬空按钮比没有按钮更糟。
 *
 * 卡片统一走 [GlassSurface]（真·磨砂，透出背后那块背景），**不给整页加 blur**
 * （项目里已注明整页实时模糊会掉帧）。
 *
 * 不碰 `ui/Pages.kt` / `ui/Screens.kt` / `data/Api.kt`：
 *   · 路由仍是 `roleset:<pid>`，签名保持 `(pid, onBack, onOpenPersona, onOpenLibrary)`；
 *   · 「对话历史」直接在本页内联渲染现有的 [ChatLogScreen]（返回只关它自己），不新增路由。
 */
@Suppress("UNUSED_PARAMETER")
@Composable
fun RoleSetScreen(
    pid: String,
    onBack: () -> Unit,
    onOpenPersona: () -> Unit,
    // 资源库（129）：参考图里这一格没有了，参数保留只为不改 Screens.kt 的调用点
    onOpenLibrary: () -> Unit = {}
) {
    val ctx = LocalContext.current
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()

    // 半窗里改完聊天模式 / 回复风格，这一页的副标题要跟着变
    val uiVer = ChatPrefs.uiVersion
    val libVer = LocalPersonaStore.version

    var persona by remember { mutableStateOf<Api.Persona?>(null) }
    var msgCount by remember { mutableStateOf(0) }
    var knownDays by remember(pid) { mutableStateOf(1) }

    var showEdit by remember { mutableStateOf(false) }
    var editName by remember { mutableStateOf("") }
    var editPersona by remember { mutableStateOf("") }

    var showChatSettings by remember { mutableStateOf(false) }
    var showLogs by remember { mutableStateOf(false) }
    var confirmClear by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    // 2026-12-19：通话 / 音色 / 不定时打电话 / AI 工具权限（对齐 iOS 角色设置）
    var showMiniMax by remember { mutableStateOf(false) }
    var showVoicePick by remember { mutableStateOf(false) }
    var showAutoCall by remember { mutableStateOf(false) }
    var showAITools by remember { mutableStateOf(false) }

    // 主动唤醒：进页读一次本地落盘值（服务端没有 GET pref，只有 POST —— 见 Api.proactivePref）
    var proactiveOn by remember(pid) { mutableStateOf(ChatPrefs.proactiveOn(pid)) }

    var modelMap by remember { mutableStateOf(RoleSetModelInfo.cached()) }

    fun toast(msg: String) {
        android.widget.Toast.makeText(ctx, msg, android.widget.Toast.LENGTH_SHORT).show()
    }

    // 角色资料 + 消息条数（本地库 / 本地会话，不发网络）
    LaunchedEffect(pid, libVer) {
        val loaded = withContext(Dispatchers.IO) {
            val p = PersonaLib.localOf(pid)?.let { PersonaLib.toPersona(it) }
            val n = runCatching { Api.loadConv(pid).size }.getOrDefault(0)
            p to n
        }
        persona = loaded.first
        msgCount = loaded.second
    }

    // 认识天数：本地首次进这页时记一笔（云端没有这个数据，老用户从今天算起，不编历史）
    LaunchedEffect(pid) {
        knownDays = withContext(Dispatchers.IO) { firstSeenDays(ctx, pid) }
    }

    // 2026-12-12（Phase 2）：回前台重拉模型名字/计费口径（原 key `pid` 保留在后）。
    // 拉不到就保持空 map（= 不显示计费前缀），不清已有值。
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    // 模型名字 + 计费口径（/v1/llm/models 是公开接口；拿不到就不显示计费前缀）
    LaunchedEffect(syncEpoch, pid) {
        val fresh = withContext(Dispatchers.IO) { RoleSetModelInfo.load() }
        if (fresh.isNotEmpty()) modelMap = fresh
    }

    BackHandler {
        when {
            showLogs -> showLogs = false
            else -> onBack()
        }
    }

    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        AppBackdrop(Modifier.fillMaxSize())

        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            SubPageHeader(title = tr("角色设置"), onBack = onBack)

            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                Spacer(Modifier.height(6.dp))

                // ---------- 搜索聊天记录 ----------
                GlassSurface(
                    dark = dark,
                    modifier = Modifier.padding(horizontal = V2.gutter),
                    corner = 12.dp
                ) {
                    Row(
                        Modifier.fillMaxWidth()
                            .tapable { showLogs = true }
                            .padding(horizontal = 12.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_search), null,
                            tint = ink.copy(alpha = 0.45f),
                            modifier = Modifier.size(16.dp)
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(tr("搜索聊天记录"), fontSize = V2.sub, color = ink.copy(alpha = 0.5f))
                    }
                }

                Spacer(Modifier.height(12.dp))

                // ---------- 角色卡 ----------
                GlassSurface(
                    dark = dark,
                    modifier = Modifier.padding(horizontal = V2.gutter),
                    corner = 18.dp
                ) {
                    Row(
                        Modifier.fillMaxWidth().padding(14.dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        PersonaAvatar(
                            pid, persona?.avatar.orEmpty(), persona?.name.orEmpty(), 56.dp
                        )
                        Spacer(Modifier.width(12.dp))
                        Column(Modifier.weight(1f)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    persona?.name?.takeIf { it.isNotBlank() } ?: tr("这个角色"),
                                    fontSize = 17.sp, fontWeight = FontWeight.Bold, color = ink,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false)
                                )
                                Spacer(Modifier.width(6.dp))
                                Text(
                                    modelChipText(modelMap),
                                    fontSize = 10.5.sp, color = ink.copy(alpha = 0.5f),
                                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(ink.copy(alpha = 0.07f))
                                        .padding(horizontal = 6.dp, vertical = 2.dp)
                                )
                            }
                            val intro = persona?.tagline.orEmpty()
                                .replace("\n", " ").trim()
                            if (intro.isNotBlank()) {
                                Spacer(Modifier.height(4.dp))
                                Text(
                                    intro, fontSize = 11.5.sp, lineHeight = 16.sp,
                                    color = ink.copy(alpha = 0.5f),
                                    maxLines = 2, overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                        Spacer(Modifier.width(8.dp))
                        Text(
                            if (showEdit) tr("收起") else tr("编辑"),
                            fontSize = 12.sp, color = V2.accent,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(ink.copy(alpha = 0.05f))
                                .tapable {
                                    if (showEdit) {
                                        showEdit = false
                                    } else if (LocalPersonaStore.find(pid) == null) {
                                        // 本地库里没有这条（例如还没下载的角色）→ 交给完整编辑页
                                        onOpenPersona()
                                    } else {
                                        editName = persona?.name.orEmpty()
                                        editPersona = persona?.tagline.orEmpty()
                                        showEdit = true
                                    }
                                }
                                .padding(horizontal = 10.dp, vertical = 5.dp)
                        )
                    }
                }

                // ---------- 人设编辑（展开态）----------
                if (showEdit) {
                    Spacer(Modifier.height(10.dp))
                    GlassSurface(
                        dark = dark,
                        modifier = Modifier.padding(horizontal = V2.gutter),
                        corner = 18.dp
                    ) {
                        Column(Modifier.padding(14.dp)) {
                            Text(
                                tr("编辑人设"), fontSize = V2.sub, fontWeight = FontWeight.SemiBold
                            )
                            Spacer(Modifier.height(8.dp))
                            RoleSetFieldLabel(tr("名字"))
                            RoleSetFieldBox(
                                value = editName,
                                onValueChange = { editName = it },
                                placeholder = tr("它叫什么"),
                                singleLine = true,
                                minHeight = 22.dp
                            )
                            Spacer(Modifier.height(10.dp))
                            RoleSetFieldLabel(tr("人设设定（聊天时作为她的性格与说话方式）"))
                            RoleSetFieldBox(
                                value = editPersona,
                                onValueChange = { editPersona = it },
                                placeholder = tr("例如：外冷内热，说话带刺但会默默关心人"),
                                singleLine = false,
                                minHeight = 96.dp
                            )
                            Spacer(Modifier.height(12.dp))
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    tr("头像 · 说话风格"), fontSize = V2.micro,
                                    color = V2.accent,
                                    modifier = Modifier.tapable { onOpenPersona() }
                                )
                                Spacer(Modifier.weight(1f))
                                Text(
                                    tr("保存"),
                                    fontSize = V2.sub, fontWeight = FontWeight.Medium,
                                    color = Color.White,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(
                                            if (editName.trim().isEmpty()) ink.copy(alpha = 0.2f)
                                            else V2.accent
                                        )
                                        .tapable(enabled = editName.trim().isNotEmpty()) {
                                            val n = editName.trim()
                                            if (n.isEmpty()) return@tapable
                                            LocalPersonaStore.update(
                                                pid, name = n, persona = editPersona.trim()
                                            )
                                            showEdit = false
                                            toast(tr("已保存到本机"))
                                        }
                                        .padding(horizontal = 16.dp, vertical = 7.dp)
                                )
                            }
                            Spacer(Modifier.height(6.dp))
                            Text(
                                tr("只存在这台设备：不上传，也不会送审"),
                                fontSize = 10.sp, color = ink.copy(alpha = 0.42f)
                            )
                        }
                    }
                }

                Spacer(Modifier.height(12.dp))

                // ---------- 认识天数 / 消息 ----------
                GlassSurface(
                    dark = dark,
                    modifier = Modifier.padding(horizontal = V2.gutter),
                    corner = 18.dp
                ) {
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RoleSetStatCell(knownDays.toString(), tr("认识天数"), Modifier.weight(1f))
                        Box(
                            Modifier.width(1.dp).height(30.dp)
                                .background(ink.copy(alpha = 0.08f))
                        )
                        RoleSetStatCell(msgCount.toString(), tr("消息"), Modifier.weight(1f))
                    }
                }

                Spacer(Modifier.height(V2.sectionGap))

                // ---------- 常用 ----------
                RoleSetSectionTitle(tr("常用"))
                Column(Modifier.padding(horizontal = V2.gutter)) {
                    Row(Modifier.fillMaxWidth()) {
                        RoleSetEntryTile(
                            modifier = Modifier.weight(1f),
                            icon = R.drawable.ic_chat_mode,
                            tint = Color(0xFF6C7BC4),
                            title = tr("聊天模式"),
                            sub = remember(uiVer) {
                                if (ChatPrefs.outputStyle == "narrative") tr("内心 OS") else tr("普通")
                            },
                            onClick = { showChatSettings = true }
                        )
                        Spacer(Modifier.width(10.dp))
                        // 记忆中心：安卓还没有这页（后端有 /v1/context/*），做成禁用态，不做假入口
                        RoleSetEntryTile(
                            modifier = Modifier.weight(1f),
                            icon = R.drawable.ic_cpu,
                            tint = Color(0xFF48A88B),
                            title = tr("记忆中心"),
                            sub = tr("敬请期待"),
                            enabled = false
                        )
                    }
                    Spacer(Modifier.height(10.dp))
                    Row(Modifier.fillMaxWidth()) {
                        RoleSetEntryTile(
                            modifier = Modifier.weight(1f),
                            icon = R.drawable.ic_hourglass,
                            tint = Color(0xFFE8913F),
                            title = tr("对话历史"),
                            sub = tr("每轮模型与用量"),
                            onClick = { showLogs = true }
                        )
                        Spacer(Modifier.width(10.dp))
                        RoleSetProactiveTile(
                            modifier = Modifier.weight(1f),
                            on = proactiveOn,
                            onToggle = { want ->
                                if (Api.token() == null) {
                                    toast(tr("登录后才能开启"))
                                    return@RoleSetProactiveTile
                                }
                                proactiveOn = want
                                ChatPrefs.setProactiveOn(pid, want)
                                toast(if (want) tr("已开启：TA 会主动找你") else tr("已关闭主动唤醒"))
                                scope.launch {
                                    withContext(Dispatchers.IO) {
                                        runCatching { Api.proactivePref(want, pid) }
                                    }
                                }
                            }
                        )
                    }
                }

                Spacer(Modifier.height(V2.sectionGap))

                // ---------- 通话与工具（2026-12-19，对 iOS 2.0 角色设置）----------
                RoleSetSectionTitle(tr("通话与工具"))
                Column(Modifier.padding(horizontal = V2.gutter)) {
                    Row(Modifier.fillMaxWidth()) {
                        RoleSetEntryTile(
                            modifier = Modifier.weight(1f),
                            icon = R.drawable.ic_call_phone,
                            tint = Color(0xFF4C9A6A),
                            title = tr("语音通话 · MiniMax"),
                            sub = tr("API Key / 音色"),
                            onClick = { showMiniMax = true }
                        )
                        Spacer(Modifier.width(10.dp))
                        RoleSetEntryTile(
                            modifier = Modifier.weight(1f),
                            icon = R.drawable.ic_row_mic,
                            tint = Color(0xFF7C6BC4),
                            title = tr("声音"),
                            sub = tr("给 TA 选音色"),
                            onClick = { showVoicePick = true }
                        )
                    }
                    Spacer(Modifier.height(10.dp))
                    Row(Modifier.fillMaxWidth()) {
                        RoleSetEntryTile(
                            modifier = Modifier.weight(1f),
                            icon = R.drawable.ic_row_bell,
                            tint = Color(0xFFE8913F),
                            title = tr("不定时打电话"),
                            sub = tr("频率 / 时间段"),
                            onClick = { showAutoCall = true }
                        )
                        Spacer(Modifier.width(10.dp))
                        RoleSetEntryTile(
                            modifier = Modifier.weight(1f),
                            icon = R.drawable.ic_shield,
                            tint = Color(0xFF4B8BBE),
                            title = tr("AI 工具权限"),
                            sub = tr("12 项能力开关"),
                            onClick = { showAITools = true }
                        )
                    }
                }

                Spacer(Modifier.height(V2.sectionGap))

                // ---------- 设置 ----------
                RoleSetSectionTitle(tr("设置"))
                GlassSurface(
                    dark = dark,
                    modifier = Modifier.padding(horizontal = V2.gutter),
                    corner = 18.dp
                ) {
                    Column(Modifier.padding(horizontal = 14.dp)) {
                        RoleSetSettingRow(
                            icon = R.drawable.ic_hourglass,
                            title = tr("对话历史"),
                            chevron = true
                        ) { showLogs = true }
                        RoleSetDivider()
                        RoleSetSettingRow(
                            icon = null,
                            title = tr("清空聊天记录"),
                            chevron = false
                        ) { confirmClear = true }
                    }
                }

                Spacer(Modifier.height(10.dp))

                // ---------- 危险 ----------
                GlassSurface(
                    dark = dark,
                    modifier = Modifier.padding(horizontal = V2.gutter),
                    corner = 18.dp
                ) {
                    Row(
                        Modifier.fillMaxWidth()
                            .tapable { confirmDelete = true }
                            .padding(horizontal = 14.dp, vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            tr("删除好友"), fontSize = 14.sp, fontWeight = FontWeight.Medium,
                            color = V2.alert
                        )
                    }
                }

                Spacer(Modifier.height(34.dp))
            }
        }

        // 对话历史：内联渲染现有看板（不新增路由、不进 Screens.kt）
        if (showLogs) {
            ChatLogScreen(onBack = { showLogs = false })
        }
        // 2026-12-19：通话 / 音色 / 不定时打电话 / AI 工具权限（全屏覆盖）
        if (showMiniMax) MiniMaxVoiceScreen(onBack = { showMiniMax = false })
        if (showVoicePick) VoicePickScreen(pid, persona?.name.orEmpty(), onBack = { showVoicePick = false })
        if (showAutoCall) AutoCallScreen(onBack = { showAutoCall = false })
        if (showAITools) AIToolsScreen(onBack = { showAITools = false })
    }

    if (showChatSettings) {
        // 半窗已经实现了 普通/内心OS、时间感知、回复方式、记忆与情绪 —— 直接复用，不改它
        ChatSettingsSheet(
            pid = pid,
            onOpenPersona = { showChatSettings = false; onOpenPersona() },
            onClose = { showChatSettings = false }
        )
    }

    if (confirmClear) {
        val name = persona?.name?.takeIf { it.isNotBlank() } ?: tr("这个角色")
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            title = { Text(tr("清空聊天记录")) },
            text = {
                Text(
                    tr("将清空与「%s」在本机的全部聊天记录，此操作不可恢复。", name),
                    fontSize = V2.sub, lineHeight = 20.sp
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmClear = false
                    Api.clearConv(pid)
                    msgCount = 0
                    toast(tr("已清空本机聊天记录"))
                }) { Text(tr("清空"), color = V2.alert) }
            },
            dismissButton = {
                TextButton(onClick = { confirmClear = false }) { Text(tr("取消")) }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }

    if (confirmDelete) {
        val name = persona?.name?.takeIf { it.isNotBlank() } ?: tr("这个角色")
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text(tr("删除好友")) },
            text = {
                Text(
                    tr("将从本机删除「%s」这个角色，聊天记录一并清除，不可恢复。", name),
                    fontSize = V2.sub, lineHeight = 20.sp
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmDelete = false
                    // 2026-12-12：删角色要连云端那份会话一起删，否则重装/恢复时又回来
                    Api.deleteConv(pid)
                    runCatching { AvatarStore.reset(pid) }
                    LocalPersonaStore.remove(pid)
                    msgCount = 0
                    toast(tr("已删除「%s」", name))
                    onBack()
                }) { Text(tr("删除"), color = V2.alert) }
            },
            dismissButton = {
                TextButton(onClick = { confirmDelete = false }) { Text(tr("取消")) }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }
}

// ---------------------------------------------------------------- 数据

/**
 * 认识天数：本地**首次**打开这个角色页时记一笔时间戳。
 *
 * 云端没有「第一次认识」的数据，老用户第一次进新页面就从今天起算 ——
 * 不编造历史天数（跟 iOS 的 `aevisFirstSeen_<pid>` 同一个口径）。
 */
private fun firstSeenDays(ctx: android.content.Context, pid: String): Int {
    val sp = ctx.getSharedPreferences("aevis_persona_first_seen", android.content.Context.MODE_PRIVATE)
    val key = "aevisFirstSeen_$pid"
    var ts = sp.getLong(key, 0L)
    if (ts <= 0L) {
        ts = System.currentTimeMillis()
        runCatching { sp.edit().putLong(key, ts).apply() }
    }
    val days = (System.currentTimeMillis() - ts) / 86_400_000L
    return (days + 1L).toInt().coerceAtLeast(1)
}

/**
 * 角色卡上的模型胶囊：`【按次】模型名`。
 *
 * 模型 id 取当前生效的那一个（安卓只有全局 [ModelPrefs]，没有按角色分存）。
 * 名字优先用服务端 label，计费口径取 `/v1/llm/models` 的 `billing`
 * （`per_call` → 按次 / `per_token` → 按量）。拿不到就只写名字，
 * **不猜**一个计费方式上去。
 */
private fun modelChipText(models: Map<String, Pair<String, String>>): String {
    val id = runCatching { ModelPrefs.current() }.getOrDefault("")
    if (id.isBlank()) return tr("跟随服务器默认")
    val meta = models[id]
    val name = meta?.first?.takeIf { it.isNotBlank() }
        ?: runCatching { Api.shortLabel(id) }.getOrDefault(id)
        .takeIf { it.isNotBlank() }
        ?: return tr("跟随服务器默认")
    val tag = when (meta?.second) {
        "per_token" -> tr("按量")
        "per_call" -> tr("按次")
        else -> ""
    }
    return if (tag.isBlank()) name else "【$tag】$name"
}

/**
 * 模型清单（id → label, billing），进程内缓存 10 分钟。
 *
 * 为什么不复用 `Api.modelList()`：它把 `billing` 丢掉了（`ModelInfo` 没有这个字段），
 * 而 `data/Api.kt` 这次**不允许改**（另一个工程师在改广场，会冲突）。
 * 这里只读公开接口 `/v1/llm/models`，失败就当没有 —— 不阻断页面。
 */
private object RoleSetModelInfo {
    private const val TTL_MS = 10 * 60 * 1000L

    @Volatile private var at = 0L
    @Volatile private var map: Map<String, Pair<String, String>> = emptyMap()

    fun cached(): Map<String, Pair<String, String>> = map

    fun load(): Map<String, Pair<String, String>> {
        val now = System.currentTimeMillis()
        if (map.isNotEmpty() && now - at < TTL_MS) return map
        val fresh = fetch()
        if (fresh.isNotEmpty()) {
            at = now
            map = fresh
        }
        return map
    }

    /** 返回 id → (label, billing)。任何异常都返回空表。*/
    private fun fetch(): Map<String, Pair<String, String>> {
        val out = HashMap<String, Pair<String, String>>()
        runCatching {
            val base = Api.baseUrl().trimEnd('/')
            val conn = (java.net.URL("$base/v1/llm/models").openConnection()
                as java.net.HttpURLConnection).apply {
                connectTimeout = 4000
                readTimeout = 4000
                requestMethod = "GET"
            }
            val text = try {
                conn.inputStream.bufferedReader().use { it.readText() }
            } finally {
                runCatching { conn.disconnect() }
            }
            val j = org.json.JSONObject(text)
            val d = j.optJSONObject("data") ?: j
            val arr = d.optJSONArray("models") ?: d.optJSONArray("rows") ?: return@runCatching
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val id = o.optString("id").ifBlank { o.optString("model") }
                if (id.isBlank()) continue
                val label = o.optString("label").ifBlank { o.optString("name") }
                out[id] = label to o.optString("billing")
            }
        }
        return out
    }
}

// ---------------------------------------------------------------- 小组件

@Composable
private fun RoleSetSectionTitle(text: String) {
    Text(
        text, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f),
        modifier = Modifier.padding(horizontal = V2.gutter, vertical = 8.dp)
    )
}

@Composable
private fun RoleSetStatCell(value: String, label: String, modifier: Modifier = Modifier) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(value, fontSize = 18.sp, fontWeight = FontWeight.Bold, color = ink)
        Spacer(Modifier.height(3.dp))
        Text(label, fontSize = 11.sp, color = ink.copy(alpha = 0.45f))
    }
}

@Composable
private fun RoleSetDivider() {
    Box(
        Modifier.fillMaxWidth().height(0.7.dp)
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.07f))
    )
}

/** 常用 2×2 里的一格。`enabled = false` 用来表达「这功能还没做」，不做假跳转。*/
@Composable
private fun RoleSetEntryTile(
    modifier: Modifier = Modifier,
    @DrawableRes icon: Int,
    tint: Color,
    title: String,
    sub: String,
    enabled: Boolean = true,
    onClick: (() -> Unit)? = null
) {
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val a = if (enabled) 1f else 0.45f
    GlassSurface(dark = dark, modifier = modifier, corner = 18.dp) {
        Column(
            Modifier.fillMaxWidth()
                .tapable(enabled = enabled && onClick != null) { onClick?.invoke() }
                .padding(12.dp)
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.size(28.dp).clip(squircle(9.dp))
                        .background(tint.copy(alpha = 0.12f * a)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        painterResource(icon), null,
                        tint = tint.copy(alpha = a),
                        modifier = Modifier.size(15.dp)
                    )
                }
                Spacer(Modifier.weight(1f))
                Icon(
                    painterResource(R.drawable.ic_chevron), null,
                    tint = ink.copy(alpha = 0.25f * a),
                    modifier = Modifier.size(12.dp)
                )
            }
            Spacer(Modifier.height(8.dp))
            Text(
                title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
                color = ink.copy(alpha = a), maxLines = 1, overflow = TextOverflow.Ellipsis
            )
            Spacer(Modifier.height(2.dp))
            Text(
                sub, fontSize = 10.5.sp, color = ink.copy(alpha = 0.45f * a),
                maxLines = 1, overflow = TextOverflow.Ellipsis
            )
        }
    }
}

/** 主动唤醒格：自带小开关，点格子或点开关都是同一个动作。*/
@Composable
private fun RoleSetProactiveTile(
    modifier: Modifier = Modifier,
    on: Boolean,
    onToggle: (Boolean) -> Unit
) {
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val tint = Color(0xFFC9743F)
    GlassSurface(dark = dark, modifier = modifier, corner = 18.dp) {
        Column(
            Modifier.fillMaxWidth()
                .tapable { onToggle(!on) }
                .padding(12.dp)
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.size(28.dp).clip(squircle(9.dp))
                        .background(tint.copy(alpha = 0.12f)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        painterResource(R.drawable.ic_bell), null,
                        tint = tint, modifier = Modifier.size(15.dp)
                    )
                }
                Spacer(Modifier.weight(1f))
                RoleSetSmallSwitch(on = on, onChange = onToggle)
            }
            Spacer(Modifier.height(8.dp))
            Text(
                tr("主动唤醒"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
                color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis
            )
            Spacer(Modifier.height(2.dp))
            Text(
                if (on) tr("TA 会主动找你") else tr("TA 会自己来找你"),
                fontSize = 10.5.sp, color = ink.copy(alpha = 0.45f),
                maxLines = 1, overflow = TextOverflow.Ellipsis
            )
        }
    }
}

/**
 * 38×22 的小开关。
 *
 * 不用 Material 的 [androidx.compose.material3.Switch]：它 52×32 的半窗尺寸塞进
 * 118dp 宽的格子里会把整格撑高，跟参考图的比例也对不上。
 */
@Composable
private fun RoleSetSmallSwitch(on: Boolean, onChange: (Boolean) -> Unit) {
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

/** 设置区的一行。`icon = null` 时只写标题（没有语义对的图标就不硬塞一个）。*/
@Composable
private fun RoleSetSettingRow(
    @DrawableRes icon: Int?,
    title: String,
    chevron: Boolean,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (icon != null) {
            Icon(
                painterResource(icon), null,
                tint = ink.copy(alpha = 0.8f),
                modifier = Modifier.size(16.dp)
            )
            Spacer(Modifier.width(10.dp))
        }
        Text(title, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = ink)
        Spacer(Modifier.weight(1f))
        if (chevron) {
            Icon(
                painterResource(R.drawable.ic_chevron), null,
                tint = ink.copy(alpha = 0.25f),
                modifier = Modifier.size(12.dp)
            )
        }
    }
}

/** 表单小标题（跟 PersonaEditScreen 的 FieldLabel 同观感，这里是本地私有的）。*/
@Composable
private fun RoleSetFieldLabel(text: String) {
    Text(
        text, fontSize = 10.5.sp,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.42f),
        modifier = Modifier.padding(bottom = 6.dp)
    )
}

/**
 * 表单输入框：`BasicTextField` + 浅底圆角（不用 OutlinedTextField ——
 * 那套 Material 边框/浮动标签一眼就是安卓原生表单，跟 V2 不搭）。
 */
@Composable
private fun RoleSetFieldBox(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    singleLine: Boolean,
    minHeight: Dp
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.fillMaxWidth()
            .clip(squircle(12.dp))
            .background(ink.copy(alpha = 0.05f))
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = singleLine,
            textStyle = TextStyle(fontSize = V2.sub, color = ink),
            cursorBrush = SolidColor(V2.accent),
            modifier = Modifier.fillMaxWidth()
                .then(if (singleLine) Modifier.heightIn(min = minHeight) else Modifier.height(minHeight)),
            decorationBox = { inner ->
                Box {
                    if (value.isEmpty()) {
                        Text(placeholder, fontSize = V2.sub, color = ink.copy(alpha = 0.3f))
                    }
                    inner()
                }
            }
        )
    }
}
