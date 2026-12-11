package com.aevis.android.ui

import android.Manifest
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitEachGesture
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.scaleIn
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.aevis.android.R
import com.aevis.android.core.BackgroundStore
import com.aevis.android.core.ChatPrefs
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

/**
 * 聊天页（2026-11-29 第 5 版：按 iOS `ChatView.swift` 重做）。
 *
 * 这一版不是调色，是整页重做：
 * - 顶部栏：iOS inline 样式（返回 / 三点在左，标题居中，状态小字）。
 * - 消息：连续圆角玻璃气泡、双方头像按设置显示、字体/括号变浅按角色设置生效。
 * - 滚动：只有贴底时才跟随新消息，翻历史时不拽回；保留"加载更早"横幅。
 * - 底部：悬浮胶囊输入栏（22 连续圆角、白 0.72）、猫咪标记、麦克风=语音输入、
 *   加号=表情包半窗；不再是贴边的工具栏。
 * - 菜单：三点改成半窗，跟 iOS `ConvMenuSheet` 一致。
 *
 * 发送链路（Api.chat / 拆条 / 人设 system prompt）保持不动，只换皮和交互壳。
 */

internal fun chatAnnotated(
    text: String,
    normal: Color,
    dim: Color,
    visibleLen: Int = -1,
    dimEnabled: Boolean = true
): AnnotatedString {
    val limit = if (visibleLen >= 0) minOf(visibleLen, text.length) else text.length
    return buildAnnotatedString {
        var depth = 0
        for (i in 0 until limit) {
            val c = text[i]
            when (c) {
                '（', '(', '【', '[' -> {
                    depth++
                    withStyle(SpanStyle(color = if (dimEnabled) dim else normal)) { append(c) }
                }
                '）', ')', '】', ']' -> {
                    withStyle(SpanStyle(color = if (dimEnabled) dim else normal)) { append(c) }
                    if (depth > 0) depth--
                }
                else -> {
                    val useDim = dimEnabled && depth > 0
                    withStyle(SpanStyle(color = if (useDim) dim else normal)) { append(c) }
                }
            }
        }
    }
}

