package com.aevis.android.ui

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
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
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.core.PersonaLib
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.zip.ZipInputStream

/**
 * 导入 DeepSeek（2026-12-12，**全本地**）。
 *
 * 用户口径：「云端砍」+「就是可以根据现有的聊天记录选择一个人设，然后进行合并聊天记录，
 * 也能添加聊天记录，也能单开一个角色。对话应该叫对话框。」
 *
 * 流程：**选对话框 → 选角色 → 选落法（合并 / 新建对话框）→ 导入 → 报结果**。
 *   · 解析：本机读文件（≤128MB，zip 逐 entry 流式）→ `java.util.zip` + `org.json`，**不调 `/v1/import/deepseek/…`**；
 *   · 粘链接：App 自己下字节（`HttpURLConnection`）再本地解，也不经服务器；
 *   · 落库：`Api.loadConv` / `Api.saveConv`（工程现成的一套，一人一条 `conv_<pid>`）。
 *
 * ⚠️ 本地消息模型 `Api.Msg` **没有时间字段**，所以「按时间戳顺序合并」只在导入这一侧生效：
 *   包内消息按时间排好后，用「内容锚点」插到已有记录里对应的位置（无锚点的落到末尾）。
 *   判重用「角色+内容」（见 [dsMerge]）。
 */
