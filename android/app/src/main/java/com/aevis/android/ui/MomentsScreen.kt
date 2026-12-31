package com.aevis.android.ui

import android.content.Context
import android.graphics.Bitmap
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.ChatPrefs
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import com.aevis.android.data.decodeSampledFile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** 微信朋友圈昵称蓝（真朋友圈版式要求，独立于 Aevis 主题色）。 */
private val WeChatBlue = Color(0xFF576B95)

/** 封面 230dp 减去顶栏 52dp：滚过这段距离后顶栏离开封面，切成磨砂白底。 */
private val MomentCoverScrollThreshold = 178.dp

private data class MomentComment(val author: String, val text: String)

/**
 * 朋友圈（2026-12-30 照真朋友圈重做，build288 区分背景与右上角）。
 *
 * - 封面头图（230dp）：优先取用户自定义主背景（AppBgStore / ChatPrefs 同一份本机图），
 *   叠墨靛蓝渐层蒙版保证白色昵称与相机图标可读；没自定义图时沿用墨靛蓝渐变。
 * - 右下角 66dp 白边头像压过封面底边；列表通栏白底 + 发丝线，无悬浮圆角白卡。
 * - 右上角在封面内是白色相机，滚出封面后顶栏切 `frostedSheetColor()` + 墨靛蓝图标；
 *   点击相机弹「写一条动态 / 让 TA 发一条（AI）/ 从相册选图」小菜单，不再静默发 AI 文案。
 * - 滚动判定走 `snapshotFlow` + `distinctUntilChanged`，只有布尔翻转才重组，不逐帧抖动。
 * - 本地持久化：SharedPreferences 存 JSON，重启还在；旧数据无 liked/comments/image 时按默认值读。
 */
private data class Moment(
    val id: Long,
    val author: String,
    val text: String,
    val ts: Long,
    val likes: Int,
    val mine: Boolean,
    val ai: Boolean,
    val liked: Boolean = false,
    val comments: List<MomentComment> = emptyList(),
    val image: String = ""
)

private object MomentStore {
    private const val F = "aevis_moments"
    private const val K = "items"

    private fun sp(ctx: Context) = ctx.getSharedPreferences(F, Context.MODE_PRIVATE)

    fun load(ctx: Context): MutableList<Moment> {
        val raw = sp(ctx).getString(K, "") ?: ""
        if (raw.isBlank()) return mutableListOf()
        return try {
            val arr = JSONArray(raw)
            (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                val cs = o.optJSONArray("comments")
                val comments = if (cs == null) emptyList() else (0 until cs.length()).mapNotNull { j ->
                    val c = cs.optJSONObject(j) ?: return@mapNotNull null
                    MomentComment(c.optString("author"), c.optString("text"))
                }
                Moment(
                    o.optLong("id"), o.optString("author"), o.optString("text"),
                    o.optLong("ts"), o.optInt("likes"),
                    o.optBoolean("mine"), o.optBoolean("ai"),
                    o.optBoolean("liked", false), comments,
                    o.optString("image")
                )
            }.toMutableList()
        } catch (e: Exception) {
            mutableListOf()
        }
    }

    fun save(ctx: Context, list: List<Moment>) {
        val arr = JSONArray()
        list.forEach {
            val cs = JSONArray()
            it.comments.forEach { c ->
                cs.put(JSONObject().put("author", c.author).put("text", c.text))
            }
            arr.put(
                JSONObject().put("id", it.id).put("author", it.author).put("text", it.text)
                    .put("ts", it.ts).put("likes", it.likes).put("mine", it.mine).put("ai", it.ai)
                    .put("liked", it.liked).put("comments", cs)
                    .put("image", it.image)
            )
        }
        sp(ctx).edit().putString(K, arr.toString()).apply()
    }
}

private fun relTime(ts: Long): String {
    val d = (System.currentTimeMillis() - ts) / 1000
    return when {
        d < 60 -> "刚刚"
        d < 3600 -> "${d / 60} 分钟前"
        d < 86400 -> "${d / 3600} 小时前"
        else -> "${d / 86400} 天前"
    }
}