internal fun loadMemes(ctx: android.content.Context): List<String> = emptyList()
internal fun appendMemes(list: List<String>): String = ""
internal fun statusOf(pid: Long, kind: Int): String = ""

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChatScreen(
    pid: String,
    onBack: () -> Unit,
    onOpenRoleSet: (String) -> Unit = {},
    onOpenPersona: (String) -> Unit = {},
    onOpenLook: (String) -> Unit = {},
    onOpenDiary: (String) -> Unit = {},
    onOpenModels: (String) -> Unit = {}
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current

    // 1.1.120：人设改完（改名 / 换头像 / 改正文）要**立刻**反映到聊天页标题和头像 ——
    // LocalPersonaStore 是 SharedPreferences，不订阅 version 就一直是进来那一刻的旧值。
    val personaVer = LocalPersonaStore.version
    val persona = remember(pid, personaVer) {
        runCatching { LocalPersonaStore.find(pid) }.getOrNull()
    }
    val charName = persona?.name.orEmpty()
    val charAvatar = persona?.avatar.orEmpty()

    // 1.1.120：进聊天页就后台预热「城市 / 天气」（≤2s 硬超时，失败不影响任何功能）
    LaunchedEffect(pid) {
        withContext(Dispatchers.IO) { com.aevis.android.core.RealityEnv.refreshIfStale() }
    }

    var msgs by remember(pid) { mutableStateOf<List<Api.Msg>>(emptyList()) }
    var input by remember(pid) { mutableStateOf("") }
    var sending by remember(pid) { mutableStateOf(false) }
    var err by remember(pid) { mutableStateOf("") }
    var loaded by remember(pid) { mutableStateOf(false) }
    var scrollTick by remember(pid) { mutableIntStateOf(0) }
    var moreOpen by remember(pid) { mutableStateOf(false) }
    var stickerOpen by remember(pid) { mutableStateOf(false) }
    var packs by remember(pid) { mutableStateOf<List<Api.EmojiPack>>(emptyList()) }
    var speechHint by remember(pid) { mutableStateOf("") }
    var listening by remember(pid) { mutableStateOf(false) }

    // 角色级外观设置：uiVersion 变了就重组，设置页改完返回立刻生效。
    val uiVer = ChatPrefs.uiVersion
    val fontSp = remember(pid, uiVer) { ChatPrefs.msgFontSpOf(pid) }
    val lineSp = remember(pid, uiVer) { ChatPrefs.msgLineSpOf(pid) }
    val annotDim = remember(pid, uiVer) { ChatPrefs.annotDimOf(pid) }
    val avatarMode = remember(pid, uiVer) { ChatPrefs.avatarModeOf(pid) }
    val enterSend = remember(pid, uiVer) { ChatPrefs.enterSendOf(pid) }
    val showStatus = remember(pid, uiVer) { ChatPrefs.showReplyStatusOf(pid) }
    val bubbleStyle = ChatPrefs.bubbleStyle.coerceIn(0, 2)
    val avatarSize = ChatPrefs.avatarSize.dp.coerceIn(28.dp, 48.dp)
    val bubbleGap = ChatPrefs.gap.dp
    val widthPct = ChatPrefs.bubbleWidthPct / 100f
    // 逐字气泡（2026-12-11）：设置页的「逐字显示 / 逐字速度」以前没有任何消费者，
    // 现役聊天页必须订阅 uiVersion 才能改完返回立刻生效（setter 已补 ++）。
    val typewriterOn = remember(uiVer) { ChatPrefs.typewriter }
    val typeStepMs = remember(uiVer) { ChatPrefs.typeSpeedMs().coerceAtLeast(1L) }

    val dark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    val ink = if (dark) Color(0xFFF2F1EC) else Color(0xFF1C2231)
    val dimInk = ink.copy(alpha = 0.55f)
    val accent = if (dark) V2.accentDark else V2.accent
    val glassFill = if (dark) Color(0xFF232630).copy(alpha = 0.72f) else Color.White.copy(alpha = 0.72f)
    val veil = if (dark) Color.Black.copy(alpha = 0.28f) else Color.White.copy(alpha = 0.32f)

    // 气泡：iOS 浅色双方都是白玻璃；深色才分深靛蓝 / 深灰。用户自定义色优先。
    fun bubbleFill(mine: Boolean): Color {
        val custom = if (mine) ChatPrefs.mineBubble else ChatPrefs.aiBubble
        if (mine && custom != 0xFF9B8AF0.toInt()) return Color(custom)
        if (!mine && custom != 0) return Color(custom)
        return when {
            mine && dark -> Color(0xFF2E3A57).copy(alpha = 0.68f)
            mine -> Color.White.copy(alpha = 0.70f)
            dark -> Color(0xFF232630).copy(alpha = 0.62f)
            else -> Color.White.copy(alpha = 0.70f)
        }
    }
    val bubbleText = if (dark) Color(0xFFF2F1EC) else Color(0xFF1C2231)

    // ---------- 语音两步式（2026-12-04，照 iOS 交互）----------
    // 点 mic 切模式 → 输入框整块换成「按住 说话」→ 只有在这个大按钮上长按才开录；
    // 松手 <1s 丢弃 / 上滑 >60dp 丢弃；转文字只填输入框，**不自动发送**。
    var voiceMode by remember { mutableStateOf(false) }
    var holding by remember { mutableStateOf(false) }
    var cancelZone by remember { mutableStateOf(false) }
    var holdAt by remember { mutableStateOf(0L) }

    // 语音输入（Android 侧对标 iOS SpeechInput：结果写进输入框，不自动发送）。
    val speech = remember {
        AndroidSpeech(
            ctx,
            onText = { input = it },
            onState = { active, hint ->
                listening = active
                speechHint = hint
            },
            onRestore = { input = it }
        )
    }
    val micPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) speech.start(input) else speechHint = "未授权麦克风，无法语音输入"
    }
    DisposableEffect(Unit) { onDispose { speech.destroy() } }

    // 1.1.120：头像统一从 PersonaAvatar.personaAvatarUrl 解析（本地文件 → 本地头像库 → 远程），
    // 不再各写一套「startsWith("/") 就当本地文件」。远程图这里只留空（气泡用首字兜底），
    // 跟以前的行为一致，但本地/头像库两张一定能显示。
    val charAvatarUrl = remember(pid, personaVer) {
        personaAvatarUrl(pid, charAvatar)
    }
    val avatarBmp = remember(charAvatarUrl) {
        runCatching {
            if (charAvatarUrl.isNotBlank() && isLocalFile(charAvatarUrl))
                BitmapFactory.decodeFile(File(localImagePath(charAvatarUrl)).absolutePath)
            else null
        }.getOrNull()
    }

    // 悬浮窗（2026-12-05）：记住「最近打开的会话」，浮窗点开就接着这个聊。
    // `convExternalTick` 是浮窗写盘后自增的，这里订阅它 —— 浮窗聊完回到 App，
    // 已打开的聊天页会重新读盘，不会出现「浮窗里有、主界面没有」。
    LaunchedEffect(pid, Api.convExternalTick.intValue) {
        com.aevis.android.core.OverlayChat.lastPid = pid
        msgs = withContext(Dispatchers.IO) { runCatching { Api.loadConv(pid) }.getOrDefault(emptyList()) }
        loaded = true
    }

    val listState = rememberLazyListState()
    // 分页渲染：数据层仍全量，只控制画多少条（长会话不卡）。
    var shown by remember(pid) { mutableIntStateOf(80) }
    val render = remember(msgs, shown) {
        if (msgs.size <= shown) msgs else msgs.takeLast(shown)
    }
    var lastAuto by remember(pid) { mutableIntStateOf(-1) }
    LaunchedEffect(listState) {
        snapshotFlow { listState.firstVisibleItemIndex }.collect { idx ->
            if (idx <= 2 && msgs.size > shown && lastAuto != shown) {
                lastAuto = shown
                shown = minOf(shown + 200, msgs.size)
            }
        }
    }

    // 微信式贴底跟随：用户上翻看历史时不拽回底部。
    // 2026-11-29 修复"默认不在最底下"：空列表/首次布局时 layoutInfo 的
    // lastOrNull() 为 null、totalItemsCount 为 0，会被误判成"不在底"→ stickBottom=false。
    // 2026-11-29 二修（1.1.106）：1.1.105 把 stickBottom 放进 LaunchedEffect 的 key，
    // 而 snapshotFlow 又持续写它 → effect 自激重启；再叠加 animateScrollToItem 被
    // runCatching 吞掉 CancellationException，进聊天会瞬间堆积协程导致闪退。
    // 现在：stickBottom 只由 snapshotFlow 维护，**不作为 effect key**；滚动一律用
    // 瞬间 scrollToItem（无动画、无取消异常），彻底断开自激环。
    var stickBottom by remember(pid) { mutableStateOf(true) }
    LaunchedEffect(listState) {
        snapshotFlow {
            val li = listState.layoutInfo
            if (li.totalItemsCount == 0 || li.visibleItemsInfo.isEmpty()) true
            else li.visibleItemsInfo.lastOrNull()?.index == li.totalItemsCount - 1
        }.collect { stickBottom = it }
    }
    LaunchedEffect(loaded, render.size, scrollTick) {
        if (loaded && render.isNotEmpty() && stickBottom) {
            val extra = if (msgs.size > shown) 1 else 0
            val target = (render.size - 1 + extra).coerceAtLeast(0)
            runCatching { listState.scrollToItem(target) }
        }
    }

    fun pushOut(text: String) {
        val after = msgs + Api.Msg("assistant", text)
        msgs = after
        Api.saveConv(pid, after)
        scrollTick++
    }

    val pickImage = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val path = withContext(Dispatchers.IO) { runCatching { Api.uploadImage(ctx, uri) }.getOrNull() }
            if (path.isNullOrBlank()) {
                err = "图片上传失败"
            } else {
                val after = msgs + Api.Msg("user", "[图片]", img = path)
                msgs = after
                Api.saveConv(pid, after)
                stickBottom = true
                scrollTick++
            }
        }
    }

    fun sendText(raw: String) {
        val text = raw.trim()
        if (text.isEmpty() || sending) return
        input = ""
        err = ""
        focus.clearFocus()
        stickBottom = true
        val withUser = msgs + Api.Msg("user", text)
        msgs = withUser
        Api.saveConv(pid, withUser)
        scrollTick++
        sending = true
        scope.launch {
            val isOs = ChatPrefs.chatMode == 1
            val sys = buildString {
                if (charName.isNotBlank()) appendLine("你叫$charName。")
                val pText = persona?.persona.orEmpty()
                if (pText.isNotBlank()) appendLine("你的人设：" + pText.take(2000))
                // 1.1.120：城市/天气/时间注入。人设**在后面接**，别覆盖人设；
                // RealityEnv 只读缓存（后台线程预热），这一行不会发请求、不会拖慢发送。
                val env = com.aevis.android.core.RealityEnv.envText()
                if (env.isNotBlank()) appendLine(env)
                if (isOs) {
                    appendLine("【内心 OS 模式】这一轮只写一段内心独白，200-600 字；可以用括号写动作神态；不分条、不加小标题。")
                } else {
                    appendLine("【微信聊天模式】每条不超过 15 字；一次发 3-5 条，情绪起来 6-8 条；每条之间用换行分开；不要用括号写动作。")
                }
                appendLine("【状态标记】回复最后单独一行输出 [[状态]]两到六个字，用户看不到。")
            }
            // 2026-12-05：聊天页是**唯一**允许带 tools 的入口（AI 操控手机）。
            // 开关没开 / 无障碍没连时，Api.chat 内部会自己忽略这个参数。
            val reply = withContext(Dispatchers.IO) {
                Api.chat("deepseek-flash", withUser.takeLast(20), sys, allowTools = true)
            }
            if (reply.isNullOrBlank()) {
                err = Api.lastChatError.ifBlank { "发送失败，可点右侧重发" }
                sending = false
                return@launch
            }
            val clean = reply.replace(Regex("\\[\\[状态\\]\\].*"), "").trim()
            val parts = if (isOs) listOf(clean) else {
                val byLine = splitReply(clean, "。！？～")
                if (byLine.size <= 1 && clean.length > 24) {
                    val cut = splitByPunct(clean, "。！？…").map { it.trim() }.filter { it.isNotEmpty() }
                    if (cut.size >= 2) cut.take(4) else byLine
                } else byLine
            }
            parts.forEachIndexed { i, part ->
                if (i > 0) delay(if (part.length > 40) 900L else 620L)
                pushOut(part)
            }
            sending = false
        }
    }

    fun send() { sendText(input.trim()) }

    fun resend() {
        val idx = msgs.indexOfLast { it.role == "user" }
        if (idx < 0) return
        val text = msgs[idx].content
        msgs = msgs.take(idx)
        Api.saveConv(pid, msgs)
        sendText(text)
    }

    fun sendSticker(url: String) {
        val after = msgs + Api.Msg("user", "[表情]", img = url)
        msgs = after
        Api.saveConv(pid, after)
        stickBottom = true
        scrollTick++
    }

    LaunchedEffect(stickerOpen) {
        if (stickerOpen && packs.isEmpty()) {
            packs = withContext(Dispatchers.IO) { runCatching { Api.emojiPacks() }.getOrDefault(emptyList()) }
        }
    }

    val screenW = LocalConfiguration.current.screenWidthDp.dp
    val maxBubble = (screenW * widthPct - avatarSize - bubbleGap - 16.dp).coerceAtLeast(160.dp)
    val bubbleShape = when (bubbleStyle) {
        1 -> RoundedCornerShape(8.dp)
        2 -> RoundedCornerShape(3.dp)
        else -> squircle(V2.bubbleRadius)
    }

    Box(Modifier.fillMaxSize()) {
        BackgroundStore.renderBg(
            ctx, ChatPrefs.bgKind, ChatPrefs.bgPreset,
            ChatPrefs.bgBlur, ChatPrefs.bgDim, ChatPrefs.bgVersion
        )
        // iOS veilChat：轻白膜/黑膜压住花哨背景，文字靠气泡承载。
        Box(Modifier.fillMaxSize().background(veil))

        Column(Modifier.fillMaxSize().statusBarsPadding().imePadding()) {
            // ── 顶部栏（2026-11-29：三点 + 日记一并挪到右上角） ─────────────
            // 左边只留返回；标题居中；日记 + 三点并排在右，跟 iOS 右上角口径一致。
            Box(Modifier.fillMaxWidth().height(56.dp)) {
                Box(Modifier.align(Alignment.CenterStart).padding(start = 8.dp)) {
                    CircleIcon(R.drawable.ic_chevron, accent, rotate = 180f, onClick = onBack)
                }
                Column(
                    Modifier.align(Alignment.Center).padding(horizontal = 100.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Text(
                        charName.ifBlank { "聊天" }, fontSize = V2.title,
                        fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1
                    )
                    if (showStatus) {
                        Text(
                            if (sending) "正在输入…" else "在线 · 上下文 ${ChatPrefs.ctxWindow} 条",
                            fontSize = V2.micro, color = if (sending) accent else dimInk, maxLines = 1
                        )
                    }
                }
                Row(
                    Modifier.align(Alignment.CenterEnd).padding(end = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    CircleIcon(R.drawable.ic_diary, accent) { onOpenDiary(pid) }
                    Spacer(Modifier.width(4.dp))
                    CircleIcon(R.drawable.ic_menu, accent) { moreOpen = true }
                }
            }

            AnimatedVisibility(
                visible = err.isNotBlank(),
                enter = fadeIn(tween(180)) + expandVertically(),
                exit = fadeOut(tween(140)) + shrinkVertically()
            ) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(err, fontSize = V2.tiny, color = V2.alert, modifier = Modifier.weight(1f))
                    Text(
                        "重发", fontSize = V2.tiny, color = accent,
                        modifier = Modifier.tapable { resend() }
                    )
                }
            }

            // ── 消息列表 ──────────────────────────────────────────────────
            // 已"弹"过的消息。`Api.Msg` **没有 id 字段**（只有 role/content/who/img/skip/quote），
            // 所以这里用「在 msgs 里的绝对下标」当身份：列表只在末尾追加
            // （`resend` 会截断重发，属于可接受的例外），下标是稳定的。
            // 首帧把已有下标全塞进去，之后只有新出现的下标才播进场动效；
            // 滚动出屏再回来（重新 compose）时命中集合，一帧都不播。
            val renderOffset = msgs.size - render.size
            val poppedIds = remember { msgs.indices.mapTo(mutableSetOf<Int>()) { it } }
            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (msgs.size > shown) {
                    item(key = "loadMore") {
                        Row(
                            Modifier.fillMaxWidth().clip(squircle(14.dp))
                                .background(glassFill)
                                .tapable {
                                    val added = minOf(200, msgs.size - shown)
                                    val keepIdx = listState.firstVisibleItemIndex
                                    val keepOff = listState.firstVisibleItemScrollOffset
                                    shown += added
                                    stickBottom = false
                                    scope.launch {
                                        runCatching { listState.scrollToItem(keepIdx + added + 1, keepOff) }
                                    }
                                }
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text("已显示最近 $shown 条 / 共 ${msgs.size} 条", fontSize = V2.tiny, color = dimInk)
                            Spacer(Modifier.weight(1f))
                            Text("加载更早", fontSize = V2.tiny, color = accent)
                        }
                    }
                }
                itemsIndexed(render) { index, m ->
                    val mine = m.role == "user"
                    // 只有"第一次见到这个下标"才弹：`add` 返回 true 表示新插入。
                    // `render` 是 `msgs.takeLast(shown)` 的切片，所以要加上 `renderOffset`
                    // 才是 msgs 里的绝对下标。历史消息首帧已预置 → add 返回 false；
                    // 滚动把它们移出再移回（重新 compose）时同样返回 false。
                    val absIndex = renderOffset + index
                    val isNew = remember(absIndex) { poppedIds.add(absIndex) }
                    // 逐字气泡：只对「新到的 AI 回复」生效，历史消息一次性画全。
                    // visibleLen = -1 表示不截断（chatAnnotated 的既有语义）。
                    val animateTyping = isNew && !mine && m.img.isBlank() &&
                        typewriterOn && m.content.isNotBlank()
                    var visibleLen by remember(absIndex) {
                        mutableIntStateOf(if (animateTyping) 0 else -1)
                    }
                    LaunchedEffect(absIndex, animateTyping, typeStepMs, m.content) {
                        if (!animateTyping) {
                            visibleLen = -1
                            return@LaunchedEffect
                        }
                        var n = 0
                        while (n < m.content.length) {
                            delay(typeStepMs)
                            n++
                            visibleLen = n
                            // 气泡长高时继续贴底，否则逐字会把最后一条顶出屏幕。
                            if (stickBottom) {
                                val last = listState.layoutInfo.totalItemsCount - 1
                                if (last >= 0) runCatching { listState.scrollToItem(last) }
                            }
                        }
                    }
                    val showAvatar = when {
                        mine -> avatarMode == 0
                        else -> avatarMode != 2
                    }
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = if (mine) Arrangement.End else Arrangement.Start,
                        verticalAlignment = Alignment.Top
                    ) {
                        if (!mine && showAvatar) {
                            Avatar(avatarBmp, charName, avatarSize)
                            Spacer(Modifier.width(bubbleGap))
                        }
                        if (mine) Spacer(Modifier.weight(1f, fill = false).widthIn(min = 24.dp))
                        // 气泡弹跳进场（2026-12-03）：只有新到/新发的那条 animate=true，
                        // 滚动复用重新 compose 时 animate=false，不会重复弹。
                        BubblePopIn(animate = isNew) {
                            Box(
                                Modifier.widthIn(max = maxBubble)
                                    .clip(bubbleShape)
                                    .background(bubbleFill(mine))
                                    .padding(horizontal = 12.dp, vertical = 9.dp)
                            ) {
                                if (m.img.isNotBlank()) {
                                    EmojiImage(
                                        url = m.img,
                                        modifier = Modifier.size(120.dp),
                                        radius = V2.bubbleRadius
                                    )
                                } else {
                                    Text(
                                        text = chatAnnotated(
                                            m.content, bubbleText, dimInk,
                                            visibleLen = visibleLen,
                                            dimEnabled = annotDim
                                        ),
                                        fontSize = fontSp.sp, lineHeight = lineSp.sp
                                    )
                                }
                            }
                        }
                        if (mine) {
                            Spacer(Modifier.width(bubbleGap))
                            if (showAvatar) MeBubbleAvatar(avatarSize)
                        } else {
                            Spacer(Modifier.weight(1f, fill = false).widthIn(min = 24.dp))
                        }
                    }
                }
                if (sending) {
                    item(key = "typing") {
                        Text(
                            "正在输入…", fontSize = V2.tiny, color = dimInk,
                            modifier = Modifier.padding(start = 14.dp)
                        )
                    }
                }
            }

            // ── 底部悬浮输入栏 ────────────────────────────────────────────
            AnimatedVisibility(
                visible = speechHint.isNotBlank(),
                enter = fadeIn(tween(180)) + expandVertically(),
                exit = fadeOut(tween(140)) + shrinkVertically()
            ) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 3.dp)
                        .clip(squircle(12.dp)).background(glassFill)
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        speechHint, fontSize = V2.tiny,
                        color = if (listening) accent else V2.alert,
                        modifier = Modifier.weight(1f)
                    )
                }
            }

            Column(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp)
                    .navigationBarsPadding()
            ) {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 48.dp)
                        .clip(squircle(22.dp)).background(glassFill)
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Box(
                        Modifier.size(26.dp), contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_cat_line), contentDescription = null,
                            tint = accent, modifier = Modifier.size(22.dp)
                        )
                    }
                    Spacer(Modifier.width(8.dp))
                    if (!voiceMode) {
                    Box(Modifier.weight(1f).heightIn(min = 30.dp), contentAlignment = Alignment.CenterStart) {
                        if (input.isEmpty()) {
                            Text(if (listening) "正在听你说…" else "发消息", fontSize = V2.body, color = dimInk.copy(alpha = 0.7f))
                        }
                        BasicTextField(
                            value = input,
                            onValueChange = { input = it },
                            enabled = !listening,
                            singleLine = enterSend,
                            maxLines = if (enterSend) 1 else 4,
                            textStyle = TextStyle(fontSize = V2.body, color = ink),
                            keyboardActions = KeyboardActions(onDone = { if (enterSend) send() }),
                            keyboardOptions = KeyboardOptions(
                                imeAction = if (enterSend) ImeAction.Done else ImeAction.Default
                            ),
                            modifier = Modifier.fillMaxWidth()
                        )
                    }
                    Spacer(Modifier.width(6.dp))
                    if (input.trim().isNotBlank()) {
                        InputCircle(accent) { send() }
                    } else {
                        // 2026-12-04：点一下只切模式，不直接开录（以前按下就录，是错的）
                        InputIcon(
                            if (voiceMode) R.drawable.ic_row_mic else R.drawable.ic_row_mic,
                            accent
                        ) {
                            if (voiceMode && listening) speech.cancelListening()
                            voiceMode = !voiceMode
                            cancelZone = false
                        }
                        Spacer(Modifier.width(4.dp))
                        PlusKey(accent) { stickerOpen = true }
                    }
                    } else {
                        // 「按住 说话」：只有长按这里才开录（点一下不算）
                        HoldToTalkBar(
                            modifier = Modifier.weight(1f),
                            holding = holding,
                            cancelZone = cancelZone,
                            onClickKeyboard = { voiceMode = false; cancelZone = false },
                            onStart = {
                                if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO)
                                    != PackageManager.PERMISSION_GRANTED
                                ) {
                                    speechHint = "未授权麦克风，无法语音输入"
                                    micPermission.launch(Manifest.permission.RECORD_AUDIO)
                                } else {
                                    holding = true
                                    holdAt = System.currentTimeMillis()
                                    speech.start(input)
                                }
                            },
                            onStop = { cancelled ->
                                holding = false
                                val dur = System.currentTimeMillis() - holdAt
                                if (cancelled || dur < 1000L) {
                                    // 取消：结果一律丢弃，输入框恢复原样
                                    speech.cancelListening()
                                    speechHint = if (cancelled) "已取消发送" else "说话时间太短"
                                } else {
                                    speech.stopListening()
                                }
                            },
                            onZone = { cancelZone = it }
                        )
                    }
                }
            }
        }
    }

    // ── 三点半窗（iOS ConvMenuSheet） ─────────────────────────────────────
    if (moreOpen) {
        ModalBottomSheet(
            onDismissRequest = { moreOpen = false },
            containerColor = frostedSheetColor()
        ) {
            Column(Modifier.fillMaxWidth().padding(bottom = 18.dp)) {
                Text(
                    charName.ifBlank { "聊天" }, fontSize = V2.title,
                    fontWeight = FontWeight.SemiBold, color = ink,
                    modifier = Modifier.padding(horizontal = V2.gutter, vertical = 10.dp)
                )
                ChatMenuRow("角色设置") { moreOpen = false; onOpenRoleSet(pid) }
                ChatMenuRow("编辑人设") { moreOpen = false; onOpenPersona(pid) }
                ChatMenuRow("模型设置") { moreOpen = false; onOpenModels(pid) }
                ChatMenuRow("聊天外观") { moreOpen = false; onOpenLook(pid) }
                ChatMenuRow("聊天日记") { moreOpen = false; onOpenDiary(pid) }
                ChatMenuRow("清空本会话", enabled = msgs.isNotEmpty(), danger = true) {
                    moreOpen = false
                    msgs = emptyList()
                    runCatching { Api.saveConv(pid, emptyList()) }
                }
                ChatMenuRow("取消") { moreOpen = false }
            }
        }
    }

    // ── 表情包半窗（iOS stickerSheet） ────────────────────────────────────
    if (stickerOpen) {
        ModalBottomSheet(
            onDismissRequest = { stickerOpen = false },
            containerColor = frostedSheetColor()
        ) {
            Column(Modifier.fillMaxWidth().fillMaxHeight(0.78f)) {
                Row(Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 8.dp)) {
                    Text("表情包", fontSize = V2.title, fontWeight = FontWeight.SemiBold, color = ink)
                    Spacer(Modifier.weight(1f))
                    Text("完成", fontSize = V2.body, color = accent, modifier = Modifier.tapable { stickerOpen = false })
                }
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    SheetAction("相册") { stickerOpen = false; pickImage.launch("image/*") }
                    SheetAction("背景") { stickerOpen = false; onOpenLook(pid) }
                    SheetAction("外观") { stickerOpen = false; onOpenLook(pid) }
                }
                Box(Modifier.weight(1f)) {
                    if (packs.isEmpty()) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text("还没有下载的表情包", fontSize = V2.body, color = dimInk)
                        }
                    } else {
                        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                            EmojiGallery(packs) { url ->
                                sendSticker(url)
                                stickerOpen = false
                            }
                        }
                    }
                }
            }
        }
    }
}