@Composable
fun ImportDeepSeekScreen(onBack: () -> Unit, onOpenChat: (String) -> Unit = {}) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val ink = MaterialTheme.colorScheme.onSurface
    val dim = ink.copy(alpha = 0.5f)

    var url by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var phase by remember { mutableStateOf("") }
    var err by remember { mutableStateOf("") }

    var parsed by remember { mutableStateOf<DsParsed?>(null) }
    var selected by remember { mutableStateOf<Set<String>>(emptySet()) }
    var mode by remember { mutableStateOf("merge") }
    var importing by remember { mutableStateOf(false) }
    var importErr by remember { mutableStateOf("") }
    var result by remember { mutableStateOf<DsImportResult?>(null) }

    var personas by remember { mutableStateOf<List<Api.Persona>>(emptyList()) }
    var target by remember { mutableStateOf("") }

    var history by remember { mutableStateOf(dsHistory(ctx)) }
    var historyTick by remember { mutableStateOf(0) }

    /** 上一次解析的汇总（「共识别 578 个对话框，跳过 M 个空会话」），导入成功后一起展示。*/
    var parseSummary by remember { mutableStateOf("") }

    LaunchedEffect(Unit) {
        personas = withContext(Dispatchers.IO) {
            runCatching { PersonaLib.localList() }.getOrElse { emptyList() }
        }
        if (target.isBlank()) target = personas.firstOrNull()?.id.orEmpty()
    }

    fun toast(msg: String) = Toast.makeText(ctx, msg, Toast.LENGTH_SHORT).show()

    /** 解析进度回 UI（`11/582` 这种）。解析在 IO 线程跑，这里切回主线程落状态。*/
    val onProgress: (String) -> Unit = { msg -> scope.launch { if (busy) phase = msg } }

    /** 解析结果 → UI 状态。**在主线程调用**。*/
    fun ingest(r: DsParsed) {
        busy = false
        phase = ""
        if (r.convs.isEmpty()) {
            err = r.note.ifBlank { tr("这个文件里没有解析出对话框（不是 DeepSeek 导出的包？）") }
        } else {
            err = ""
            parsed = r
            importErr = ""
            mode = "merge"
            selected = r.convs.map { it.key }.toSet()
            parseSummary = buildString {
                if (r.found > 0) append(tr("共识别 %d 个对话框", r.found))
                if (r.skippedEmpty > 0) {
                    if (isNotEmpty()) append("，")
                    append(tr("跳过 %d 个空会话", r.skippedEmpty))
                }
            }
        }
    }

    val fileLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri == null) {
            busy = false
            phase = ""
            return@rememberLauncherForActivityResult
        }
        busy = true
        err = ""
        phase = tr("正在读取文件…")
        scope.launch {
            val name = withContext(Dispatchers.IO) {
                dsDisplayName(ctx, uri).substringBeforeLast('.')
            }
            val r = withContext(Dispatchers.IO) { dsParseUri(ctx, uri, name, onProgress) }
            ingest(r)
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
            V2Card(Modifier.padding(top = 4.dp)) {
                Text(
                    tr("把 DeepSeek 的对话框搬进某个角色"),
                    fontSize = V2.body, fontWeight = FontWeight.SemiBold
                )
                Spacer(Modifier.height(8.dp))
                DsStep("1", tr("在 DeepSeek 里点「分享」复制链接；或用「设置 → 数据导出」拿到 zip"))
                DsStep("2", tr("粘贴分享链接，或直接选那个 zip / json（都在本机解析）"))
                DsStep("3", tr("勾要搬的对话框 → 选角色 → 合并到现有对话框，或单开一个"))
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("单个文件上限 128MB，最多 60 个对话框 / 20000 条消息。分享链接和导出 zip 两种都支持，不上传服务器。"),
                    fontSize = V2.micro, lineHeight = 17.sp, color = ink.copy(alpha = 0.4f)
                )
            }

            // ---------- 上一次导入的结果 ----------
            val r = result
            if (r != null) {
                Spacer(Modifier.height(10.dp))
                V2Card {
                    Text(
                        tr("导入完成"), fontSize = V2.sub, fontWeight = FontWeight.SemiBold
                    )
                    Spacer(Modifier.height(4.dp))
                    Text(
                        tr(
                            "成功 %d 条 / 跳过重复 %d 条\n落到「%s · %s」",
                            r.added, r.dup, r.persona, r.title
                        ),
                        fontSize = V2.micro, lineHeight = 18.sp, color = ink.copy(alpha = 0.6f)
                    )
                    if (parseSummary.isNotBlank()) {
                        Spacer(Modifier.height(3.dp))
                        Text(
                            "$parseSummary · " + tr("导入 %d 条消息", r.added),
                            fontSize = V2.micro, lineHeight = 17.sp, color = ink.copy(alpha = 0.45f)
                        )
                    }
                    Spacer(Modifier.height(8.dp))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        DsButton(
                            text = tr("去看看"),
                            enabled = r.pid.isNotBlank(),
                            modifier = Modifier.weight(1f)
                        ) { onOpenChat(r.pid) }
                        Spacer(Modifier.width(8.dp))
                        DsButton(
                            text = tr("知道了"),
                            enabled = true,
                            modifier = Modifier.weight(1f),
                            solid = false
                        ) { result = null }
                    }
                }
            }

            Spacer(Modifier.height(12.dp))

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
                        text = if (busy) tr("处理中…") else tr("下载并解析"),
                        enabled = !busy && url.trim().isNotEmpty(),
                        modifier = Modifier.weight(1f)
                    ) {
                        if (busy) return@DsButton
                        busy = true
                        err = ""
                        phase = if (dsShareId(url) != null) tr("正在读取分享链接…") else tr("正在下载…")
                        scope.launch {
                            val r = withContext(Dispatchers.IO) { dsLoadUrl(ctx, url.trim(), onProgress) }
                            ingest(r)
                        }
                    }
                    Spacer(Modifier.width(10.dp))
                    DsButton(
                        text = if (busy) tr("处理中…") else tr("选本地文件"),
                        enabled = !busy,
                        modifier = Modifier.weight(1f),
                        solid = false
                    ) {
                        runCatching {
                            fileLauncher.launch(
                                arrayOf(
                                    "application/zip", "application/json",
                                    "text/plain", "application/octet-stream", "*/*"
                                )
                            )
                        }.onFailure { err = tr("没有可用的文件选择器") }
                    }
                }
                if (busy && phase.isNotBlank()) {
                    Spacer(Modifier.height(8.dp))
                    Text(phase, fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
                }
                if (err.isNotBlank()) {
                    Spacer(Modifier.height(8.dp))
                    Text(err, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert)
                }
            }

            Spacer(Modifier.height(12.dp))
            Text(
                tr("已导入的包"), fontSize = V2.micro, fontWeight = FontWeight.Medium,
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
                        tr("还没有导入过。上面粘个链接或选个文件试试。"),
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
                                if (h.failed) {
                                    Text(
                                        tr("失败 · %s · %s", h.note.ifBlank { "没导进去" }, h.time),
                                        fontSize = V2.micro, lineHeight = 16.sp, color = V2.alert
                                    )
                                } else {
                                    Text(
                                        tr("%d 条 · %s到「%s」· %s", h.msgs, h.mode, h.persona, h.time),
                                        fontSize = V2.micro, color = ink.copy(alpha = 0.4f)
                                    )
                                }
                            }
                        }
                    }
                }
            }

            Spacer(Modifier.height(12.dp))
            Text(
                tr("导入只写在这台设备上，重复的内容会跳过，不会把已有的聊天冲掉。"),
                fontSize = V2.micro, lineHeight = 17.sp, color = ink.copy(alpha = 0.35f)
            )
            Spacer(Modifier.height(30.dp))
        }
    }

    LaunchedEffect(historyTick) { history = dsHistory(ctx) }

    val p = parsed
    if (p != null) {
        DsImportSheet(
            parse = p,
            selected = selected,
            personas = personas,
            target = target,
            mode = mode,
            importing = importing,
            importErr = importErr,
            onToggle = { id ->
                selected = if (selected.contains(id)) selected - id else selected + id
            },
            onSelectAll = { ids -> selected = ids },
            onTarget = { target = it },
            onMode = { mode = it },
            onPersonaCreated = { ps ->
                personas = personas + ps
                target = ps.id
            },
            onDismiss = { if (!importing) parsed = null },
            onImport = {
                if (importing) return@DsImportSheet
                val pid = target
                if (pid.isBlank()) {
                    toast(tr("先去广场下载一个角色，或点「＋ 新建角色」"))
                    return@DsImportSheet
                }
                val picked = p.convs.filter { selected.contains(it.key) }
                if (picked.isEmpty()) {
                    toast(tr("至少勾一个对话框"))
                    return@DsImportSheet
                }
                importing = true
                importErr = ""
                val roleName = personas.firstOrNull { it.id == pid }?.name.orEmpty()
                    .ifBlank { "这个角色" }
                val lines = ArrayList<DsLine>()
                picked.forEach { lines.addAll(it.lines) }
                val title = picked.first().title.let { t ->
                    if (picked.size > 1) "$t 等 ${picked.size} 个对话框" else t
                }
                val useNew = mode == "new"
                scope.launch {
                    val res = withContext(Dispatchers.IO) {
                        runCatching { dsWrite(pid, roleName, title, lines, useNew) }
                            .getOrElse {
                                DsImportResult(0, 0, "", roleName, title, it.message ?: "未知错误")
                            }
                    }
                    importing = false
                    if (res.err.isNotBlank() || (res.added <= 0 && res.dup <= 0)) {
                        // 失败**不关半窗**：勾好的对话框 / 角色还在，窗内红字说明原因
                        importErr = res.err.ifBlank { "没有可导入的新消息（都和已有的重复）" }
                        dsHistoryAdd(
                            ctx, title, 0, roleName,
                            failed = true, note = importErr, mode = if (useNew) "新建" else "合并"
                        )
                        historyTick++
                    } else {
                        dsHistoryAdd(
                            ctx, title, res.added, res.persona,
                            mode = if (useNew) "新建" else "合并"
                        )
                        historyTick++
                        result = res
                        parsed = null
                        toast(tr("成功 %d 条，跳过重复 %d 条", res.added, res.dup))
                    }
                }
            }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DsImportSheet(
    parse: DsParsed,
    selected: Set<String>,
    personas: List<Api.Persona>,
    target: String,
    mode: String,
    importing: Boolean,
    importErr: String,
    onToggle: (String) -> Unit,
    onSelectAll: (Set<String>) -> Unit,
    onTarget: (String) -> Unit,
    onMode: (String) -> Unit,
    onPersonaCreated: (Api.Persona) -> Unit,
    onDismiss: () -> Unit,
    onImport: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    var creating by remember { mutableStateOf(false) }
    var newName by remember { mutableStateOf("") }
    var newBody by remember { mutableStateOf("") }
    var newErr by remember { mutableStateOf("") }

    /** 新建角色（纯本地，复用 LocalPersonaStore；建完直接当导入目标）。*/
    fun createPersona() {
        val n = newName.trim()
        if (n.isEmpty()) { newErr = tr("先写个名字"); return }
        newErr = ""
        val item = LocalPersonaStore.Item(
            id = LocalPersonaStore.newId(),
            name = n.take(24),
            avatar = "",
            persona = newBody.trim(),
            style = "",
            origin = "created",
            updatedAt = 0L
        )
        runCatching { LocalPersonaStore.save(item) }
            .onSuccess {
                onPersonaCreated(
                    Api.Persona(
                        id = item.id, name = item.name, tagline = item.persona,
                        avatar = "", adopt = 0, official = false, relation = ""
                    )
                )
                creating = false
                newName = ""
                newBody = ""
            }
            .onFailure { newErr = it.message ?: "创建失败" }
    }

    val picked = parse.convs.filter { selected.contains(it.key) }
    val pickedCount = picked.sumOf { it.count }
    val allOn = parse.convs.isNotEmpty() && parse.convs.all { selected.contains(it.key) }
    val targetName = personas.firstOrNull { it.id == target }?.name.orEmpty()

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
                if (parse.convs.size == 1) parse.convs.first().title.ifBlank { tr("解析到一个对话框") }
                else tr("解析出 %d 个对话框", parse.convs.size),
                fontSize = V2.sectionTitle, fontWeight = FontWeight.SemiBold,
                maxLines = 2, overflow = TextOverflow.Ellipsis
            )
            Spacer(Modifier.height(3.dp))
            Text(
                tr("共 %d 条消息 · 已勾 %d 条", parse.msgCount, pickedCount),
                fontSize = V2.micro, color = ink.copy(alpha = 0.45f)
            )
            if (parse.found > 0) {
                Spacer(Modifier.height(3.dp))
                Text(
                    buildString {
                        append(tr("共识别 %d 个对话框", parse.found))
                        append("，")
                        append(tr("可导入 %d 个", parse.convs.size))
                        if (parse.skippedEmpty > 0) {
                            append("，")
                            append(tr("跳过 %d 个空会话", parse.skippedEmpty))
                        }
                    },
                    fontSize = V2.micro, color = ink.copy(alpha = 0.45f)
                )
            }
            if (parse.convCapped) {
                Spacer(Modifier.height(6.dp))
                Text(
                    tr("对话框超过 60 个，只取了最新的 60 个，其余未导入"),
                    fontSize = V2.micro, color = V2.alert
                )
            }
            if (parse.truncated) {
                Spacer(Modifier.height(6.dp))
                Text(
                    tr("超过 20000 条，只读了前面 20000 条，超出部分未导入"),
                    fontSize = V2.micro, color = V2.alert
                )
            }
            if (parse.note.isNotBlank()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    parse.note, fontSize = V2.micro, lineHeight = 16.sp,
                    color = ink.copy(alpha = 0.55f)
                )
            }

            // ---------- 对话框列表（每条可单独勾）----------
            Row(
                Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    tr("勾要导入的对话框"), fontSize = V2.micro, color = ink.copy(alpha = 0.45f),
                    modifier = Modifier.weight(1f)
                )
                Text(
                    if (allOn) tr("取消全选") else tr("全选"),
                    fontSize = V2.micro, color = V2.accent, maxLines = 1,
                    modifier = Modifier
                        .clip(CircleShape).background(V2.accent.copy(alpha = 0.1f))
                        .tapable {
                            val ids = parse.convs.map { it.key }.toSet()
                            onSelectAll(if (allOn) selected - ids else selected + ids)
                        }
                        .padding(horizontal = 11.dp, vertical = 6.dp)
                )
            }
            Column(
                Modifier.fillMaxWidth().heightIn(max = 220.dp)
                    .verticalScroll(rememberScrollState())
            ) {
                parse.convs.forEach { c ->
                    val on = selected.contains(c.key)
                    Row(
                        Modifier.fillMaxWidth()
                            .clip(squircle(12.dp))
                            .background(if (on) V2.accent.copy(alpha = 0.08f) else Color.Transparent)
                            .tapable { onToggle(c.key) }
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
                                tr(
                                    "%d 条消息 · %s",
                                    c.count,
                                    dsTimeText(if (c.updatedAt > 0) c.updatedAt else c.firstTs)
                                ),
                                fontSize = V2.micro, color = ink.copy(alpha = 0.4f)
                            )
                        }
                    }
                }
            }

            // ---------- 目标角色 ----------
            Spacer(Modifier.height(12.dp))
            Text(tr("导入到哪个角色"), fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
            Spacer(Modifier.height(6.dp))
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    if (creating) tr("－ 收起") else tr("＋ 新建角色"),
                    fontSize = V2.tiny, fontWeight = FontWeight.Medium, color = V2.accent,
                    maxLines = 1,
                    modifier = Modifier
                        .clip(squircle(10.dp)).background(V2.accent.copy(alpha = 0.12f))
                        .tapable { creating = !creating; newErr = "" }
                        .padding(horizontal = 12.dp, vertical = 7.dp)
                )
                personas.forEach { ps ->
                    val on = ps.id == target
                    Text(
                        ps.name.ifBlank { tr("未命名") },
                        fontSize = V2.tiny, maxLines = 1,
                        fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                        color = if (on) V2.accent else ink.copy(alpha = 0.6f),
                        modifier = Modifier
                            .clip(squircle(10.dp))
                            .background(if (on) V2.accent.copy(alpha = 0.14f) else ink.copy(alpha = 0.05f))
                            .tapable { onTarget(ps.id) }
                            .padding(horizontal = 12.dp, vertical = 7.dp)
                    )
                }
            }

            if (creating) {
                Spacer(Modifier.height(8.dp))
                DsField(value = newName, hint = tr("角色名字"), single = true) { newName = it }
                Spacer(Modifier.height(6.dp))
                DsField(
                    value = newBody,
                    hint = tr("人设正文（性格、说话方式，想写多长都行）"),
                    single = false
                ) { newBody = it }
                if (newErr.isNotBlank()) {
                    Spacer(Modifier.height(4.dp))
                    Text(newErr, fontSize = V2.micro, color = V2.alert)
                }
                Spacer(Modifier.height(6.dp))
                DsButton(
                    text = tr("创建并选为导入目标"),
                    enabled = newName.trim().isNotEmpty(),
                    modifier = Modifier.fillMaxWidth()
                ) { createPersona() }
            } else if (personas.isEmpty()) {
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("本地还没有角色 —— 点上面的「＋ 新建角色」，或先去广场下载一个。"),
                    fontSize = V2.tiny, color = V2.alert
                )
            }

            // ---------- 落法 ----------
            Spacer(Modifier.height(12.dp))
            Text(tr("怎么落"), fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
            Spacer(Modifier.height(6.dp))
            DsRadioRow(
                title = tr("合并到「%s」现有的对话框", targetName.ifBlank { "这个角色" }),
                desc = tr("按时间戳顺序插进去，已有的一样的消息跳过"),
                on = mode == "merge"
            ) { onMode("merge") }
            Spacer(Modifier.height(6.dp))
            DsRadioRow(
                title = tr("新建一个对话框"),
                desc = tr("独立一条，标题用「%s」。该角色已经有对话框时会单开一个同名角色条目来放它", picked.firstOrNull()?.title ?: tr("包里的标题")),
                on = mode == "new"
            ) { onMode("new") }

            Spacer(Modifier.height(14.dp))
            if (importErr.isNotBlank()) {
                Text(
                    importErr, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert,
                    modifier = Modifier.padding(bottom = 8.dp)
                )
            }
            DsButton(
                text = if (importing) tr("正在导入…") else tr("导入 %d 条消息", pickedCount),
                enabled = !importing && picked.isNotEmpty() && target.isNotBlank(),
                modifier = Modifier.fillMaxWidth()
            ) { onImport() }
            Spacer(Modifier.height(18.dp))
        }
    }
}

