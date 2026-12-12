package com.aevis.android.ui

import android.content.Context
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 表情包市场（2026-12-12 从占位页做成真功能）。
 *
 * 用户口径：主页「服务 → 表情包」点进来要能逛、能搜、能整组下到本地。
 *   · 列表：`GET /v1/emoji/list?sort=hot|new&q=&page=&size=`（三列封面网格）
 *   · 详情：`GET /v1/emoji/pack/<id>` 整组图 + 「下载到本地」
 *   · 下载：`POST /v1/emoji/pack/<id>/download` → `{ok,added}`；
 *     成功后记本地「已保存」（复用广场那套 `plazaMarkPackDownloaded`，两处口径一致）。
 *
 * 失败不静默：列表失败在网格位置显示红字 + 「重试」；详情/下载失败在按钮下方显示原因。
 */
@Composable
fun EmojiPackScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()

    var sort by remember { mutableStateOf("hot") }
    var query by remember { mutableStateOf("") }
    var applied by remember { mutableStateOf("") }

    var items by remember { mutableStateOf<List<Api.EmojiPack>?>(null) }
    var total by remember { mutableIntStateOf(0) }
    var page by remember { mutableIntStateOf(1) }
    var loading by remember { mutableStateOf(false) }
    var loadingMore by remember { mutableStateOf(false) }
    var err by remember { mutableStateOf("") }

    var detailId by remember { mutableStateOf<String?>(null) }
    var detail by remember { mutableStateOf<Api.EmojiPack?>(null) }
    var detailErr by remember { mutableStateOf("") }
    var detailLoading by remember { mutableStateOf(false) }
    var savedIds by remember { mutableStateOf(plazaDownloadedPacks(ctx)) }

    // ---------- 本地导入的表情包（只在本机，`filesDir/emoji_local`）----------
    var localPacks by remember { mutableStateOf(localEmojiPacks(ctx)) }
    var localBusy by remember { mutableStateOf(false) }
    var localErr by remember { mutableStateOf("") }
    var previewing by remember { mutableStateOf<String?>(null) }

    val importLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isEmpty()) {
            localBusy = false
            return@rememberLauncherForActivityResult
        }
        localBusy = true
        localErr = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) { importLocalEmoji(ctx, uris) }
            localBusy = false
            if (r.second.isNotBlank()) localErr = r.second
            if (r.first != null) {
                localPacks = localEmojiPacks(ctx)
                Toast.makeText(ctx, tr("已导入 %d 张到本机", r.first!!.files.size), Toast.LENGTH_SHORT).show()
            }
        }
    }

    fun load(reset: Boolean) {
        if (reset) {
            if (loading) return
            loading = true
            err = ""
        } else {
            if (loadingMore || loading) return
            loadingMore = true
        }
        val wantPage = if (reset) 1 else page + 1
        scope.launch {
            val r = withContext(Dispatchers.IO) { runCatching { Api.emojiListPage(sort, applied, wantPage) } }
                .getOrElse { Api.EmojiPage(emptyList(), false, 0, "请求失败：${it.message ?: "未知错误"}") }
            if (r.ok) {
                items = if (reset) r.items else (items.orEmpty() + r.items)
                total = r.total
                page = wantPage
                err = ""
            } else {
                err = r.err.ifBlank { "加载失败" }
                if (reset) items = items ?: emptyList()
            }
            loading = false
            loadingMore = false
        }
    }

    // 2026-12-12（Phase 2）：回前台重拉第一页（`load(reset = true)` 内部失败不写 state）
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch, sort, applied) { load(reset = true) }

    // 详情：单独拉一次整组（列表那一页可能没带全 items）
    LaunchedEffect(detailId) {
        val id = detailId ?: return@LaunchedEffect
        detailLoading = true
        detailErr = ""
        detail = items?.firstOrNull { it.id == id }
        val r = withContext(Dispatchers.IO) { runCatching { Api.emojiPackDetail(id) } }
            .getOrElse { null to "请求失败：${it.message ?: "未知错误"}" }
        if (r.first != null) {
            detail = r.first
        } else if (detail == null) {
            detailErr = r.second.ifBlank { "这个表情包打不开了" }
        } else {
            detailErr = r.second
        }
        detailLoading = false
    }

    BackHandler {
        if (detailId != null) detailId = null else onBack()
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        val openId = detailId
        if (openId != null) {
            EmojiPackDetail(
                pack = detail,
                loading = detailLoading,
                err = detailErr,
                saved = savedIds.contains(openId),
                onBack = { detailId = null },
                onSaved = { savedIds = savedIds + openId }
            )
            return@Column
        }

        SubPageHeader(title = tr("表情包"), onBack = onBack)

        // ---------- 搜索 ----------
        Row(
            Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 2.dp)
                .clip(squircle(12.dp))
                .background(ink.copy(alpha = 0.05f))
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                painterResource(R.drawable.ic_search), null,
                tint = ink.copy(alpha = 0.45f), modifier = Modifier.size(16.dp)
            )
            Spacer(Modifier.width(8.dp))
            Box(Modifier.weight(1f)) {
                if (query.isEmpty()) {
                    Text(tr("搜表情包名字"), fontSize = V2.sub, color = ink.copy(alpha = 0.3f))
                }
                BasicTextField(
                    value = query,
                    onValueChange = { query = it },
                    singleLine = true,
                    textStyle = TextStyle(fontSize = V2.sub, color = ink),
                    modifier = Modifier.fillMaxWidth()
                )
            }
            if (query.isNotEmpty()) {
                Text(
                    tr("搜索"), fontSize = V2.tiny, fontWeight = FontWeight.Medium,
                    color = V2.accent,
                    modifier = Modifier.tapable {
                        applied = query.trim()
                    }.padding(start = 8.dp, top = 2.dp, bottom = 2.dp)
                )
            }
        }

        Spacer(Modifier.height(8.dp))

        // ---------- 热门 / 最新 ----------
        Row(
            Modifier.fillMaxWidth().padding(horizontal = V2.gutter),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            listOf("hot" to tr("热门"), "new" to tr("最新")).forEach { (key, label) ->
                val on = sort == key
                Text(
                    label, fontSize = V2.tiny,
                    fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                    color = if (on) Color.White else ink.copy(alpha = 0.6f),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(if (on) V2.accent else ink.copy(alpha = 0.05f))
                        .tapable {
                            // 切排序 → LaunchedEffect(sort, applied) 重新拉第一页
                            if (sort != key) sort = key
                        }
                        .padding(horizontal = 14.dp, vertical = 6.dp)
                )
            }
        }

        Spacer(Modifier.height(10.dp))

        // ---------- 我的（本机）表情包 ----------
        Row(
            Modifier.fillMaxWidth().padding(horizontal = V2.gutter),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                tr("我的表情包 · 本机 %d 套", localPacks.size),
                fontSize = V2.micro, fontWeight = FontWeight.Medium,
                color = ink.copy(alpha = 0.5f),
                modifier = Modifier.weight(1f)
            )
            Text(
                if (localBusy) tr("正在导入…") else tr("＋ 本地导入"),
                fontSize = V2.tiny, fontWeight = FontWeight.Medium,
                color = if (localBusy) ink.copy(alpha = 0.4f) else V2.accent,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(ink.copy(alpha = 0.06f))
                    .tapable(enabled = !localBusy) {
                        runCatching {
                            importLauncher.launch(arrayOf("image/*"))
                        }.onFailure { localErr = tr("没有可用的文件选择器") }
                    }
                    .padding(horizontal = 12.dp, vertical = 6.dp)
            )
        }
        if (localErr.isNotBlank()) {
            Text(
                localErr, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert,
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 3.dp)
            )
        }
        if (localPacks.isNotEmpty()) {
            Column(Modifier.fillMaxWidth().padding(top = 4.dp)) {
                // 只铺最近两套（本机几百张时不能把云端列表顶出屏幕）
                localPacks.take(2).forEach { pack ->
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 3.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            tr("%s · %d 张", pack.name, pack.files.size),
                            fontSize = V2.micro, color = ink.copy(alpha = 0.6f),
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        Text(
                            tr("删除"), fontSize = V2.micro, color = V2.alert,
                            modifier = Modifier.tapable {
                                localEmojiDelete(ctx, pack.id)
                                localPacks = localEmojiPacks(ctx)
                            }.padding(horizontal = 8.dp, vertical = 2.dp)
                        )
                    }
                    EmojiGrid(
                        urls = pack.files,
                        onTap = { u -> previewing = u },
                        modifier = Modifier.padding(horizontal = V2.gutter)
                    )
                }
                Spacer(Modifier.height(4.dp))
            }
        }

        val list = items
        when {
            list == null && loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(tr("正在加载…"), fontSize = V2.tiny, color = ink.copy(alpha = 0.4f))
            }

            list == null || (list.isEmpty() && err.isNotBlank()) -> Box(
                Modifier.fillMaxSize().padding(horizontal = V2.gutter),
                contentAlignment = Alignment.Center
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        err.ifBlank { tr("加载失败") }, fontSize = V2.tiny,
                        color = V2.alert, textAlign = TextAlign.Center
                    )
                    Spacer(Modifier.height(10.dp))
                    Text(
                        tr("重试"), fontSize = V2.tiny, fontWeight = FontWeight.Medium,
                        color = Color.White,
                        modifier = Modifier.clip(CircleShape).background(V2.accent)
                            .tapable { load(reset = true) }
                            .padding(horizontal = 18.dp, vertical = 8.dp)
                    )
                }
            }

            list.orEmpty().isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    if (applied.isBlank()) tr("还没有表情包") else tr("没有搜到「%s」", applied),
                    fontSize = V2.tiny, color = ink.copy(alpha = 0.45f)
                )
            }

            else -> Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                val ps = list.orEmpty()
                ps.chunked(3).forEach { row ->
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 5.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        row.forEach { p ->
                            EmojiPackCell(
                                pack = p,
                                saved = savedIds.contains(p.id),
                                modifier = Modifier.weight(1f),
                                onClick = { detailId = p.id }
                            )
                        }
                        repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
                if (err.isNotBlank()) {
                    Text(
                        err, fontSize = V2.micro, color = V2.alert,
                        modifier = Modifier.padding(horizontal = V2.gutter, vertical = 6.dp)
                    )
                }
                if (ps.size < total) {
                    Box(
                        Modifier.fillMaxWidth().padding(vertical = 14.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            if (loadingMore) tr("正在加载…") else tr("加载更多"),
                            fontSize = V2.tiny, color = if (loadingMore) ink.copy(alpha = 0.35f) else V2.accent,
                            modifier = Modifier.clip(CircleShape).background(ink.copy(alpha = 0.05f))
                                .tapable(enabled = !loadingMore) { load(reset = false) }
                                .padding(horizontal = 18.dp, vertical = 8.dp)
                        )
                    }
                }
                Spacer(Modifier.height(26.dp))
            }
        }
    }

    // 本机表情大图预览（本地导入那些没有详情页，点开看大图）
    val pv = previewing
    if (pv != null) {
        EmojiPreviewSheet(url = pv, onDismiss = { previewing = null })
    }
}