/** iOS 头像：白环 + 深墨靛蓝渐变占位 + 首字；有本地图直接用图。 */
@Composable
private fun Avatar(bmp: android.graphics.Bitmap?, name: String, size: Dp) {
    Box(
        Modifier.size(size + 2.dp).clip(CircleShape)
            .background(Color.White.copy(alpha = 0.85f))
            .border(1.dp, Color.White.copy(alpha = 0.85f), CircleShape)
            .padding(1.dp),
        contentAlignment = Alignment.Center
    ) {
        Box(
            Modifier.fillMaxSize().clip(CircleShape)
                .background(Brush.linearGradient(listOf(V2.accentLift, V2.accentDeep))),
            contentAlignment = Alignment.Center
        ) {
            if (bmp != null) {
                Image(
                    bitmap = bmp.asImageBitmap(), contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize().clip(CircleShape)
                )
            } else {
                Text(
                    name.take(1).ifBlank { "?" }, fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold, color = Color.White
                )
            }
        }
    }
}

@Composable
private fun MeBubbleAvatar(size: Dp) {
    // 1.1.107：旧版在组合阶段直接 `AvatarStore.file("me")` + `f.length()`，
    // AvatarStore 未初始化时 `ctxRef!!` 空指针 → 聊天页一渲染我方消息就闪退。
    // 现在统一走带兜底的 load()（永不抛异常），并订阅 uiVersion 保留「换头像立即生效」
    // （Pages.kt 里 import 完会 bumpUi()）；128 采样沿用原来的聊天头像尺寸。
    val tick = com.aevis.android.core.ChatPrefs.uiVersion
    val bmp = remember(tick) {
        runCatching { com.aevis.android.core.AvatarStore.load("me", 128) }.getOrNull()
    }
    Avatar(bmp, "我", size)
}