/** 一类落法的单选行。 */
@Composable
private fun DsRadioRow(title: String, desc: String, on: Boolean, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth()
            .clip(squircle(12.dp))
            .background(if (on) V2.accent.copy(alpha = 0.08f) else ink.copy(alpha = 0.04f))
            .tapable { onClick() }
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.Top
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
            Text(title, fontSize = V2.tiny, fontWeight = FontWeight.Medium, color = ink)
            Spacer(Modifier.height(2.dp))
            Text(desc, fontSize = V2.micro, lineHeight = 16.sp, color = ink.copy(alpha = 0.45f))
        }
    }
}

/** 一条输入框（名字 / 人设正文）。 */
@Composable
private fun DsField(value: String, hint: String, single: Boolean, onChange: (String) -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.fillMaxWidth()
            .clip(squircle(12.dp))
            .background(ink.copy(alpha = 0.05f))
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        if (value.isEmpty()) {
            Text(hint, fontSize = V2.tiny, color = ink.copy(alpha = 0.3f))
        }
        BasicTextField(
            value = value,
            onValueChange = onChange,
            singleLine = single,
            textStyle = TextStyle(fontSize = V2.tiny, color = ink, lineHeight = 19.sp),
            modifier = Modifier.fillMaxWidth().heightIn(min = if (single) 20.dp else 96.dp)
        )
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

// ---------------------------------------------------------------- 解析结果模型

/** 包内一条消息 + 它自己的时间戳（毫秒；0 = 导出里没给）。时间**只用于排序**，不落库。*/
internal data class DsLine(val msg: Api.Msg, val ts: Long)

/** 本地解析出的一个**对话框**。`key` 只用于界面多选。*/
internal data class DsConv(
    val key: String,
    val title: String,
    val lines: List<DsLine>,
    /** 会话级 `updated_at`（导出包 / 分享接口给的，用来排序和显示「最近一次说话」）。*/
    val updatedAt: Long = 0L
) {
    val count: Int get() = lines.size

    /** 这条对话框的第一条带时间的消息（界面上显示「07-12 09:31」用它）。*/
    val firstTs: Long get() = lines.firstOrNull { it.ts > 0 }?.ts ?: 0L
}

internal data class DsParsed(
    val convs: List<DsConv>,
    val truncated: Boolean = false,
    /** 给人看的备注（比如「压缩包里 582 个条目，认出 578 个对话框，跳过 2 个空会话」）。*/
    val note: String = "",
    /** 包里共认出多少个对话框（含空会话、含超出上限没导入的）。*/
    val found: Int = 0,
    /** 0 条消息被跳过的空会话数。*/
    val skippedEmpty: Int = 0,
    /** 对话框数超过 60，多出来的没导入。*/
    val convCapped: Boolean = false
) {
    val msgCount: Int get() = convs.sumOf { it.count }
}

/** 一次导入的结果（同一个类型也拿来装错误：`err` 非空即失败）。*/
internal data class DsImportResult(
    val added: Int,
    val dup: Int,
    /** 真正落到哪个会话 id 上（「去看看」跳它）。*/
    val pid: String,
    val persona: String,
    val title: String,
    val err: String = ""
)

/** 毫秒 → 「07-12 09:31」；没有时间就给一句人话。*/
internal fun dsTimeText(ts: Long): String =
    if (ts <= 0) tr("时间未知")
    else java.text.SimpleDateFormat("MM-dd HH:mm", java.util.Locale.US).format(java.util.Date(ts))

// ---------------------------------------------------------------- 本地读字节

/**
 * 单个文件上限 **128MB**。旧值 32MB 会把 43.3MB 的实测导出包整包拦死
 * （用户原话「能看但是点不动」就是这个分支直接 return 了）。
 */
private const val DS_MAX_BYTES = 128L * 1024L * 1024L

/**
 * 单次最多 20000 条（原 5000 → 2026-12-12 提到 20000）。
 * 理由：60 个最新会话实测就有 5,215 条，5000 会把最新那个对话截掉一半；
 * 39,794 条纯文本落本地也就 ~20MB，截断对话比多存 20MB 更糟。
 */
private const val DS_MAX_MSGS = 20000

/** 一次最多搬 60 个对话框，超出部分在界面上明说「未导入」。*/
private const val DS_MAX_CONVS = 60

/** 单个 zip entry 最多读 8MB（会话 json 通常几十 KB，DeepSeek 最大实测 427KB）。*/
private const val DS_ENTRY_MAX = 8L * 1024L * 1024L

/** 非 zip（纯 json 文本）要在内存里整体解码，单独给一个更小的上限。*/
private const val DS_TEXT_MAX = 48L * 1024L * 1024L

/** DeepSeek 包里的元数据文件 —— 不是会话，别当对话框解析（旧版会产出标题为「manifest」的空会话）。*/
private val DS_META_FILES = setOf("manifest.json", "user.json", "chat_session_index.json")

private fun dsMb(bytes: Long): String = "${bytes / 1048576}MB"

/** 选中的文件 → 缓存里的临时文件（流式拷贝，**不把整包读进内存**；超 128MB 直接拦）。*/
private fun dsCopyUriToTemp(ctx: Context, uri: Uri): Pair<File?, String> {
    val declared = runCatching {
        ctx.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else -1L
        } ?: -1L
    }.getOrDefault(-1L)
    if (declared > DS_MAX_BYTES) {
        return null to "文件太大了（${dsMb(declared)}，上限 128MB）"
    }
    val tmp = runCatching { File.createTempFile("ds_src_", ".bin", ctx.cacheDir) }
        .getOrElse { return null to "缓存目录不可写：${it.message ?: "未知错误"}" }
    return try {
        val ins = ctx.contentResolver.openInputStream(uri) ?: return null to "读不到这个文件"
        ins.use { input ->
            FileOutputStream(tmp).use { out ->
                val buf = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > DS_MAX_BYTES) {
                        runCatching { tmp.delete() }
                        return null to "文件太大了（上限 128MB）"
                    }
                    out.write(buf, 0, n)
                }
            }
        }
        if (tmp.length() < 4) {
            runCatching { tmp.delete() }
            null to "文件是空的"
        } else {
            tmp to ""
        }
    } catch (e: Exception) {
        runCatching { tmp.delete() }
        null to "读取文件失败：${e.message ?: "未知错误"}"
    }
}

/** 文件显示名（OpenableColumns.DISPLAY_NAME）。拿不到返回空串。*/
private fun dsDisplayName(ctx: Context, uri: Uri): String = runCatching {
    ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
        ?.use { c -> if (c.moveToFirst() && !c.isNull(0)) c.getString(0).orEmpty() else "" }
        .orEmpty()
}.getOrDefault("")

/**
 * 粘的链接 → 解析结果。**在 IO 线程调用**。
 *
 * 两条路：
 *   · `chat.deepseek.com/share/<shareId>` → 反查分享接口（[dsParseShare]，免登录）；
 *   · 其它直链（导出包的下载地址）→ 流式下到缓存文件再按 zip / json 解析。
 */
private fun dsLoadUrl(ctx: Context, rawUrl: String, onProgress: (String) -> Unit): DsParsed {
    val u = rawUrl.trim()
    if (!u.startsWith("http", true)) {
        return DsParsed(emptyList(), note = "链接要以 http:// 或 https:// 开头（也可以直接选本地文件）")
    }
    dsShareId(u)?.let { return dsParseShare(it, onProgress) }
    val (f, e) = dsDownloadToTemp(u, ctx.cacheDir)
    if (f == null) return DsParsed(emptyList(), note = e.ifBlank { "下载失败" })
    return try {
        dsParseFile(f, "DeepSeek 对话框", onProgress)
    } finally {
        runCatching { f.delete() }
    }
}

