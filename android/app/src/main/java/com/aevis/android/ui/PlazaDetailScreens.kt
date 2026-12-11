package com.aevis.android.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.core.SecureCache
import com.aevis.android.data.Api
import com.aevis.android.data.decodeSampledFile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale

/*
 * 广场两个详情页（2026-12-11，照 iOS `PlazaDetailViews.swift` 重做）。
 *
 * 版式（人设）：
 *   `‹ 人设详情` → 形象图轮播（左上「形象图 1/N」+ 右上圆点，底部压作者浮层）
 *   → 两个数据胶囊（🐾 N 次下载 / 形象图 N）→「人设」正文卡（右上字数，超 6 行折叠）
 *   → 底部常驻绿色胶囊「+ 添加为好友」（= 原来的下载导入，写进本地角色库）
 *
 * 版式（表情包）：
 *   `‹ 标题 完成` → `@作者 · N 张 · N 次下载` → 简介 → 两列大图网格
 *   → 底部深墨胶囊「下载整组（N 张）到我的表情包」
 *
 * 卡片一律用 [GlassSurface]（项目里唯一的毛玻璃实现，见 `AppBackdrop.kt`）：
 * 它画的是"卡片背后那块背景的预模糊版本"，**不逐帧重采样** —— 别改成半透明白矩形，
 * 也别给整页加 `Modifier.blur`（滚动必掉帧，AppBackdrop.kt 里有同样的注释）。
 */

// ------------------------------------------------------------------ 共用

/** `@作者`：后端给了 author 就用，没给按官方兜底，**不编造名字**。*/
internal fun plazaAuthorLine(official: Boolean, author: String): String {
    val a = author.trim()
    if (a.isNotEmpty()) return "@$a"
    return if (official) tr("@官方") else tr("@匿名")
}

/** 5.4 万 / 1.3 万 / 860 —— 跟设计稿一致。*/
internal fun plazaCompactCount(n: Int): String =
    if (n >= 10000) String.format(Locale.US, "%.1f 万", n / 10000.0) else "$n"

/** 下载过哪些表情包（本地集合，`SharedPreferences`）。后端计数失败也要记得住。*/
private const val PLAZA_PREFS = "aevis_plaza"
private const val KEY_DL_PACKS = "downloaded_packs"

internal fun plazaDownloadedPacks(ctx: Context): Set<String> =
    ctx.getSharedPreferences(PLAZA_PREFS, Context.MODE_PRIVATE)
        .getStringSet(KEY_DL_PACKS, emptySet())?.toSet() ?: emptySet()

internal fun plazaMarkPackDownloaded(ctx: Context, id: String) {
    if (id.isBlank()) return
    val sp = ctx.getSharedPreferences(PLAZA_PREFS, Context.MODE_PRIVATE)
    val cur = sp.getStringSet(KEY_DL_PACKS, emptySet())?.toMutableSet() ?: mutableSetOf()
    cur.add(id)
    sp.edit().putStringSet(KEY_DL_PACKS, cur).apply()
}

/**
 * 广场用的大图（封面 / 形象图 / 表情格）。
 *
 * 跟 `EmojiImage`、`Avatar` 同一口径：本地文件读盘、其余走 `Api.fetchImage`（多线路兜底），
 * 结果按 `img:` 前缀加密缓存；区别只有一个 —— **采样边长由调用方给**
 * （卡片 512、详情大图 1080），列表封面按 512 解码在详情页会糊。
 */
