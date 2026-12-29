package com.aevis.android.ui

import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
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
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.HongguoClient
import com.aevis.android.core.HongguoDrama
import com.aevis.android.core.HongguoDramaDetail
import com.aevis.android.core.HongguoEpisode
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Collections
import java.util.LinkedHashMap

/**
 * 红果短剧（2026-12-30，Android 移植自 iOS `HongguoView.swift` / `HongguoClient.swift`）。
 *
 * · 数据全部来自红果短剧官网 https://hongguoduanju.com 的 SSR `_ROUTER_DATA`，不编数据；
 * · 首页分栏 推荐 / 热播真人剧 / 漫剧 / AI 剧，封面走项目现有 `Api.fetchImage(url, reqPx)`；
 * · 详情展示剧情简介、标称集数、官网公开可试看集数；选集用 `Intent.ACTION_VIEW` 外跳
 *   官网公开 `<video src="/video/public/<vid>/360p.mp4">`，页面如实说明是外跳；
 * · 官网搜索接口有签名风控，这里如实标注「搜索暂未接入」，不伪造搜索结果；
 * · 网页端只公开少量试看集，全集需到官方 App —— 与 iOS 同一口径。
 *
 * 路由接入由主线程在 `Screens.kt` 统一做，本文件只暴露 [HongguoScreen]。
 */