/** 本地选中的文件 → 解析结果（先流式拷到缓存，解析完删掉）。**在 IO 线程调用**。*/
private fun dsParseUri(
    ctx: Context,
    uri: Uri,
    fallbackTitle: String,
    onProgress: (String) -> Unit
): DsParsed {
    val (f, e) = dsCopyUriToTemp(ctx, uri)
    if (f == null) return DsParsed(emptyList(), note = e.ifBlank { "读不到这个文件" })
    return try {
        dsParseFile(f, fallbackTitle, onProgress)
    } catch (ex: Exception) {
        DsParsed(emptyList(), note = "解析失败：${ex.message ?: "未知错误"}")
    } finally {
        runCatching { f.delete() }
    }
}

/** 按链接流式下到缓存文件（App 自己下，不转给服务器；**边下边写，不攒 ByteArray**）。*/
private fun dsDownloadToTemp(rawUrl: String, dir: File): Pair<File?, String> {
    var conn: HttpURLConnection? = null
    var tmp: File? = null
    return try {
        conn = (URL(rawUrl).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15000
            readTimeout = 30000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android) Aevis")
            setRequestProperty("Accept", "application/zip,application/json,*/*")
        }
        val code = conn.responseCode
        if (code !in 200..299) {
            return null to when (code) {
                401, 403 -> "这个链接要登录才能下（HTTP $code），请用「导出数据」的 zip 再选本地文件"
                404 -> "链接失效了（HTTP 404）"
                else -> "下载失败（HTTP $code）"
            }
        }
        val len = conn.contentLengthLong
        if (len > DS_MAX_BYTES) return null to "文件太大了（${dsMb(len)}，上限 128MB）"
        val f = File.createTempFile("ds_dl_", ".bin", dir)
        tmp = f
        conn.inputStream.use { input ->
            FileOutputStream(f).use { out ->
                val buf = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > DS_MAX_BYTES) {
                        runCatching { f.delete() }
                        return null to "文件太大了（上限 128MB）"
                    }
                    out.write(buf, 0, n)
                }
            }
        }
        if (f.length() < 4L) {
            runCatching { f.delete() }
            null to "下载到的是空文件"
        } else {
            f to ""
        }
    } catch (e: Exception) {
        runCatching { tmp?.delete() }
        null to "下载失败：${e.message ?: "网络不通"}"
    } finally {
        runCatching { conn?.disconnect() }
    }
}

// ---------------------------------------------------------------- 分享链接

/** `https://chat.deepseek.com/share/67praowcygm8m2ob52` → `67praowcygm8m2ob52`。*/
private val DS_SHARE_RE = Regex("""chat\.deepseek\.com/share/([A-Za-z0-9_-]+)""")

internal fun dsShareId(raw: String): String? =
    DS_SHARE_RE.find(raw.trim())?.groupValues?.getOrNull(1)?.takeIf { it.isNotBlank() }

/**
 * 一条分享链接 → 一个对话框。走 DeepSeek 自己的分享接口（**免登录**，实测 HTTP 200）：
 * `GET https://chat.deepseek.com/api/v0/share/content?share_id=<shareId>`
 * 返回 `{"code":0,"data":{"biz_code":0,"biz_data":{"title":…,"messages":[…]}}}`，
 * `messages` 与导出包里的 `messages[]` 结构完全相同。
 *
 * 注意：`chat.deepseek.com/share/xxx` 直接下是 10KB 的 HTML 外壳，当 zip/json 解必然失败，
 * 所以链接必须先认到 shareId 再走这个接口。
 */
private fun dsParseShare(shareId: String, onProgress: (String) -> Unit): DsParsed {
    onProgress(tr("正在读取分享链接…"))
    var conn: HttpURLConnection? = null
    val body = try {
        val api = "https://chat.deepseek.com/api/v0/share/content?share_id=" +
            java.net.URLEncoder.encode(shareId, "UTF-8")
        conn = (URL(api).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15000
            readTimeout = 30000
            instanceFollowRedirects = true
            setRequestProperty("Accept", "application/json")
            setRequestProperty("Referer", "https://chat.deepseek.com/share/$shareId")
            setRequestProperty(
                "User-Agent",
                "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 " +
                    "(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"
            )
        }
        val code = conn.responseCode
        if (code !in 200..299) {
            return DsParsed(
                emptyList(),
                note = if (code == 404) "这条分享不存在或已删除（HTTP 404）"
                else "分享链接打不开（HTTP $code），请确认链接是 chat.deepseek.com/share/…"
            )
        }
        val bos = ByteArrayOutputStream()
        conn.inputStream.use { input ->
            val buf = ByteArray(16 * 1024)
            var total = 0
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                total += n
                if (total > 8 * 1024 * 1024) {
                    return DsParsed(emptyList(), note = "分享接口返回的数据异常（超过 8MB）")
                }
                bos.write(buf, 0, n)
            }
        }
        bos.toString("UTF-8")
    } catch (e: java.io.IOException) {
        return DsParsed(emptyList(), note = "分享链接下载失败：${e.message ?: "网络不通"}")
    } finally {
        runCatching { conn?.disconnect() }
    }

    val root = runCatching { JSONObject(body.trim()) }.getOrNull()
        ?: return DsParsed(emptyList(), note = "分享接口返回的不是 JSON（可能被风控拦了）")
    val code = root.optInt("code", -1)
    if (code != 0) {
        val msg = root.optString("msg").trim()
        val tail = if (msg.isNotEmpty()) " · $msg" else ""
        return DsParsed(emptyList(), note = "分享链接打不开（code=$code$tail）")
    }
    val data = root.optJSONObject("data")
        ?: return DsParsed(emptyList(), note = "分享接口没给 data")
    val bizCode = data.optInt("biz_code", 0)
    if (bizCode != 0) {
        val msg = data.optString("biz_msg").trim()
        val tail = if (msg.isNotEmpty()) " · $msg" else ""
        return DsParsed(emptyList(), note = "分享已失效（biz_code=$bizCode$tail）")
    }
    val biz = data.optJSONObject("biz_data")
        ?: return DsParsed(emptyList(), note = "分享接口没给 biz_data")
    val arr = biz.optJSONArray("messages")
        ?: return DsParsed(emptyList(), note = "这条分享里没有消息")
    val lines = dsDsMessages(arr)
    if (lines.isEmpty()) {
        return DsParsed(emptyList(), note = "这条分享里没有可读的消息（可能只有附件）")
    }
    val rawTitle = biz.optString("title").trim()
    val title = if (rawTitle.isBlank() || rawTitle.equals("Shared Conversation", true)) {
        "分享的对话 · " + java.text.SimpleDateFormat("MM-dd", java.util.Locale.US)
            .format(java.util.Date())
    } else {
        rawTitle.take(120)
    }
    return DsParsed(
        listOf(DsConv("c0", title, lines, dsConvTs(biz))),
        note = "来自分享链接 · $shareId",
        found = 1
    )
}


// ---------------------------------------------------------------- 本地解析

/**
 * 本地文件 → 对话框列表。zip（`PK\x03\x04`）用 [ZipInputStream] **逐 entry 流式**读，
 * 绝不把整包读进内存；非 zip 的纯文本再整体解码（另有 48MB 上限）。
 */
private fun dsParseFile(
    file: File,
    fallbackTitle: String,
    onProgress: (String) -> Unit
): DsParsed {
    val len = file.length()
    if (len < 4L) return DsParsed(emptyList(), note = "文件是空的")
    if (len > DS_MAX_BYTES) {
        return DsParsed(emptyList(), note = "文件太大了（${dsMb(len)}，上限 128MB）")
    }
    val isZip = runCatching {
        FileInputStream(file).use { ins ->
            val b = ByteArray(4)
            ins.read(b) == 4 &&
                b[0] == 'P'.code.toByte() && b[1] == 'K'.code.toByte() &&
                b[2] == 3.toByte() && b[3] == 4.toByte()
        }
    }.getOrDefault(false)
    if (!isZip) return dsParsePlain(file, len, fallbackTitle)
    return try {
        FileInputStream(file).buffered().use { ins ->
            dsParseZip(ZipInputStream(ins.buffered()), fallbackTitle, dsZipEntryCount(file), onProgress)
        }
    } catch (ex: Exception) {
        DsParsed(emptyList(), note = "压缩包读不出来：${ex.message ?: "文件可能坏了"}")
    }
}

/** 非 zip：整段文本（JSON / JSON Lines）。纯文本要在内存里解码，所以单独限 48MB。*/
private fun dsParsePlain(file: File, size: Long, fallbackTitle: String): DsParsed {
    if (size > DS_TEXT_MAX) {
        return DsParsed(
            emptyList(),
            note = "纯文本 json 太大了（${dsMb(size)}，上限 ${dsMb(DS_TEXT_MAX)}）—— 导出包请用 zip"
        )
    }
    val bytes = runCatching {
        val bos = ByteArrayOutputStream()
        FileInputStream(file).use { ins ->
            val buf = ByteArray(64 * 1024)
            var total = 0L
            while (true) {
                val n = ins.read(buf)
                if (n < 0) break
                total += n
                if (total > DS_TEXT_MAX) return DsParsed(
                    emptyList(),
                    note = "纯文本 json 太大了（上限 ${dsMb(DS_TEXT_MAX)}）—— 导出包请用 zip"
                )
                bos.write(buf, 0, n)
            }
        }
        bos.toByteArray()
    }.getOrElse { return DsParsed(emptyList(), note = "读取文件失败：${it.message ?: "未知错误"}") }

    val text = dsDecode(bytes) ?: return DsParsed(emptyList(), note = "文件不是 UTF-8 / GB18030 文本")
    val got = dsParseText(text, fallbackTitle)
    if (got.isEmpty()) {
        return DsParsed(emptyList(), note = "解析不了这个文件，请确认是 DeepSeek 导出的 zip / json")
    }
    val convs = got.mapIndexed { i, c -> DsConv("c$i", c.title, c.lines) }
    return dsCap(convs, found = convs.size, empty = 0, big = 0, failed = 0, isZip = false, entries = 1)
}

