package com.aevis.android.ui

import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast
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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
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
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.aevis.android.core.HongguoClient
import com.aevis.android.core.HongguoDrama
import com.aevis.android.core.HongguoDramaDetail
import com.aevis.android.core.HongguoEpisode
import com.aevis.android.core.HongguoException
import com.aevis.android.core.HongguoMyData
import com.aevis.android.core.HongguoMyItem
import com.aevis.android.core.HongguoOfficialQr
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Collections
import java.util.LinkedHashMap

/**
 * 红果短剧（2026-12-30，Android 对齐 iOS `HongguoView.swift` / `HongguoOfficial`）。
 *
 * · 数据全部来自红果短剧官网 https://hongguoduanju.com 的 SSR `_ROUTER_DATA` 与官网热播榜分页，不编数据；
 * · 右上角「登录」走官网官方扫码（/passport/web/get_qrcode/）+ 官方网页 WebView 入口；
 *   官方网页 Cookie 只用于同一官方域名的 SSR 与 `/api/pc/` 公开可读数据，不转 App 登录态；
 * · 「我的」展示官方网页版实际返回的喜欢 / 书架 / 观看记录，拿不到如实提示；
 * · 详情页右上角「分享」调起 [HongguoShareSheet] 生成 9:16 卡片；
 * · 选集按 `accessible_episode_cnt` 标注「可试看」与「官方 App 全集 · 不可播」，不隐藏未开放集；
 * · 官网搜索接口有签名风控，这里如实标注「搜索暂未接入」，不伪造搜索结果。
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
    var loggedIn by remember { mutableStateOf(false) }
    var nickname by remember { mutableStateOf("") }
    var showLogin by remember { mutableStateOf(false) }
    var showMine by remember { mutableStateOf(false) }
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

    fun refreshLogin() {
        scope.launch {
            val state = withContext(Dispatchers.IO) { runCatching { HongguoClient.isLoggedIn() }.getOrDefault(false) }
            loggedIn = state
            if (state) {
                val name = withContext(Dispatchers.IO) { runCatching { HongguoClient.fetchMyData().nickname }.getOrDefault("") }
                nickname = name
                loadHome()
            }
        }
    }

    LaunchedEffect(Unit) {
        loadHome()
        refreshLogin()
    }

    val categories = remember(dramas) {
        val fixed = linkedMapOf(
            "all" to tr("推荐"),
            "human" to tr("热播真人剧"),
            "comic" to tr("漫剧"),
            "ai" to tr("AI 剧")
        )
        dramas.forEach { d ->
            if (d.categoryKey !in fixed && d.categoryKey.isNotEmpty()) fixed[d.categoryKey] = d.categoryName
        }
        fixed.toList()
    }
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
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                            HongguoHeaderPill(label = tr("我的"), accent = false) { showMine = true }
                            HongguoHeaderPill(
                                label = if (loggedIn) tr("已登录") else tr("登录"),
                                accent = !loggedIn
                            ) { showLogin = true }
                        }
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
                        categories.forEach { (key, label) ->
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
                    Spacer(Modifier.height(8.dp))
                    Text(
                        if (loggedIn && nickname.isNotEmpty()) tr("官网已登录：$nickname · 我的收藏/观看记录点右上角查看")
                        else tr("官网公开剧目 ${dramas.size} 部 · 搜索暂未接入（点此查看说明）"),
                        fontSize = 11.sp,
                        color = V2.textSecondary,
                        modifier = Modifier.fillMaxWidth().tapable { showSearchNotice = !showSearchNotice }
                            .padding(horizontal = 2.dp, vertical = 2.dp)
                    )
                    Spacer(Modifier.height(8.dp))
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
                                "登录仅走红果官方网页版扫码，登录态只用于访问官方网页公开可见内容，" +
                                "不转为 App 登录态。想看完整剧集请到红果短剧官方 App。"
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

    if (showLogin) {
        HongguoLoginSheet(
            loggedIn = loggedIn,
            onClose = { showLogin = false },
            onLoggedIn = {
                loggedIn = true
                refreshLogin()
            }
        )
    }
    if (showMine) {
        HongguoMySheet(
            onClose = { showMine = false },
            onLogin = { showMine = false; showLogin = true },
            onOpenDrama = { item ->
                showMine = false
                selected = HongguoDrama(
                    id = item.id,
                    title = item.title,
                    cover = item.cover,
                    episodeCount = 0,
                    episodeRightText = item.subtitle,
                    intro = "",
                    tags = listOf(item.kind),
                    categoryName = "我的",
                    categoryKey = "all"
                )
            }
        )
    }
}

@Composable
private fun HongguoHeaderPill(label: String, accent: Boolean, onClick: () -> Unit) {
    Text(
        label,
        fontSize = 12.sp,
        fontWeight = FontWeight.Medium,
        color = if (accent) Color.White else V2.accentDeep,
        modifier = Modifier
            .clip(squircle(12.dp))
            .background(if (accent) V2.accentDeep else Color.White.copy(alpha = 0.92f))
            .border(1.dp, V2.cardStroke, squircle(12.dp))
            .tapable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 6.dp)
    )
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

/** 详情页：简介 / 标称集数 / 可试看集数 / 全部分集如实标注 / 右上角分享。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HongguoDetail(drama: HongguoDrama, onBack: () -> Unit) {
    var detail by remember(drama.id) { mutableStateOf<HongguoDramaDetail?>(null) }
    var loading by remember(drama.id) { mutableStateOf(true) }
    var errorText by remember(drama.id) { mutableStateOf("") }
    var playMsg by remember(drama.id) { mutableStateOf("") }
    var showShare by remember(drama.id) { mutableStateOf(false) }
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
        if (!ep.playable || ep.mp4.isEmpty()) {
            playMsg = tr("第 %d 集官网网页版未开放试看，全集需到红果短剧官方 App。", ep.index)
            return
        }
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(ep.mp4)).apply {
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
        onBack = onBack,
        trailing = {
            HongguoHeaderPill(label = tr("分享"), accent = true) { showShare = true }
        }
    )
    Column(
        Modifier.fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = V2.gutter)
            .padding(bottom = 28.dp)
            .motionAppear()
    ) {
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
                            tr("共 %d 集 · 当前可免费试看 %d 集", d.episodeCount, d.episodes.count { it.playable }),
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
                val playable = d.episodes.filter { it.playable }
                val locked = d.episodes.filter { !it.playable }
                Column(Modifier.fillMaxWidth().hongguoGlass().padding(13.dp)) {
                    Text(
                        tr("选集（官网公开试看 %d 集）", playable.size),
                        fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = V2.textPrimary
                    )
                    Spacer(Modifier.height(10.dp))
                    if (playable.isEmpty()) {
                        Text(
                            tr("这部剧官网当前没有返回可播放的分集，可能还没上线，稍后再试。"),
                            fontSize = 12.sp, color = V2.textSecondary, lineHeight = 18.sp
                        )
                    } else {
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            playable.forEach { ep ->
                                Text(
                                    tr("第 %d 集 · 可试看", ep.index),
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = V2.accentDeep,
                                    modifier = Modifier
                                        .clip(squircle(10.dp))
                                        .background(V2.brandSoft)
                                        .tapable { play(ep) }
                                        .padding(horizontal = 11.dp, vertical = 8.dp)
                                )
                            }
                        }
                    }
                    if (locked.isNotEmpty()) {
                        Spacer(Modifier.height(12.dp))
                        Text(
                            tr("其余 %d 集（官方 App 全集 · 网页版不可播）", locked.size),
                            fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = V2.textSecondary
                        )
                        Spacer(Modifier.height(8.dp))
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            locked.take(30).forEach { ep ->
                                Text(
                                    tr("第 %d 集", ep.index),
                                    fontSize = 11.5.sp,
                                    color = V2.hint,
                                    modifier = Modifier
                                        .clip(squircle(9.dp))
                                        .background(V2.buttonDisabled)
                                        .tapable { play(ep) }
                                        .padding(horizontal = 10.dp, vertical = 6.dp)
                                )
                            }
                            if (locked.size > 30) {
                                Text(
                                    tr("…其余 %d 集同样需到官方 App", locked.size - 30),
                                    fontSize = 11.5.sp, color = V2.hint,
                                    modifier = Modifier.padding(horizontal = 4.dp, vertical = 6.dp)
                                )
                            }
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

    if (showShare) {
        HongguoShareSheet(drama = drama, detail = detail, onClose = { showShare = false })
    }
}

/** 官方网页版扫码登录底部弹层：真二维码 + WebView 打开官网 + 已登录刷新。 */
@Composable
private fun HongguoLoginSheet(
    loggedIn: Boolean,
    onClose: () -> Unit,
    onLoggedIn: () -> Unit
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var qr by remember { mutableStateOf<HongguoOfficialQr?>(null) }
    var status by remember { mutableStateOf("正在获取红果短剧官网登录二维码…") }
    var error by remember { mutableStateOf("") }
    var showWeb by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }

    fun startQr() {
        scope.launch {
            qr = null
            error = ""
            status = "正在获取红果短剧官网登录二维码…"
            val result = withContext(Dispatchers.IO) { runCatching { HongguoClient.qrStart() } }
            result.onSuccess { q ->
                qr = q
                status = "${q.title}（有效期约 ${maxOf(1, q.expiresIn / 60)} 分钟）"
            }.onFailure {
                error = it.message ?: "获取官方二维码失败，可改在官方网页版登录"
                status = "官方二维码暂不可用，可打开官网页面自行扫码登录"
            }
        }
    }

    LaunchedEffect(Unit) { startQr() }

    LaunchedEffect(qr?.token) {
        val q = qr ?: return@LaunchedEffect
        val deadline = System.currentTimeMillis() + (q.expiresIn.coerceAtLeast(60) * 1000L)
        while (System.currentTimeMillis() < deadline && qr?.token == q.token) {
            delay(2000)
            val st = withContext(Dispatchers.IO) { runCatching { HongguoClient.qrPoll(q) }.getOrNull() } ?: continue
            when (st) {
                "scanned" -> status = "已扫码，请在手机上点确认登录"
                "confirmed" -> {
                    status = "登录成功"
                    onLoggedIn()
                    onClose()
                    return@LaunchedEffect
                }
                "expired" -> {
                    status = "二维码已过期，请点下方「刷新二维码」"
                    qr = null
                    return@LaunchedEffect
                }
            }
        }
        if (qr?.token == q.token) status = "二维码已过期，请点下方「刷新二维码」"
    }

    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(
            Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.62f)).tapable(onClick = onClose),
            contentAlignment = Alignment.BottomCenter
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .motionAppear(fromBlur = 0.dp, fromScale = 1f, fromOffsetYDp = 40f, durationMillis = 300)
                    .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                    .background(MaterialTheme.colorScheme.background)
                    .tapable {}
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = V2.gutter, vertical = 16.dp)
                    .navigationBarsPadding()
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("取消"), fontSize = 13.5.sp, color = V2.textSecondary,
                        modifier = Modifier.tapable(onClick = onClose).padding(vertical = 4.dp))
                    Spacer(Modifier.weight(1f))
                    Text(tr("登录红果短剧"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = V2.textPrimary)
                    Spacer(Modifier.weight(1f))
                    Spacer(Modifier.width(32.dp))
                }
                Spacer(Modifier.height(10.dp))
                Text(
                    tr("红果短剧官方网页版 · 这是官网官方登录二维码，请用已登录的抖音 App 扫码确认。登录态仅保存在官方网页域名，只用于读取官方网页版公开可见内容，不会转为 App 登录态。"),
                    fontSize = 11.5.sp, color = V2.textSecondary, lineHeight = 17.sp
                )
                Spacer(Modifier.height(12.dp))
                if (!showWeb) {
                    Column(
                        Modifier.fillMaxWidth().hongguoGlass().padding(16.dp),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Box(
                            Modifier.size(208.dp).clip(squircle(16.dp)).background(Color.White)
                                .border(1.dp, V2.cardStroke, squircle(16.dp)),
                            contentAlignment = Alignment.Center
                        ) {
                            val bmp = qr?.qrBitmap
                            if (bmp != null) {
                                Image(
                                    bitmap = bmp.asImageBitmap(),
                                    contentDescription = tr("红果官网登录二维码"),
                                    contentScale = ContentScale.Fit,
                                    modifier = Modifier.fillMaxSize().padding(8.dp)
                                )
                            } else {
                                CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp)
                            }
                        }
                        Spacer(Modifier.height(10.dp))
                        Text(status, fontSize = 12.sp, color = V2.accentDeep, textAlign = TextAlign.Center)
                        if (error.isNotEmpty()) {
                            Spacer(Modifier.height(4.dp))
                            Text(error, fontSize = 11.sp, color = V2.alert, textAlign = TextAlign.Center)
                        }
                        Spacer(Modifier.height(10.dp))
                        Text(
                            tr("刷新二维码"),
                            fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = Color.White,
                            modifier = Modifier.clip(squircle(12.dp)).background(V2.accentDeep)
                                .tapable { startQr() }.padding(horizontal = 20.dp, vertical = 8.dp)
                        )
                    }
                } else {
                    Text(
                        tr("在下方官方网页里点「登录」自行扫码；Cookie 仅留在红果官网域名，登录后点「已登录则刷新」。"),
                        fontSize = 11.sp, color = V2.textSecondary, lineHeight = 16.sp
                    )
                    Spacer(Modifier.height(8.dp))
                    AndroidView(
                        modifier = Modifier.fillMaxWidth().height(400.dp).clip(squircle(16.dp))
                            .border(1.dp, V2.cardStroke, squircle(16.dp)),
                        factory = { c ->
                            WebView(c).apply {
                                layoutParams = ViewGroup.LayoutParams(
                                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
                                )
                                settings.javaScriptEnabled = true
                                settings.domStorageEnabled = true
                                settings.useWideViewPort = true
                                settings.loadWithOverviewMode = true
                                CookieManager.getInstance().setAcceptCookie(true)
                                CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                                webViewClient = object : WebViewClient() {
                                    override fun onPageFinished(view: WebView?, url: String?) {
                                        super.onPageFinished(view, url)
                                        scope.launch {
                                            val ok = withContext(Dispatchers.IO) {
                                                runCatching { HongguoClient.isLoggedIn() }.getOrDefault(false)
                                            }
                                            if (ok) {
                                                onLoggedIn()
                                                onClose()
                                            }
                                        }
                                    }
                                }
                                loadUrl(HongguoClient.officialLoginUrl())
                            }
                        }
                    )
                }
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        if (showWeb) tr("返回二维码") else tr("在官网网页中登录"),
                        fontSize = 12.sp, fontWeight = FontWeight.Medium, color = V2.accentDeep,
                        modifier = Modifier.weight(1f).hongguoGlass(12.dp)
                            .tapable { showWeb = !showWeb }.padding(vertical = 10.dp),
                        textAlign = TextAlign.Center
                    )
                    Text(
                        tr("已登录则刷新"),
                        fontSize = 12.sp, fontWeight = FontWeight.Medium, color = V2.accentDeep,
                        modifier = Modifier.weight(1f).hongguoGlass(12.dp)
                            .tapable {
                                scope.launch {
                                    busy = true
                                    val ok = withContext(Dispatchers.IO) { runCatching { HongguoClient.isLoggedIn() }.getOrDefault(false) }
                                    busy = false
                                    if (ok) {
                                        onLoggedIn()
                                        onClose()
                                    } else {
                                        Toast.makeText(ctx, tr("官网登录态尚未生效，请先扫码或在官网页面登录"), Toast.LENGTH_SHORT).show()
                                    }
                                }
                            }.padding(vertical = 10.dp),
                        textAlign = TextAlign.Center
                    )
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    tr("浏览器打开官网：hongguoduanju.com"),
                    fontSize = 11.5.sp, color = V2.accentDeep,
                    modifier = Modifier.fillMaxWidth().tapable {
                        runCatching {
                            ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(HongguoClient.officialLoginUrl())))
                        }.onFailure { Toast.makeText(ctx, tr("没有可用的浏览器"), Toast.LENGTH_SHORT).show() }
                    }.padding(vertical = 6.dp),
                    textAlign = TextAlign.Center
                )
                if (loggedIn) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        tr("退出官网登录"),
                        fontSize = 11.5.sp, color = V2.alert,
                        modifier = Modifier.fillMaxWidth().tapable {
                            HongguoClient.clearOfficialSession()
                            onClose()
                        }.padding(vertical = 6.dp),
                        textAlign = TextAlign.Center
                    )
                }
                if (busy) Spacer(Modifier.height(2.dp))
            }
        }
    }
}