@Composable
private fun CircleIcon(
    @androidx.annotation.DrawableRes icon: Int,
    tint: Color,
    rotate: Float = 0f,
    onClick: () -> Unit
) {
    Box(
        Modifier.size(36.dp).clip(CircleShape)
            .background(Color.White.copy(alpha = 0.62f))
            .tapable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            painterResource(icon), contentDescription = null, tint = tint,
            modifier = Modifier.size(19.dp).graphicsLayer { rotationZ = rotate }
        )
    }
}

@Composable
private fun InputIcon(@androidx.annotation.DrawableRes icon: Int, tint: Color, onClick: () -> Unit) {
    Box(Modifier.size(34.dp).tapable(onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(painterResource(icon), contentDescription = null, tint = tint, modifier = Modifier.size(22.dp))
    }
}

@Composable
private fun InputCircle(tint: Color, onClick: () -> Unit) {
    val scale by animateFloatAsState(targetValue = 1f, animationSpec = spring(), label = "sendScale")
    Box(
        Modifier.size(30.dp).graphicsLayer { scaleX = scale; scaleY = scale }
            .clip(CircleShape).background(tint).tapable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            painterResource(R.drawable.ic_send), contentDescription = "发送",
            tint = Color.White, modifier = Modifier.size(16.dp)
        )
    }
}