/**
 * DeepSeek 导出包（实测 582 entries）→ 对话框列表。
 *
 * 目录形状：
 * ```
 * manifest.json                 {"export_format_version":3}          ← 元数据，跳过
 * user.json                     {"user_id":…,"email":…}              ← 元数据，跳过
 * chat_session_index.json       [{id,title,pinned,message_count,updated_at}, …]
 * chat_sessions/<uuid>.json     [{id,title,updated_at,messages:[{role,fragments}]}, …] × 578
 * ```
 * 一次顺序扫完（不能随机访问，所以索引可能出现在会话之后 —— 先收着，扫完再补标题/时间），
 * 最后按 `updated_at` **倒序**（新的在前）排，再走 [dsCap] 收口 60 个 / 20000 条。
 */
private fun dsParseZip(
    zis: ZipInputStream,
    fallbackTitle: String,
    totalEntries: Int,
    onProgress: (String) -> Unit
): DsParsed {
    /**
     * 只保留「最新的 60 个」：510 个会话全收下来再排序会吃掉上百 MB 内存，
     * 所以用一个小顶堆边扫边淘汰最旧的（堆顶 = `updated_at` 最小的那个）。
     */
    val keep = java.util.PriorityQueue<DsRaw>(compareBy<DsRaw> { it.updatedAt })
    val generic = ArrayList<DsConv>()
    val seen = HashSet<String>()
    var index = emptyMap<String, JSONObject>()
    var entries = 0
    var withMsgs = 0
    var empty = 0
    var big = 0
    var failed = 0
    val totalHint = if (totalEntries > 0) "/$totalEntries" else ""

    while (true) {
        val e = runCatching { zis.nextEntry }.getOrNull() ?: break
        val name = e.name.orEmpty()
        if (e.isDirectory) {
            runCatching { zis.closeEntry() }
            continue
        }
        entries++
        val lower = name.lowercase()
        val base = name.substringAfterLast('/')
        if (!lower.endsWith(".json") && !lower.endsWith(".jsonl")) {
            runCatching { zis.closeEntry() }
            continue
        }
        val (text, over) = dsReadEntry(zis)
        runCatching { zis.closeEntry() }
        // 进度：`11/582` 这种，别让用户对着转圈
        if (entries % 8 == 1) {
            onProgress(tr("正在解析 %d%s 个条目 · 已认 %d 个对话框", entries, totalHint, withMsgs))
        }
        if (over) { big++; continue }
        if (text.isNullOrBlank()) { failed++; continue }

        // ★ 元数据文件不是会话：旧版会把 manifest / user / index 当会话解析出空壳，这里显式跳过
        if (base.equals("chat_session_index.json", true)) {
            index = dsIndexOf(text)
            continue
        }
        if (DS_META_FILES.any { it.equals(base, true) }) continue

        val raw = dsSessionOf(text, base)
        if (raw != null) {
            if (raw.lines.isEmpty()) {
                empty++
            } else {
                withMsgs++
                keep.add(raw)
                if (keep.size > DS_MAX_CONVS) keep.poll()
            }
            continue
        }
        // 其它形状（旧版整包 conversations.json / ChatGPT 风格）走通用解析兜底
        val got = dsParseText(text, base.substringBeforeLast('.'))
        if (got.isEmpty()) failed++
        else got.forEach { dsAddGeneric(it, fallbackTitle, generic, seen) }
    }

    // 索引补标题 / 时间（会话文件里本来就带 title 和 updated_at，缺了才用索引兜）
    if (index.isNotEmpty() && keep.isNotEmpty()) {
        for (r in keep) {
            val o = index[r.key] ?: continue
            if (r.title.isBlank()) r.title = dsTitleOf(o)
            if (r.updatedAt <= 0) r.updatedAt = dsConvTs(o)
        }
    }

    val found = withMsgs + empty + generic.size
    if (keep.isEmpty() && generic.isEmpty()) {
        return DsParsed(
            emptyList(),
            note = if (entries == 0) "压缩包是空的"
            else "压缩包里没有能认的对话框（DeepSeek 导出包里应有 chat_sessions/<id>.json）",
            found = found,
            skippedEmpty = empty
        )
    }

    // 按 updated_at 倒序：新的在前（稳定排序，没有时间的排在最后）
    val ordered = keep.sortedByDescending { it.updatedAt }
    val all = ArrayList<DsConv>(ordered.size + generic.size)
    ordered.forEach { r ->
        all.add(
            DsConv(
                key = "c${all.size}",
                title = r.title.ifBlank { fallbackTitle }.ifBlank { "和 DeepSeek 的对话框" },
                lines = r.lines,
                updatedAt = r.updatedAt
            )
        )
    }
    all.addAll(generic)
    return dsCap(all, found, empty, big, failed, isZip = true, entries = entries)
}

/** 上限统一收口：60 个对话框 / 20000 条消息，并把「跳过了什么」写进 note。*/
private fun dsCap(
    convs: List<DsConv>,
    found: Int,
    empty: Int,
    big: Int,
    failed: Int,
    isZip: Boolean,
    entries: Int
): DsParsed {
    if (convs.isEmpty()) {
        return DsParsed(
            emptyList(),
            note = "这个文件里没有解析出对话框（不是 DeepSeek 导出的包？）",
            found = found,
            skippedEmpty = empty
        )
    }
    // 有内容的对话框数 > 60 就是「超出部分未导入」（包里只留了最新的 60 个，所以看 found 而不是 convs.size）
    val convCapped = convs.size > DS_MAX_CONVS || (found - empty) > DS_MAX_CONVS
    val kept = if (convCapped) convs.take(DS_MAX_CONVS) else convs
    var total = 0
    var msgsCapped = false
    val cut = ArrayList<DsConv>(kept.size)
    for (c in kept) {
        if (total >= DS_MAX_MSGS) { msgsCapped = true; break }
        val room = DS_MAX_MSGS - total
        val lines = if (c.lines.size <= room) c.lines else {
            msgsCapped = true
            c.lines.take(room)
        }
        total += lines.size
        cut.add(c.copy(key = "c${cut.size}", lines = lines))
    }
    val note = buildString {
        if (isZip) append("压缩包里 $entries 个条目，认出 $found 个对话框")
        if (empty > 0) {
            if (isNotEmpty()) append("，")
            append("跳过 $empty 个空会话")
        }
        if (big > 0) {
            if (isNotEmpty()) append("，")
            append("跳过 $big 个超大条目")
        }
        if (failed > 0) {
            if (isNotEmpty()) append("，")
            append("$failed 个读不出来已跳过")
        }
    }
    return DsParsed(
        cut, truncated = msgsCapped, note = note,
        found = found, skippedEmpty = empty, convCapped = convCapped
    )
}

/** 包内一个会话的中间形态（排序 / 索引补全用）。*/
private class DsRaw(
    var title: String,
    val key: String,
    val lines: List<DsLine>,
    var updatedAt: Long
)

/**
 * 一个 `chat_sessions/<uuid>.json` → 会话。不是这种结构（没有 `messages` 数组）返回 null，
 * 交给通用解析兜底。
 */
private fun dsSessionOf(text: String, base: String): DsRaw? {
    val o = runCatching { JSONObject(text.trim().removePrefix("\uFEFF")) }.getOrNull() ?: return null
    val arr = o.optJSONArray("messages") ?: return null
    val id = o.optString("id").trim().ifBlank { base.substringBeforeLast('.') }
    if (id.isBlank()) return null
    return DsRaw(
        title = dsTitleOf(o),
        key = id,
        lines = dsDsMessages(arr),
        updatedAt = dsConvTs(o)
    )
}

/**
 * DeepSeek 的 `messages[]` → 消息行。
 *
 * ★ 正文藏在 `fragments[]` 里，而且**两种角色用的 type 不一样**（实测 43MB 导出包：
 * `USER` 19,469 条全是 `REQUEST`，`ASSISTANT` 19,923 条全是 `RESPONSE`）：
 *   · `USER`   → `REQUEST`
 *   · `ASSISTANT` → `RESPONSE`，另有少量 `TEMPLATE_RESPONSE`（官方兜底话术，也算正文）
 * `THINK`（思考）、`CONTENT_RISK` / `TIP`（免责声明）**不进正文**，`FILE` 只是附件元数据
 * （`export_path` 常为 null，包里没有文件本体）。
 *
 * 纯附件轮分两种，**不能一律丢**：
 *   · **USER** 只发了图 / 文件（没有 REQUEST）→ 留一条 `user` 占位消息（`[图片] 文件名`），
 *     否则后面那条 assistant 回答就成了「无源之水」；
 *   · **ASSISTANT** 没有正文（只有 THINK / FILE）→ 跳过，那是纯思考。
 * `SYSTEM` / `TOOL` 这类角色也丢。
 */