@Composable
internal fun PlazaImage(
    url: String,
    modifier: Modifier = Modifier,
    radius: androidx.compose.ui.unit.Dp = 12.dp,
    reqPx: Int = 512,
    seed: String = "",
    scale: ContentScale = ContentScale.Crop,
    content: @Composable BoxScope.() -> Unit = {}
) {
    val appCtx = LocalContext.current.applicationContext
    var bmp by remember(url, reqPx) { mutableStateOf<Bitmap?>(null) }

    LaunchedEffect(url, reqPx) {
        if (url.isBlank()) { bmp = null; return@LaunchedEffect }
        bmp = withContext(Dispatchers.IO) {
            if (isLocalFile(url)) {
                decodeSampledFile(localImagePath(url), reqPx, reqPx)
            } else {
                // 大图单独一个键：不然详情页会吃到列表先写进去的 512 缩略图
                val ck = (if (reqPx > 512) "imgbig:" else "img:") + url
                val cached = SecureCache.getBytes(appCtx, ck)
                if (cached != null) {
                    BitmapFactory.decodeByteArray(cached, 0, cached.size)
                } else {
                    val b = runCatching { Api.fetchImage(url, reqPx) }.getOrNull()
                    if (b != null) {
                        runCatching {
                            val out = java.io.ByteArrayOutputStream()
                            b.compress(Bitmap.CompressFormat.JPEG, 85, out)
                            SecureCache.putBytes(appCtx, ck, out.toByteArray())
                        }
                    }
                    b
                }
            }
        }
    }

    Box(
        modifier.clip(squircle(radius))
            .background(V2.accent.copy(alpha = 0.10f)),
        contentAlignment = Alignment.Center
    ) {
        val f = bmp
        if (f != null) {
            Image(
                bitmap = f.asImageBitmap(), contentDescription = null,
                contentScale = scale, modifier = Modifier.fillMaxSize()
            )
        } else if (seed.isNotBlank()) {
            // 没图（或还在加载）→ 首字占位，和头像兜底一个观感
            Text(
                seed.trim().take(1), fontSize = 30.sp, fontWeight = FontWeight.Bold,
                color = Color.White.copy(alpha = 0.68f)
            )
        }
        content()
    }
}

/** 深色小药丸（覆盖在图片上的角标：形象图 1/N、爪子下载数）。*/
@Composable
private fun ScrimChip(text: String, modifier: Modifier = Modifier) {
    Text(
        text, fontSize = 11.sp, fontWeight = FontWeight.Medium, color = Color.White,
        modifier = modifier
            .clip(CircleShape)
            .background(Color.Black.copy(alpha = 0.34f))
            .padding(horizontal = 9.dp, vertical = 4.dp)
    )
}

/** 数据条上的浅色胶囊（🐾 N 次下载 / 形象图 N）。*/
@Composable
private fun StatChip(text: String) {
    val ink = MaterialTheme.colorScheme.onSurface
    Text(
        text, fontSize = 11.5.sp, color = ink.copy(alpha = 0.6f),
        modifier = Modifier
            .clip(CircleShape)
            .background(V2.accent.copy(alpha = 0.09f))
            .padding(horizontal = 10.dp, vertical = 5.dp)
    )
}

/** 详情页统一顶栏：左边「‹ 标题」，右边可选动作。*/
@Composable
private fun DetailTopBar(
    title: String,
    onBack: () -> Unit,
    trailing: (@Composable () -> Unit)? = null
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Row(
            Modifier.clip(CircleShape).tapable { onBack() }
                .padding(horizontal = 8.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                painterResource(R.drawable.ic_row_chevron), null,
                tint = ink.copy(alpha = 0.75f),
                modifier = Modifier.size(18.dp).rotate(180f)
            )
            Spacer(Modifier.width(2.dp))
            Text(title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
        }
        Spacer(Modifier.weight(1f))
        trailing?.invoke()
    }
}

// ------------------------------------------------------------------ 人设详情

/**
 * 广场 → 人设卡片点进来的详情页。
 *
 * 「+ 添加为好友」就是原来的**下载导入**：`Api.adopt`（服务端只 +1 计数）+ 写进
 * `LocalPersonaStore`，导入后它就是普通本地角色（能编辑 / 删 / 聊天），跟服务端无关。
 */
