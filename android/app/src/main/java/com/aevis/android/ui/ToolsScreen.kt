package com.aevis.android.ui

import android.content.Context
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * 全局「工具」页（2026-12-11）。
 *
 * 用户原话：「发言方式和模型这些都是可以调的，表情包也是可以……就是那个可用工具它是
 * 所有的……你要单独做一个叫工具这个东西……在我们主页就是单独做一个工具，这个东西它是
 * 所有全局的」。
 *
 * 所以工具**不再按机器人各存一份**：这里是唯一一份，`POST /v1/qqbot/tools` 整份提交，
 * 对所有角色、以及 QQ 里的回复统一生效。QQ 接入页那行只是跳过来。
 *
 * 本地缓存（[TOOLS_PREFS]）的意义：没登录 / 断网时也能把上次的状态画出来，
 * 不当成「已经生效」的承诺 —— 真值永远以服务端 `status.tools` 为准。
 */

/** 全局工具缓存（`aevis_tools_global`，键 `tools`，值是 JSON）。*/
private const val TOOLS_PREFS = "aevis_tools_global"
private const val TOOLS_KEY = "tools"

/**
 * 一项工具。[id] 就是后端白名单里的键（合法键只有这 10 个，改这里要同步后端）。
 * 默认**全开**：服务端 `status.tools` 没配过时的语义就是全 true。
 */
internal class AevisTool(val id: String, val name: String, val desc: String, val group: String)

/** 10 项工具，顺序即界面顺序；分组见 [group]。*/
internal fun aevisTools(): List<AevisTool> = listOf(
    AevisTool("sticker", "表情包", "聊天时发表情包", "聊天增强"),
    AevisTool("search", "联网搜索", "查新闻、时事和网页", "聊天增强"),
    AevisTool("mood", "情绪控制", "更明确地表达情绪", "聊天增强"),
    AevisTool("revise", "修改设定", "按你的要求改自己的设定", "聊天增强"),
    AevisTool("memory", "记忆检索", "想起你们以前聊过的事", "记忆"),
    AevisTool("notebook", "笔记本", "把你说过的事记下来", "记忆"),
    AevisTool("profile", "资料卡", "看你的资料和偏好", "记忆"),
    AevisTool("diary", "日记与周记", "写日记、整理这一周", "记忆"),
    AevisTool("wake", "唤醒器", "该说话的时候主动找你", "陪伴"),
    AevisTool("silence", "适时不回", "不方便的时候就先不说话", "陪伴")
)

private fun toolsSp(ctx: Context) =
    ctx.getSharedPreferences(TOOLS_PREFS, Context.MODE_PRIVATE)

/** 读本地缓存；缺的键按默认（开）补齐，保证永远是完整 10 项。*/
internal fun loadGlobalTools(ctx: Context): Map<String, Boolean> {
    val raw = toolsSp(ctx).getString(TOOLS_KEY, "").orEmpty()
    val o = runCatching { if (raw.isBlank()) null else JSONObject(raw) }.getOrNull()
    val m = LinkedHashMap<String, Boolean>()
    aevisTools().forEach { t -> m[t.id] = o?.optBoolean(t.id, true) ?: true }
    return m
}

internal fun saveGlobalTools(ctx: Context, m: Map<String, Boolean>) {
    val o = JSONObject()
    m.forEach { (k, v) -> o.put(k, v) }
    toolsSp(ctx).edit().putString(TOOLS_KEY, o.toString()).apply()
}

/** 已开启几项（QQ 页那行副文案「全局 · N 项」用）。*/
internal fun globalToolsOnCount(ctx: Context): Int = loadGlobalTools(ctx).count { it.value }