/** 三列网格里的一个封面 + 名字 + 张数。*/
@Composable
private fun EmojiPackCell(
    pack: Api.EmojiPack,
    saved: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(modifier) {
        Box {
            EmojiImage(
                url = pack.cover,
                modifier = Modifier.fillMaxWidth().aspectRatio(1f),
                radius = 14.dp,
                failText = tr("无封面"),
                onClick = onClick
            )
            if (saved) {
                Text(
                    tr("已保存"), fontSize = 9.sp, color = Color.White,
                    modifier = Modifier.align(Alignment.TopEnd)
                        .padding(5.dp)
                        .clip(CircleShape)
                        .background(V2.accent.copy(alpha = 0.88f))
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                )
            }
            if (pack.animated) {
                Text(
                    tr("动图"), fontSize = 9.sp, color = Color.White,
                    modifier = Modifier.align(Alignment.BottomStart)
                        .padding(5.dp)
                        .clip(CircleShape)
                        .background(Color.Black.copy(alpha = 0.45f))
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                )
            }
        }
        Spacer(Modifier.height(5.dp))
        Text(
            pack.name.ifBlank { pack.intro.take(8) }.ifBlank { tr("表情包") },
            fontSize = V2.micro, fontWeight = FontWeight.Medium, color = ink,
            maxLines = 1, overflow = TextOverflow.Ellipsis
        )
        Text(
            tr("%d 张 · %d 次下载", if (pack.count > 0) pack.count else pack.items.size, pack.downloads),
            fontSize = 9.5.sp, color = ink.copy(alpha = 0.4f), maxLines = 1
        )
    }
}

