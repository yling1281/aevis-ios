package com.aevis.android.ui

import android.Manifest
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitEachGesture
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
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
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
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
import com.aevis.android.core.AvatarStore
import com.aevis.android.core.BackgroundStore
import com.aevis.android.core.ChatPrefs
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.data.Api
import com.aevis.android.call.AutoCallScheduler
import com.aevis.android.call.CallManager
import com.aevis.android.call.CallNotifier
import com.aevis.android.ui.bubble.BubblePainter
import com.aevis.android.ui.bubble.BubbleTheme
import com.aevis.android.ui.bubble.BubbleThemeRepository
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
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

/**
 * 聊天页统一用的模型 / 上下文口径（2026-12-11）。
 *
 * `MIN_CTX_MSGS = 20`：跟 iOS `ChatView.performSend` 的 `msgs.dropLast().suffix(20)` 对齐。
 * 以前这里是 `ChatPrefs.ctxWindow`（默认 12），而微信模式会把一条回复拆成 3-8 条气泡
 * 分别落盘，12 条只够 1 轮半 —— 模型自然「记不住上面聊了什么」。
 *
 * 2026-12-31：原来这里写死 `CHAT_MODEL = "deepseek-flash"`，模型页（ModelScreen → ModelPrefs）
 * 选的模型聊天页根本没用。现在发送时一律读 [com.aevis.android.core.ModelPrefs.current]，
 * 并订阅 `ModelPrefs.version` 让切换立即生效；如果选中的是生图模型
 * （`Api.isImageModel`），改走 `Api.generateImage`。
 */
private const val MIN_CTX_MSGS = 20

/** 进程内只补拉一次 `/v1/me`（本地缓存里没有头像时）。*/
private var meAvatarFetched = false

/** 气泡长按动作表的一行：`danger` = 红色（删除 / 撤回）。*/
private data class BubbleAction(val label: String, val danger: Boolean, val run: () -> Unit)

internal fun ctxLimitOf(): Int = maxOf(ChatPrefs.ctxWindow, MIN_CTX_MSGS)

/** 「星期五」这种中文星期，拿不到就空串。*/
internal fun weekdayCn(): String = runCatching {
    java.text.SimpleDateFormat("EEEE", Locale.CHINA).format(java.util.Date())
}.getOrDefault("")

/**
 * **实时**拼上下文（2026-12-11，修「上下文不是动态的」）。
 *
 * · 优先读盘（[Api.loadConv]）—— 悬浮窗 / 主动消息刚写进去的也算数，不用等页面重组；
 * · 连续多条 assistant（微信模式把一条回复拆成 3-8 个气泡落盘）**合并成一条**，
 *   否则窗口里大部分槽位被同一轮回复吃掉，模型跨轮记忆几乎为零；
 * · `skip = true`（用户「从上下文移除」）照旧不发；
 * · 刚发的那条用户消息由 `fallback` 保证在末尾 —— 不重复追加、也不会漏。
 */
internal fun liveChatHistory(pid: String, fallback: List<Api.Msg>): List<Api.Msg> {
    val disk = runCatching { Api.loadConv(pid) }.getOrDefault(emptyList())
    // 盘上还没写进最新一条（理论上不会，sent 前已 saveConv）时用内存的那份。
    val src = if (disk.size >= fallback.size) disk else fallback
    val merged = ArrayList<Api.Msg>(src.size)
    for (m in src) {
        if (m.skip) continue
        val prev = merged.lastOrNull()
        if (m.role == "assistant" && prev != null && prev.role == "assistant" &&
            m.img.isEmpty() && prev.img.isEmpty()
        ) {
            merged[merged.size - 1] = prev.copy(content = (prev.content + "\n" + m.content).trim())
        } else {
            merged.add(m)
        }
    }
    return merged.takeLast(ctxLimitOf())
}

/**
 * 聊天气泡进场账本（2026-12-27 引入，2026-12-30 改成可观察状态）。
 *
 * `Api.Msg` 没有 id，这里用「msgs 绝对下标 + 已结算条数」认新消息：
 *  · `loaded` 第一次为 true 的那批 = 历史消息，只记基线，一条都不播；
 *  · 之后 msgs 变长 → 新到的下标区间记进 `freshFrom..freshTo`（Compose state，条目组合直接读）；
 *  · msgs 变短（resend / 清空）→ 清掉区间；
 *  · 每批新消息只覆盖最近这一批 —— 上一批气泡进入组合后已把「播过」锁在 BubblePopIn 里，
 *    区间被顶掉也不会回退 / 重播。
 *
 * ⚠️ 之前是 `pending` + 一次性 `remember(absIndex){ claim() }`：只要条目首次组合前
 *    pending 被下一次 settle 清掉，remember 就把 -1 永久锁死在那条消息上 → 气泡再也不弹。
 *    改成 state 区间后，条目每次组合都读当前值，不存在「名额被吞」。
 */
private class ChatPopBook {
    /** 已结算的消息条数（<0 = 还没拿到首次加载）；`0 until settled` 一律算历史。*/
    private var settled = -1
    /** 上次结算的 msgs 引用（同一引用重复进来直接 return）。*/
    private var seen: List<Api.Msg>? = null
    /** 最近一批新到消息的下标区间 [freshFrom, freshTo)；-1 = 当前没有新到。*/
    var freshFrom by mutableIntStateOf(-1)
        private set
    var freshTo by mutableIntStateOf(-1)
        private set

    /** 由 ChatScreen 在 LazyColumn 之前调用：把这次 msgs 的变化结算成「新到区间」。*/
    fun settle(msgs: List<Api.Msg>, loaded: Boolean) {
        if (!loaded) return
        if (msgs === seen) return
        seen = msgs
        val n = msgs.size
        when {
            settled < 0 -> {                     // 首次加载：整批都是历史
                settled = n
                freshFrom = -1
                freshTo = -1
            }
            n > settled -> {                     // 末尾追加：这一段是新到的
                freshFrom = settled
                freshTo = n
                settled = n
            }
            n < settled -> {                     // 截断 / 清空：不回放
                settled = n
                freshFrom = -1
                freshTo = -1
            }
        }
    }