/** 动态页封面专用背景：读主背景用户图（AppBgStore.import 写进 appBgValue 的本机图）。*/
@Composable
private fun momentCoverBitmap(): Bitmap? {
    val type = ChatPrefs.appBgType
    val bgValue = ChatPrefs.appBgValue
    val ver = ChatPrefs.bgVersion
    val key = "$type|$bgValue|$ver"
    return produceState<Bitmap?>(initialValue = null, key) {
        if (type != "image" || bgValue.isBlank()) {
            value = null
            return@produceState
        }
        // 复用 PageBackdrop 已解码的那一份，切进动态页不再解第二次
        if (AppBackdropCache.key.startsWith("$bgValue|")) {
            val cached = AppBackdropCache.blurred ?: AppBackdropCache.bitmap
            if (cached != null) {
                value = cached
                return@produceState
            }
        }
        value = withContext(Dispatchers.IO) {
            if (isLocalFile(bgValue)) decodeSampledFile(localImagePath(bgValue), 1080, 1080)
            else Api.fetchImage(bgValue, 1080)
        }
    }.value
}

/** 本地动态配图（相册选图复制到 files/moments/ 后的绝对路径）。*/
@Composable
private fun momentImage(path: String): Bitmap? = produceState<Bitmap?>(
    initialValue = null, path
) {
    if (path.isBlank()) {
        value = null
        return@produceState
    }
    value = withContext(Dispatchers.IO) { decodeSampledFile(localImagePath(path), 900, 900) }
}.value