@Composable
fun PlazaPersonaDetail(
    persona: Api.Persona,
    onBack: () -> Unit,
    onAdopted: (Api.Persona) -> Unit = {}
) {
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    // 形象图 = cover + avatar（去重；都没图时留空，PlazaImage 用首字兜底）
    val images = remember(persona.id, persona.cover, persona.avatar) {
        listOf(persona.cover, persona.avatar).filter { it.isNotBlank() }.distinct()
    }
    val bodyText = remember(persona.id, persona.body, persona.tagline) {
        persona.body.trim().ifEmpty { persona.tagline.trim() }
    }
    val authorLine = plazaAuthorLine(persona.official, persona.author)

    var page by remember(persona.id) { mutableIntStateOf(0) }
    var expanded by remember(persona.id) { mutableStateOf(false) }
    // 已经导入过（按 id，再按同名兜底 —— 广场 id 和早期导入的 id 可能不一致）
    var added by remember(persona.id, persona.name) {
        mutableStateOf(
            LocalPersonaStore.has(persona.id) ||
                LocalPersonaStore.all().any { it.name.trim() == persona.name.trim() }
        )
    }
    var busy by remember { mutableStateOf(false) }
    var tip by remember { mutableStateOf("") }

    BackHandler { onBack() }

    fun adopt() {
        if (added || busy) return
        busy = true
        scope.launch {
            withContext(Dispatchers.IO) {
                // 服务端只做计数（+1），失败不影响本地这份
                runCatching { Api.adopt(persona.id) }
                val exist = LocalPersonaStore.find(persona.id)
                    ?: LocalPersonaStore.all()
                        .firstOrNull { it.name.trim() == persona.name.trim() }
                if (exist != null) {
                    // upsert：已有的只更新字段，绝不新建第二条（用户报过「两个沈砚之」）
                    LocalPersonaStore.update(
                        exist.id,
                        name = persona.name,
                        avatar = persona.avatar.ifBlank { exist.avatar },
                        persona = if (bodyText.isBlank()) exist.persona else bodyText
                    )
                } else {
                    LocalPersonaStore.save(
                        LocalPersonaStore.Item(
                            id = persona.id,
                            name = persona.name,
                            avatar = persona.avatar,
                            persona = bodyText,
                            style = "",
                            origin = "square",
                            updatedAt = 0L   // save() 内部补当前时间
                        )
                    )
                }
            }
            added = true
            busy = false
            tip = tr("已添加到我的角色，可在聊天列表找到")
            onAdopted(persona)
        }
    }

    PageBackdrop {
        Box(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().statusBarsPadding()) {
                DetailTopBar(title = tr("人设详情"), onBack = onBack)

                Column(
                    Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                ) {
                    // ---------- 形象图轮播 ----------
                    Box(
                        Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp)
                            .padding(top = 4.dp, bottom = 10.dp)
                    ) {
                        Box(
                            Modifier.fillMaxWidth().aspectRatio(1f)
                                .clip(squircle(22.dp))
                        ) {
                            if (images.size > 1) {
                                val pager = rememberPagerState(pageCount = { images.size })
                                HorizontalPager(state = pager, modifier = Modifier.fillMaxSize()) { i ->
                                    PlazaImage(
                                        url = images[i],
                                        modifier = Modifier.fillMaxSize(),
                                        radius = 22.dp, reqPx = 1080, seed = persona.name,
                                        scale = ContentScale.Crop
                                    )
                                }
                                LaunchedEffect(pager.currentPage) { page = pager.currentPage }
                            } else {
                                PlazaImage(
                                    url = images.firstOrNull().orEmpty(),
                                    modifier = Modifier.fillMaxSize(),
                                    radius = 22.dp, reqPx = 1080, seed = persona.name,
                                    scale = ContentScale.Crop
                                )
                            }

                            // 底部作者浮层（毛玻璃）
                            GlassSurface(
                                dark = dark, corner = 16.dp,
                                modifier = Modifier.align(Alignment.BottomStart)
                                    .padding(10.dp)
                            ) {
                                Row(
                                    Modifier.padding(10.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    PersonaAvatar(
                                        persona.id, persona.avatar, persona.name, 40.dp
                                    )
                                    Spacer(Modifier.width(10.dp))
                                    Column {
                                        Text(
                                            persona.name, fontSize = 16.sp,
                                            fontWeight = FontWeight.SemiBold, maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                        Spacer(Modifier.height(2.dp))
                                        Text(
                                            tr("%s 发布", authorLine), fontSize = 11.sp,
                                            color = ink.copy(alpha = 0.5f), maxLines = 1
                                        )
                                    }
                                    if (persona.official) {
                                        Spacer(Modifier.width(8.dp))
                                        Text(
                                            tr("官方"), fontSize = 9.5.sp,
                                            fontWeight = FontWeight.Bold, color = Color.White,
                                            modifier = Modifier.clip(CircleShape)
                                                .background(V2.brandPurple)
                                                .padding(horizontal = 6.dp, vertical = 2.dp)
                                        )
                                    }
                                }
                            }

                            // 左上「形象图 1/N」
                            ScrimChip(
                                tr(
                                    "形象图 %d/%d",
                                    page.coerceAtMost(images.size - 1).coerceAtLeast(0) + 1,
                                    images.size.coerceAtLeast(1)
                                ),
                                Modifier.align(Alignment.TopStart).padding(12.dp)
                            )

                            // 右上圆点
                            if (images.size > 1) {
                                Row(
                                    Modifier.align(Alignment.TopEnd).padding(12.dp)
                                        .clip(CircleShape)
                                        .background(Color.Black.copy(alpha = 0.24f))
                                        .padding(horizontal = 9.dp, vertical = 6.dp),
                                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                                ) {
                                    images.indices.forEach { i ->
                                        Box(
                                            Modifier.size(5.dp).clip(CircleShape)
                                                .background(
                                                    if (i == page) Color.White
                                                    else Color.White.copy(alpha = 0.42f)
                                                )
                                        )
                                    }
                                }
                            }
                        }
                    }

                    // ---------- 数据条 ----------
                    GlassSurface(
                        dark = dark, corner = 18.dp,
                        modifier = Modifier.padding(horizontal = 16.dp)
                    ) {
                        Row(
                            Modifier.fillMaxWidth().padding(10.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            StatChip(tr("🐾 %s 次下载", plazaCompactCount(persona.adopt)))
                            StatChip(tr("形象图 %d", images.size.coerceAtLeast(1)))
                            Spacer(Modifier.weight(1f))
                        }
                    }

                    Spacer(Modifier.height(10.dp))

                    // ---------- 人设正文卡 ----------
                    GlassSurface(
                        dark = dark, corner = 18.dp,
                        modifier = Modifier.padding(horizontal = 16.dp)
                    ) {
                        Column(Modifier.fillMaxWidth().padding(14.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    tr("人设"), fontSize = 15.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                                Spacer(Modifier.weight(1f))
                                Text(
                                    tr("%d 字", bodyText.length), fontSize = 11.sp,
                                    color = ink.copy(alpha = 0.45f)
                                )
                            }
                            Spacer(Modifier.height(8.dp))
                            Text(
                                bodyText.ifEmpty { tr("这个角色还没有填写人设正文。") },
                                fontSize = 13.sp, lineHeight = 20.sp,
                                color = ink.copy(alpha = 0.86f),
                                maxLines = if (expanded) Int.MAX_VALUE else 6,
                                overflow = TextOverflow.Ellipsis
                            )
                            if (!expanded && bodyText.length > 90) {
                                Spacer(Modifier.height(6.dp))
                                Text(
                                    tr("查看全部 ›"), fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium, color = V2.accent,
                                    modifier = Modifier.tapable { expanded = true }
                                )
                            }
                        }
                    }

                    if (tip.isNotEmpty()) {
                        Spacer(Modifier.height(8.dp))
                        Text(
                            tip, fontSize = 12.sp, color = ink.copy(alpha = 0.5f),
                            modifier = Modifier.padding(horizontal = 16.dp)
                        )
                    }

                    // 给底部常驻按钮留位置，否则正文最后一行永远被压住
                    Spacer(Modifier.height(110.dp))
                }
            }

            // ---------- 底部常驻「+ 添加为好友」 ----------
            Box(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 10.dp)
            ) {
                GlassSurface(dark = dark, corner = 18.dp) {
                    Box(Modifier.fillMaxWidth().padding(8.dp)) {
                        Box(
                            Modifier.fillMaxWidth().height(50.dp)
                                .clip(CircleShape)
                                .background(
                                    if (added) ink.copy(alpha = 0.22f)
                                    else Color(0xFF2E7D5B)
                                )
                                .tapable(enabled = !added && !busy) { adopt() },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                when {
                                    added -> tr("已添加到我的角色")
                                    busy -> tr("正在添加…")
                                    else -> tr("+ 添加为好友")
                                },
                                fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                                color = Color.White, maxLines = 1
                            )
                        }
                    }
                }
            }
        }
    }
}