    /**
     * 该下标是不是本次新到的：
     *  · ≥ 0：返回值 = 同批里「离末尾第几条」（0 = 最新那条，立即弹；越早到的越晚 55ms 起步，
     *         最多叠 3 档，与 iOS `popSlot` 同口径）；
     *  · -1：历史消息 / 滚动复用 / 翻出的旧消息，不播进场。
     */
    fun slotOf(absIndex: Int): Int {
        val a = freshFrom
        val b = freshTo
        if (a < 0 || absIndex < a || absIndex >= b) return -1
        return (b - 1 - absIndex).coerceIn(0, 3)
    }
}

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
    // 系统关掉动画（开发者选项 / 省电 / 无障碍）时，聊天页自己驱动的弹簧一律不播。
    val motionOn = motionEnabled()

    // 1.1.120：人设改完（改名 / 换头像 / 改正文）要**立刻**反映到聊天页标题和头像 ——
    // LocalPersonaStore 是 SharedPreferences，不订阅 version 就一直是进来那一刻的旧值。
    // 2026-12-31：当前模型同理 —— 订阅 ModelPrefs.version，模型页切完回来立刻生效。
    val modelVer = com.aevis.android.core.ModelPrefs.version
    val chatModel = remember(modelVer) {
        runCatching { com.aevis.android.core.ModelPrefs.current() }.getOrDefault("deepseek-flash")
    }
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
    var stickerOpen by remember(pid) { mutableStateOf(false) }
    var callMenu by remember(pid) { mutableStateOf(false) }
    var packs by remember(pid) { mutableStateOf<List<Api.EmojiPack>>(emptyList()) }
    var speechHint by remember(pid) { mutableStateOf("") }
    var listening by remember(pid) { mutableStateOf(false) }
    // build289：锁手机/锁 APP 权限未开时，聊天区给一条可点的一键授权入口
    var lockPermHint by remember(pid) { mutableStateOf(false) }

    // ── 气泡长按菜单 / 引用回复 / 轻提示 ────────────────────────────────
    // `Api.Msg` 没有 id，用 msgs 里的绝对下标定位（菜单打开期间列表只会追加，下标稳定）。
    var msgMenu by remember(pid) { mutableStateOf<Pair<Int, Api.Msg>?>(null) }
    // 输入栏上方的引用条；发送时写进 Api.Msg.quote（loadConv/saveConv 已持久化 `"q"`）。
    var pendingQuote by remember(pid) { mutableStateOf("") }
    var toast by remember(pid) { mutableStateOf("") }
    var toastSeq by remember(pid) { mutableIntStateOf(0) }
    fun showToast(s: String) { toast = s; toastSeq++ }
    LaunchedEffect(toastSeq) {
        if (toast.isNotBlank()) {
            delay(1800L)
            toast = ""
        }
    }
    /** 一条消息用于「复制 / 引用」的文本（表情图用正文占位如 `[表情]`）。*/
    fun menuText(m: Api.Msg): String {
        val t = m.content.trim()
        if (t.isNotEmpty()) return t
        return if (m.img.isNotEmpty()) "[表情]" else ""
    }
    /** 删除 / 撤回：从当前会话移除并落盘（saveConv 自带云备份节流推送）。*/
    fun removeMessageAt(idx: Int, recalled: Boolean) {
        if (idx !in msgs.indices) return
        val after = msgs.filterIndexed { i, _ -> i != idx }
        msgs = after
        Api.saveConv(pid, after)
        msgMenu = null
        showToast(if (recalled) "已撤回（仅本地）" else "已删除")
    }

    // 角色级外观设置：uiVersion 变了就重组，设置页改完返回立刻生效。
    val uiVer = ChatPrefs.uiVersion
    // 2026-12-19：气泡主题走 iOS / Android 共用的 /v1/theme/bubble（按角色取覆盖）。
    // 进聊天页先吃本地缓存 → 后台拉网络 → 失败保持默认，不阻塞聊天。
    var bubbleTheme by remember(pid) { mutableStateOf(BubbleThemeRepository.cached(pid)) }
    LaunchedEffect(pid) {
        bubbleTheme = withContext(Dispatchers.IO) {
            runCatching { BubbleThemeRepository.loadBlocking(ctx, pid) }
                .getOrElse { BubbleThemeRepository.cached(pid) }
        }
    }
    val th = bubbleTheme.bubble
    // 2026-12-19：主题协议 image 段的 DIY 底图（URL → Bitmap），只有 image.enabled 才拉。
    var bubbleBgBmp by remember(bubbleTheme) { mutableStateOf<android.graphics.Bitmap?>(null) }
    LaunchedEffect(bubbleTheme) {
        val img = bubbleTheme.bubble
        bubbleBgBmp = if (img.imageEnabled && img.imageUrl.isNotBlank()) {
            withContext(Dispatchers.IO) {
                runCatching {
                    val u = if (img.imageUrl.startsWith("http")) img.imageUrl
                    else Api.baseUrl().trimEnd('/') + img.imageUrl
                    java.net.URL(u).openStream().use {
                        android.graphics.BitmapFactory.decodeStream(it)
                    }
                }.getOrNull()
            }
        } else null
    }
    // 气泡排版（2026-12-12）：默认档 15sp 太挤 —— 拉到 15.5sp，行高固定 ×1.55（≈24sp），
    // 再给 0.2sp 字距。用户自己选过 13.5 / 17 两档的**保持原值**，只调默认档；
    // 行高一律按新系数（1.45 让中英混排贴在一起）。
    val fontSp = remember(pid, uiVer) {
        val base = ChatPrefs.msgFontSpOf(pid)
        if (base == 15f) 15.5f else base
    }
    // 行高：用户自己存过主题就按协议的 lineHeight，否则沿用聊天页的 1.55 系数。
    val lineSp = remember(pid, uiVer, th.lineHeight, bubbleTheme.source) {
        fontSp * (if (bubbleTheme.source == "user") th.lineHeight else 1.55f)
    }
    val annotDim = remember(pid, uiVer) { ChatPrefs.annotDimOf(pid) }
    val avatarMode = remember(pid, uiVer) { ChatPrefs.avatarModeOf(pid) }
    val enterSend = remember(pid, uiVer) { ChatPrefs.enterSendOf(pid) }
    val showStatus = remember(pid, uiVer) { ChatPrefs.showReplyStatusOf(pid) }
    val bubbleStyle = ChatPrefs.bubbleStyle.coerceIn(0, 2)
    val avatarSize = ChatPrefs.avatarSize.dp.coerceIn(28.dp, 48.dp)
    val bubbleGap = ChatPrefs.gap.dp
    // 最大宽度：用户没改过本地宽度（默认 72）时用主题协议的 maxWidthRatio。
    val widthPct = remember(uiVer, th.maxWidthRatio) {
        if (ChatPrefs.bubbleWidthPct == 72) th.maxWidthRatio else ChatPrefs.bubbleWidthPct / 100f
    }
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

    // 气泡配色（2026-12-12 用户：「颜色太淡 / 两边太像」）——
    // 根因：浅色下双方都是 `Color.White.copy(alpha = 0.70f)`，压在背景上谁说的分不清。
    // 现在默认色改成**我方靛蓝实色 / 对方白玻璃 + 描边**，深色也是两条不同的灰蓝。
    // 用户自定义色（ChatPrefs.mineBubble / aiBubble）优先级不变：自定义就整块用它、不描边。
    fun bubbleIsCustom(mine: Boolean): Boolean {
        val custom = if (mine) ChatPrefs.mineBubble else ChatPrefs.aiBubble
        return if (mine) custom != 0xFF9B8AF0.toInt() else custom != 0
    }

    fun bubbleFill(mine: Boolean): Color {
        val custom = if (mine) ChatPrefs.mineBubble else ChatPrefs.aiBubble
        if (bubbleIsCustom(mine)) return Color(custom)
        // 2026-12-19：主题协议（colors.bg / colors.selfBg + glass.enabled/opacity）
        val base = Color(BubblePainter.parseColor(if (mine) th.selfBgColor else th.bgColor))
        return if (th.glassEnabled) base.copy(alpha = base.alpha * th.glassOpacity.coerceIn(0f, 1f))
        else base
    }

    /** 气泡描边：默认底色才描（对方侧），自定义色不描 —— 免得框住用户自己选的颜色。*/
    fun bubbleBorder(mine: Boolean): Color {
        if (bubbleIsCustom(mine)) return Color.Transparent
        return Color(BubblePainter.parseColor(if (mine) th.selfBorderColor else th.borderColor, 0))
    }

    /**
     * 文字颜色**跟着气泡底色走**（以前是一个全局 `bubbleText`，深色底上也会写深灰，
     * 括号内心 OS 用 `dimInk` 更是直接看不见）。浅底 → 深字，深底 → 白字。
     */
    fun bubbleTextFor(mine: Boolean): Color {
        if (!bubbleIsCustom(mine)) {
            val tc = BubblePainter.parseColor(if (mine) th.selfTextColor else th.textColor, 0)
            if (tc != 0) return Color(tc)
        }
        return if (bubbleFill(mine).luminance() > 0.55f) Color(0xFF1C2231) else Color.White
    }

    // ---------- 语音两步式（2026-12-04，照 iOS 交互）----------
    // 点 mic 切模式 → 输入框整块换成「按住 说话」→ 只有在这个大按钮上长按才开录；
    // 松手 <1s 丢弃 / 上滑 >60dp 丢弃；转文字只填输入框，**不自动发送**。
    var voiceMode by remember { mutableStateOf(false) }
    var holding by remember { mutableStateOf(false) }
    var cancelZone by remember { mutableStateOf(false) }
    var holdAt by remember { mutableStateOf(0L) }

    // ── 输入栏回弹（2026-12-27，对齐 iOS ChatView）──────────────────────────
    // iOS：`inputBounce = true → false`，`.scaleEffect(inputBounce ? 0.98 : 1)`，
    // 回弹弹簧 `.spring(response: 0.18, dampingFraction: 0.75)`（ChatView.swift:3408-3412）。
    // 发送 / 切语音 / 聚焦输入框都走这一口径：先压到 0.98 再弹簧回 1，只让 `graphicsLayer` 读值，
    // 不动布局、不重组整页。`motionOn` 关掉时直接不播。
    val inputBarScale = remember { Animatable(1f) }
    val inputFocusWas = remember { booleanArrayOf(false) }
    fun kickInputBar(from: Float = 0.98f) {
        if (!motionOn) return
        scope.launch {
            inputBarScale.snapTo(from)
            inputBarScale.animateTo(1f, iosSpring(damping = 0.75f, response = 0.18f))
        }
    }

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

    // ── 头像（2026-12-11 重做：两侧都要真头像）──────────────────────────────
    // 用户投诉「两边的头像都显示成文字，真头像出不来」，根因两条：
    //  ① 对方：`persona.avatar` 里存的是**服务端相对路径**，线上实际取值样例
    //     `/v1/media/f736dd57c861eb9523fae8afec1bfdf355409c97.jpg`（不是本地文件、
    //     也不是 http(s)）。上一版 `remember(charAvatarUrl)` 只 `decodeFile` 本地路径，
    //     远程一律不下载 → 永远 null → 永远回退首字。
    //  ② 我方：只读 `AvatarStore`（用户手动换过的 `me.jpg`），从没读过 `/v1/me` 的
    //     `avatar` → 没手动换过头像的用户永远是「我」字。
    // 现在统一交给 BubbleAvatar：本地覆盖 → 本地路径 → 远程下载落盘 → 首字兜底。
    val charAvatarUrl = remember(pid, personaVer) {
        personaAvatarUrl(pid, charAvatar)
    }

    // 我方头像：先吃 `/v1/me` 的落盘缓存（同步、不发请求）；没缓存才后台补拉一次。
    var meAvatarUrl by remember {
        mutableStateOf(runCatching { Api.cachedMe()?.avatar }.getOrNull().orEmpty())
    }
    LaunchedEffect(Unit) {
        if (meAvatarUrl.isBlank() && !meAvatarFetched) {
            meAvatarFetched = true
            val info = withContext(Dispatchers.IO) { runCatching { Api.me() }.getOrNull() }
            if (info != null) {
                runCatching { Api.saveMe(info) }
                meAvatarUrl = info.avatar
            }
        }
    }
    // 头像文件版本戳（两个文件的 mtime）：换完头像立刻重新解码，不用重进页面。
    val avatarStamp = remember(pid, personaVer, meAvatarUrl, ChatPrefs.uiVersion) {
        runCatching { AvatarStore.stamp(pid) * 31 + AvatarStore.stamp("me") }.getOrDefault(0L)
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
    // 2026-12-19：首次进会话必定贴底 —— 首帧布局的 snapshotFlow 可能在滚动前先把
    // stickBottom 置成 false（列表还没滚到底就报告「不在底」），于是打开停在中间。
    var didInitialScroll by remember(pid) { mutableStateOf(false) }
    LaunchedEffect(listState) {
        snapshotFlow {
            val li = listState.layoutInfo
            if (li.totalItemsCount == 0 || li.visibleItemsInfo.isEmpty()) true
            else li.visibleItemsInfo.lastOrNull()?.index == li.totalItemsCount - 1
        }.collect { stickBottom = it }
    }
    LaunchedEffect(loaded, render.size, scrollTick) {
        if (loaded && render.isNotEmpty() && (stickBottom || !didInitialScroll)) {
            val extra = if (msgs.size > shown) 1 else 0
            val target = (render.size - 1 + extra).coerceAtLeast(0)
            runCatching { listState.scrollToItem(target) }.onSuccess { didInitialScroll = true }
        }
    }

    fun pushOut(text: String) {
        val after = msgs + Api.Msg("assistant", text)
        msgs = after
        Api.saveConv(pid, after)
        scrollTick++
    }

    /** AI 生图结果：assistant 图片消息（`img` = 服务端返回的 `/v1/media/…` 相对路径）。*/
    fun pushOutImage(url: String) {
        val after = msgs + Api.Msg("assistant", "[图片]", img = url)
        msgs = after
        Api.saveConv(pid, after)
        stickBottom = true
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
        // 2026-12-19：违禁词本地先查（云控词表；服务端还会再拦一次）。命中就留在输入框里不丢字。
        Api.censorHit(text)?.let { hit ->
            err = "消息包含违禁词「$hit」，发不出去。"
            return
        }
        input = ""
        err = ""
        focus.clearFocus()
        kickInputBar()          // 发送瞬间输入条 0.98 → 1 回弹（iOS inputBounce）
        stickBottom = true
        // 长按「引用回复」带的引用快照随这条消息一起落盘（Api.Msg.quote → "q"）
        val withUser = msgs + Api.Msg("user", text, quote = pendingQuote)
        pendingQuote = ""
        msgs = withUser
        Api.saveConv(pid, withUser)
        scrollTick++
        // build289：权限没开时，明确给出授权引导 + 一键入口，不让模型空口「已经锁好了」
        if (!com.aevis.android.core.PhoneTools.available() && isLockRequest(text)) {
            lockPermHint = true
            pushOut(
                "点下面按钮开一次无障碍，回来我就能直接锁（锁手机再授权一次设备管理员）。" +
                    "我暂时还没拿到权限，不能假装已经锁上。"
            )
            return
        }
        sending = true
        // 天气/城市是缓存，过期了就在后台悄悄刷一次（≤2s，不挡发送）；下一轮就用到新的。
        scope.launch(Dispatchers.IO) {
            runCatching { com.aevis.android.core.RealityEnv.refreshIfStale() }
        }
        scope.launch {
          // build290：整个发送过程兜底 —— 任何异常 / 协程被取消都要把 sending 复位，
          // 否则聊天页会永远卡在「正在输入…」（锁屏后尤其容易触发）。
          try {
            val isOs = ChatPrefs.chatMode == 1
            // 2026-12-31：当前模型（模型页选的，不再写死 deepseek-flash）。
            val model = chatModel.ifBlank { com.aevis.android.core.ModelPrefs.current() }
            // AI 生图模型：**绝对不打 /v1/llm/chat** —— 走 POST /v1/llm/image。
            // 用户消息已照常入列；成功推一条 assistant 图片消息（img 字段），失败显示服务端原因。
            if (Api.isImageModel(model)) {
                val url = withContext(Dispatchers.IO) { Api.generateImage(text, model) }
                if (url.isNullOrBlank()) {
                    err = Api.lastImageError.ifBlank { "生图失败，可点右侧重发" }
                    return@launch   // finally 里统一复位 sending
                }
                pushOutImage(url)
                return@launch
            }
            // 2026-12-11「上下文不是动态的」：以前 sys 里的人设是**进页面那一刻**的
            // `remember(personaVer)` 快照；真正的杀手是上下文窗口 —— `Api.chat` 里按
            // `ChatPrefs.ctxWindow`（默认 12）截，而微信模式下一条回复会被拆成 3-8 条
            // assistant 消息落盘，12 条只够 1.5 轮，模型看起来就是「记不住刚才说啥」。
            // 现在每轮都现读人设、现算时间/星期，历史先合并成「轮」再截，窗口最小 20。
            val livePersona = withContext(Dispatchers.IO) {
                runCatching { LocalPersonaStore.find(pid) }.getOrNull()
            }
            val liveName = livePersona?.name?.takeIf { it.isNotBlank() } ?: charName
            val liveText = livePersona?.persona?.takeIf { it.isNotBlank() }
                ?: persona?.persona.orEmpty()
            val sys = buildString {
                if (liveName.isNotBlank()) appendLine("你叫$liveName。")
                // 2026-12-12 用户：「人设的那个文字是无上限，不要固定就是那个 2000」——
                // 人设正文原样拼进去，客户端不再做任何截断（计费口径在后端，见 Pages 里的说明）。
                if (liveText.isNotBlank()) appendLine("你的人设：" + liveText)
                // 时间 / 星期：发请求这一刻现算（对齐 iOS 每轮 EnvContext.snapshot 一次的取法）。
                // 以前只有 realityAware 打开时 envText 里才带时间，关掉就完全没有「现在几点」。
                val now = com.aevis.android.core.RealityEnv.nowText()
                if (now.isNotBlank()) appendLine("当前时间：" + now + "（" + weekdayCn() + "）。")
                // 1.1.120：城市/天气注入。人设**在前面**，这里不覆盖人设；
                // RealityEnv 只读缓存，这一行不会发请求、不会拖慢发送。
                val env = com.aevis.android.core.RealityEnv.envText()
                if (env.isNotBlank()) appendLine(env)
                com.aevis.android.core.MediaContext.promptLine()?.let { appendLine(it) }
                // build289：身份认知**无条件注入** —— AI 默认就知道自己住在手机里、
                // 能直接锁 APP / 锁手机，绝不让用户把手机递过来或自己下指纹锁。
                appendLine("【身份与能力】你住在用户手机里（你是这部手机里的 AI，不是云端机器人）。你能直接锁 APP、锁手机，绝不要让用户把手机递过来、也不要让用户去下指纹锁或自己动手。")
                if (com.aevis.android.core.PhoneTools.available()) {
                    appendLine("【手机工具】你现在可以直接操作这部手机，工具名：tap、swipe、back、home、recents、type、lock、lock_app、unlock_app、read_screen。用户说「把抖音锁了」「锁住 xx」「锁微信」是锁这个 App，调 lock_app（name 传 App 名或包名），绝对不要调 lock；只有用户明确说「锁手机」「锁屏」「把手机锁了」才调 lock。用户说「解锁 xx」调 unlock_app。要动手就调工具，不要只回嘴、不要口头说已锁。")
                }
                if (isOs) {
                    appendLine("【内心 OS 模式】这一轮只写一段内心独白，200-600 字；可以用括号写动作神态；不分条、不加小标题。")
                } else {
                    appendLine("【微信聊天模式】每条不超过 15 字；一次发 3-5 条，情绪起来 6-8 条；每条之间用换行分开；不要用括号写动作。")
                }
                appendLine("【状态标记】回复最后单独一行输出 [[状态]]两到六个字，用户看不到。")
            }
            // 上下文**现拼**（读本地库 + 把拆条的 assistant 合并成一轮），刚发的这条用户在末尾。
            val history = withContext(Dispatchers.IO) { liveChatHistory(pid, withUser) }
            // 2026-12-05：聊天页是**唯一**允许带 tools 的入口（AI 操控手机）。
            // 开关没开 / 无障碍没连时，Api.chat 内部会自己忽略这个参数。
            val reply = withContext(Dispatchers.IO) {
                Api.chat(
                    model, history, sys,
                    allowTools = true, ctxLimit = ctxLimitOf()
                )
            }
            if (reply.isNullOrBlank()) {
                err = Api.lastChatError.ifBlank { "发送失败，可点右侧重发" }
                return@launch   // finally 里统一复位 sending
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
            // 2026-12-31（build 294）：整条回复落库后发一条系统通知（不管在前台聊天页还是别的页面）。
            // 拆条逐气泡上屏是界面动效，通知只发一次，文案用完整正文（已去掉状态标记）。
            runCatching {
                com.aevis.android.core.ReplyNotifier.notifyReply(
                    ctx, pid, charName.ifBlank { "Aevis" }, clean
                )
            }
          } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
          } catch (e: Throwable) {
            err = "发送失败：" + (e.message ?: "未知错误")
          } finally {
            sending = false
            // build290：AI 调了 lock（锁手机）时不立刻锁屏，等回复真正显示出来再锁，
            // 否则屏幕一黑后续请求被后台掐掉，聊天页永远停在「正在输入…」。
            runCatching { com.aevis.android.core.PhoneTools.runPendingLock(ctx) }
          }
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
    val maxBubble = (screenW * widthPct - avatarSize - bubbleGap - 16.dp).coerceAtLeast(180.dp)
    // 形状（2026-12-12）：**朝头像那一侧的底角收小**，四周同圆角看不出是谁说的。
    // RoundedCornerShape 的参数顺序是 (左上, 右上, 右下, 左下)：
    //   我方头像在右 → 右下收小；对方头像在左 → 左下收小。
    // 三档语义保留：0 圆润 / 1 小圆角 / 2 方档（半径更小）。
    fun bubbleShape(mine: Boolean): RoundedCornerShape = when (bubbleStyle) {
        1 -> if (mine) RoundedCornerShape(14.dp, 14.dp, 5.dp, 14.dp)
        else RoundedCornerShape(14.dp, 14.dp, 14.dp, 5.dp)
        2 -> if (mine) RoundedCornerShape(10.dp, 10.dp, 4.dp, 10.dp)
        else RoundedCornerShape(10.dp, 10.dp, 10.dp, 4.dp)
        // 2026-12-19：默认档跟主题协议的 bubble.radius（四角同半径）
        else -> RoundedCornerShape(th.radiusDp.dp)
    }
    // 内边距同样跟协议走（默认档）；用户手动选了 1/2 档形状时仍用聊天页老口径。
    val bubblePadH = if (bubbleStyle == 0) th.paddingHDp.dp else 14.dp
    val bubblePadV = if (bubbleStyle == 0) th.paddingVDp.dp else 10.dp

    // 2026-12-19：App 内直拨（头像/名字进通话页，接通后走 CallManager 的识别→回复→TTS 循环）
    fun startOutgoingNow() {
        CallManager.start(ctx, pid, charName, charAvatar)
        CallNotifier.onCallStarting(ctx, charName)
        runCatching { ctx.startActivity(CallActivity.outgoingIntent(ctx, pid, charName, charAvatar)) }
    }
    val callPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { ok -> if (ok) startOutgoingNow() else err = "未授权麦克风，无法通话" }
    fun outgoingCall() {
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO)
            != PackageManager.PERMISSION_GRANTED
        ) {
            callPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
        } else startOutgoingNow()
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
            // 2026-12-27 进场：淡入 + 6dp 自上方落定（接 Motion 的 easeOut 口径，见 topBarAppear）。
            // 进度只在 graphicsLayer 里读，整段动画零重组；motionEnabled() 关闭时直接到位。
            Box(
                Modifier.fillMaxWidth().height(56.dp).topBarAppear()
            ) {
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
                            if (sending) "正在输入…" else "在线 · 上下文 ${ctxLimitOf()} 条",
                            fontSize = V2.micro, color = if (sending) accent else dimInk, maxLines = 1
                        )
                    }
                }
                Row(
                    Modifier.align(Alignment.CenterEnd).padding(end = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    // 2026-12-19：电话图标——App 内通话 / 让 AI 打电话给我（对齐 iOS 2.0）
                    CircleIcon(R.drawable.ic_call_phone, accent) { callMenu = true }
                    Spacer(Modifier.width(4.dp))
                    CircleIcon(R.drawable.ic_diary, accent) { onOpenDiary(pid) }
                    Spacer(Modifier.width(4.dp))
                    CircleIcon(R.drawable.ic_menu, accent) { onOpenRoleSet(pid) }   // 直接进角色设置整页
                }
            }

            AnimatedVisibility(
                visible = err.isNotBlank(),
                enter = toastEnter,
                exit = toastExit
            ) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(err, fontSize = V2.tiny, color = V2.alert, modifier = Modifier.weight(1f))
                    Text(
                        "重发", fontSize = V2.tiny, color = accent,
                        modifier = Modifier.pressScale(scale = 0.94f) { resend() }
                    )
                }
            }

            // ── 消息列表 ──────────────────────────────────────────────────
            // 进场动效账本（2026-12-27 重做，对齐 iOS `ChatView.poppedIDs`）：
            // 旧版 `poppedIds = remember { msgs.indices… }` 是坏的 —— 首帧 msgs 还是空表
            // （消息在 :403 的 LaunchedEffect 里异步读盘），预置出来是个空集合，历史消息
            // 全被当成「新消息」；而且同一方连发被 `prevSameSide` 拦掉（见下）。
            // 现在：`popBook` 每帧在 LazyColumn 之前结算「这次 msgs 里哪些下标是新到的」
            // （首次加载 = 历史，一条都不播；之后只在末尾追加的才发名额），条目首次组合时
            // `claim` 领走名额并锁进 `remember(absIndex)` —— 每条新消息都播，历史 / 滚动复用 /
            // 「加载更早」翻出来的旧消息一律领不到。
            val renderOffset = msgs.size - render.size
            val popBook = remember(pid) { ChatPopBook() }
            popBook.settle(msgs, loaded)
            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (msgs.size > shown) {
                    item(key = "loadMore") {
                        Row(
                            Modifier.fillMaxWidth()
                                // 整块（玻璃底 + 文字）一起缩：pressScale 必须排在 clip/background 之前
                                .pressScale(scale = 0.985f, response = 0.2f, damping = 0.85f) {
                                    val added = minOf(200, msgs.size - shown)
                                    val keepIdx = listState.firstVisibleItemIndex
                                    val keepOff = listState.firstVisibleItemScrollOffset
                                    shown += added
                                    stickBottom = false
                                    scope.launch {
                                        runCatching { listState.scrollToItem(keepIdx + added + 1, keepOff) }
                                    }
                                }
                                .clip(squircle(14.dp))
                                .background(glassFill)
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text("已显示最近 $shown 条 / 共 ${msgs.size} 条", fontSize = V2.tiny, color = dimInk)
                            Spacer(Modifier.weight(1f))
                            Text("加载更早", fontSize = V2.tiny, color = accent)
                        }
                    }
                }
                // build289：权限未开时的可点一键授权入口（不依赖改导航路由）
                if (lockPermHint && !com.aevis.android.core.PhoneTools.available()) {
                    item(key = "lockPermHint") {
                        Column(
                            Modifier.fillMaxWidth()
                                .clip(squircle(14.dp))
                                .background(glassFill)
                                .padding(horizontal = 14.dp, vertical = 10.dp)
                        ) {
                            Text(
                                "点下面按钮开一次无障碍，回来我就能直接锁；要锁手机再授权设备管理员。",
                                fontSize = V2.tiny, color = dimInk
                            )
                            Spacer(Modifier.height(8.dp))
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    "去开启手机权限",
                                    fontSize = V2.tiny, color = accent, fontWeight = FontWeight.Medium,
                                    modifier = Modifier.pressScale(scale = 0.94f) {
                                        runCatching {
                                            ctx.startActivity(
                                                Intent(android.provider.Settings.ACTION_ACCESSIBILITY_SETTINGS)
                                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                            )
                                        }
                                    }
                                )
                                Spacer(Modifier.width(18.dp))
                                Text(
                                    "授权设备管理员",
                                    fontSize = V2.tiny, color = accent, fontWeight = FontWeight.Medium,
                                    modifier = Modifier.pressScale(scale = 0.94f) {
                                        com.aevis.android.core.PhoneLocker.requestAdmin(ctx)
                                    }
                                )
                            }
                        }
                    }
                }
                itemsIndexed(render) { index, m ->
                    val mine = m.role == "user"
                    // 进场名额：`render` 是 `msgs.takeLast(shown)` 的切片，要加上 `renderOffset`
                    // 才是 msgs 里的绝对下标。首次组合时向账本领一次：
                    //   ≥0 → 本次新到的消息（值 = 同批里离末尾第几条，用来错峰，见 BubblePopIn）；
                    //   -1 → 历史消息 / 滚动复用 / 「加载更早」翻出来的旧消息，不播。
                    // `remember(absIndex)` 把它锁在这一行上：之后父级怎么重组都不会改判，
                    // 滚出屏重新组合时账本里已无名额 → 不会重播。
                    val absIndex = renderOffset + index
                    // 2026-12-30：改成组合期直接读账本的可观察状态（不再用一次性 claim + remember）。
                    // 旧写法一旦首次组合前 pending 被下一次 settle 清掉，remember 会把 -1 永久锁死
                    // 在这条消息上 → 气泡永远不弹（用户反馈：2.0.7 气泡弹跳又没了）。
                    // 用 derivedStateOf 包一层：fresh 区间变化时只有「结果真的变了」的那几条消息会重组，
                    // 其余几十条历史消息不会被拖着重画（气泡弹跳时不能掉帧）。
                    val popSlot by remember(absIndex) { derivedStateOf { popBook.slotOf(absIndex) } }
                    val isNew = popSlot >= 0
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
                    // 2026-12-27：删掉旧的 `prevSameSide` 拦截 —— 以前同一方连发（微信模式一轮回复
                    // 被拆成 3–8 条 assistant 逐条 pushOut）只有换说话人的第一条弹，后面全部硬切。
                    // 现在跟 iOS 一样**每条新到的气泡都播**，同批到达靠 popSlot 错峰。
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = if (mine) Arrangement.End else Arrangement.Start,
                        verticalAlignment = Alignment.Top
                    ) {
                        if (!mine && showAvatar) {
                            BubbleAvatar(charAvatarUrl, charName, avatarSize, pid, avatarStamp)
                            Spacer(Modifier.width(bubbleGap))
                        }
                        if (mine) Spacer(Modifier.weight(1f, fill = false).widthIn(min = 24.dp))
                        // 气泡进场（2026-12-27 对齐 iOS ChatView.BubblePopIn）：
                        // opacity 0→1 + scale 0.86→1（锚点贴朝头像的内侧下角）+ 12dp 位移（我方右下来、
                        // 对方左下来），弹簧 `.spring(response: 0.42, dampingFraction: 0.72)`；按下再缩 0.97。
                        // 每条新到的消息都播（不再按同侧连发拦），历史消息 / 滚动复用不播（animate=false）。
                        BubblePopIn(animate = isNew, mine = mine, slot = popSlot) {
                            val shape = bubbleShape(mine)
                            if (m.call.isNotEmpty()) {
                                // 2026-12-19：通话记录气泡（对齐 iOS CallRecordBubble）——点一下重拨
                                // 按压缩放由外层 BubblePopIn 统一做，这里 scale = 1f 不叠两层。
                                val status = runCatching {
                                    org.json.JSONObject(m.call).optString("status")
                                }.getOrNull()?.takeIf { it.isNotBlank() } ?: m.content
                                // pressScale 内部就是 combinedClickable：单击仍重拨，
                                    // 长按弹气泡动作表；pressScale 排在 clip/background 之前整块缩放。
                                Row(
                                    Modifier.pressScale(
                                        scale = 0.985f, response = 0.2f, damping = 0.85f,
                                        onLongClick = { msgMenu = absIndex to m }
                                    ) { outgoingCall() }
                                        .clip(shape)
                                        .background(bubbleFill(mine))
                                        .padding(horizontal = bubblePadH, vertical = bubblePadV - 1.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Text(
                                        status, fontSize = 14.sp, fontWeight = FontWeight.Medium,
                                        color = bubbleTextFor(mine)
                                    )
                                    Spacer(Modifier.width(8.dp))
                                    Icon(
                                        painterResource(R.drawable.ic_call_phone), null,
                                        tint = bubbleTextFor(mine).copy(alpha = 0.8f),
                                        modifier = Modifier.size(15.dp)
                                    )
                                }
                            } else {
                                // 长按气泡：pressScale（内部 combinedClickable）让按住时轻微压缩，
                                // 松手 / 弹出菜单后由弹簧还原；单击保留原「无动作」行为，不抢列表滚动。
                                Box(
                                    Modifier.widthIn(max = maxBubble)
                                        .pressScale(
                                            scale = 0.985f, response = 0.2f, damping = 0.85f,
                                            onLongClick = { msgMenu = absIndex to m }
                                        ) {}
                                        .clip(shape)
                                        .then(
                                            // 2026-12-19：默认档气泡改走共享协议的自绘（BubblePainter：
                                            // 底色 / 玻璃高光 / 描边 / DIY 底图压暗），自定义色仍走老路径。
                                            if (bubbleStyle == 0 && !bubbleIsCustom(mine)) {
                                                Modifier.drawBehind {
                                                    BubblePainter.draw(
                                                        scope = this,
                                                        size = androidx.compose.ui.geometry.Size(
                                                            size.width.toFloat(), size.height.toFloat()
                                                        ),
                                                        theme = th,
                                                        isMine = mine,
                                                        density = this,
                                                        base = bubbleBgBmp,
                                                        tail = if (mine) BubblePainter.Tail.END
                                                        else BubblePainter.Tail.START
                                                    )
                                                }
                                            } else Modifier
                                                .background(bubbleFill(mine))
                                                .border(1.dp, bubbleBorder(mine), shape)
                                        )
                                        .padding(horizontal = bubblePadH, vertical = bubblePadV)
                                ) {
                                    // 引用回复的原文块（Api.Msg.quote，持久化 "q"）
                                    if (m.quote.isNotBlank()) {
                                        Box(Modifier.padding(bottom = 6.dp)) {
                                            Text(
                                                "引用：${m.quote.take(40)}",
                                                fontSize = V2.micro,
                                                color = bubbleTextFor(mine).copy(alpha = 0.72f),
                                                maxLines = 2,
                                                modifier = Modifier.clip(squircle(8.dp))
                                                    .background(bubbleTextFor(mine).copy(alpha = 0.08f))
                                                    .padding(horizontal = 8.dp, vertical = 4.dp)
                                            )
                                        }
                                    }
                                    if (m.img.isNotBlank()) {
                                        EmojiImage(
                                            url = m.img,
                                            modifier = Modifier.size(120.dp),
                                            radius = V2.bubbleRadius
                                        )
                                    } else {
                                        // 正文色跟气泡底色走；括号内心 OS 用同色的 62% 透明
                                        // （原来是 dimInk，深底上等于隐形）。
                                        val tc = bubbleTextFor(mine)
                                        Text(
                                            text = chatAnnotated(
                                                m.content, tc, tc.copy(alpha = 0.62f),
                                                visibleLen = visibleLen,
                                                dimEnabled = annotDim
                                            ),
                                            fontSize = fontSp.sp,
                                            lineHeight = lineSp.sp,
                                            letterSpacing = 0.2.sp
                                        )
                                    }
                                }
                            }
                        }
                        if (mine) {
                            Spacer(Modifier.width(bubbleGap))
                            if (showAvatar) MeBubbleAvatar(avatarSize, meAvatarUrl, avatarStamp)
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
            // 语音提示条：淡入 + 从下方上移（对齐 iOS `.transition(.move(edge: .bottom).combined(with: .opacity))`）
            AnimatedVisibility(
                visible = speechHint.isNotBlank(),
                enter = toastEnter,
                exit = toastExit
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

            // 引用条（长按气泡「引用回复」后钉在输入栏上方；× 取消）
            AnimatedVisibility(
                visible = pendingQuote.isNotBlank(),
                enter = toastEnter,
                exit = toastExit
            ) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 2.dp)
                        .clip(squircle(12.dp)).background(glassFill)
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("引用：", fontSize = V2.tiny, color = accent, fontWeight = FontWeight.Medium)
                    Text(
                        pendingQuote.take(40), fontSize = V2.tiny, color = dimInk,
                        maxLines = 1, modifier = Modifier.weight(1f)
                    )
                    Text(
                        "取消", fontSize = V2.tiny, color = accent,
                        modifier = Modifier.pressScale(scale = 0.94f) { pendingQuote = "" }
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
                        // 输入条回弹：只在绘制阶段读 `inputBarScale`，不触发重组；
                        // 排在 clip/background 之前，整条胶囊（底 + 内容）一起缩。
                        .graphicsLayer {
                            val s = inputBarScale.value
                            scaleX = s; scaleY = s
                        }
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
                            // 点输入框（首次聚焦）给输入条一个 0.98 → 1 的轻弹；用数组记状态，不触发重组。
                            // 只挂 onFocusChanged，绝不挂 pointerInput 抢手势 —— 长按由 BasicTextField
                            // 原生处理，系统「全选 / 复制 / 粘贴」文本选择菜单照常弹出。
                            modifier = Modifier.fillMaxWidth().onFocusChanged { fs ->
                                if (fs.isFocused && !inputFocusWas[0]) kickInputBar(0.98f)
                                inputFocusWas[0] = fs.isFocused
                            }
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
                            kickInputBar(0.98f)      // 切文字 / 切语音：输入条 0.98 → 1 轻弹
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
                            onClickKeyboard = { voiceMode = false; cancelZone = false; kickInputBar(0.98f) },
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

        // 长按菜单动作轻提示（复制 / 引用 / 删除 / 撤回），弹簧 + 淡入，1.8s 后自行收起
        AnimatedVisibility(
            visible = toast.isNotBlank(),
            enter = toastEnter,
            exit = toastExit,
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 96.dp)
        ) {
            Box(
                Modifier.clip(squircle(14.dp))
                    .background(
                        if (dark) Color(0xFF2B3140).copy(alpha = 0.94f)
                        else Color(0xFF1C2231).copy(alpha = 0.88f)
                    )
                    .padding(horizontal = 14.dp, vertical = 8.dp)
            ) {
                Text(toast, fontSize = V2.tiny, color = Color.White)
            }
        }
    }

    // 2026-12-12 用户口径：三点直接进角色设置整页（`roleset:<pid>`），半屏二级菜单整块删除。
    // 原来那套聊天设置（模式 / 回复方式 / 记忆）仍在角色设置页的「聊天模式」里；
    // 清空会话 / 重命名 / 导出在角色设置页与「我 → 聊天记录」里，聊天内只留这一条主路径。


    // ── 电话菜单（2026-12-19，对齐 iOS 2.0：App 内通话 / 让 AI 打电话给我） ──
    if (callMenu) {
        ModalBottomSheet(
            onDismissRequest = { callMenu = false },
            containerColor = frostedSheetColor()
        ) {
            Column(Modifier.fillMaxWidth().padding(horizontal = V2.gutter).padding(bottom = 26.dp)) {
                Text(
                    "通话", fontSize = V2.title, fontWeight = FontWeight.SemiBold, color = ink,
                    modifier = Modifier.padding(vertical = 6.dp)
                )
                Spacer(Modifier.height(4.dp))
                SheetAction("在 App 内直接通话") {
                    callMenu = false
                    outgoingCall()
                }
                Spacer(Modifier.height(8.dp))
                SheetAction("让 AI 打电话给我（约 4 秒后）") {
                    callMenu = false
                    AutoCallScheduler.scheduleOneShot(ctx, 4000, pid, charName, charAvatar)
                    err = "约 4 秒后 AI 会打给你，请回到桌面接听"
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    "不定时打电话在「角色设置 → 不定时打电话」里开关。",
                    fontSize = V2.tiny, color = dimInk
                )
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
                    Text("完成", fontSize = V2.body, color = accent, modifier = Modifier.pressScale(scale = 0.94f) { stickerOpen = false })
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

    // ── 消息气泡长按菜单（苹果风底部动作表，对齐 iOS bubbleActionMenu）──────
    // 只列真实可用的项：项目没有跨会话转发能力，也不显示「转发」空按钮；
    // 后端没有聊天消息撤回接口，「撤回」按要求走本地删除并明确提示「仅本地」。
    val menu = msgMenu
    if (menu != null) {
        val (idx, m) = menu
        val source = menuText(m)
        val actions = buildList {
            if (source.isNotEmpty()) {
                add(BubbleAction("复制", false) {
                    copyToClipboard(ctx, source)   // ChatScreen.kt 的 internal 剪贴板工具
                    showToast("已复制")
                })
                add(BubbleAction("引用回复", false) {
                    pendingQuote = source.take(40)
                    showToast("已引用，输入回复")
                })
            }
            if (m.role == "user") {
                add(BubbleAction("撤回", true) { removeMessageAt(idx, recalled = true) })
            }
            add(BubbleAction("删除", true) { removeMessageAt(idx, recalled = false) })
        }
        ModalBottomSheet(
            onDismissRequest = { msgMenu = null },
            containerColor = frostedSheetColor()
        ) {
            AnimatedVisibility(
                visible = true,
                enter = fadeIn(tween(180, easing = Motion.easeOut)) +
                    slideInVertically(iosSpring(damping = 0.82f, response = 0.3f)) { it / 3 },
                modifier = Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .padding(bottom = 26.dp)
            ) {
                Column {
                    Text(
                        "消息", fontSize = V2.title, fontWeight = FontWeight.SemiBold, color = ink,
                        modifier = Modifier.padding(vertical = 4.dp)
                    )
                    if (source.isNotEmpty()) {
                        Text(
                            source.take(80), fontSize = V2.tiny, color = dimInk, maxLines = 2,
                            modifier = Modifier.padding(bottom = 10.dp)
                        )
                    }
                    actions.forEachIndexed { i, a ->
                        if (i > 0) Spacer(Modifier.height(8.dp))
                        Row(
                            Modifier.fillMaxWidth()
                                // pressScale 排在 clip/background 之前，整行一起压回弹
                                .pressScale(scale = 0.97f, response = 0.2f, damping = 0.8f) {
                                    msgMenu = null
                                    a.run()
                                }
                                .clip(squircle(14.dp))
                                .background(
                                    if (a.danger) V2.alert.copy(alpha = 0.10f)
                                    else (if (dark) Color.White.copy(alpha = 0.10f)
                                    else Color.White.copy(alpha = 0.72f))
                                )
                                .padding(horizontal = 16.dp, vertical = 13.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                a.label, fontSize = V2.body,
                                fontWeight = if (a.danger) FontWeight.Medium else FontWeight.Normal,
                                color = if (a.danger) V2.alert else ink
                            )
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
private fun MeBubbleAvatar(size: Dp, url: String, stamp: Long) {
    // 1.1.107 的 `ctxRef!!` 空指针早修了（MainActivity 掉了 init 那次；AvatarStore 自己
    // 现在也不再抛异常）。但那版之后我方头像**只**读 `AvatarStore.file("me")`，
    // 没手动换过头像的用户永远看到「我」字 —— 用户这次投诉的一半就是这个。
    // 现在统一走 BubbleAvatar：`me.jpg`（用户换的）→ `/v1/me` 的 avatar → 「我」。
    BubbleAvatar(url, "我", size, "me", stamp)
}

/**
 * 聊天页头像（2026-12-11 重做，两侧共用）。
 *
 * 来源按顺序试，全都没有才回退首字：
 *   1. `AvatarStore.file(pid)` —— 用户自己在设置里换的头像（`<pid>.jpg` / `me.jpg`）；
 *   2. `url` 是本地绝对路径（编辑页刚选的那张）→ 直接解码；
 *   3. `url` 是远程（`/v1/media/xxx.jpg` 或 http(s)）→ 上次下载的副本（URL 变了自动重下）
 *      → 再没有才真下载一次，落盘到 `AvatarStore.remoteFile(pid)`。
 *
 * 解码一律 `decodeSampled(…, px, px)`（`inSampleSize` 缩放），整张大图不进内存；
 * `stamp` 是头像文件的 mtime 版本戳，换头像后 `remember` / `LaunchedEffect` 立刻重跑。
 * 所有文件 / 网络 IO 都在 `LaunchedEffect` 的 IO 线程里，**组合阶段不碰 IO**。
 */
@Composable
private fun BubbleAvatar(url: String, name: String, size: Dp, cachePid: String, stamp: Long) {
    val px = (size.value * 3).toInt().coerceIn(96, 384)
    var bmp by remember(url, cachePid, stamp, px) {
        mutableStateOf<android.graphics.Bitmap?>(null)
    }
    LaunchedEffect(url, cachePid, stamp, px) {
        bmp = withContext(Dispatchers.IO) { loadBubbleAvatar(url, cachePid, px) }
    }
    Avatar(bmp, name, size)
}

/** 头像加载本体（**只在 IO 线程调**）：本地覆盖 → 本地路径 → 远程缓存 → 下载。*/
private fun loadBubbleAvatar(url: String, pid: String, px: Int): android.graphics.Bitmap? {
    // 1. 用户手动换过的头像，优先级最高
    if (pid.isNotBlank()) {
        val f = runCatching { AvatarStore.file(pid) }.getOrNull()
        if (f != null && f.exists() && f.length() > 64) {
            val b = com.aevis.android.data.decodeSampledFile(f.absolutePath, px, px)
            if (b != null) return b
            runCatching { f.delete() }   // 坏文件清掉，别每次组合都白解一遍
        }
    }
    val u = url.trim()
    if (u.isBlank()) return null
    // 2. 本地绝对路径（`file:` / `/data/` / `/storage/`）
    if (isLocalFile(u)) return com.aevis.android.data.decodeSampledFile(localImagePath(u), px, px)
    // 3. 远程：先看上次下载的副本（来源 URL 没变才算命中），没有再下
    if (pid.isNotBlank()) AvatarStore.loadRemote(pid, u, px)?.let { return it }
    val bytes = runCatching { Api.fetchImageRaw(u) }.getOrNull() ?: return null
    if (pid.isNotBlank()) runCatching { AvatarStore.storeRemote(pid, u, bytes) }
    return runCatching {
        java.io.ByteArrayInputStream(bytes).use {
            com.aevis.android.data.decodeSampled(it, px, px)
        }
    }.getOrNull()
}

@Composable
private fun CircleIcon(
    @androidx.annotation.DrawableRes icon: Int,
    tint: Color,
    rotate: Float = 0f,
    onClick: () -> Unit
) {
    // 顶栏圆钮：iOS `ChatTopCircleButton` 走 AEPressScaleStyle（按下 0.96，短促回弹，不果冻）。
    // `pressScale` 排在 clip/background 之前，整颗圆（底 + 图标）一起缩。
    Box(
        Modifier.size(36.dp)
            .pressScale(scale = 0.96f, response = 0.2f, damping = 0.85f, onClick = onClick)
            .clip(CircleShape)
            .background(Color.White.copy(alpha = 0.62f)),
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
    // 输入栏圆钮（麦克风 / 键盘 / 笑脸）：iOS `roundBarButton` 走 PressScaleButtonStyle（0.92 + spring 0.22/0.7）
    Box(
        Modifier.size(34.dp).pressScale(scale = 0.92f, response = 0.22f, damping = 0.7f, onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = tint, modifier = Modifier.size(22.dp))
    }
}

@Composable
private fun InputCircle(tint: Color, onClick: () -> Unit) {
    // 发送键「有字才出现」（iOS ChatView.swift:482）：入场给一个 0.7 → 1 的短弹簧，克制不夸张；
    // 按下走 PressScaleButtonStyle 的 0.92。
    val on = motionEnabled()
    val pop = remember { Animatable(if (on) 0.7f else 1f) }
    LaunchedEffect(on) {
        if (on) pop.animateTo(1f, iosSpring(damping = 0.72f, response = 0.28f)) else pop.snapTo(1f)
    }
    Box(
        Modifier.size(30.dp)
            .graphicsLayer { val s = pop.value; scaleX = s; scaleY = s }
            .pressScale(scale = 0.92f, response = 0.22f, damping = 0.7f, onClick = onClick)
            .clip(CircleShape).background(tint),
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
    // 加号：同上 PressScaleButtonStyle（0.92 + spring 0.22/0.7）
    Box(
        Modifier.size(30.dp)
            .pressScale(scale = 0.92f, response = 0.22f, damping = 0.7f, onClick = onClick)
            .clip(CircleShape).background(tint),
        contentAlignment = Alignment.Center
    ) {
        Text("＋", fontSize = 18.sp, color = Color.White)
    }
}

@Composable
private fun SheetAction(label: String, onClick: () -> Unit) {
    Column(
        Modifier.pressScale(scale = 0.95f, response = 0.22f, damping = 0.75f, onClick = onClick)
            .clip(squircle(14.dp)).background(Color.White.copy(alpha = 0.65f))
            .padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text(label, fontSize = V2.tiny, color = V2.accent)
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
 * 聊天页顶栏进场（2026-12-27）：淡入 + 6dp 自上方落定，`Motion.easeOut` / 300ms。
 *
 * 没有直接挂 `Modifier.motionAppear`：一是聊天页顶栏不是自绘玻璃（只是 56dp 的返回 / 标题 / 三个圆钮），
 * 二是 motionAppear 每帧在组合期读进度（模糊半径要重建 Modifier）会带着整列内容一起重组；
 * 这里只在 `graphicsLayer` 绘制阶段读进度，零重组。`motionEnabled()` 关闭时直接到位。
 */
@Composable
private fun Modifier.topBarAppear(durationMillis: Int = Motion.PAGE, riseDp: Float = 6f): Modifier {
    val on = motionEnabled()
    val p = remember { Animatable(if (on) 0f else 1f) }
    LaunchedEffect(on) {
        if (on && p.value < 1f) {
            p.animateTo(1f, tween(durationMillis, easing = Motion.easeOut))
        } else if (!on) {
            p.snapTo(1f)
        }
    }
    return this.graphicsLayer {
        val v = p.value
        alpha = v.coerceIn(0f, 1f)
        translationY = -(1f - v) * riseDp * density
    }
}

/**
 * 聊天页提示条（错误条 / 语音提示）进出场（2026-12-27）：
 * 淡入 + 从下方上移，对齐 iOS `.transition(.move(edge: .bottom).combined(with: .opacity))`；
 * 高度同时展开 / 收起，列表不会「跳」一下。进场用 iOS 短弹簧，退场用 tween 干脆收掉。
 */
private val toastEnter: EnterTransition =
    fadeIn(tween(180, easing = Motion.easeOut)) +
        slideInVertically(iosSpring(damping = 0.82f, response = 0.3f)) { it / 2 } +
        expandVertically(tween(220, easing = Motion.easeOut))

private val toastExit: ExitTransition =
    fadeOut(tween(140, easing = Motion.easeIn)) +
        slideOutVertically(tween(140, easing = Motion.easeIn)) { it / 4 } +
        shrinkVertically(tween(160, easing = Motion.easeIn))

/**
 * 气泡进场 + 按压反馈（2026-12-27 对齐 iOS `ChatView.BubblePopIn` / `BubblePressFeedback`）。
 *
 * iOS 原版（ChatView.swift:3863-3908 / :3914-3926）：
 *  · 进场：opacity 0→1、scale 0.86→1（锚点贴朝头像的内侧下角：我方 bottomTrailing，对方 bottomLeading）、
 *    12pt 位移（我方从右下、对方从左下抬上来），弹簧 `.spring(response: 0.42, dampingFraction: 0.72)`；
 *    同批到达的多条按 `popSlot`（离末尾第几条）错峰 55ms、最多叠 3 档，一条条「弹」出来；
 *  · 按压：`.scaleEffect(pressed ? 0.97 : 1)` + `.spring(response: 0.2, dampingFraction: 0.8)`，
 *    用 `simultaneousGesture` 旁听，不抢列表滚动 —— Android 这边用 [pressFeedback]（Initial pass 只看不吞）。
 *
 * `animate = false`（历史消息 / 滚动复用）时直接是终态，一帧都不播；
 * `motionEnabled()` 关闭时同样直接到位。
 * 「播不播」在首次组合时锁存进 `play` —— 之后父级重组、`animate` 变成 false 也不会打断
 * 正在跑的弹簧（旧版 `else if (!animate) p.snapTo(1f)` 会把播到一半的气泡直接拍到终态硬切）。
 * 缩放 / 位移 / 透明度都只在 `graphicsLayer` 绘制阶段读，弹簧跑起来不触发重组。
 */
@Composable
private fun BubblePopIn(animate: Boolean, mine: Boolean, slot: Int = 0, content: @Composable () -> Unit) {
    val on = motionEnabled()
    // 首次组合时若已经是新消息：直接从 0 起播（避免先露一帧终态）；否则从终态开始。
    val p = remember { Animatable(if (animate && on) 0f else 1f) }
    // 只播一次：播过之后 fresh 区间被下一批消息顶掉（animate 变 false）也不回退 / 不重播。
    var played by remember { mutableStateOf(false) }
    LaunchedEffect(animate, on) {
        if (animate && on) {
            if (!played) {
                played = true
                p.snapTo(0f)
                // iOS 同款错峰：同批到的多条，离末尾越远越晚起步（最多 3 档 × 55ms）。
                // 等待期间 p 停在 0（透明），但气泡已占好 layout 位置，不会引起列表跳动。
                val wait = slot.coerceIn(0, 3) * 55L
                if (wait > 0) delay(wait)
                p.animateTo(1f, iosSpring(damping = 0.72f, response = 0.42f))
            }
        } else if (!played) {
            p.snapTo(1f)
        }
    }
    Box(Modifier.pressFeedback(scale = 0.97f, response = 0.2f, damping = 0.8f)) {
        Box(
            Modifier.graphicsLayer {
                val v = p.value
                alpha = v.coerceIn(0f, 1f)
                val s = 0.86f + 0.14f * v
                scaleX = s
                scaleY = s
                // 锚点：贴头像那一侧的下角（我方右下 / 对方左下），像从对话那一侧「蹦」出来
                transformOrigin = TransformOrigin(if (mine) 1f else 0f, 1f)
                // iOS：我方 offset(+12, +12)、对方 offset(-12, +12)；落定后归零
                val d = 1f - v
                translationX = d * (if (mine) 12f else -12f) * density
                translationY = d * 12f * density
            }
        ) { content() }
    }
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
    // 按住说话：iOS `voiceHolding` → `.scaleEffect(0.98)` + `.animation(.spring(response: 0.25, dampingFraction: 0.72))`
    // （ChatView.swift:2968-2970）。缩放值只在 graphicsLayer 读，不触发重组。
    val motionOn = motionEnabled()
    val holdScale by animateFloatAsState(
        targetValue = if (holding && motionOn) 0.98f else 1f,
        animationSpec = iosSpring(damping = 0.72f, response = 0.25f),
        label = "voiceHold"
    )

    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.weight(1f).height(36.dp)
                .graphicsLayer { scaleX = holdScale; scaleY = holdScale }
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

/** 明显的「锁手机 / 锁屏 / 锁住 xx / 把 xx 锁了 / 把手机递过来 / 我给你下指纹锁」意图（用于权限未开时的引导）。*/
private fun isLockRequest(text: String): Boolean {
    val t = text.replace(Regex("\\s+"), "")
    if (t.contains("解锁")) return false
    return t.contains("锁手机") || t.contains("锁屏") || t.contains("锁住") ||
        t.contains("锁上") || Regex(".{1,16}锁了").containsMatchIn(t) ||
        t.contains("锁app", ignoreCase = true) ||
        t.contains("把手机递过来") || t.contains("手机递给我") || t.contains("手机给我") ||
        t.contains("下指纹锁") || t.contains("指纹锁")
}