@Composable
fun HongguoScreen(onBack: () -> Unit) {
    var dramas by remember { mutableStateOf<List<HongguoDrama>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var errorText by remember { mutableStateOf("") }
    var category by remember { mutableStateOf("all") }
    var selected by remember { mutableStateOf<HongguoDrama?>(null) }
    var showSearchNotice by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun loadHome() {
        scope.launch {
            loading = true
            errorText = ""
            val result = withContext(Dispatchers.IO) {
                runCatching { HongguoClient.fetchHome() }
            }
            result.onSuccess { dramas = it }.onFailure {
                if (dramas.isEmpty()) errorText = it.message ?: tr("加载失败，请稍后重试")
            }
            loading = false
        }
    }

    LaunchedEffect(Unit) { loadHome() }

    val filtered = if (category == "all") dramas else dramas.filter { it.categoryKey == category }

    PageBackdrop {
        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            if (selected != null) {
                HongguoDetail(drama = selected!!, onBack = { selected = null })
            } else {
                SubPageHeader(
                    title = tr("红果短剧"),
                    subtitle = tr("数据来自红果短剧官网 · 免费试看"),
                    onBack = onBack,
                    trailing = {
                        Text(
                            tr("搜索"),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = V2.accentDeep,
                            modifier = Modifier
                                .clip(squircle(12.dp))
                                .background(Color.White.copy(alpha = 0.92f))
                                .border(1.dp, V2.cardStroke, squircle(12.dp))
                                .tapable { showSearchNotice = !showSearchNotice }
                                .padding(horizontal = 11.dp, vertical = 6.dp)
                        )
                    }
                )
                Column(
                    Modifier.fillMaxSize()
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = V2.gutter)
                        .padding(bottom = 28.dp)
                        .motionAppear()
                ) {
                    if (showSearchNotice) {
                        Spacer(Modifier.height(6.dp))
                        Text(
                            tr("搜索暂未接入：红果官网搜索接口有签名风控，匿名及登录态均无法直连；本页不提供伪造结果。"),
                            fontSize = 11.5.sp,
                            color = V2.textSecondary,
                            lineHeight = 18.sp,
                            modifier = Modifier.fillMaxWidth().hongguoGlass().padding(12.dp)
                        )
                    }
                    Spacer(Modifier.height(6.dp))
                    Row(
                        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        listOf(
                            "all" to tr("推荐"),
                            "human" to tr("热播真人剧"),
                            "comic" to tr("漫剧"),
                            "ai" to tr("AI 剧")
                        ).forEach { (key, label) ->
                            val on = category == key
                            Text(
                                label,
                                fontSize = 13.sp,
                                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                                color = if (on) Color.White else V2.textSecondary,
                                modifier = Modifier
                                    .clip(squircle(14.dp))
                                    .background(
                                        if (on) V2.accentDeep else Color.White.copy(alpha = 0.92f)
                                    )
                                    .border(1.dp, V2.cardStroke, squircle(14.dp))
                                    .tapable { category = key }
                                    .padding(horizontal = 14.dp, vertical = 7.dp)
                            )
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                    HongguoGrid(
                        filtered = filtered,
                        loading = loading && dramas.isEmpty(),
                        errorText = errorText,
                        onRetry = { loadHome() },
                        onOpen = { selected = it }
                    )
                    Spacer(Modifier.height(14.dp))
                    Text(
                        tr(
                            "红果短剧官网目前只公开试看前几集，点开剧目可看剧情简介并选集播放；" +
                                "想看完整剧集请到红果短剧官方 App。搜索暂未接入（官网搜索接口有签名风控）。"
                        ),
                        fontSize = 11.sp,
                        color = V2.textSecondary,
                        lineHeight = 18.sp,
                        modifier = Modifier.fillMaxWidth().hongguoGlass().padding(13.dp)
                    )
                }
            }
        }
    }
}

/** 三列封面网格（与 iOS `coverCard` 同结构：3:4 封面 + 集数状态角标 + 标题 + 题材）。 */
@Composable
private fun HongguoGrid(
    filtered: List<HongguoDrama>,
    loading: Boolean,
    errorText: String,
    onRetry: () -> Unit,
    onOpen: (HongguoDrama) -> Unit
) {
    when {
        loading -> {
            Column(
                Modifier.fillMaxWidth().hongguoGlass().padding(vertical = 40.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp)
                Spacer(Modifier.height(12.dp))
                Text(
                    tr("正在从红果短剧官网加载热播剧…"),
                    fontSize = 12.sp,
                    color = V2.textSecondary
                )
            }
        }
        errorText.isNotEmpty() && filtered.isEmpty() -> {
            Column(
                Modifier.fillMaxWidth().hongguoGlass().padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(errorText, fontSize = 12.5.sp, color = V2.textSecondary, textAlign = TextAlign.Center)
                Spacer(Modifier.height(14.dp))
                Text(
                    tr("重试"),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White,
                    modifier = Modifier
                        .clip(squircle(13.dp))
                        .background(V2.accentDeep)
                        .tapable(onClick = onRetry)
                        .padding(horizontal = 22.dp, vertical = 9.dp)
                )
            }
        }
        filtered.isEmpty() -> {
            Text(
                tr("这一栏官网今天没有返回剧目，换个分栏看看或稍后重试。"),
                fontSize = 12.5.sp,
                color = V2.textSecondary,
                modifier = Modifier.fillMaxWidth().hongguoGlass().padding(18.dp)
            )
        }
        else -> {
            // 每行三列直接铺在页面 verticalScroll 里，避免 LazyVerticalGrid 嵌套滚动
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                filtered.chunked(3).forEachIndexed { rowIdx, row ->
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        row.forEachIndexed { colIdx, d ->
                            Box(Modifier.weight(1f)) {
                                HongguoDramaCard(
                                    drama = d,
                                    index = rowIdx * 3 + colIdx,
                                    onClick = { onOpen(d) }
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HongguoDramaCard(drama: HongguoDrama, index: Int, onClick: () -> Unit) {
    Column(
        Modifier.fillMaxWidth().hongguoGlass(16.dp).staggerEnter(index = index).tapable(onClick = onClick).padding(7.dp)
    ) {
        Box(Modifier.fillMaxWidth().aspectRatio(3f / 4f)) {
            HongguoCover(
                url = drama.cover,
                modifier = Modifier.fillMaxSize(),
                reqPx = 512
            )
            val status = drama.episodeRightText.ifEmpty {
                if (drama.episodeCount > 0) "${drama.episodeCount}集" else ""
            }
            if (status.isNotEmpty()) {
                Text(
                    status,
                    fontSize = 9.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White,
                    maxLines = 1,
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .padding(6.dp)
                        .clip(squircle(8.dp))
                        .background(Color.Black.copy(alpha = 0.58f))
                        .padding(horizontal = 6.dp, vertical = 3.dp)
                )
            }
        }
        Spacer(Modifier.height(6.dp))
        Text(
            drama.title,
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            color = V2.textPrimary,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            lineHeight = 16.sp
        )
        val tag = drama.tags.firstOrNull()
        if (!tag.isNullOrEmpty()) {
            Spacer(Modifier.height(2.dp))
            Text(
                tag,
                fontSize = 10.sp,
                color = V2.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

/** 详情页：简介 / 标称集数 / 可试看集数 / 选集外跳播放（与 iOS `HongguoDetailView` 同口径）。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HongguoDetail(drama: HongguoDrama, onBack: () -> Unit) {
    var detail by remember(drama.id) { mutableStateOf<HongguoDramaDetail?>(null) }
    var loading by remember(drama.id) { mutableStateOf(true) }
    var errorText by remember(drama.id) { mutableStateOf("") }
    var playMsg by remember(drama.id) { mutableStateOf("") }
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    fun loadDetail() {
        scope.launch {
            loading = true
            errorText = ""
            val result = withContext(Dispatchers.IO) { runCatching { HongguoClient.fetchDetail(drama.id) } }
            result.onSuccess { detail = it }
                .onFailure { errorText = it.message ?: tr("加载失败，请稍后重试") }
            loading = false
        }
    }

    LaunchedEffect(drama.id) { loadDetail() }

    fun play(ep: HongguoEpisode) {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(HongguoClient.videoUrl(ep.vid))).apply {
            setType("video/mp4")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        runCatching { ctx.startActivity(intent) }
            .onSuccess {
                playMsg = tr("已调用系统播放器外跳官网试看第 %d 集（非 App 内嵌播放）。", ep.index)
            }
            .onFailure {
                playMsg = tr("本机没有可用的视频播放器；可在浏览器打开官网地址，或到红果短剧官方 App 观看。")
            }
    }

    SubPageHeader(
        title = tr("剧集详情"),
        subtitle = tr("数据来自红果短剧官网"),
        onBack = onBack
    )
    Column(
        Modifier.fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = V2.gutter)
            .padding(bottom = 28.dp)
            .motionAppear()
    ) {
        // 顶部信息卡
        Row(Modifier.fillMaxWidth().hongguoGlass(18.dp).padding(12.dp)) {
            HongguoCover(
                url = detail?.cover?.ifEmpty { drama.cover } ?: drama.cover,
                modifier = Modifier.width(104.dp).height(145.dp),
                reqPx = 512
            )
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    detail?.name?.ifEmpty { drama.title } ?: drama.title,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.Bold,
                    color = V2.textPrimary,
                    lineHeight = 21.sp,
                    maxLines = 3
                )
                Spacer(Modifier.height(7.dp))
                val d = detail
                if (d != null) {
                    if (d.episodeCount > 0) {
                        Text(
                            tr("共 %d 集 · 当前可免费试看 %d 集", d.episodeCount, minOf(d.accessibleCount, d.episodes.size)),
                            fontSize = 11.5.sp,
                            color = V2.textSecondary,
                            lineHeight = 17.sp
                        )
                    }
                    val rank = listOf(d.rankLabel, d.hotText).filter { it.isNotEmpty() }.joinToString(" · ")
                    if (rank.isNotEmpty()) {
                        Spacer(Modifier.height(4.dp))
                        Text(rank, fontSize = 11.5.sp, color = V2.alert)
                    }
                    if (d.rating.isNotEmpty() && d.rating != "0") {
                        Spacer(Modifier.height(4.dp))
                        Text(tr("评分 %s", d.rating), fontSize = 11.5.sp, color = V2.textSecondary)
                    }
                    if (d.tags.isNotEmpty()) {
                        Spacer(Modifier.height(5.dp))
                        Text(
                            d.tags.take(4).joinToString(" / "),
                            fontSize = 10.5.sp,
                            color = V2.textSecondary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                } else {
                    Text(
                        drama.episodeRightText.ifEmpty { tr("共 %d 集", drama.episodeCount) },
                        fontSize = 11.5.sp,
                        color = V2.textSecondary
                    )
                }
            }
        }
        Spacer(Modifier.height(12.dp))
        if (loading) {
            Column(
                Modifier.fillMaxWidth().hongguoGlass().padding(vertical = 28.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp)
                Spacer(Modifier.height(10.dp))
                Text(tr("正在读取官网详情…"), fontSize = 12.sp, color = V2.textSecondary)
            }
        } else if (errorText.isNotEmpty()) {
            Column(
                Modifier.fillMaxWidth().hongguoGlass().padding(20.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(errorText, fontSize = 12.5.sp, color = V2.textSecondary, textAlign = TextAlign.Center)
                Spacer(Modifier.height(10.dp))
                Text(
                    tr("重试"),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = V2.accentDeep,
                    modifier = Modifier.tapable { loadDetail() }
                        .padding(horizontal = 16.dp, vertical = 6.dp)
                )
            }
        } else {
            val d = detail
            if (d != null) {
                if (d.intro.isNotEmpty()) {
                    Column(Modifier.fillMaxWidth().hongguoGlass().padding(13.dp)) {
                        Text(tr("剧情简介"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = V2.textPrimary)
                        Spacer(Modifier.height(6.dp))
                        Text(d.intro, fontSize = 12.5.sp, color = V2.textSecondary, lineHeight = 19.sp)
                    }
                    Spacer(Modifier.height(12.dp))
                }
                Column(Modifier.fillMaxWidth().hongguoGlass().padding(13.dp)) {
                    Text(tr("选集（官网公开试看）"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = V2.textPrimary)
                    Spacer(Modifier.height(10.dp))
                    if (d.episodes.isEmpty()) {
                        Text(
                            tr("这部剧官网当前没有返回可播放的分集，可能还没上线，稍后再试。"),
                            fontSize = 12.sp,
                            color = V2.textSecondary,
                            lineHeight = 18.sp
                        )
                    } else {
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            d.episodes.forEach { ep ->
                                Text(
                                    tr("第 %d 集", ep.index),
                                    fontSize = 12.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = V2.accentDeep,
                                    modifier = Modifier
                                        .clip(squircle(10.dp))
                                        .background(V2.brandSoft)
                                        .tapable { play(ep) }
                                        .padding(horizontal = 14.dp, vertical = 8.dp)
                                )
                            }
                        }
                        if (d.episodeCount > d.episodes.size) {
                            Spacer(Modifier.height(10.dp))
                            Text(
                                tr(
                                    "官网网页版仅开放前 %d 集试看，其余 %d 集需到红果短剧官方 App 观看。",
                                    d.episodes.size,
                                    maxOf(0, d.episodeCount - d.episodes.size)
                                ),
                                fontSize = 11.sp,
                                color = V2.textSecondary,
                                lineHeight = 17.sp
                            )
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    tr("选集播放会调用系统播放器外跳红果短剧官网公开视频地址（360p.mp4），非 App 内嵌播放；网页端只公开少量试看集，想看全集请到红果短剧官方 App。"),
                    fontSize = 11.sp,
                    color = V2.textSecondary,
                    lineHeight = 18.sp,
                    modifier = Modifier.fillMaxWidth().hongguoGlass().padding(13.dp)
                )
                if (playMsg.isNotEmpty()) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        playMsg,
                        fontSize = 11.5.sp,
                        color = V2.accentDeep,
                        lineHeight = 17.sp,
                        modifier = Modifier.fillMaxWidth().hongguoGlass().padding(12.dp)
                    )
                }
            }
        }
    }
}

/** 厚实白玻璃卡（对齐 Aevis 苹果风：纯白 92% + 1dp 暖灰描边 + squircle）。 */
private fun Modifier.hongguoGlass(radius: Dp = 16.dp): Modifier =
    this.clip(squircle(radius))
        .background(Color.White.copy(alpha = 0.92f))
        .border(1.dp, V2.cardStroke, squircle(radius))

/** 进程内小缓存：切分栏 / 进详情不重复解码官网封面。 */
private object HongguoCoverCache {
    private val map = Collections.synchronizedMap(LinkedHashMap<String, Bitmap>())

    fun get(url: String): Bitmap? = map[url]

    fun put(url: String, bitmap: Bitmap) {
        synchronized(map) {
            if (map.size >= 96) map.clear()
            map[url] = bitmap
        }
    }
}

/** 封面：走项目现有的 `Api.fetchImage(url, reqPx)`（suspend，返回 Bitmap）。 */
@Composable
private fun HongguoCover(url: String, modifier: Modifier = Modifier, reqPx: Int = 512) {
    var bmp by remember(url, reqPx) { mutableStateOf<Bitmap?>(HongguoCoverCache.get(url)) }
    LaunchedEffect(url, reqPx) {
        if (url.isBlank() || bmp != null) return@LaunchedEffect
        val loaded = withContext(Dispatchers.IO) {
            runCatching { Api.fetchImage(url, reqPx) }.getOrNull()
        }
        if (loaded != null) {
            HongguoCoverCache.put(url, loaded)
            bmp = loaded
        }
    }
    Box(
        modifier.clip(squircle(12.dp)).background(V2.brandSoft),
        contentAlignment = Alignment.Center
    ) {
        val b = bmp
        if (b != null) {
            Image(
                bitmap = b.asImageBitmap(),
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        } else {
            Text("▶", fontSize = 20.sp, color = V2.textSecondary.copy(alpha = 0.45f))
        }
    }
}
