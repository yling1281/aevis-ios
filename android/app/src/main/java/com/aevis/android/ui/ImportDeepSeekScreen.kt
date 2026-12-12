package com.aevis.android.ui

import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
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
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.ChatArchive
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.PersonaLib
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * 导入 DeepSeek（2026-12-12 从占位页做成真功能）。
 *
 * 用户口径：主页「服务」里点进来要能真把 DeepSeek 的对话搬过来。两条路：
 *   1. **分享链接**：`POST /v1/import/deepseek/parse` 服务端抓取 → 会话列表 →
 *      选角色 → 按本地会话口径合并（`ChatArchive.applyJson`，同一套去重 / 占位角色逻辑）；
 *   2. **本地 zip**：用户自己导出的压缩包，`java.util.zip` 那条路复用
 *      `ChatArchive.prepare` / `apply`（跟「我 → 导入聊天记录」完全同一条路径）。
 *
 * 失败一律写在页面上的红字里（不全靠 Toast），空态 / 加载态各有一句人话。
 */
@Composable
fun ImportDeepSeekScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val ink = MaterialTheme.colorScheme.onSurface
    val dim = ink.copy(alpha = 0.5f)

    var url by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var err by remember { mutableStateOf("") }
    var zipBusy by remember { mutableStateOf(false) }

    var parsed by remember { mutableStateOf<Api.DeepseekParse?>(null) }
    var selected by remember { mutableStateOf<Set<String>>(emptySet()) }
    var importing by remember { mutableStateOf(false) }
    var importErr by remember { mutableStateOf("") }

    var personas by remember { mutableStateOf<List<Api.Persona>>(emptyList()) }
    var target by remember { mutableStateOf("") }

    var history by remember { mutableStateOf(dsHistory(ctx)) }

    LaunchedEffect(Unit) {
        personas = withContext(Dispatchers.IO) {
            runCatching { PersonaLib.localList() }.getOrElse { emptyList() }
        }
        if (target.isBlank()) target = personas.firstOrNull()?.id.orEmpty()
    }

    fun toast(msg: String) {
        Toast.makeText(ctx, msg, Toast.LENGTH_SHORT).show()
    }

    /** 本地 zip：选中 → 预检 → 合并写入。跟「我 → 导入聊天记录」同一条路径。*/
    val zipLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        // 用户点了取消：把「正在读取…」收回去，别让按钮永远卡在那个状态
        if (uri == null) {
            zipBusy = false
            return@rememberLauncherForActivityResult
        }
        zipBusy = true
        err = ""
        scope.launch {
            val msg = withContext(Dispatchers.IO) {
                runCatching {
                    val plan = ChatArchive.prepare(ctx, uri)
                        ?: return@runCatching "这个文件不认（要 Aevis 导出的 zip，或 DeepSeek 的对话 JSON）"
                    val r = ChatArchive.apply(ctx, plan, merge = true)
                    if (r.err.isNotBlank()) "导入失败：${r.err}"
                    else "已导入 ${r.convs} 个会话 · ${r.msgs} 条消息 · ${r.images} 张图片"
                }.getOrElse { "读取文件失败：${it.message ?: "未知错误"}" }
            }
            zipBusy = false
            if (msg.startsWith("已导入")) {
                toast(msg)
                dsHistoryAdd(ctx, "本地 zip", dsImportedCount(msg), "—")
                history = dsHistory(ctx)
            } else {
                err = msg
            }
        }
    }

    BackHandler { onBack() }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("导入 DeepSeek"), onBack = onBack)

        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(horizontal = V2.gutter)
        ) {
            // ---------- 三步说明 ----------
            V2Card(Modifier.padding(top = 4.dp)) {
                Text(
                    tr("把 DeepSeek 里的对话搬到这边的角色下"),
                    fontSize = V2.body, fontWeight = FontWeight.SemiBold
                )
                Spacer(Modifier.height(8.dp))
                DsStep("1", tr("在 DeepSeek 里打开要搬的对话，点「分享」复制链接"))
                DsStep("2", tr("把链接粘到下面，点「开始下载」"))
                DsStep("3", tr("选一个角色，导入后会接在这个角色的聊天记录后面"))
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("也可以直接选 DeepSeek 导出的 zip / JSON 文件（含图片也能认）。"),
                    fontSize = V2.micro, lineHeight = 17.sp, color = ink.copy(alpha = 0.4f)
                )
            }

            Spacer(Modifier.height(12.dp))

            // ---------- 链接输入 ----------
            V2Card(Modifier.padding(bottom = 12.dp)) {
                Text(tr("分享链接"), fontSize = V2.micro, color = dim)
                Spacer(Modifier.height(6.dp))
                Box(
                    Modifier.fillMaxWidth()
                        .clip(squircle(12.dp))
                        .background(ink.copy(alpha = 0.05f))
                        .padding(horizontal = 12.dp, vertical = 12.dp)
                ) {
                    if (url.isEmpty()) {
                        Text(
                            tr("https://chat.deepseek.com/share/…"),
                            fontSize = V2.sub, color = ink.copy(alpha = 0.3f)
                        )
                    }
                    BasicTextField(
                        value = url,
                        onValueChange = { url = it },
                        singleLine = true,
                        textStyle = TextStyle(fontSize = V2.sub, color = ink),
                        modifier = Modifier.fillMaxWidth()
                    )
                }
                Spacer(Modifier.height(10.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    DsButton(
                        text = if (busy) tr("正在下载…") else tr("开始下载"),
                        enabled = !busy && url.trim().isNotEmpty(),
                        modifier = Modifier.weight(1f)
                    ) {
                        if (busy) return@DsButton
                        busy = true
                        err = ""
                        scope.launch {
                            val r = withContext(Dispatchers.IO) {
                                runCatching { Api.deepseekParse(url) }
                                    .getOrElse {
                                        Api.DeepseekParse(false, emptyList(), err = "请求失败：${it.message ?: "未知错误"}")
                                    }
                            }
                            busy = false
                            if (!r.ok) {
                                err = r.err.ifBlank { "下载失败" }
                            } else if (r.convs.isEmpty()) {
                                err = tr("这个链接里没有解析出对话（可能被删了，或者需要登录才能看）")
                            } else {
                                parsed = r
                                importErr = ""
                                selected = r.convs.map { it.id }.toSet()
                            }
                        }
                    }
                    Spacer(Modifier.width(10.dp))
                    DsButton(
                        text = if (zipBusy) tr("正在读取…") else tr("导入本地 zip"),
                        enabled = !zipBusy,
                        modifier = Modifier.weight(1f),
                        solid = false
                    ) {
                        zipBusy = true
                        runCatching {
                            zipLauncher.launch(
                                arrayOf(
                                    "application/zip", "application/json",
                                    "application/octet-stream", "text/plain", "*/*"
                                )
                            )
                        }.onFailure {
                            zipBusy = false
                            err = tr("没有可用的文件选择器")
                        }
                    }
                }
                if (err.isNotBlank()) {
                    Spacer(Modifier.height(8.dp))
                    Text(err, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert)
                }
            }

            // ---------- 已导入列表 ----------
            Spacer(Modifier.height(12.dp))
            Text(
                tr("已导入"), fontSize = V2.micro, fontWeight = FontWeight.Medium,
                color = ink.copy(alpha = 0.45f)
            )
            Spacer(Modifier.height(6.dp))
            if (history.isEmpty()) {
                Box(
                    Modifier.fillMaxWidth()
                        .clip(squircle(16.dp))
                        .background(ink.copy(alpha = 0.04f))
                        .padding(vertical = 28.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        tr("还没有导入过。上面粘个链接试试。"),
                        fontSize = V2.tiny, color = ink.copy(alpha = 0.42f)
                    )
                }
            } else {
                V2Card(pad = 0.dp) {
                    history.forEachIndexed { i, h ->
                        if (i > 0) {
                            Box(
                                Modifier.fillMaxWidth().height(0.5.dp)
                                    .padding(start = V2.gutter)
                                    .background(ink.copy(alpha = 0.07f))
                            )
                        }
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text(
                                    h.title, fontSize = V2.sub, fontWeight = FontWeight.Medium,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis
                                )
                                Spacer(Modifier.height(2.dp))
                                Text(
                                    tr("%d 条 · 导入到「%s」· %s", h.msgs, h.persona, h.time),
                                    fontSize = V2.micro, color = ink.copy(alpha = 0.4f)
                                )
                            }
                        }
                    }
                }
            }

            Spacer(Modifier.height(12.dp))
            Text(
                tr("导入只写在这台设备上，重复导入会按内容去重，不会把已有的聊天冲掉。"),
                fontSize = V2.micro, lineHeight = 17.sp, color = ink.copy(alpha = 0.35f)
            )
            Spacer(Modifier.height(30.dp))
        }
    }

    // ---------- 解析结果 → 选会话 + 选角色 ----------
    val p = parsed
    if (p != null) {
        DsImportSheet(
            parse = p,
            selected = selected,
            personas = personas,
            target = target,
            importing = importing,
            importErr = importErr,
            onToggle = { id ->
                selected = if (selected.contains(id)) selected - id else selected + id
            },
            onTarget = { target = it },
            onDismiss = { if (!importing) parsed = null },
            onImport = {
                if (importing) return@DsImportSheet
                val pid = target
                if (pid.isBlank()) {
                    toast(tr("先在广场下载或创建一个角色"))
                    return@DsImportSheet
                }
                val picked = p.convs.filter { selected.contains(it.id) }
                if (picked.isEmpty()) {
                    toast(tr("至少选一个会话"))
                    return@DsImportSheet
                }
                importing = true
                val name = personas.firstOrNull { it.id == pid }?.name.orEmpty().ifBlank { "这个角色" }
                scope.launch {
                    val msg = withContext(Dispatchers.IO) {
                        runCatching {
                            val json = Api.deepseekConvsJson(pid, picked)
                            val r = ChatArchive.applyJson(ctx, json, merge = true)
                            if (r.err.isNotBlank()) "导入失败：${r.err}"
                            else tr("已导入 %d 条消息", r.msgs)
                        }.getOrElse { "导入失败：${it.message ?: "未知错误"}" }
                    }
                    importing = false
                    if (msg.startsWith("已导入")) {
                        dsHistoryAdd(
                            ctx,
                            picked.first().title.let { t ->
                                if (picked.size > 1) "$t 等 ${picked.size} 个会话" else t
                            },
                            picked.sumOf { it.messages.size },
                            name
                        )
                        history = dsHistory(ctx)
                        parsed = null
                        toast(msg)
                    } else {
                        // 失败**不关半窗**：用户刚挑好的会话 / 角色还在，改成窗内红字说明原因
                        importErr = msg
                    }
                }
            }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DsImportSheet(
    parse: Api.DeepseekParse,
    selected: Set<String>,
    personas: List<Api.Persona>,
    target: String,
    importing: Boolean,
    importErr: String,
    onToggle: (String) -> Unit,
    onTarget: (String) -> Unit,
    onDismiss: () -> Unit,
    onImport: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val picked = parse.convs.filter { selected.contains(it.id) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = frostedSheetColor(),
        scrimColor = frostedScrimColor()
    ) {
        Column(
            Modifier.fillMaxWidth()
                .padding(horizontal = V2.gutter)
                .navigationBarsPadding()
        ) {
            Text(
                tr("已下载 %d 个会话", parse.convs.size),
                fontSize = V2.sectionTitle, fontWeight = FontWeight.SemiBold
            )
            Spacer(Modifier.height(3.dp))
            Text(
                tr("%d 条消息 · %d 字", parse.msgCount, parse.chars),
                fontSize = V2.micro, color = ink.copy(alpha = 0.45f)
            )
            if (parse.warnings.isNotEmpty()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    parse.warnings.joinToString("；"),
                    fontSize = V2.micro, lineHeight = 16.sp, color = ink.copy(alpha = 0.55f)
                )
            }

            Spacer(Modifier.height(10.dp))
            Column(
                Modifier.fillMaxWidth().heightIn(max = 240.dp)
                    .verticalScroll(rememberScrollState())
            ) {
                parse.convs.forEach { c ->
                    val on = selected.contains(c.id)
                    Row(
                        Modifier.fillMaxWidth()
                            .clip(squircle(12.dp))
                            .background(if (on) V2.accent.copy(alpha = 0.08f) else Color.Transparent)
                            .tapable { onToggle(c.id) }
                            .padding(horizontal = 10.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Box(
                            Modifier.size(18.dp).clip(CircleShape)
                                .background(if (on) V2.accent else ink.copy(alpha = 0.12f)),
                            contentAlignment = Alignment.Center
                        ) {
                            if (on) Text("✓", fontSize = 11.sp, color = Color.White)
                        }
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f)) {
                            Text(
                                c.title, fontSize = V2.sub, fontWeight = FontWeight.Medium,
                                maxLines = 1, overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                tr("%d 条消息", c.messages.size),
                                fontSize = V2.micro, color = ink.copy(alpha = 0.4f)
                            )
                        }
                    }
                }
            }

            Spacer(Modifier.height(12.dp))
            Text(tr("导到哪个角色"), fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
            Spacer(Modifier.height(6.dp))
            if (personas.isEmpty()) {
                Text(
                    tr("本地还没有角色 —— 先去广场下载一个，或自己创建一个。"),
                    fontSize = V2.tiny, color = V2.alert
                )
            } else {
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    personas.forEach { ps ->
                        val on = ps.id == target
                        Text(
                            ps.name.ifBlank { tr("未命名") },
                            fontSize = V2.tiny,
                            fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                            color = if (on) V2.accent else ink.copy(alpha = 0.6f),
                            maxLines = 1,
                            modifier = Modifier
                                .clip(squircle(10.dp))
                                .background(if (on) V2.accent.copy(alpha = 0.14f) else ink.copy(alpha = 0.05f))
                                .tapable { onTarget(ps.id) }
                                .padding(horizontal = 12.dp, vertical = 7.dp)
                        )
                    }
                }
            }

            Spacer(Modifier.height(14.dp))
            if (importErr.isNotBlank()) {
                Text(
                    importErr, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert,
                    modifier = Modifier.padding(bottom = 8.dp)
                )
            }
            DsButton(
                text = if (importing) tr("正在导入…") else tr("导入 %d 条消息", picked.sumOf { it.messages.size }),
                enabled = !importing && picked.isNotEmpty() && target.isNotBlank(),
                modifier = Modifier.fillMaxWidth()
            ) { onImport() }
            Spacer(Modifier.height(18.dp))
        }
    }
}