// ------------------------------------------------------------------ 表情包详情

/**
 * 广场 → 表情包卡片点进来的详情页。
 *
 * 下载走 `POST /v1/emoji/adopt`（后端把 `download_count` +1）；**接口失败也记本地
 * 「已下载」** —— 后端没升级不该让用户下不了表情（跟 iOS 一致）。
 */
@Composable
fun PlazaPackDetail(
    pack: Api.EmojiPack,
    onBack: () -> Unit,
    onDownloaded: () -> Unit = {}
) {
    val dark = isDarkTheme()
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    var done by remember(pack.id) {
        mutableStateOf(plazaDownloadedPacks(ctx).contains(pack.id))
    }
    var busy by remember { mutableStateOf(false) }
    var tip by remember { mutableStateOf("") }

    val count = if (pack.count > 0) pack.count else pack.items.size
    val downloads = if (pack.downloads > 0) pack.downloads else 0

    BackHandler { onBack() }

    fun download() {
        if (busy) return
        busy = true
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { Api.adoptEmoji(pack.id) }
                plazaMarkPackDownloaded(ctx, pack.id)
            }
            done = true
            busy = false
            tip = tr("已存到我的表情包，聊天里点表情包就能用")
            onDownloaded()
        }
    }

    PageBackdrop {
        Box(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().statusBarsPadding()) {
                // ---------- 顶栏：‹ 标题 完成 ----------
                Box(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 6.dp)
                ) {
                    Text(
                        pack.name.ifBlank { tr("表情包") },
                        fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.align(Alignment.Center)
                            .padding(horizontal = 52.dp)
                    )
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Box(
                            Modifier.size(44.dp).clip(CircleShape).tapable { onBack() },
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                painterResource(R.drawable.ic_row_chevron), null,
                                tint = ink.copy(alpha = 0.75f),
                                modifier = Modifier.size(18.dp).rotate(180f)
                            )
                        }
                        Spacer(Modifier.weight(1f))
                        Box(
                            Modifier.height(44.dp).clip(CircleShape).tapable { onBack() }
                                .padding(horizontal = 6.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                tr("完成"), fontSize = 15.sp,
                                fontWeight = FontWeight.Medium, color = V2.accent
                            )
                        }
                    }
                }

                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                    Text(
                        tr(
                            "%s · %d 张 · %s 次下载",
                            plazaAuthorLine(pack.official, pack.author), count,
                            plazaCompactCount(downloads)
                        ),
                        fontSize = 12.sp, color = ink.copy(alpha = 0.5f),
                        modifier = Modifier.padding(horizontal = 16.dp)
                    )

                    if (pack.intro.isNotBlank()) {
                        Spacer(Modifier.height(6.dp))
                        Text(
                            pack.intro, fontSize = 12.5.sp, lineHeight = 19.sp,
                            color = ink.copy(alpha = 0.5f),
                            modifier = Modifier.padding(horizontal = 16.dp)
                        )
                    }

                    Spacer(Modifier.height(10.dp))

                    if (pack.items.isEmpty()) {
                        Text(
                            tr("这包表情暂时没有图片"), fontSize = 12.5.sp,
                            color = ink.copy(alpha = 0.5f),
                            textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth().padding(vertical = 40.dp)
                        )
                    } else {
                        GlassSurface(
                            dark = dark, corner = 18.dp,
                            modifier = Modifier.padding(horizontal = 16.dp)
                        ) {
                            Column(Modifier.fillMaxWidth().padding(10.dp)) {
                                pack.items.chunked(2).forEach { row ->
                                    Row(
                                        Modifier.fillMaxWidth().padding(bottom = 10.dp),
                                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                                    ) {
                                        row.forEach { u ->
                                            PlazaImage(
                                                url = u,
                                                modifier = Modifier.weight(1f).aspectRatio(1f),
                                                radius = 16.dp, reqPx = 720,
                                                seed = pack.name
                                            )
                                        }
                                        // 落单的那张补个等宽空位，别被拉成整行宽
                                        if (row.size == 1) Spacer(Modifier.weight(1f))
                                    }
                                }
                            }
                        }
                    }

                    if (tip.isNotEmpty()) {
                        Spacer(Modifier.height(8.dp))
                        Text(
                            tip, fontSize = 12.sp, color = ink.copy(alpha = 0.5f),
                            modifier = Modifier.padding(horizontal = 16.dp)
                        )
                    }

                    Spacer(Modifier.height(110.dp))
                }
            }

            // ---------- 底部「下载整组」 ----------
            Box(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 10.dp)
            ) {
                GlassSurface(dark = dark, corner = 18.dp) {
                    Box(Modifier.fillMaxWidth().padding(8.dp)) {
                        Box(
                            Modifier.fillMaxWidth().height(50.dp)
                                .clip(CircleShape)
                                .background(V2.accentDeep)
                                .tapable(enabled = !busy) { download() },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                when {
                                    done -> tr("已下载到我的表情包")
                                    busy -> tr("正在下载…")
                                    else -> tr("下载整组（%d 张）到我的表情包", count)
                                },
                                fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold,
                                color = Color.White, maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }
    }
}