private fun dsDsMessages(arr: JSONArray): List<DsLine> {
    val out = ArrayList<DsLine>(arr.length())
    for (i in 0 until arr.length()) {
        val o = arr.optJSONObject(i) ?: continue
        val role = when (o.optString("role").trim().lowercase()) {
            "user", "human" -> "user"
            "assistant", "ai", "model", "bot" -> "assistant"
            else -> continue
        }
        val sb = StringBuilder()
        val files = ArrayList<String>()
        val frs = o.optJSONArray("fragments")
        if (frs != null) {
            for (j in 0 until frs.length()) {
                val f = frs.optJSONObject(j) ?: continue
                val type = f.optString("type")
                if (type.equals("FILE", true)) {
                    val fa = f.optJSONArray("files")
                    if (fa != null) {
                        for (k in 0 until fa.length()) {
                            val fo = fa.optJSONObject(k) ?: continue
                            // 导出包 / 分享接口都是 `file_name`；个别形状只有 `name`，兜一下
                            files.add(
                                fo.optString("file_name").trim().ifBlank { fo.optString("name").trim() }
                            )
                        }
                    } else {
                        files.add(f.optString("file_name").trim().ifBlank { f.optString("name").trim() })
                    }
                    continue
                }
                if (!DS_TEXT_FRAGMENTS.any { it.equals(type, true) }) continue
                val c = dsContentOf(f.opt("content")).trim()
                if (c.isEmpty()) continue
                if (sb.isNotEmpty()) sb.append("\n\n")
                sb.append(c)
            }
        }
        var content = sb.toString()
        // 分享接口里偶尔是裸 content 字符串，兜一下
        if (content.isBlank()) content = dsContentOf(o.opt("content")).trim()
        if (content.isBlank()) {
            // 纯附件轮：只给 USER 留占位（占位也是普通消息，照样算进 20000 条上限）
            if (role != "user" || files.isEmpty()) continue
            content = dsFilePlaceholder(files)
        }
        out.add(
            DsLine(
                Api.Msg(role = role, content = content.take(8000), who = o.optString("who")),
                dsTsOf(o)
            )
        )
    }
    return out
}

/** 能进正文的 fragment 类型（大小写不敏感比较）。*/
private val DS_TEXT_FRAGMENTS = setOf("RESPONSE", "REQUEST", "TEMPLATE_RESPONSE")

/**
 * 纯附件 USER 轮的占位文案：
 *   · 一个 → `[图片] 《剥离计划》.docx`
 *   · 多个 → `[图片] a.png、b.webp（共 3 个）`
 *   · 拿不到文件名 → `[图片]`
 */
private fun dsFilePlaceholder(files: List<String>): String {
    val named = files.filter { it.isNotBlank() }
    return when {
        named.isEmpty() -> "[图片]"
        named.size == 1 -> "[图片] ${named[0]}"
        else -> "[图片] ${named.take(2).joinToString("、")}（共 ${named.size} 个）"
    }
}

/** 会话级时间：`updated_at` 优先（排序用），其次 `inserted_at` / `created_at`。*/
private fun dsConvTs(o: JSONObject): Long {
    for (k in listOf("updated_at", "inserted_at", "create_time", "created_at")) {
        if (!o.has(k)) continue
        val t = when (val v = o.opt(k)) {
            is Number -> dsTsNum(v.toDouble())
            is String -> dsTsStr(v)
            else -> 0L
        }
        if (t > 0) return t
    }
    return 0L
}

/** `chat_session_index.json` → `{id: 那一条索引}`。*/
private fun dsIndexOf(text: String): Map<String, JSONObject> {
    val arr = runCatching { JSONArray(text.trim().removePrefix("\uFEFF")) }.getOrNull() ?: return emptyMap()
    val m = HashMap<String, JSONObject>(arr.length() * 2)
    for (i in 0 until arr.length()) {
        val o = arr.optJSONObject(i) ?: continue
        val id = o.optString("id").trim()
        if (id.isNotEmpty()) m[id] = o
    }
    return m
}

/** 读一个 entry 的文本；第二个值 = 因为超过 8MB 被放弃（要计入「跳过超大条目」，不能静默）。*/
private fun dsReadEntry(zis: ZipInputStream): Pair<String?, Boolean> = runCatching {
    val bos = ByteArrayOutputStream()
    val buf = ByteArray(32 * 1024)
    var total = 0L
    while (true) {
        val n = zis.read(buf)
        if (n < 0) break
        total += n
        if (total > DS_ENTRY_MAX) return@runCatching null to true
        bos.write(buf, 0, n)
    }
    dsDecode(bos.toByteArray()) to false
}.getOrElse { null to false }

/** 从 zip 末尾的 EOCD 读总条目数（只用于「11/582」这种进度，读不出来返回 0）。*/
private fun dsZipEntryCount(file: File): Int = runCatching {
    java.io.RandomAccessFile(file, "r").use { r ->
        val len = r.length()
        val n = minOf(64L * 1024L, len).toInt()
        if (n < 22) return@use 0
        r.seek(len - n)
        val buf = ByteArray(n)
        r.readFully(buf)
        var i = n - 22
        while (i >= 0) {
            if (buf[i] == 0x50.toByte() && buf[i + 1] == 0x4b.toByte() &&
                buf[i + 2] == 0x05.toByte() && buf[i + 3] == 0x06.toByte()
            ) {
                val total = (buf[i + 10].toInt() and 0xFF) or ((buf[i + 11].toInt() and 0xFF) shl 8)
                return@use if (total == 0xFFFF) 0 else total
            }
            i--
        }
        0
    }
}.getOrDefault(0)

/** 通用解析出来的对话框收进列表（同一份文件里重复出现只留一份）。*/
private fun dsAddGeneric(
    c: DsConv,
    fallbackTitle: String,
    out: MutableList<DsConv>,
    seen: MutableSet<String>
) {
    if (c.lines.isEmpty() || out.size >= DS_MAX_CONVS) return
    val key = c.lines.first().msg.content.take(60) + "|" + c.lines.size
    if (!seen.add(key)) return
    out.add(
        DsConv(
            "g${out.size}",
            c.title.ifBlank { fallbackTitle }.ifBlank { "和 DeepSeek 的对话框" },
            c.lines
        )
    )
}

/** utf-8 优先，坏了再 GB18030（Windows 上导出的文件偶尔是这个）。*/
private fun dsDecode(bytes: ByteArray): String? {
    val utf8 = runCatching { String(bytes, Charsets.UTF_8) }.getOrNull() ?: return null
    if (utf8.indexOf('\uFFFD') < 0) return utf8
    val gb = runCatching { String(bytes, java.nio.charset.Charset.forName("GB18030")) }.getOrNull()
    return if (gb != null && gb.indexOf('\uFFFD') < 0) gb else utf8
}

/** 一段 JSON / JSON Lines 文本 → 对话框列表。`fallbackTitle` 用于没有标题的单文件。*/
private fun dsParseText(raw: String, fallbackTitle: String = ""): List<DsConv> {
    val t = raw.trim().removePrefix("\uFEFF").trim()
    if (t.isEmpty()) return emptyList()
    val node: Any? = when (t.first()) {
        '{' -> runCatching { JSONObject(t) }.getOrNull()
        '[' -> runCatching { JSONArray(t) }.getOrNull()
        else -> null
    } ?: return dsParseLines(t, fallbackTitle)
    return dsConvsOf(node, fallbackTitle)
}

/** JSON Lines（一行一条消息）兜底。*/
private fun dsParseLines(text: String, fallbackTitle: String): List<DsConv> {
    val arr = JSONArray()
    text.lineSequence().forEach { line ->
        val s = line.trim().trimEnd(',').trim()
        if (s.isEmpty() || s == "[" || s == "]") return@forEach
        runCatching { arr.put(JSONObject(s)) }
    }
    if (arr.length() == 0) return emptyList()
    val lines = dsMsgsOf(arr)
    if (lines.isEmpty()) return emptyList()
    val title = fallbackTitle.ifBlank { "和 DeepSeek 的对话框" }
    return listOf(DsConv("c0", title, lines))
}

/** 在任意套壳里找对话框（先找「像对话框的对象」，找不到再退化成「找消息数组」）。*/
private fun dsConvsOf(node: Any?, fallbackTitle: String): List<DsConv> {
    val out = ArrayList<DsConv>()
    val seen = HashSet<String>()
    dsWalkConvs(node, 0, fallbackTitle, out, seen)
    if (out.isEmpty()) dsWalkMsgArrays(node, 0, fallbackTitle, out, seen)
    return out
}

private val DS_MSG_KEYS = listOf(
    "messages", "chat_messages", "chatMessages", "msgs", "messages_list", "dialog", "history"
)
private val DS_TITLE_KEYS = listOf("title", "name", "chat_title", "conversation_title", "subject")
private val DS_HEAVY_KEYS = setOf(
    "settings", "user", "account", "config", "meta", "usage", "feedback", "files",
    "inserted_at", "updated_at", "created_at", "id", "version", "title"
)