@Composable
private fun PlusKey(tint: Color, onClick: () -> Unit) {
    val rot by animateFloatAsState(targetValue = 0f, animationSpec = spring(), label = "plus")
    Box(
        Modifier.size(30.dp).clip(CircleShape).background(tint).tapable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Text(
            "＋", fontSize = 18.sp, color = Color.White,
            modifier = Modifier.graphicsLayer { rotationZ = rot }
        )
    }
}

@Composable
private fun SheetAction(label: String, onClick: () -> Unit) {
    Column(
        Modifier.clip(squircle(14.dp)).background(Color.White.copy(alpha = 0.65f))
            .tapable(onClick = onClick).padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text(label, fontSize = V2.tiny, color = V2.accent)
    }
}

@Composable
private fun ChatMenuRow(
    text: String,
    enabled: Boolean = true,
    danger: Boolean = false,
    onClick: () -> Unit
) {
    Box(
        Modifier.fillMaxWidth().heightIn(min = 48.dp).tapable { if (enabled) onClick() }
            .padding(horizontal = V2.gutter, vertical = 12.dp),
        contentAlignment = Alignment.CenterStart
    ) {
        Text(
            text, fontSize = V2.body,
            color = when {
                danger -> V2.alert
                !enabled -> dimColor()
                else -> inkColor()
            }
        )
    }
}