@Composable
fun MomentsScreen(onBack: () -> Unit, asTab: Boolean = false) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()
    val thresholdPx = with(LocalDensity.current) { MomentCoverScrollThreshold.toPx() }

    var list by remember { mutableStateOf<List<Moment>>(MomentStore.load(ctx)) }
    var aiBusy by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf("") }
    var replyTo by remember { mutableStateOf<Long?>(null) }
    var replyText by remember { mutableStateOf("") }
    var publishMenu by remember { mutableStateOf(false) }
    var composeOpen by remember { mutableStateOf(false) }
    var draft by remember { mutableStateOf("") }
    // 2026-12-31：草稿的 AI 配图（本地 files/moments/ai_*.jpg 绝对路径）+ 生图状态
    var draftImg by remember { mutableStateOf("") }
    var imgBusy by remember { mutableStateOf(false) }
    var draftErr by remember { mutableStateOf("") }

    val me = remember { Api.cachedMe() }
    val meName = me?.nickname.orEmpty().ifBlank { tr("我") }
    val meAvatar = me?.avatar.orEmpty()
    val coverBmp = momentCoverBitmap()

    // 只有「是否还在封面区」这一个布尔翻转才重组顶栏，避免每帧 recomposition 抖动
    var onCover by remember { mutableStateOf(true) }
    LaunchedEffect(listState, thresholdPx) {
        snapshotFlow {
            listState.firstVisibleItemIndex == 0 &&
                listState.firstVisibleItemScrollOffset < thresholdPx
        }.distinctUntilChanged().collect { onCover = it }
    }

    fun save(next: List<Moment>) {
        list = next
        MomentStore.save(ctx, next)
    }

    val photoPick = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia()
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val path = withContext(Dispatchers.IO) {
                runCatching {
                    val dir = File(ctx.filesDir, "moments")
                    if (!dir.exists()) dir.mkdirs()
                    val dst = File(dir, "m_${System.currentTimeMillis()}.jpg")
                    ctx.contentResolver.openInputStream(uri)?.use { input ->
                        dst.outputStream().use { out -> input.copyTo(out) }
                    }
                    dst.absolutePath
                }.getOrNull()
            }
            if (path.isNullOrBlank()) {
                note = tr("图片读取失败，换一张试试")
            } else {
                val now = System.currentTimeMillis()
                save(listOf(Moment(now, meName, "", now, 0, true, false, image = path)) + list)
                note = tr("已发布图片动态")
            }
        }
    }

    fun toggleLike(m: Moment) {
        save(list.map { if (it.id == m.id) it.copy(liked = !it.liked) else it })
    }

    fun sendComment(m: Moment, raw: String) {
        val t = raw.trim()
        if (t.isEmpty()) return
        save(list.map {
            if (it.id == m.id) it.copy(comments = it.comments + MomentComment(meName, t)) else it
        })
        replyText = ""
        replyTo = null
    }

    /**
     * 「AI 配图」（2026-12-31）：用草稿文本当提示词调 `Api.generateImage`，
     * 成功后把 `/v1/media/…` 图片下载进 `files/moments/ai_*.jpg`（跟相册选图同一处落盘），
     * 挂到草稿配图上刷新预览。网络/写文件全在 IO 线程；busy 期间按钮禁用防重复。
     */
    fun aiComposeImage() {
        if (imgBusy) return
        val prompt = draft.trim()
        if (prompt.isEmpty()) {
            draftErr = tr("先写点想法，再让 AI 配图")
            return
        }
        imgBusy = true
        draftErr = ""
        scope.launch {
            val path = withContext(Dispatchers.IO) {
                runCatching {
                    val model = runCatching { Api.imageModels().firstOrNull()?.id }.getOrNull()
                        ?.takeIf { it.isNotBlank() }
                        ?: "gemini-3.1-flash-lite-image"
                    val url = Api.generateImage(prompt, model)
                    if (url.isNullOrBlank()) return@runCatching null
                    val abs = if (url.startsWith("http")) url
                              else Api.baseUrl().trimEnd('/') + "/" + url.trimStart('/')
                    val conn = (java.net.URL(abs).openConnection() as java.net.HttpURLConnection).apply {
                        connectTimeout = 15000
                        readTimeout = 45000
                        setRequestProperty("Accept", "image/*")
                    }
                    try {
                        if (conn.responseCode !in 200..299) return@runCatching null
                        val dir = File(ctx.filesDir, "moments")
                        if (!dir.exists()) dir.mkdirs()
                        val dst = File(dir, "ai_${System.currentTimeMillis()}.jpg")
                        conn.inputStream.use { input ->
                            dst.outputStream().use { out -> input.copyTo(out) }
                        }
                        if (dst.length() <= 0L) { runCatching { dst.delete() }; null }
                        else dst.absolutePath
                    } finally {
                        runCatching { conn.disconnect() }
                    }
                }.getOrNull()
            }
            imgBusy = false
            if (path.isNullOrBlank()) {
                draftErr = Api.lastImageError.ifBlank { tr("AI 配图失败，稍后再试") }
            } else {
                draftImg = path
                draftErr = ""
            }
        }
    }

    /** 显式菜单项「让 TA 发一条」：保留 AI 代写，但绝不静默直接发。 */
    fun askAiPost() {
        if (aiBusy) return
        aiBusy = true
        note = ""
        scope.launch {
            val txt = withContext(Dispatchers.IO) {
                runCatching {
                    Api.chat(
                        "deepseek-flash",
                        listOf(Api.Msg("user",
                            "用第一人称写一条朋友圈，20-40 字，生活化、有点情绪，" +
                                "不要话题标签，不要引号，直接给正文。")),
                        "你是一个真实的人，说话口语化，不发广告。"
                    )
                }.getOrNull()
            }
            aiBusy = false
            if (txt.isNullOrBlank()) {
                note = tr("AI 没写成，检查网络或额度")
            } else {
                val now = System.currentTimeMillis()
                save(listOf(Moment(now, "TA", txt.trim(), now, 0, false, true)) + list)
                note = tr("TA 发了一条")
            }
        }
    }

    val fg = if (onCover) Color.White else V2.accent

    Box(Modifier.fillMaxSize().background(V2.bgLight)) {
        LazyColumn(state = listState, modifier = Modifier.fillMaxSize()) {
            item(key = "cover") {
                MomentCoverHeader(coverBmp, meName, meAvatar)
            }
            if (note.isNotBlank()) {
                item(key = "note") {
                    Text(
                        note, fontSize = 11.5.sp, color = V2.hint,
                        modifier = Modifier.fillMaxWidth().background(V2.bgLight)
                            .padding(horizontal = 16.dp, vertical = 5.dp)
                    )
                }
            }
            if (list.isEmpty()) {
                item(key = "empty") {
                    Box(
                        Modifier.fillMaxWidth().height(260.dp).background(V2.cardLight),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(tr("还没有动态，点右上角相机发布"), fontSize = 13.sp, color = V2.hint)
                    }
                }
            } else {
                itemsIndexed(list, key = { _, m -> m.id }) { i, m ->
                    MomentItem(
                        m = m,
                        index = i,
                        meName = meName,
                        replyOpen = replyTo == m.id,
                        replyText = replyText,
                        onReplyText = { replyText = it },
                        onLike = { toggleLike(m) },
                        onComment = {
                            replyTo = if (replyTo == m.id) null else m.id
                            replyText = ""
                        },
                        onSendComment = { sendComment(m, it) }
                    )
                    Spacer(Modifier.height(1.dp).fillMaxWidth().background(V2.lineLight))
                }
            }
            item(key = "bottom") { Spacer(Modifier.height(72.dp).background(V2.cardLight)) }
        }

        // 悬浮顶栏：封面内透明 + 白图标；滚出封面切磨砂白底 + 墨靛蓝图标
        Column(
            Modifier.align(Alignment.TopStart).fillMaxWidth()
                .statusBarsPadding()
        ) {
            Row(
                Modifier.fillMaxWidth().height(52.dp)
                    .background(if (onCover) Color.Transparent else frostedSheetColor())
                    .padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (!asTab) {
                    Box(
                        Modifier.size(44.dp).clip(CircleShape).tapable { onBack() },
                        contentAlignment = Alignment.Center
                    ) { Text("‹", fontSize = 28.sp, color = fg) }
                } else {
                    Spacer(Modifier.width(8.dp))
                }
                Spacer(Modifier.weight(1f))
                Box(
                    Modifier.size(44.dp).clip(CircleShape).tapable { publishMenu = true },
                    contentAlignment = Alignment.Center
                ) {
                    if (aiBusy) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(20.dp),
                            strokeWidth = 2.dp,
                            color = fg
                        )
                    } else {
                        Icon(
                            painter = painterResource(R.drawable.ic_att_camera),
                            contentDescription = tr("发布"),
                            tint = fg,
                            modifier = Modifier.size(24.dp)
                        )
                    }
                    DropdownMenu(
                        expanded = publishMenu,
                        onDismissRequest = { publishMenu = false }
                    ) {
                        DropdownMenuItem(
                            text = { Text(tr("写一条动态")) },
                            onClick = {
                                publishMenu = false
                                draftImg = ""
                                draftErr = ""
                                composeOpen = true
                            }
                        )
                        DropdownMenuItem(
                            text = { Text(tr("让 TA 发一条（AI 代写）")) },
                            onClick = { publishMenu = false; askAiPost() }
                        )
                        DropdownMenuItem(
                            text = { Text(tr("从相册选图")) },
                            onClick = {
                                publishMenu = false
                                photoPick.launch(
                                    androidx.activity.result.PickVisualMediaRequest(
                                        ActivityResultContracts.PickVisualMedia.ImageOnly
                                    )
                                )
                            }
                        )
                    }
                }
            }
            if (!onCover) {
                Box(Modifier.fillMaxWidth().height(0.6.dp).background(V2.lineLight))
            }
        }
    }

    if (composeOpen) {
        AlertDialog(
            onDismissRequest = { composeOpen = false },
            title = { Text(tr("发一条动态")) },
            text = {
                Column {
                    androidx.compose.material3.OutlinedTextField(
                        value = draft,
                        onValueChange = { draft = it },
                        placeholder = { Text(tr("这一刻的想法…")) },
                        modifier = Modifier.fillMaxWidth(),
                        minLines = 3,
                        maxLines = 5
                    )
                    Spacer(Modifier.height(8.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        // 「AI 配图」：用草稿文本当提示词生图；busy 时禁用防重复
                        Box(
                            Modifier.clip(squircle(10.dp))
                                .background(V2.wellLight)
                                .tapable { if (!imgBusy) aiComposeImage() }
                                .padding(horizontal = 12.dp, vertical = 6.dp)
                        ) {
                            Text(
                                if (imgBusy) tr("AI 配图中…") else tr("AI 配图"),
                                fontSize = 12.5.sp, fontWeight = FontWeight.Medium,
                                color = if (imgBusy) V2.hint else V2.accent
                            )
                        }
                        if (imgBusy) {
                            Spacer(Modifier.width(8.dp))
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp, color = V2.accent
                            )
                        }
                        if (draftImg.isNotBlank() && !imgBusy) {
                            Spacer(Modifier.width(10.dp))
                            Text(
                                tr("移除配图"), fontSize = 12.sp, color = V2.hint,
                                modifier = Modifier.tapable { draftImg = "" }
                                    .padding(horizontal = 4.dp, vertical = 6.dp)
                            )
                        }
                    }
                    if (draftErr.isNotBlank()) {
                        Spacer(Modifier.height(5.dp))
                        Text(draftErr, fontSize = 11.5.sp, color = Color(0xFFD0483C))
                    }
                    val preview = momentImage(draftImg)
                    if (preview != null) {
                        Spacer(Modifier.height(8.dp))
                        Image(
                            bitmap = preview.asImageBitmap(),
                            contentDescription = tr("AI 配图"),
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxWidth().heightIn(max = 180.dp)
                                .clip(squircle(8.dp))
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val t = draft.trim()
                    if (t.isNotBlank() || draftImg.isNotBlank()) {
                        val now = System.currentTimeMillis()
                        save(listOf(Moment(now, meName, t, now, 0, true, false, image = draftImg)) + list)
                        draft = ""
                        draftImg = ""
                        draftErr = ""
                        note = tr("已发布")
                    }
                    composeOpen = false
                }) { Text(tr("发布")) }
            },
            dismissButton = {
                TextButton(onClick = { composeOpen = false }) { Text(tr("取消")) }
            }
        )
    }
}