private fun dsWalkConvs(
    node: Any?,
    depth: Int,
    fallbackTitle: String,
    out: MutableList<DsConv>,
    seen: MutableSet<String>
) {
    if (node == null || depth > 6 || out.size >= 60) return
    when (node) {
        is JSONArray -> {
            val lines = dsMsgsOf(node)
            if (lines.isNotEmpty()) {
                dsAddConv(fallbackTitle, lines, out, seen)
                return
            }
            for (i in 0 until minOf(node.length(), 300)) {
                dsWalkConvs(node.opt(i), depth + 1, fallbackTitle, out, seen)
            }
        }
        is JSONObject -> {
            val lines = dsMessagesIn(node)
            if (lines.isNotEmpty()) {
                dsAddConv(dsTitleOf(node).ifBlank { fallbackTitle }, lines, out, seen)
                return
            }
            for (k in node.keys()) {
                if (k in DS_HEAVY_KEYS) continue
                dsWalkConvs(node.opt(k), depth + 1, fallbackTitle, out, seen)
            }
        }
    }
}

/** 没有「对话框对象」结构时（纯消息数组）最后兜底。*/
private fun dsWalkMsgArrays(
    node: Any?,
    depth: Int,
    fallbackTitle: String,
    out: MutableList<DsConv>,
    seen: MutableSet<String>
) {
    if (node == null || depth > 6 || out.size >= 60) return
    when (node) {
        is JSONArray -> {
            val lines = dsMsgsOf(node)
            if (lines.isNotEmpty()) {
                dsAddConv(fallbackTitle, lines, out, seen)
                return
            }
            for (i in 0 until minOf(node.length(), 300)) {
                dsWalkMsgArrays(node.opt(i), depth + 1, fallbackTitle, out, seen)
            }
        }
        is JSONObject -> node.keys().forEach { k ->
            dsWalkMsgArrays(node.opt(k), depth + 1, fallbackTitle, out, seen)
        }
    }
}

/** 一个对话框对象里的消息：`messages` 这类数组，或 DeepSeek 的 `mapping` 树。*/
private fun dsMessagesIn(o: JSONObject): List<DsLine> {
    for (k in DS_MSG_KEYS) {
        val a = o.optJSONArray(k) ?: continue
        val lines = dsMsgsOf(a)
        if (lines.isNotEmpty()) return lines
    }
    o.optJSONObject("mapping")?.let { m -> dsLinesOfMapping(m)?.let { return it } }
    o.optJSONArray("chat")?.let { a ->
        val lines = dsMsgsOf(a)
        if (lines.isNotEmpty()) return lines
    }
    return emptyList()
}

/** DeepSeek / ChatGPT 那种 `mapping: {nodeId: {message: {...}, parent, children}}`。*/
private fun dsLinesOfMapping(mapping: JSONObject): List<DsLine>? {
    val rows = ArrayList<DsLine>(mapping.length())
    mapping.keys().forEach { k ->
        val node = mapping.optJSONObject(k) ?: return@forEach
        val mo = node.optJSONObject("message") ?: return@forEach
        val line = dsMsgOf(mo) ?: return@forEach
        rows.add(line)
    }
    if (rows.isEmpty()) return null
    // 有时间就按时间排；全没时间就保持 JSON 里的原始顺序
    val timed = rows.count { it.ts > 0 }
    return if (timed > rows.size / 2) rows.sortedBy { it.ts } else rows
}

/** 数组 → 消息（前三项得「像消息」才认，避免把普通数组当聊天）。*/
private fun dsMsgsOf(arr: JSONArray): List<DsLine> {
    if (arr.length() == 0) return emptyList()
    var looks = 0
    for (i in 0 until minOf(arr.length(), 3)) {
        val o = arr.optJSONObject(i) ?: continue
        if (dsHasRole(o) && dsHasContent(o)) looks++
    }
    if (looks == 0) return emptyList()
    val out = ArrayList<DsLine>(arr.length())
    for (i in 0 until arr.length()) {
        val o = arr.optJSONObject(i) ?: continue
        dsMsgOf(o)?.let { out.add(it) }
    }
    return out
}

private fun dsHasRole(o: JSONObject) =
    o.has("role") || o.has("sender") || o.has("from") || o.has("author") ||
        o.has("is_user") || o.has("isUser")

private fun dsHasContent(o: JSONObject) =
    o.has("content") || o.has("text") || o.has("message") || o.has("msg") ||
        o.has("answer") || o.has("question")

/** 一条消息 → [DsLine]；认不出的角色（system / tool）返回 null 直接丢。*/
private fun dsMsgOf(o: JSONObject): DsLine? {
    var roleRaw = o.optString("role")
    if (roleRaw.isBlank()) roleRaw = o.optString("sender")
    if (roleRaw.isBlank()) roleRaw = o.optString("from")
    if (roleRaw.isBlank()) roleRaw = o.optString("author")
    if (roleRaw.isBlank()) {
        val s = o.optJSONObject("sender")
        if (s != null) roleRaw = s.optString("role").ifBlank { s.optString("name") }
    }
    roleRaw = roleRaw.trim().lowercase()
    val role = when (roleRaw) {
        "user", "human", "me", "question", "提问" -> "user"
        "assistant", "ai", "model", "bot", "deepseek", "answer", "回答" -> "assistant"
        "" -> when {
            o.has("is_user") -> if (o.optBoolean("is_user")) "user" else "assistant"
            o.has("isUser") -> if (o.optBoolean("isUser")) "user" else "assistant"
            else -> return null
        }
        else -> return null
    }
    var content = dsContentOf(o.opt("content"))
    if (content.isBlank()) {
        for (k in listOf("text", "message", "msg", "answer", "question")) {
            if (!o.has(k)) continue
            content = dsContentOf(o.opt(k))
            if (content.isNotBlank()) break
        }
    }
    content = content.trim()
    if (content.isBlank()) return null
    val who = o.optString("who").ifBlank { o.optString("w") }
    return DsLine(
        Api.Msg(role = role, content = content.take(8000), who = who),
        dsTsOf(o)
    )
}

/**
 * 消息时间戳。**真实键名**（按优先级）：
 * `created_at` / `create_time` / `timestamp` / `time` / `inserted_at` / `updated_at` / `ts` /
 * `date` / `createdAt`。数值按「>1e12 毫秒、>1e9 秒」判，字符串认数字和 ISO
 *（`2026-05-01T12:34:56.789+08:00`、`2026-05-01 12:34`、`2026/05/01`）。
 * 一个都没有 → 0（排序时排在这批有时间的后面）。
 */
private val DS_TS_KEYS = listOf(
    "created_at", "create_time", "timestamp", "time", "inserted_at",
    "updated_at", "ts", "date", "createdAt"
)

private fun dsTsOf(o: JSONObject): Long {
    for (k in DS_TS_KEYS) {
        if (!o.has(k)) continue
        val v = o.opt(k)
        val t = when (v) {
            is Number -> dsTsNum(v.toDouble())
            is String -> dsTsStr(v)
            else -> 0L
        }
        if (t > 0) return t
    }
    return 0L
}

private fun dsTsNum(d: Double): Long {
    if (d <= 0) return 0
    val l = d.toLong()
    return when {
        l > 1_000_000_000_000L -> l            // 毫秒
        l > 1_000_000_000L -> l * 1000          // 秒
        else -> 0L
    }
}

private fun dsTsStr(raw: String): Long {
    val s = raw.trim()
    if (s.isEmpty()) return 0
    s.toLongOrNull()?.let { return dsTsNum(it.toDouble()) }
    val core = s.replace('T', ' ')
        .substringBefore('+')
        .substringBefore('Z')
        .substringBefore('.')
        .trim()
    for (p in listOf(
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm",
        "yyyy/MM/dd HH:mm:ss", "yyyy-MM-dd"
    )) {
        val t = runCatching {
            java.text.SimpleDateFormat(p, java.util.Locale.US)
                .apply { isLenient = true }
                .parse(core)?.time ?: 0L
        }.getOrDefault(0L)
        if (t > 0) return t
    }
    return 0L
}

/** content 可能是字符串、`[{type,text}]`、`{text:…}`，或者直接是个数字。*/
private fun dsContentOf(v: Any?): String = when (v) {
    null, JSONObject.NULL -> ""
    is String -> v
    is Number, is Boolean -> v.toString()
    is JSONObject -> {
        var s = ""
        for (k in listOf("text", "content", "value", "answer", "question")) {
            val x = v.opt(k)
            if (x is String && x.isNotBlank()) { s = x; break }
        }
        s
    }
    is JSONArray -> {
        val sb = StringBuilder()
        for (i in 0 until v.length()) {
            when (val it = v.opt(i)) {
                is String -> sb.append(it)
                is JSONObject -> {
                    val x = it.optString("text").ifBlank { it.optString("content") }
                    if (x.isNotBlank()) sb.append(x)
                }
            }
        }
        sb.toString()
    }
    else -> ""
}

private fun dsTitleOf(o: JSONObject): String {
    for (k in DS_TITLE_KEYS) {
        val v = o.optString(k).trim()
        if (v.isNotEmpty()) return v.take(120)
    }
    return ""
}