@Composable
private fun inkColor(): Color =
    if (MaterialTheme.colorScheme.surface.luminance() < 0.5f) Color(0xFFF2F1EC) else Color(0xFF1C2231)

@Composable
private fun dimColor(): Color = inkColor().copy(alpha = 0.4f)

/** Android 语音输入：结果只写输入框，不自动发送（与 iOS SpeechInput 同口径）。 */
private class AndroidSpeech(
    ctx: Context,
    private val onText: (String) -> Unit,
    private val onState: (Boolean, String) -> Unit,
    /** 取消时把输入框恢复成开始前的内容（上滑取消 / 时长不足）。*/
    private val onRestore: (String) -> Unit = {}
) : RecognitionListener {
    /** 本次识别的结果是否丢弃。上滑取消 / <1s 取消时置 true。*/
    @Volatile private var discard = false

    /** 松手：让识别器收尾，正常出结果。*/
    fun stopListening() = runCatching { recognizer?.stopListening() }

    /**
     * 取消：**结果一律丢弃**（哪怕系统已经把文字吐回来）。
     * 注意：Android 的系统识别条会闪一下，这是系统 UI，客户端无法隐藏。
     */
    fun cancelListening() {
        discard = true
        runCatching { recognizer?.cancel() }
        onRestore(base)
        onState(false, "")
    }
    private val recognizer: SpeechRecognizer? = runCatching { SpeechRecognizer.createSpeechRecognizer(ctx) }.getOrNull()
    private var base = ""

    fun start(current: String) {
        val r = recognizer
        if (r == null) { onState(false, "语音识别不可用"); return }
        base = current
        discard = false
        r.setRecognitionListener(this)
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.CHINA.toString())
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_PROMPT, "正在听你说…")
        }
        onState(true, "正在听你说，说完自动结束")
        runCatching { r.startListening(intent) }.onFailure { onState(false, "语音识别启动失败") }
    }

    fun destroy() { runCatching { recognizer?.destroy() } }

    override fun onReadyForSpeech(params: Bundle?) {}
    override fun onBeginningOfSpeech() {}
    override fun onRmsChanged(rmsdB: Float) {}
    override fun onBufferReceived(buffer: ByteArray?) {}
    override fun onEndOfSpeech() { onState(false, "") }
    override fun onError(error: Int) { onState(false, "语音识别失败，请重试") }
    override fun onEvent(eventType: Int, params: Bundle?) {}

    override fun onResults(results: Bundle?) {
        if (discard) { discard = false; onState(false, ""); return }
        val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
        if (text.isNotBlank()) onText(base + text)
        onState(false, "")
    }

    override fun onPartialResults(partialResults: Bundle?) {
        if (discard) return
        val text = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
        if (text.isNotBlank()) onText(base + text)
    }
}
/**
 * 气泡弹跳进场（2026-12-03）。
 *
 * `AnimatedVisibility + scaleIn(0.86 → 1, spring(dampingRatio = 0.68, StiffnessMediumLow)) + fadeIn`
 * —— 与 iOS 的 `scaleEffect 0.86→1 + spring(0.34, 0.68)` 同一套手感。
 *
 * `animate = false`（历史消息 / 滚动复用）时初始就是 `visible = true`，一帧都不播，
 * 避免「往上翻历史，每屏气泡重新弹一次」这种廉价感。
 */