/** 「我的」：官方网页版公开可见的喜欢 / 书架 / 观看记录；拿不到如实提示，不造假。 */
@Composable
private fun HongguoMySheet(
    onClose: () -> Unit,
    onLogin: () -> Unit,
    onOpenDrama: (HongguoMyItem) -> Unit
) {
    var data by remember { mutableStateOf<HongguoMyData?>(null) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf("") }
    var tab by remember { mutableStateOf(0) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(Unit) {
        val res = withContext(Dispatchers.IO) { runCatching { HongguoClient.fetchMyData() } }
        res.onSuccess { data = it }.onFailure { error = (it as? HongguoException)?.message ?: tr("加载失败，请稍后重试") }
        loading = false
    }

    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(
            Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.62f)).tapable(onClick = onClose),
            contentAlignment = Alignment.BottomCenter
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .motionAppear(fromBlur = 0.dp, fromScale = 1f, fromOffsetYDp = 40f, durationMillis = 300)
                    .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                    .background(MaterialTheme.colorScheme.background)
                    .tapable {}
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = V2.gutter, vertical = 16.dp)
                    .navigationBarsPadding()
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("取消"), fontSize = 13.5.sp, color = V2.textSecondary,
                        modifier = Modifier.tapable(onClick = onClose).padding(vertical = 4.dp))
                    Spacer(Modifier.weight(1f))
                    Text(tr("我的 · 红果官网"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = V2.textPrimary)
                    Spacer(Modifier.weight(1f))
                    Spacer(Modifier.width(32.dp))
                }
                Spacer(Modifier.height(10.dp))
                if (loading) {
                    Column(Modifier.fillMaxWidth().hongguoGlass().padding(vertical = 36.dp),
                        horizontalAlignment = Alignment.CenterHorizontally) {
                        CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp)
                        Spacer(Modifier.height(10.dp))
                        Text(tr("正在读取官方网页版账号数据…"), fontSize = 12.sp, color = V2.textSecondary)
                    }
                } else if (error.isNotEmpty()) {
                    Text(error, fontSize = 12.5.sp, color = V2.textSecondary,
                        modifier = Modifier.fillMaxWidth().hongguoGlass().padding(18.dp))
                } else {
                    val d = data
                    if (d == null || !d.loggedIn) {
                        Text(
                            tr("需在红果官方网页版登录后查看收藏与观看记录。点下方按钮用官方二维码扫码登录；网页版拿不到的数据会如实提示，不会伪造。"),
                            fontSize = 12.5.sp, color = V2.textSecondary, lineHeight = 19.sp,
                            modifier = Modifier.fillMaxWidth().hongguoGlass().padding(16.dp)
                        )
                        Spacer(Modifier.height(12.dp))
                        Text(
                            tr("去官方网页版登录"),
                            fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Color.White,
                            modifier = Modifier.fillMaxWidth().clip(squircle(14.dp)).background(V2.accentDeep)
                                .tapable(onClick = onLogin).padding(vertical = 12.dp),
                            textAlign = TextAlign.Center
                        )
                    } else {
                        Column(Modifier.fillMaxWidth().hongguoGlass().padding(14.dp)) {
                            Text(
                                tr("官网账号：%s", d.nickname.ifEmpty { "红果用户" }),
                                fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = V2.textPrimary
                            )
                            if (d.userId.isNotEmpty()) {
                                Spacer(Modifier.height(2.dp))
                                Text(tr("ID：%s", d.userId), fontSize = 11.sp, color = V2.textSecondary)
                            }
                        }
                        Spacer(Modifier.height(10.dp))
                        val tabs = listOf(
                            tr("喜欢") to d.likes,
                            tr("追剧（书架）") to d.bookshelf,
                            tr("观看记录") to d.history
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            tabs.forEachIndexed { i, (label, rows) ->
                                val on = tab == i
                                Text(
                                    "$label ${rows.size}",
                                    fontSize = 12.sp,
                                    fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                                    color = if (on) Color.White else V2.textSecondary,
                                    modifier = Modifier.weight(1f).clip(squircle(12.dp))
                                        .background(if (on) V2.accentDeep else Color.White.copy(alpha = 0.92f))
                                        .border(1.dp, V2.cardStroke, squircle(12.dp))
                                        .tapable { tab = i }.padding(vertical = 8.dp),
                                    textAlign = TextAlign.Center
                                )
                            }
                        }
                        Spacer(Modifier.height(10.dp))
                        val rows = tabs[tab].second
                        if (rows.isEmpty()) {
                            Text(
                                tr("这一栏官网网页版当前没有返回记录；可能需到红果官方 App 查看。"),
                                fontSize = 12.sp, color = V2.textSecondary,
                                modifier = Modifier.fillMaxWidth().hongguoGlass().padding(16.dp)
                            )
                        } else {
                            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                rows.forEach { item ->
                                    Row(
                                        Modifier.fillMaxWidth().hongguoGlass(14.dp).tapable { onOpenDrama(item) }.padding(8.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        HongguoCover(url = item.cover, modifier = Modifier.width(46.dp).height(62.dp), reqPx = 256)
                                        Spacer(Modifier.width(10.dp))
                                        Column(Modifier.weight(1f)) {
                                            Text(item.title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                                                color = V2.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                            Spacer(Modifier.height(2.dp))
                                            Text(listOf(item.kind, item.subtitle).filter { it.isNotEmpty() }.joinToString(" · "),
                                                fontSize = 10.5.sp, color = V2.textSecondary, maxLines = 1)
                                        }
                                    }
                                }
                            }
                        }
                        if (d.unavailableReason.isNotEmpty()) {
                            Spacer(Modifier.height(10.dp))
                            Text(
                                tr("说明：%s", d.unavailableReason),
                                fontSize = 11.sp, color = V2.textSecondary, lineHeight = 17.sp,
                                modifier = Modifier.fillMaxWidth().hongguoGlass().padding(12.dp)
                            )
                        }
                    }
                }
                Spacer(Modifier.height(4.dp))
            }
        }
    }
}

/** 厚实白玻璃卡（对齐 Aevis 苹果风：纯白 92% + 1dp 暖灰描边 + squircle）。 */
private fun Modifier.hongguoGlass(radius: Dp = 16.dp): Modifier =
    this.clip(squircle(radius))
        .background(Color.White.copy(alpha = 0.92f))
        .border(1.dp, V2.cardStroke, squircle(radius))

/** 进程内小缓存：切分栏 / 进详情 / 分享不重复解码官网封面。 */
internal object HongguoCoverCache {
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
            HongguoCoverCache.get(url) ?: runCatching { Api.fetchImage(url, reqPx) }
                .getOrNull()?.also { HongguoCoverCache.put(url, it) }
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