/** 详情整页（不新开路由：就在本页内切换，返回键回网格）。*/
@Composable
private fun EmojiPackDetail(
    pack: Api.EmojiPack?,
    loading: Boolean,
    err: String,
    saved: Boolean,
    onBack: () -> Unit,
    onSaved: () -> Unit
) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var fail by remember { mutableStateOf("") }
    var savedNow by remember { mutableStateOf(saved) }
    var cacheNote by remember { mutableStateOf("") }
    var preview by remember { mutableStateOf<String?>(null) }

    fun download() {
        val p = pack ?: return
        if (busy || savedNow) return
        busy = true
        fail = ""
        cacheNote = ""
        scope.launch {
            val (added, e) = withContext(Dispatchers.IO) {
                runCatching { Api.emojiPackDownload(p.id) }
                    .getOrElse { 0 to "请求失败：${it.message ?: "未知错误"}" }
            }
            if (e.isNotBlank()) {
                busy = false
                fail = e
                return@launch
            }
            // 云端只记账，图还是要落到本机才算「下过」—— 逐张塞进表情缓存（`img:` 键，
            // 跟聊天页/表情面板读的是同一份缓存），断网也能显示、能发。
            if (p.items.isNotEmpty()) {
                cacheNote = tr("正在存到本机（%d 张）…", p.items.size)
                val ok = withContext(Dispatchers.IO) { cacheEmojiItems(ctx, p.items) }
                cacheNote = tr("已存到本机 %d / %d 张", ok, p.items.size)
            }
            busy = false
            plazaMarkPackDownloaded(ctx, p.id)
            savedNow = true
            onSaved()
            Toast.makeText(
                ctx,
                if (added > 0) tr("已保存 %d 张表情", added) else tr("已保存到本地"),
                Toast.LENGTH_SHORT
            ).show()
        }
    }

    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        SubPageHeader(
            title = pack?.name?.takeIf { it.isNotBlank() } ?: tr("表情包"),
            onBack = onBack
        )

        if (pack == null) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    when {
                        loading -> tr("正在加载…")
                        err.isNotBlank() -> err
                        else -> tr("这个表情包打不开了")
                    },
                    fontSize = V2.tiny,
                    color = if (!loading && err.isNotBlank()) V2.alert else ink.copy(alpha = 0.42f)
                )
            }
            return@Column
        }

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            val count = if (pack.count > 0) pack.count else pack.items.size
            Text(
                tr("%s · %d 张 · %d 次下载", pack.author.ifBlank { if (pack.official) tr("官方") else tr("用户") }, count, pack.downloads),
                fontSize = V2.micro, color = ink.copy(alpha = 0.45f),
                modifier = Modifier.padding(horizontal = V2.gutter)
            )
            if (pack.intro.isNotBlank()) {
                Spacer(Modifier.height(4.dp))
                Text(
                    pack.intro, fontSize = V2.tiny, lineHeight = 18.sp, color = ink.copy(alpha = 0.55f),
                    modifier = Modifier.padding(horizontal = V2.gutter)
                )
            }
            Spacer(Modifier.height(10.dp))

            if (pack.items.isEmpty()) {
                Box(Modifier.fillMaxWidth().padding(vertical = 40.dp), contentAlignment = Alignment.Center) {
                    Text(
                        tr("这包表情暂时没有图片（封面：%s）", pack.cover.ifBlank { "—" }),
                        fontSize = V2.micro, color = ink.copy(alpha = 0.4f), textAlign = TextAlign.Center
                    )
                }
            } else {
                EmojiGrid(
                    urls = pack.items,
                    onTap = { u -> preview = u },
                    modifier = Modifier.padding(horizontal = V2.gutter)
                )
            }

            if (err.isNotBlank()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    err, fontSize = V2.micro, color = ink.copy(alpha = 0.45f),
                    modifier = Modifier.padding(horizontal = V2.gutter)
                )
            }

            Spacer(Modifier.height(14.dp))
            val bg = when {
                savedNow -> ink.copy(alpha = 0.07f)
                busy -> ink.copy(alpha = 0.14f)
                else -> V2.accent
            }
            val fg = when {
                savedNow -> ink.copy(alpha = 0.5f)
                busy -> ink.copy(alpha = 0.4f)
                else -> Color.White
            }
            Box(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .clip(squircle(14.dp)).background(bg)
                    .tapable(enabled = !busy && !savedNow) { download() }
                    .heightIn(min = 48.dp).padding(vertical = 14.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    when {
                        savedNow -> tr("已保存")
                        busy -> tr("正在保存…")
                        else -> tr("下载到本地")
                    },
                    fontSize = V2.sub, fontWeight = FontWeight.Medium, color = fg
                )
            }
            if (fail.isNotBlank()) {
                Spacer(Modifier.height(8.dp))
                Text(
                    fail, fontSize = V2.micro, lineHeight = 17.sp, color = V2.alert,
                    modifier = Modifier.padding(horizontal = V2.gutter)
                )
            }
            if (cacheNote.isNotBlank()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    cacheNote, fontSize = V2.micro, color = ink.copy(alpha = 0.45f),
                    modifier = Modifier.padding(horizontal = V2.gutter)
                )
            }
            Spacer(Modifier.height(10.dp))
            Text(
                tr("保存后在聊天页点输入框左边的表情按钮就能直接发。"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.35f),
                modifier = Modifier.padding(horizontal = V2.gutter)
            )
            Spacer(Modifier.height(28.dp))
        }
    }

    val pv = preview
    if (pv != null) {
        EmojiPreviewSheet(url = pv, onDismiss = { preview = null })
    }
}