/** 去重后收进列表：同一份文件里重复出现（整包 + 单文件）只留一份。*/
private fun dsAddConv(
    title: String,
    lines: List<DsLine>,
    out: MutableList<DsConv>,
    seen: MutableSet<String>
) {
    if (lines.isEmpty() || out.size >= 60) return
    val key = lines.first().msg.content.take(60) + "|" + lines.size
    if (!seen.add(key)) return
    out.add(DsConv("c${out.size}", title.ifBlank { "和 DeepSeek 的对话框" }, lines))
}

// ---------------------------------------------------------------- 落库（合并 / 新建对话框）

/** 判重键：角色 + 内容。本地 `Api.Msg` 没有时间字段，只能这么判（见 [dsMerge]）。*/
private fun dsKey(m: Api.Msg) = m.role + "\u0001" + m.content

/** 包内消息先去重（同一内容出现两次只留第一条），保持时间顺序。*/
private fun dsUnique(lines: List<DsLine>): Pair<List<Api.Msg>, Int> {
    val seen = HashSet<String>()
    val out = ArrayList<Api.Msg>(lines.size)
    var dup = 0
    lines.forEach { l ->
        if (seen.add(dsKey(l.msg))) out.add(l.msg) else dup++
    }
    return out to dup
}

/**
 * 把导入的消息**合并**进已有记录（用户口径「合并聊天记录」）。
 *
 * 排序：包内按 `DsLine.ts`（[dsTsOf] 读出来的时间戳）升序；没有时间戳的排在这批有时间的后面，
 * 彼此保持导出里的原顺序。
 *
 * 判重：`角色 + 内容`（`Api.Msg` 只有 role/content/who/img，没有时间字段，
 * 所以「同一时间戳 + 同内容」退化成「同角色 + 同内容」，宁可多跳一条重复也别重复铺）。
 *
 * 插入位置：用**内容锚点** —— 某条导入消息如果已经在本地存在，它就是锚点；
 * 落在两个锚点之间的新消息就插到后一个锚点前面，而不是整段堆在末尾。
 * 整包和本地完全没有重合时，就只能接在末尾（本地没有时间可比）。
 *
 * 返回 `(合并后的列表, 跳过条数)`。
 */
internal fun dsMerge(existing: List<Api.Msg>, lines: List<DsLine>): Pair<List<Api.Msg>, Int> {
    val sorted = lines.sortedWith(compareBy({ it.ts <= 0 }, { it.ts }))
    if (existing.isEmpty()) return dsUnique(sorted)

    val posOf = HashMap<String, Int>()
    existing.forEachIndexed { i, m ->
        val k = dsKey(m)
        if (!posOf.containsKey(k)) posOf[k] = i
    }

    // kind：>=0 命中已有（锚点位置），-2 包内重复，-1 新消息
    val kind = IntArray(sorted.size) { -1 }
    var dup = 0
    val batch = HashSet<String>()
    for (i in sorted.indices) {
        val k = dsKey(sorted[i].msg)
        if (!batch.add(k)) { kind[i] = -2; dup++; continue }
        val p = posOf[k]
        if (p != null) { kind[i] = p; dup++ }
    }

    // 每条新消息的插入位置 = 它后面最近的那个锚点（没有锚点 → 末尾）
    val target = IntArray(sorted.size) { -1 }
    var nextAnchor = existing.size
    for (i in sorted.indices.reversed()) {
        if (kind[i] >= 0) nextAnchor = kind[i]
        else if (kind[i] == -1) target[i] = nextAnchor
    }

    val groups = java.util.TreeMap<Int, MutableList<Api.Msg>>()
    for (i in sorted.indices) {
        val pos = target[i]
        if (pos < 0) continue
        var list = groups[pos]
        if (list == null) { list = ArrayList(); groups[pos] = list }
        list.add(sorted[i].msg)
    }

    val out = ArrayList<Api.Msg>(existing.size + sorted.size)
    var cursor = 0
    groups.forEach { (pos, list) ->
        if (pos > cursor) {
            out.addAll(existing.subList(cursor, pos))
            cursor = pos
        }
        out.addAll(list)
    }
    out.addAll(existing.subList(cursor, existing.size))
    return out to dup
}

/**
 * 真正写进本地会话。
 *
 * `useNew = false` → 合并到 `pid` 现有的对话框（[dsMerge]）；
 * `useNew = true`  → 新建一个对话框：
 *   · 该角色**还没有**消息 → 直接写进 `conv_<pid>`，标题就是包里的标题；
 *   · 该角色**已经有**消息 → 安卓一个人设只有一条 `conv_<pid>`，没法挂第二条，
 *     所以按用户说的「单开一个角色」：复制这个人设（正文/风格/头像）建一个新条目
 *     `角色名 · 标题`（`origin = "import"`），对话框落在**新条目的 id** 上。
 *
 * 返回里带 `pid` = 真正落到的会话 id（「去看看」跳它）。
 * **不要在 UI 线程调用。**
 */
internal fun dsWrite(
    pid: String,
    roleName: String,
    title: String,
    lines: List<DsLine>,
    useNew: Boolean
): DsImportResult {
    if (pid.isBlank()) return DsImportResult(0, 0, "", roleName, title, "没选角色")
    if (lines.isEmpty()) return DsImportResult(0, 0, "", roleName, title, "没有可导入的消息")
    return try {
        val existing = Api.loadConv(pid)
        if (!useNew) {
            val (merged, dup) = dsMerge(existing, lines)
            val added = merged.size - existing.size
            if (added <= 0) return DsImportResult(0, dup, pid, roleName, title)
            Api.saveConv(pid, merged)
            DsImportResult(added, dup, pid, roleName, title)
        } else if (existing.isEmpty()) {
            val (msgs, dup) = dsUnique(lines)
            if (msgs.isEmpty()) return DsImportResult(0, dup, pid, roleName, title)
            Api.saveConv(pid, msgs)
            DsImportResult(msgs.size, dup, pid, roleName, title)
        } else {
            val src = LocalPersonaStore.find(pid)
            val nid = LocalPersonaStore.newId()
            val name = "$roleName · $title".take(24)
            LocalPersonaStore.save(
                LocalPersonaStore.Item(
                    id = nid,
                    name = name,
                    avatar = src?.avatar.orEmpty(),
                    persona = src?.persona.orEmpty(),
                    style = src?.style.orEmpty(),
                    origin = "import",
                    updatedAt = 0L
                )
            )
            val (msgs, dup) = dsUnique(lines)
            if (msgs.isEmpty()) return DsImportResult(0, dup, nid, name, title)
            Api.saveConv(nid, msgs)
            DsImportResult(msgs.size, dup, nid, name, title)
        }
    } catch (e: Exception) {
        DsImportResult(0, 0, "", roleName, title, "写入失败：${e.message ?: "未知错误"}")
    }
}

// ---------------------------------------------------------------- 本地「已导入」记录

/**
 * 导入历史（只在这台设备上）：标题 / 条数 / 目标角色 / 时间 / 落法 / 成败。
 * 后端没有「导入记录」接口，硬造一个列表等于编数据 —— 所以记本地实际做过的事。
 */
private data class DsHistory(
    val title: String,
    val msgs: Int,
    val persona: String,
    val time: String,
    /** 「合并」/「新建」—— 显示成「合并到「X」」。*/
    val mode: String = "合并",
    val failed: Boolean = false,
    val note: String = ""
)

private const val DS_PREFS = "aevis_ds_import"
private const val DS_KEY = "items"
private const val DS_MAX = 30

private fun dsHistory(ctx: Context): List<DsHistory> {
    val raw = ctx.getSharedPreferences(DS_PREFS, Context.MODE_PRIVATE)
        .getString(DS_KEY, "") ?: return emptyList()
    if (raw.isBlank()) return emptyList()
    return runCatching {
        val arr = JSONArray(raw)
        (0 until arr.length()).mapNotNull { i ->
            val o = arr.optJSONObject(i) ?: return@mapNotNull null
            DsHistory(
                title = o.optString("t").ifBlank { "DeepSeek 对话框" },
                msgs = o.optInt("n", 0),
                persona = o.optString("p").ifBlank { "—" },
                time = o.optString("d"),
                mode = o.optString("m").ifBlank { "合并" },
                failed = o.optString("s") == "fail",
                note = o.optString("e")
            )
        }
    }.getOrDefault(emptyList())
}

private fun dsHistoryAdd(
    ctx: Context,
    title: String,
    msgs: Int,
    persona: String,
    failed: Boolean = false,
    note: String = "",
    mode: String = "合并"
) {
    val sp = ctx.getSharedPreferences(DS_PREFS, Context.MODE_PRIVATE)
    val arr = JSONArray()
    arr.put(
        JSONObject()
            .put("t", title)
            .put("n", msgs)
            .put("p", persona)
            .put("d", java.text.SimpleDateFormat("MM-dd HH:mm", java.util.Locale.US)
                .format(java.util.Date()))
            .put("m", mode)
            .put("s", if (failed) "fail" else "ok")
            .put("e", note)
    )
    // 新的在前，最多留 30 条（本地展示用，不是业务数据）
    runCatching {
        val old = JSONArray(sp.getString(DS_KEY, "[]") ?: "[]")
        for (i in 0 until minOf(old.length(), DS_MAX - 1)) arr.put(old.optJSONObject(i) ?: continue)
    }
    sp.edit().putString(DS_KEY, arr.toString()).apply()
}
