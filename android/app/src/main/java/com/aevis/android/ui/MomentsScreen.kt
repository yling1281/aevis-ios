package com.aevis.android.ui

import android.content.Context
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** 微信朋友圈昵称蓝（真朋友圈版式要求，独立于 Aevis 主题色）。 */
private val WeChatBlue = Color(0xFF576B95)

private data class MomentComment(val author: String, val text: String)

/**
 * 朋友圈（2026-12-30 照真朋友圈重做）。
 *
 * - 封面头图 + 右下角头像压过底边 + 顶部相机图标（无文字按钮、无底部发布栏）
 * - 通栏白底 + 发丝线，无悬浮圆角卡片
 * - 条目入场：整行上浮 + 淡入 + spring 轻微回弹
 * - 本地持久化：SharedPreferences 存 JSON，重启还在；旧数据无 liked/comments 时按默认值读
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
    val comments: List<MomentComment> = emptyList()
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
                    o.optBoolean("liked", false), comments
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

@Composable
fun MomentsScreen(onBack: () -> Unit, asTab: Boolean = false) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    var list by remember { mutableStateOf<List<Moment>>(MomentStore.load(ctx)) }
    var aiBusy by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf("") }
    var replyTo by remember { mutableStateOf<Long?>(null) }
    var replyText by remember { mutableStateOf("") }

    val me = remember { Api.cachedMe() }
    val meName = me?.nickname.orEmpty().ifBlank { tr("我") }
    val meAvatar = me?.avatar.orEmpty()

    fun save(next: List<Moment>) {
        list = next
        MomentStore.save(ctx, next)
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

    Column(
        Modifier.fillMaxSize()
            .background(V2.bgLight)
            .statusBarsPadding()
    ) {
        // 封面头图（230dp）+ 右下角头像（下半部压过封面底边）
        Box(Modifier.fillMaxWidth().height(264.dp)) {
            Box(
                Modifier.fillMaxWidth().height(230.dp).background(
                    Brush.verticalGradient(listOf(V2.accent, V2.accentLift, V2.brandSoft))
                )
            ) {
                // 苹果风柔光装饰
                Box(
                    Modifier.size(180.dp).align(Alignment.TopStart).offset(x = (-55).dp, y = (-45).dp)
                        .clip(CircleShape).background(Color.White.copy(alpha = 0.07f))
                )
                Box(
                    Modifier.size(140.dp).align(Alignment.BottomStart).offset(x = 40.dp, y = 30.dp)
                        .clip(CircleShape).background(Color.White.copy(alpha = 0.05f))
                )

                // 顶栏：一级 tab 无返回箭头；右上角只放白色相机图标
                Row(
                    Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (!asTab) {
                        Box(
                            Modifier.size(44.dp).clip(CircleShape).tapable { onBack() },
                            contentAlignment = Alignment.Center
                        ) { Text("‹", fontSize = 28.sp, color = Color.White) }
                    } else {
                        Spacer(Modifier.width(8.dp))
                    }
                    Spacer(Modifier.weight(1f))
                    Box(
                        Modifier.size(44.dp).clip(CircleShape).tapable { askAiPost() },
                        contentAlignment = Alignment.Center
                    ) {
                        if (aiBusy) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(20.dp),
                                strokeWidth = 2.dp,
                                color = Color.White
                            )
                        } else {
                            Image(
                                painter = painterResource(R.drawable.ic_att_camera),
                                contentDescription = tr("发布"),
                                modifier = Modifier.size(24.dp)
                            )
                        }
                    }
                }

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

        if (note.isNotBlank()) {
            Text(
                note, fontSize = 11.5.sp, color = V2.hint,
                modifier = Modifier.fillMaxWidth().background(V2.bgLight)
                    .padding(horizontal = 16.dp, vertical = 5.dp)
            )
        }

        if (list.isEmpty()) {
            Box(
                Modifier.fillMaxWidth().weight(1f).background(V2.cardLight),
                contentAlignment = Alignment.Center
            ) {
                Text(tr("还没有动态，点右上角相机发布"), fontSize = 13.sp, color = V2.hint)
            }
        } else {
            LazyColumn(Modifier.weight(1f).background(V2.cardLight)) {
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
                Text(m.text, fontSize = 15.sp, color = V2.textPrimary, lineHeight = 22.sp)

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