// ---------------------------------------------------------------- 本机表情包（本地导入）

/**
 * 本机一套表情包：`filesDir/emoji_local/<id>/` 下的图片，绝对路径存进 prefs。
 *
 * 为什么不建一个「云端包」：用户口径是「云端砍」—— 本地导入的东西只在本地，
 * 不上传、不发布；聊天面板读云端列表，所以这些包在**本页**可用（预览 / 发送链接）。
 */
internal data class LocalEmojiPack(
    val id: String,
    val name: String,
    val files: List<String>,
    val at: Long = 0L
)

private const val EMOJI_LOCAL_PREFS = "aevis_emoji_local"
private const val EMOJI_LOCAL_KEY = "packs"

internal fun localEmojiPacks(ctx: Context): List<LocalEmojiPack> {
    val raw = ctx.getSharedPreferences(EMOJI_LOCAL_PREFS, Context.MODE_PRIVATE)
        .getString(EMOJI_LOCAL_KEY, "") ?: return emptyList()
    if (raw.isBlank()) return emptyList()
    return runCatching {
        val arr = org.json.JSONArray(raw)
        (0 until arr.length()).mapNotNull { i ->
            val o = arr.optJSONObject(i) ?: return@mapNotNull null
            val fa = o.optJSONArray("f") ?: org.json.JSONArray()
            val files = ArrayList<String>(fa.length())
            for (j in 0 until fa.length()) {
                val f = fa.optString(j)
                // 文件被系统清掉 / 用户手动删了 → 不显示死格
                if (f.isNotBlank() && java.io.File(f).exists()) files.add(f)
            }
            if (files.isEmpty()) return@mapNotNull null
            LocalEmojiPack(
                id = o.optString("id"),
                name = o.optString("n").ifBlank { tr("本地表情") },
                files = files,
                at = o.optLong("t", 0L)
            )
        }
    }.getOrDefault(emptyList())
}