@Composable
fun ToolsScreen(onBack: () -> Unit) {
    BackHandler { onBack() }
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    var tools by remember { mutableStateOf(loadGlobalTools(ctx)) }
    var saving by remember { mutableStateOf(false) }

    fun toast(s: String) = Toast.makeText(ctx, s, Toast.LENGTH_SHORT).show()

    // 冷启动：先用本地缓存画出来（未登录也有东西看），再拿服务端那份校准
    LaunchedEffect(Unit) {
        val st = withContext(Dispatchers.IO) { runCatching { Api.qqStatus() }.getOrNull() }
        val remote = st?.tools.orEmpty()
        if (remote.isNotEmpty()) {
            val merged = LinkedHashMap<String, Boolean>()
            aevisTools().forEach { t -> merged[t.id] = remote[t.id] ?: true }
            tools = merged
            saveGlobalTools(ctx, merged)
        }
    }

    val onCount = tools.count { it.value }

    /** 改动即整份提交；失败回滚到上一份（不做「已生效」的假承诺）。*/
    fun setTool(id: String, on: Boolean) {
        if (saving) return
        val prev = tools
        val next = LinkedHashMap(tools)
        next[id] = on
        tools = next
        saving = true
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching { Api.qqSetTools(next) }.getOrDefault(false)
            }
            saving = false
            if (ok) {
                saveGlobalTools(ctx, next)
            } else {
                tools = prev
                toast(Api.lastQqError.ifBlank { tr("保存失败") })
            }
        }
    }

    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        AppBackdrop(Modifier.fillMaxSize())

        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            SubPageHeader(title = "工具", onBack = onBack)
            Column(
                Modifier.fillMaxSize()
                    .verticalScroll(rememberScrollState())
                    .padding(bottom = 30.dp)
            ) {
                // ---------- 顶部：已开启 N / 10 ----------
                GlassSurface(
                    dark = dark,
                    modifier = Modifier.padding(start = V2.gutter, end = V2.gutter, top = 4.dp),
                    corner = 18.dp
                ) {
                    Column(Modifier.fillMaxWidth().padding(16.dp)) {
                        Row(verticalAlignment = Alignment.Bottom) {
                            Text(
                                tr("已开启 %d / %d", onCount, aevisTools().size),
                                fontSize = 19.sp, fontWeight = FontWeight.SemiBold,
                                color = ink
                            )
                        }
                        Spacer(Modifier.height(8.dp))
                        // 一条细进度：开得越多越满，不做动画（滚动时省一次重绘）
                        Box(
                            Modifier.fillMaxWidth().height(5.dp)
                                .clip(CircleShape)
                                .background(ink.copy(alpha = 0.09f))
                        ) {
                            Box(
                                Modifier.fillMaxWidth(
                                    (onCount.toFloat() / aevisTools().size).coerceIn(0f, 1f)
                                )
                                    .fillMaxSize()
                                    .clip(CircleShape)
                                    .background(V2.accent)
                            )
                        }
                        Spacer(Modifier.height(10.dp))
                        Text(
                            tr("对所有角色、以及 QQ 里的回复统一生效"),
                            fontSize = 11.5.sp, lineHeight = 16.sp,
                            color = ink.copy(alpha = 0.45f)
                        )
                    }
                }

                // ---------- 分组开关 ----------
                listOf("聊天增强", "记忆", "陪伴").forEach { group ->
                    val items = aevisTools().filter { it.group == group }
                    if (items.isEmpty()) return@forEach
                    Text(
                        tr(group), fontSize = V2.sub, fontWeight = FontWeight.Medium,
                        color = ink.copy(alpha = 0.5f),
                        modifier = Modifier.padding(
                            start = V2.gutter, top = 18.dp, bottom = 7.dp
                        )
                    )
                    GlassSurface(
                        dark = dark,
                        modifier = Modifier.padding(horizontal = V2.gutter),
                        corner = 18.dp
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            items.forEachIndexed { i, t ->
                                ToolSwitchRow(
                                    name = tr(t.name),
                                    desc = tr(t.desc),
                                    on = tools[t.id] != false,
                                    last = i == items.lastIndex
                                ) { v -> setTool(t.id, v) }
                            }
                        }
                    }
                }
            }
        }
    }
}

/** 带开关的一行（跟 QQ 页同尺寸，分隔线内缩 14dp）。*/
@Composable
private fun ToolSwitchRow(
    name: String,
    desc: String,
    on: Boolean,
    last: Boolean,
    onChange: (Boolean) -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().tapable { onChange(!on) }
                .padding(horizontal = 14.dp, vertical = 12.dp),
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
            ToolSwitch(on = on, onChange = onChange)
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

/** 小开关（38×22，跟设置页 / QQ 页同尺寸）。*/
@Composable
private fun ToolSwitch(on: Boolean, onChange: (Boolean) -> Unit) {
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
