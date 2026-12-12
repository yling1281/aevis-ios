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
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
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
 *   · 解析：本机读字节（≤32MB）→ `java.util.zip` + `org.json`，**不调 `/v1/import/deepseek/…`**；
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

    LaunchedEffect(Unit) {
        personas = withContext(Dispatchers.IO) {
            runCatching { PersonaLib.localList() }.getOrElse { emptyList() }
        }
        if (target.isBlank()) target = personas.firstOrNull()?.id.orEmpty()
    }

    fun toast(msg: String) = Toast.makeText(ctx, msg, Toast.LENGTH_SHORT).show()

    /** 一份字节 → 解析结果。**在 IO 线程里调用**，状态回 UI 线程落。*/
    fun ingest(bytes: ByteArray, fallbackTitle: String) {
        val r = runCatching { dsParse(bytes, fallbackTitle) }
            .getOrElse { DsParsed(emptyList(), note = "解析失败：${it.message ?: "未知错误"}") }
        scope.launch {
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
            val (bytes, e) = withContext(Dispatchers.IO) { dsReadUri(ctx, uri) }
            if (bytes == null) {
                busy = false
                phase = ""
                err = e.ifBlank { tr("读不到这个文件") }
                return@launch
            }
            if (bytes.size > 8 * 1024 * 1024) {
                phase = tr("文件较大（%d MB），正在解析…", bytes.size / 1048576)
            }
            val name = withContext(Dispatchers.IO) {
                dsDisplayName(ctx, uri).substringBeforeLast('.')
            }
            withContext(Dispatchers.IO) { ingest(bytes, name) }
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
                DsStep("1", tr("在 DeepSeek 里点「分享」复制链接；或用「导出数据」拿到 zip"))
                DsStep("2", tr("粘贴链接，或直接选那个 zip / json 文件（都在本机解析）"))
                DsStep("3", tr("勾要搬的对话框 → 选角色 → 合并到现有对话框，或单开一个"))
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("单个文件上限 32MB，单次最多 5000 条消息。不上传服务器。"),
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
                        text = if (busy && phase.startsWith(tr("正在下载"))) tr("正在下载…")
                        else tr("下载并解析"),
                        enabled = !busy && url.trim().isNotEmpty(),
                        modifier = Modifier.weight(1f)
                    ) {
                        if (busy) return@DsButton
                        busy = true
                        err = ""
                        phase = tr("正在下载…")
                        scope.launch {
                            val (bytes, e) = withContext(Dispatchers.IO) { dsDownload(url.trim()) }
                            if (bytes == null) {
                                busy = false
                                phase = ""
                                err = e.ifBlank { tr("下载失败") }
                                return@launch
                            }
                            if (bytes.size > 8 * 1024 * 1024) {
                                phase = tr("文件较大（%d MB），正在解析…", bytes.size / 1048576)
                            }
                            withContext(Dispatchers.IO) { ingest(bytes, "DeepSeek 对话框") }
                        }
                    }
                    Spacer(Modifier.width(10.dp))
                    DsButton(
                        text = if (busy && !phase.startsWith(tr("正在下载"))) tr("正在读取…")
                        else tr("选本地文件"),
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
            if (parse.truncated) {
                Spacer(Modifier.height(6.dp))
                Text(
                    tr("超过 5000 条，只读了前面 5000 条"),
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
                                tr("%d 条消息 · %s", c.count, dsTimeText(c.firstTs)),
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
internal data class DsConv(val key: String, val title: String, val lines: List<DsLine>) {
    val count: Int get() = lines.size

    /** 这条对话框的第一条带时间的消息（界面上显示「07-12 09:31」用它）。*/
    val firstTs: Long get() = lines.firstOrNull { it.ts > 0 }?.ts ?: 0L
}

internal data class DsParsed(
    val convs: List<DsConv>,
    val truncated: Boolean = false,
    /** 给人看的备注（比如「压缩包里 2 个 json，1 个读不出来」）。*/
    val note: String = ""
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

/** 32MB 上限（用户口径「超过 32MB 本地拦下」）。*/
private const val DS_MAX_BYTES = 32L * 1024L * 1024L

/** 单次最多 5000 条（对齐后端 `MAX_MSGS`）。*/
private const val DS_MAX_MSGS = 5000

/** 单个 zip entry 最多读 8MB（会话 json 通常几十 KB，不陪超大文件赌内存）。*/
private const val DS_ENTRY_MAX = 8L * 1024L * 1024L

/** 选中的文件 → 字节。超 32MB 直接拦（先看 provider 报的大小，再看实际读到的）。*/
private fun dsReadUri(ctx: Context, uri: Uri): Pair<ByteArray?, String> {
    val declared = runCatching {
        ctx.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else -1L
        } ?: -1L
    }.getOrDefault(-1L)
    if (declared > DS_MAX_BYTES) {
        return null to "文件太大了（${declared / 1048576}MB，上限 32MB）"
    }
    return try {
        val bos = ByteArrayOutputStream()
        val ins = ctx.contentResolver.openInputStream(uri) ?: return null to "读不到这个文件"
        ins.use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                bos.write(buf, 0, n)
                if (bos.size().toLong() > DS_MAX_BYTES) return null to "文件太大了（上限 32MB）"
            }
        }
        val b = bos.toByteArray()
        if (b.size < 4) null to "文件是空的" else b to ""
    } catch (e: Exception) {
        null to "读取文件失败：${e.message ?: "未知错误"}"
    }
}

/** 文件显示名（OpenableColumns.DISPLAY_NAME）。拿不到返回空串。*/
private fun dsDisplayName(ctx: Context, uri: Uri): String = runCatching {
    ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
        ?.use { c -> if (c.moveToFirst() && !c.isNull(0)) c.getString(0).orEmpty() else "" }
        .orEmpty()
}.getOrDefault("")

/** 按链接把文件下到内存（App 自己下，不转给服务器）。*/
private fun dsDownload(rawUrl: String): Pair<ByteArray?, String> {
    val u = rawUrl.trim()
    if (!u.startsWith("http", true)) {
        return null to "链接要以 http:// 或 https:// 开头（也可以直接选本地文件）"
    }
    var conn: HttpURLConnection? = null
    return try {
        conn = (URL(u).openConnection() as HttpURLConnection).apply {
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
        if (len > DS_MAX_BYTES) return null to "文件太大了（${len / 1048576}MB，上限 32MB）"
        val bos = ByteArrayOutputStream()
        conn.inputStream.use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                bos.write(buf, 0, n)
                if (bos.size().toLong() > DS_MAX_BYTES) return null to "文件太大了（上限 32MB）"
            }
        }
        val b = bos.toByteArray()
        if (b.isEmpty()) null to "下载到的是空文件" else b to ""
    } catch (e: Exception) {
        null to "下载失败：${e.message ?: "网络不通"}"
    } finally {
        runCatching { conn?.disconnect() }
    }
}

// ---------------------------------------------------------------- 本地解析

/**
 * 字节 → 对话框列表。zip（`PK\x03\x04`）逐个 entry 认 `.json` / `.jsonl`，
 * 其它当纯文本（JSON 或 JSON Lines）解。
 */
internal fun dsParse(bytes: ByteArray, fallbackTitle: String): DsParsed {
    val isZip = bytes.size >= 4 && bytes[0] == 'P'.code.toByte() &&
        bytes[1] == 'K'.code.toByte() && bytes[2] == 3.toByte() && bytes[3] == 4.toByte()

    val convs = ArrayList<DsConv>()
    var files = 0
    var failed = 0

    fun accept(list: List<DsConv>, titleFallback: String) {
        list.forEach { c ->
            if (convs.size >= 60) return@forEach
            val title = c.title.ifBlank { titleFallback }.ifBlank { "和 DeepSeek 的对话框" }
            convs.add(DsConv("c${convs.size}", title, c.lines))
        }
    }

    if (!isZip) {
        val text = dsDecode(bytes) ?: return DsParsed(emptyList(), note = "文件不是 UTF-8 / GB18030 文本")
        val got = dsParseText(text)
        files = 1
        if (got.isEmpty()) failed = 1
        accept(got, fallbackTitle)
    } else {
        try {
            ZipInputStream(ByteArrayInputStream(bytes).buffered()).use { zis ->
                var next = zis.nextEntry
                while (next != null && convs.size < 60) {
                    val e = next
                    val name = e.name.orEmpty()
                    val lower = name.lowercase()
                    val usable = !e.isDirectory && (lower.endsWith(".json") || lower.endsWith(".jsonl"))
                    if (usable) {
                        val text = runCatching {
                            val bos = ByteArrayOutputStream()
                            val buf = ByteArray(32 * 1024)
                            var total = 0L
                            while (true) {
                                val n = zis.read(buf)
                                if (n < 0) break
                                total += n
                                if (total > DS_ENTRY_MAX) break
                                bos.write(buf, 0, n)
                            }
                            dsDecode(bos.toByteArray())
                        }.getOrNull()
                        if (text.isNullOrBlank()) {
                            failed++
                        } else {
                            files++
                            val entryTitle = name.substringAfterLast('/').substringBeforeLast('.')
                            // 一个 entry 可能就是一个对话框，也可能是整包 conversations.json
                            val got = dsParseText(text, entryTitle)
                            if (got.isEmpty()) failed++ else accept(got, entryTitle)
                        }
                    }
                    zis.closeEntry()
                    next = zis.nextEntry
                }
            }
        } catch (ex: Exception) {
            return DsParsed(emptyList(), note = "压缩包读不出来：${ex.message ?: "文件可能坏了"}")
        }
    }

    if (convs.isEmpty()) {
        return DsParsed(
            emptyList(),
            note = if (isZip) "压缩包里没有能认的对话框 json（DeepSeek 导出包里应有 conversations.json）"
            else "解析不了这个文件，请确认是 DeepSeek 导出的 zip / json"
        )
    }

    // 总量封顶 5000 条：按对话框顺序截断
    var total = 0
    var truncated = false
    val cut = ArrayList<DsConv>(convs.size)
    for (c in convs) {
        if (total >= DS_MAX_MSGS) { truncated = true; break }
        val room = DS_MAX_MSGS - total
        val lines = if (c.lines.size <= room) c.lines else c.lines.take(room)
        if (lines.size < c.lines.size) truncated = true
        total += lines.size
        cut.add(DsConv(c.key, c.title, lines))
    }
    val note = buildString {
        if (isZip) append("压缩包里认了 ${files} 个 json")
        if (failed > 0) {
            if (isNotEmpty()) append("，")
            append("$failed 个读不出来已跳过")
        }
    }
    return DsParsed(cut, truncated, note)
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