private fun saveLocalEmojiPacks(ctx: Context, packs: List<LocalEmojiPack>) {
    val arr = org.json.JSONArray()
    packs.forEach { p ->
        val fa = org.json.JSONArray()
        p.files.forEach { fa.put(it) }
        arr.put(
            org.json.JSONObject().put("id", p.id).put("n", p.name)
                .put("f", fa).put("t", p.at)
        )
    }
    ctx.getSharedPreferences(EMOJI_LOCAL_PREFS, Context.MODE_PRIVATE)
        .edit().putString(EMOJI_LOCAL_KEY, arr.toString()).apply()
}

/** 选中的图片 → 拷进 `filesDir/emoji_local/<id>/`。返回 `(新包, 错误)`；错误不影响已成功的部分。*/
private fun importLocalEmoji(ctx: Context, uris: List<Uri>): Pair<LocalEmojiPack?, String> {
    if (uris.isEmpty()) return null to "没有选中图片"
    val id = "local-" + System.currentTimeMillis().toString(36)
    val dir = java.io.File(java.io.File(ctx.filesDir, "emoji_local"), id)
    if (!dir.exists() && !dir.mkdirs()) return null to "本机存不下了（建目录失败）"
    val files = ArrayList<String>()
    var failed = 0
    uris.take(120).forEachIndexed { i, uri ->
        runCatching {
            val bytes = ctx.contentResolver.openInputStream(uri)?.use { it.readBytes() }
            if (bytes == null || bytes.size < 32) { failed++; return@forEachIndexed }
            val ext = com.aevis.android.core.ChatArchive.extOf(bytes, "png")
            val f = java.io.File(dir, "%03d.%s".format(i + 1, ext))
            f.outputStream().use { o -> o.write(bytes) }
            files.add(f.absolutePath)
        }.onFailure { failed++ }
    }
    if (files.isEmpty()) return null to "这些图片都读不出来"
    val pack = LocalEmojiPack(id = id, name = "本地 ${files.size} 张", files = files, at = System.currentTimeMillis())
    saveLocalEmojiPacks(ctx, localEmojiPacks(ctx) + pack)
    return pack to if (failed > 0) "有 $failed 张没读进来" else ""
}