/** 封面头图（独立动态页背景 + 墨靛蓝渐层蒙版）+ 右下角头像（下半部压过封面底边）。 */
@Composable
private fun MomentCoverHeader(
    coverBmp: Bitmap?,
    meName: String,
    meAvatar: String
) {
    Box(Modifier.fillMaxWidth().height(264.dp)) {
        Box(Modifier.fillMaxWidth().height(230.dp)) {
            if (coverBmp != null) {
                // 用户自定义主背景：铺满封面 + 墨靛蓝渐层蒙版，白字/白图标始终可读
                Image(
                    bitmap = coverBmp.asImageBitmap(), contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize()
                )
                Box(
                    Modifier.fillMaxSize().background(
                        Brush.verticalGradient(
                            listOf(
                                V2.accent.copy(alpha = 0.78f),
                                V2.accentLift.copy(alpha = 0.52f),
                                V2.accentDeep.copy(alpha = 0.76f)
                            )
                        )
                    )
                )
                Box(
                    Modifier.fillMaxSize().background(
                        Brush.verticalGradient(
                            listOf(
                                Color.Black.copy(alpha = 0.22f),
                                Color.Transparent,
                                Color.Black.copy(alpha = 0.16f)
                            )
                        )
                    )
                )
            } else {
                Box(
                    Modifier.fillMaxSize().background(
                        Brush.verticalGradient(listOf(V2.accent, V2.accentLift, V2.brandSoft))
                    )
                )
            }

            // 苹果风柔光装饰
            Box(
                Modifier.size(180.dp).align(Alignment.TopStart).offset(x = (-55).dp, y = (-45).dp)
                    .clip(CircleShape).background(Color.White.copy(alpha = 0.07f))
            )
            Box(
                Modifier.size(140.dp).align(Alignment.BottomStart).offset(x = 40.dp, y = 30.dp)
                    .clip(CircleShape).background(Color.White.copy(alpha = 0.05f))
            )

            // 昵称压在封面右下、头像左侧（白色）
            Text(
                meName,
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = Color.White,
                modifier = Modifier.align(Alignment.BottomEnd)
                    .padding(end = 96.dp, bottom = 22.dp)
            )
        }

        // 头像：66dp 白边方框，向下偏移 33dp，下半部压过封面底边
        Box(
            Modifier.align(Alignment.TopEnd).padding(end = 16.dp).offset(y = 197.dp)
                .size(66.dp).clip(squircle(16.dp)).background(V2.cardLight).padding(3.dp)
        ) {
            Avatar(meAvatar, meName, 60.dp)
        }
    }
}