@Composable
private fun DsStep(n: String, text: String) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().padding(vertical = 4.dp),
        verticalAlignment = Alignment.Top
    ) {
        Box(
            Modifier.size(18.dp).clip(CircleShape)
                .background(V2.accent.copy(alpha = 0.12f)),
            contentAlignment = Alignment.Center
        ) {
            Text(n, fontSize = 10.sp, fontWeight = FontWeight.Bold, color = V2.accent)
        }
        Spacer(Modifier.width(8.dp))
        Text(
            text, fontSize = V2.tiny, lineHeight = 18.sp, color = ink.copy(alpha = 0.65f),
            modifier = Modifier.weight(1f)
        )
    }
}

/** 整宽按钮（实底 / 描边两档），高度走 minHeight，系统大字号不会裁字。*/
@Composable
private fun DsButton(
    text: String,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    solid: Boolean = true,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val bg = when {
        !solid -> ink.copy(alpha = 0.05f)
        enabled -> V2.accent
        else -> ink.copy(alpha = 0.12f)
    }
    val fg = when {
        !solid -> if (enabled) V2.accent else ink.copy(alpha = 0.35f)
        enabled -> Color.White
        else -> ink.copy(alpha = 0.35f)
    }
    Box(
        modifier
            .clip(squircle(13.dp))
            .background(bg)
            .tapable(enabled = enabled) { onClick() }
            .heightIn(min = 44.dp)
            .padding(horizontal = 12.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(text, fontSize = V2.sub, fontWeight = FontWeight.Medium, color = fg, textAlign = TextAlign.Center)
    }
}

// ---------------------------------------------------------------- 本地「已导入」记录

/**
 * 导入历史（只在这台设备上）：标题 / 条数 / 目标角色 / 时间。
 * 后端没有「导入记录」接口，硬造一个列表等于编数据 —— 所以记本地实际做过的事。
 */
private data class DsHistory(val title: String, val msgs: Int, val persona: String, val time: String)

private const val DS_PREFS = "aevis_ds_import"
private const val DS_KEY = "items"
private const val DS_MAX = 30

private fun dsHistory(ctx: android.content.Context): List<DsHistory> {
    val raw = ctx.getSharedPreferences(DS_PREFS, android.content.Context.MODE_PRIVATE)
        .getString(DS_KEY, "") ?: return emptyList()
    if (raw.isBlank()) return emptyList()
    return runCatching {
        val arr = JSONArray(raw)
        (0 until arr.length()).mapNotNull { i ->
            val o = arr.optJSONObject(i) ?: return@mapNotNull null
            DsHistory(
                title = o.optString("t").ifBlank { "DeepSeek 会话" },
                msgs = o.optInt("n", 0),
                persona = o.optString("p").ifBlank { "—" },
                time = o.optString("d")
            )
        }
    }.getOrDefault(emptyList())
}

private fun dsHistoryAdd(
    ctx: android.content.Context,
    title: String,
    msgs: Int,
    persona: String
) {
    val sp = ctx.getSharedPreferences(DS_PREFS, android.content.Context.MODE_PRIVATE)
    val arr = JSONArray()
    arr.put(
        JSONObject()
            .put("t", title)
            .put("n", msgs)
            .put("p", persona)
            .put("d", java.text.SimpleDateFormat("MM-dd HH:mm", java.util.Locale.US)
                .format(java.util.Date()))
    )
    // 新的在前，最多留 30 条（本地展示用，不是业务数据）
    runCatching {
        val old = JSONArray(sp.getString(DS_KEY, "[]") ?: "[]")
        for (i in 0 until minOf(old.length(), DS_MAX - 1)) arr.put(old.optJSONObject(i) ?: continue)
    }
    sp.edit().putString(DS_KEY, arr.toString()).apply()
}

/** 从「已导入 N 个会话 · M 条消息 · K 张图片」里抠出 M（zip 分支用）。*/
private fun dsImportedCount(msg: String): Int {
    val m = Regex("·\\s*(\\d+)\\s*条消息").find(msg) ?: return 0
    return m.groupValues.getOrNull(1)?.toIntOrNull() ?: 0
}