private fun localEmojiDelete(ctx: Context, id: String) {
    val packs = localEmojiPacks(ctx)
    packs.firstOrNull { it.id == id }?.let { p ->
        p.files.forEach { f -> runCatching { java.io.File(f).delete() } }
        runCatching { java.io.File(java.io.File(ctx.filesDir, "emoji_local"), id).deleteRecursively() }
    }
    saveLocalEmojiPacks(ctx, packs.filterNot { it.id == id })
}

/**
 * 把一套表情的每张图塞进表情缓存（键 `img:<原地址>`，跟 `EmojiImage` / 聊天面板同一份）。
 *
 * 这样「下载到本地」才是真的落地：断网时表情面板里照样能显示、能发出去。
 * 单张失败跳过（不影响其他的），返回成功张数。**IO 线程调用。**
 */
private fun cacheEmojiItems(ctx: Context, urls: List<String>): Int {
    var ok = 0
    urls.take(120).forEach { u ->
        if (u.isBlank()) return@forEach
        val key = "img:" + u
        if (com.aevis.android.core.SecureCache.getBytes(ctx, key) != null) { ok++; return@forEach }
        val bytes = runCatching { Api.fetchImageRaw(u) }.getOrNull() ?: return@forEach
        if (bytes.size < 64) return@forEach
        runCatching { com.aevis.android.core.SecureCache.putBytes(ctx, key, bytes) }
            .onSuccess { ok++ }
    }
    return ok
}