/** 真朋友圈条目：通栏、42dp 微圆角方头像、微信蓝昵称、灰薄底操作条、点赞与评论行。 */
@Composable
private fun MomentItem(
    m: Moment,
    index: Int,
    meName: String,
    replyOpen: Boolean,
    replyText: String,
    onReplyText: (String) -> Unit,
    onLike: () -> Unit,
    onComment: () -> Unit,
    onSendComment: (String) -> Unit
) {
    var shown by remember { mutableStateOf(false) }
    var moreOpen by remember { mutableStateOf(false) }
    LaunchedEffect(m.id) {
        delay((index.coerceAtMost(5) * 60).toLong())
        shown = true
    }
    val p by animateFloatAsState(
        targetValue = if (shown) 1f else 0f,
        animationSpec = spring(dampingRatio = 0.62f, stiffness = Spring.StiffnessLow),
        label = "moment"
    )

    val author = m.author.ifBlank { "TA" }
    val tint = avatarSeedColor(author)
    val likeText = buildString {
        if (m.likes > 0) {
            append("TA")
            if (m.likes > 1) append(" 等 ${m.likes} 人")
        }
        if (m.liked) {
            if (isNotEmpty()) append(", ")
            append(meName)
        }
    }
    val photo = momentImage(m.image)

    Column(
        Modifier.fillMaxWidth()
            .graphicsLayer {
                alpha = p.coerceIn(0f, 1f)
                translationY = (1f - p) * 26f
            }
            .padding(start = 16.dp, end = 16.dp, top = 15.dp, bottom = 14.dp)
    ) {
        Row(Modifier.fillMaxWidth()) {
            Box(
                Modifier.size(42.dp).clip(squircle(6.dp))
                    .background(tint.copy(alpha = if (m.ai) 0.22f else 0.15f)),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    author.take(1), fontSize = 17.sp,
                    fontWeight = FontWeight.Medium, color = tint
                )
            }
            Spacer(Modifier.width(11.dp))
            Column(Modifier.weight(1f)) {
                Text(author, fontSize = 14.5.sp, fontWeight = FontWeight.Medium, color = WeChatBlue)
                Spacer(Modifier.height(5.dp))
                if (m.text.isNotBlank()) {
                    Text(m.text, fontSize = 15.sp, color = V2.textPrimary, lineHeight = 22.sp)
                }
                if (photo != null) {
                    Spacer(Modifier.height(7.dp))
                    Image(
                        bitmap = photo.asImageBitmap(),
                        contentDescription = tr("动态图片"),
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxWidth().heightIn(max = 260.dp)
                            .clip(squircle(8.dp))
                    )
                }

                // 时间 + 「··」更多
                Row(
                    Modifier.fillMaxWidth().padding(top = 7.dp),
                    horizontalArrangement = Arrangement.End,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(relTime(m.ts), fontSize = 11.5.sp, color = V2.hint)
                    Spacer(Modifier.width(6.dp))
                    Box(
                        Modifier.size(24.dp).clip(squircle(5.dp)).tapable { moreOpen = !moreOpen },
                        contentAlignment = Alignment.Center
                    ) {
                        Text("··", fontSize = 15.sp, fontWeight = FontWeight.Bold, color = WeChatBlue)
                    }
                }
                if (moreOpen) {
                    Row(
                        Modifier.fillMaxWidth().padding(top = 3.dp),
                        horizontalArrangement = Arrangement.End
                    ) {
                        Row(Modifier.clip(squircle(6.dp)).background(V2.cardLight)
                            .padding(horizontal = 2.dp, vertical = 1.dp)) {
                            Text(
                                tr("赞"), fontSize = 12.sp, color = WeChatBlue,
                                modifier = Modifier.tapable { moreOpen = false; onLike() }
                                    .padding(horizontal = 12.dp, vertical = 4.dp)
                            )
                            Spacer(Modifier.width(1.dp).height(16.dp).background(V2.lineLight)
                                .align(Alignment.CenterVertically))
                            Text(
                                tr("评论"), fontSize = 12.sp, color = WeChatBlue,
                                modifier = Modifier.tapable { moreOpen = false; onComment() }
                                    .padding(horizontal = 12.dp, vertical = 4.dp)
                            )
                        }
                    }
                }

                Spacer(Modifier.height(7.dp))
                // 灰薄底操作条：「♡ 赞」「评论」
                Row(
                    Modifier.clip(squircle(5.dp)).background(V2.wellLight)
                        .padding(horizontal = 1.dp, vertical = 1.dp)
                ) {
                    Box(
                        Modifier.clip(squircle(4.dp)).tapable { onLike() }
                            .padding(horizontal = 14.dp, vertical = 6.dp)
                    ) {
                        Text(
                            if (m.liked) "♥ ${tr("已赞")}" else "♡ ${tr("赞")}",
                            fontSize = 12.5.sp,
                            color = if (m.liked) WeChatBlue else V2.textSecondary
                        )
                    }
                    Spacer(Modifier.width(1.dp).height(18.dp).background(V2.lineLight)
                        .align(Alignment.CenterVertically))
                    Box(
                        Modifier.clip(squircle(4.dp)).tapable { onComment() }
                            .padding(horizontal = 14.dp, vertical = 6.dp)
                    ) {
                        Text(tr("评论"), fontSize = 12.5.sp, color = V2.textSecondary)
                    }
                }

                if (likeText.isNotBlank()) {
                    Spacer(Modifier.height(6.dp))
                    Text("♡ $likeText", fontSize = 13.5.sp, color = WeChatBlue, lineHeight = 20.sp)
                }
                if (m.comments.isNotEmpty()) {
                    Spacer(Modifier.height(4.dp))
                    m.comments.forEach { c ->
                        Text("${c.author}：${c.text}", fontSize = 13.5.sp,
                            color = V2.textPrimary, lineHeight = 20.sp)
                    }
                }
                if (replyOpen) {
                    Spacer(Modifier.height(8.dp))
                    Row(
                        Modifier.fillMaxWidth().clip(squircle(6.dp)).background(V2.wellLight)
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        BasicTextField(
                            value = replyText,
                            onValueChange = onReplyText,
                            textStyle = TextStyle(fontSize = 13.5.sp, color = V2.textPrimary),
                            singleLine = true,
                            modifier = Modifier.weight(1f).padding(vertical = 4.dp)
                        )
                        Box(
                            Modifier.clip(squircle(10.dp)).tapable { onSendComment(replyText) }
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        ) { Text(tr("发送"), fontSize = 12.5.sp, color = WeChatBlue) }
                    }
                }
            }
        }
    }
}