@Composable
private fun BubblePopIn(animate: Boolean, content: @Composable () -> Unit) {
    var visible by remember { mutableStateOf(!animate) }
    LaunchedEffect(animate) {
        if (animate) visible = true
    }
    AnimatedVisibility(
        visible = visible,
        enter = fadeIn() + scaleIn(
            initialScale = 0.86f,
            animationSpec = spring(
                dampingRatio = 0.68f,
                stiffness = Spring.StiffnessMediumLow
            )
        )
    ) { content() }
}

/**
 * 「按住 说话」大按钮（2026-12-04，照 iOS 交互）。
 *
 * 规则（team-lead 定的，和 iOS 一字对齐）：
 * - 只有**长按**才开录，点一下不算；
 * - 松手时 `dur < 1.0s` → 取消 + 提示「说话时间太短」，**不发送、不填框**；
 * - 手指上滑超过 60dp → 进取消区，提示「松开手指，取消发送」，松手丢弃结果；
 * - 取消后**绝不把识别结果填进输入框**（哪怕系统已经吐回文字）。
 *
 * ⚠️ 安卓用的是系统 `SpeechRecognizer`，取消时系统识别条会闪一下 —— 那是系统 UI，
 * 客户端无法隐藏；语义上我们保证「结果被丢弃」，不保证「视觉上完全没发生」。
 */
