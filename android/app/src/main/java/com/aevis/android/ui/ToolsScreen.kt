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

/** 10 项工具，顺序即界面顺序；分组见 [group]。每一项都写清楚「它具体干什么」。*/
internal fun aevisTools(): List<AevisTool> = listOf(
    AevisTool("sticker", "表情包", "聊天时自己挑表情包发给你，不只是发文字", "聊天增强"),
    AevisTool("search", "联网搜索", "遇到新闻、时事、要查证的事，会去搜网页再回答", "聊天增强"),
    AevisTool("mood", "情绪控制", "让 TA 的情绪有起伏，高兴会明显高兴、不高光也看得出来", "聊天增强"),
    AevisTool("revise", "修改设定", "你说「以后别这样」，TA 能按你的要求改自己的人设并记住", "聊天增强"),
    AevisTool("memory", "记忆检索", "会主动翻你们以前的聊天，把相关的事想起来再说", "记忆"),
    AevisTool("notebook", "笔记本", "把你说过的重要的事记进本子，下次直接拿出来用", "记忆"),
    AevisTool("profile", "资料卡", "记下你的名字、喜好、忌讳，说话时顺着你的习惯来", "记忆"),
    AevisTool("diary", "日记与周记", "每天/每周写一篇关于你们的日记，你能在成长里看到", "记忆"),
    AevisTool("wake", "唤醒器", "隔一阵没说话时，TA 会主动来找你（不用你先开口）", "陪伴"),
    AevisTool("silence", "适时不回", "你在忙或半夜时，TA 会忍住不打扰，而不是一直发", "陪伴")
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
fun ToolsScreen(onBack: () -> Unit, onOpenQQ: () -> Unit = {}) {
    BackHandler { onBack() }
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    var tools by remember { mutableStateOf(loadGlobalTools(ctx)) }
    var saving by remember { mutableStateOf(false) }
    var err by remember { mutableStateOf("") }
    /** 服务端那份能不能对上（`null` = 还没来得及回读；`false` = 断网 / 没登录，画的是缓存）。*/
    var synced by remember { mutableStateOf<Boolean?>(null) }

    fun toast(s: String) = Toast.makeText(ctx, s, Toast.LENGTH_SHORT).show()

    /** 用服务端 `status.tools` 覆盖本地（缺的键按默认开）。返回服务端到底有没有给这份表。*/
    fun adoptRemote(st: Api.QqStatus?): Boolean {
        val remote = st?.tools.orEmpty()
        if (remote.isEmpty()) return false
        val merged = LinkedHashMap<String, Boolean>()
        aevisTools().forEach { t -> merged[t.id] = remote[t.id] ?: true }
        tools = merged
        saveGlobalTools(ctx, merged)
        return true
    }

    // 冷启动：先用本地缓存画出来（未登录也有东西看），再拿服务端那份校准
    // 2026-12-12（Phase 2）：回前台也重校准一次（st == null 时 adoptRemote 会原样返回，不动状态）
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch) {
        val st = withContext(Dispatchers.IO) { runCatching { Api.qqStatus() }.getOrNull() }
        synced = adoptRemote(st)
        if (st == null) err = Api.lastQqError.ifBlank { "" }
    }

    val onCount = tools.count { it.value }

    /**
     * 改动即整份提交 → **再回读一次** `GET /v1/qqbot/status` 校验。
     * 服务端没存上（或回读与提交不一致）就回滚并显示**服务端原话**，
     * 不做「看起来生效了」的假承诺。
     */
    fun setTool(id: String, on: Boolean) {
        if (saving) return
        val prev = tools
        val next = LinkedHashMap(tools)
        next[id] = on
        tools = next
        saving = true
        err = ""
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                val ok = runCatching { Api.qqSetTools(next) }.getOrDefault(false)
                if (!ok) {
                    false to (Api.lastQqError.ifBlank { "保存失败" })
                } else {
                    // 回读：服务端真的把这一项存成 on 了吗
                    val st = runCatching { Api.qqStatus() }.getOrNull()
                    val remote = st?.tools.orEmpty()
                    when {
                        st == null -> false to (Api.lastQqError.ifBlank { "已提交，但回读状态失败" })
                        remote.isEmpty() -> false to "服务端没返回工具状态，无法确认是否生效"
                        remote[id] != null && remote[id] != on ->
                            false to "服务端回读是「${if (remote[id] == true) "开" else "关"}」，没有按你的选择保存"
                        else -> true to ""
                    }
                }
            }
            saving = false
            if (res.first) {
                saveGlobalTools(ctx, next)
                synced = true
            } else {
                // 回读能拿到就以服务端为准（可能别人在别的端改过），拿不到就退回上一份
                if (!adoptRemote(withContext(Dispatchers.IO) {
                        runCatching { Api.qqStatus() }.getOrNull()
                    })
                ) {
                    tools = prev
                }
                synced = false
                err = res.second.ifBlank { "保存失败" }
                toast(err)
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

                // ---------- 保存状态 / 服务端原话 ----------
                if (saving) {
                    Text(
                        tr("正在保存并回读校验…"),
                        fontSize = V2.micro, color = ink.copy(alpha = 0.45f),
                        modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)
                    )
                }
                if (err.isNotBlank()) {
                    Text(
                        err, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert,
                        modifier = Modifier.padding(
                            start = V2.gutter, end = V2.gutter, top = 6.dp
                        )
                    )
                } else if (synced == false && !saving) {
                    Text(
                        tr("现在画的是本机缓存，没和服务端对上 —— 连上服务器后再改一次就会同步。"),
                        fontSize = V2.micro, lineHeight = 17.sp, color = ink.copy(alpha = 0.4f),
                        modifier = Modifier.padding(
                            start = V2.gutter, end = V2.gutter, top = 6.dp
                        )
                    )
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
                // ---------- 2026-12-19 QQ 入口（照 iOS ToolsView.qqCard）----------
                Text(
                    tr("QQ"), fontSize = V2.sub, fontWeight = FontWeight.Medium,
                    color = ink.copy(alpha = 0.5f),
                    modifier = Modifier.padding(start = V2.gutter, top = 18.dp, bottom = 7.dp)
                )
                GlassSurface(
                    dark = dark,
                    modifier = Modifier.padding(horizontal = V2.gutter),
                    corner = 18.dp
                ) {
                    Row(
                        Modifier.fillMaxWidth().tapable { onOpenQQ() }
                            .padding(horizontal = 14.dp, vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(tr("QQ 绑定 · 机器人设置"), fontSize = V2.body, color = ink)
                            Spacer(Modifier.height(2.dp))
                            Text(
                                tr("扫码绑定 QQ、六位码确认、机器人设置"),
                                fontSize = 10.5.sp, lineHeight = 15.sp,
                                color = ink.copy(alpha = 0.42f)
                            )
                        }
                        Text("›", fontSize = 18.sp, color = ink.copy(alpha = 0.3f))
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