@Composable
private fun HoldToTalkBar(
    modifier: Modifier = Modifier,
    holding: Boolean,
    cancelZone: Boolean,
    onClickKeyboard: () -> Unit,
    onStart: () -> Unit,
    onStop: (Boolean) -> Unit,
    onZone: (Boolean) -> Unit
) {
    var startAt by remember { mutableStateOf(0L) }

    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.weight(1f).height(36.dp)
                .clip(squircle(10.dp))
                .background(
                    if (cancelZone) V2.alert.copy(alpha = 0.18f)
                    else if (holding) V2.accent else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f)
                )
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        startAt = System.currentTimeMillis()
                        onStart()
                        var cancelled = false
                        while (true) {
                            val ev = awaitPointerEvent()
                            val ch = ev.changes.firstOrNull() ?: break
                            val dy = ch.position.y - down.position.y
                            if (dy < -60.dp.toPx()) {
                                if (!cancelled) { cancelled = true; onZone(true) }
                            } else if (dy > -30.dp.toPx()) {
                                if (cancelled) { cancelled = false; onZone(false) }
                            }
                            if (!ch.pressed) break
                        }
                        val dur = System.currentTimeMillis() - startAt
                        // <1s 或上滑 = 取消（结果丢弃）
                        onStop(cancelled || dur < 1000L)
                        onZone(false)
                    }
                },
            contentAlignment = Alignment.Center
        ) {
            Text(
                when {
                    cancelZone -> "松开手指，取消发送"
                    holding -> "松开 发送"
                    else -> "按住 说话"
                },
                fontSize = 13.sp, fontWeight = FontWeight.Medium,
                color = if (holding || cancelZone) Color.White
                        else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.75f)
            )
        }
        Spacer(Modifier.width(6.dp))
        InputIcon(R.drawable.ic_row_mic, MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f)) {
            onClickKeyboard()
        }
    }
}
