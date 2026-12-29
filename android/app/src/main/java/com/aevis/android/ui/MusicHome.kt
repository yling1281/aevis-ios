package com.aevis.android.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.MediaContext
import com.aevis.android.core.MusicEngine
import com.aevis.android.core.MusicOverlayService
import com.aevis.android.core.MusicTransport
import com.aevis.android.core.MusicSourcePrefs
import com.aevis.android.core.NeteaseAuth
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * 音乐全屏播放状态（模块级，Screens.kt 共享）：
 *  · true 时 Dock 真隐藏、系统返回键先退全屏（不直接退音乐 tab / App）；
 *  · 由 MusicHome 在进出全屏时同步，组件销毁兜底复位。
 */
object MusicPlayerFull {
    var active by mutableStateOf(false)
}

/**
 * 音乐专区（对齐 iOS `MusicView.swift` / `MusicPlayerView.swift`）：
 * 标题栏 + 顶部迷你播放横条 + 推荐/搜索/我的 + 全屏播放页（滚动歌词 / 封面 / 队列 / 分享页）。
 */
@Composable
fun MusicHome(onBack: () -> Unit, asTab: Boolean = false) {
    val ink = MaterialTheme.colorScheme.onSurface
    val bg = MaterialTheme.colorScheme.background
    val accent = V2.accent
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    // 播放器与播放状态是进程级单例：离开音乐 tab / 切到其它 App 时音乐不停，悬浮窗与通知是真播控
    val player = MusicEngine.player

    var tab by remember { mutableIntStateOf(0) }
    var kw by remember { mutableStateOf("") }
    var hot by remember { mutableStateOf<List<Api.Track>?>(null) }
    var search by remember { mutableStateOf<List<Api.Track>?>(null) }
    var recent by remember { mutableStateOf<List<Api.Track>?>(null) }
    var pls by remember { mutableStateOf<List<JSONObject>?>(null) }
    var mineSongs by remember { mutableStateOf<List<Api.Track>?>(null) }
    var mineTitle by remember { mutableStateOf("") }
    var current by remember { mutableStateOf(MusicEngine.track) }
    var playing by remember { mutableStateOf(MusicEngine.playing) }
    var posMs by remember { mutableStateOf(MusicEngine.posMs) }
    var lines by remember { mutableStateOf(MusicEngine.lines) }
    var lineIdx by remember { mutableStateOf(MusicEngine.lineIdx) }
    var full by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf("") }
    var showLogin by remember { mutableStateOf(false) }
    var avatar by remember { mutableStateOf("") }
    var showProfile by remember { mutableStateOf(false) }
    var recPls by remember { mutableStateOf<List<JSONObject>?>(null) }
    var newSongs by remember { mutableStateOf<List<Api.Track>?>(null) }
    var queue by remember { mutableStateOf(MusicEngine.queue) }
    var queueIdx by remember { mutableStateOf(MusicEngine.queueIdx) }
    var drag by remember { mutableStateOf<Float?>(null) }
    var liked by remember { mutableStateOf(false) }
    var showLyrics by remember { mutableStateOf(true) }
    var showQueue by remember { mutableStateOf(false) }
    var showSource by remember { mutableStateOf(false) }
    var showShare by remember { mutableStateOf(false) }
    // 音源配置版本号：切换后音乐页立刻重绘（当前曲库仅网易云已接入）
    MusicSourcePrefs.version
    val musicSource = MusicSourcePrefs.current

    fun openFull() {
        full = true
        MusicPlayerFull.active = true
    }

    fun closeFull() {
        full = false
        MusicPlayerFull.active = false
        showLyrics = true
        showQueue = false
        showShare = false
    }

    /** 播放状态同步到进程级 MusicEngine + 音乐悬浮窗 + 普通通知（不用通话专属的 LiveUpdate 胶囊）。 */
    fun syncOverlay() {
        MusicEngine.track = current
        MusicEngine.playing = playing
        MusicEngine.lines = lines
        MusicEngine.lineIdx = lineIdx
        MusicEngine.posMs = posMs
        MusicEngine.queue = queue
        MusicEngine.queueIdx = queueIdx
        MusicEngine.syncOverlay(ctx)
    }

    fun parseSongs(obj: JSONObject?): List<Api.Track> {
        val arr = obj?.optJSONArray("tracks")
            ?: obj?.optJSONObject("result")?.optJSONArray("tracks")
            ?: obj?.optJSONArray("songs")
            ?: obj?.optJSONObject("result")?.optJSONArray("songs")
            ?: return emptyList()
        val out = ArrayList<Api.Track>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val id = o.optString("id")
            val name = o.optString("name")
            if (name.isBlank()) continue
            val artist = (o.optJSONArray("artists")?.optJSONObject(0)
                ?: o.optJSONArray("ar")?.optJSONObject(0))?.optString("name") ?: ""
            val album = o.optJSONObject("album") ?: o.optJSONObject("al")
            val cover = (album?.optString("picUrl") ?: "").let {
                if (it.startsWith("http://")) "https://" + it.removePrefix("http://") else it
            }
            out.add(Api.Track(id, name, artist, album?.optString("name") ?: "", cover,
                o.optInt("duration", o.optInt("dt"))))
        }
        return out
    }

    fun loadHot() {
        if (hot == null) scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { parseSongs(Api.musicHotList()) }.getOrNull()
            }
            hot = r ?: emptyList()
        }
        if (recPls == null) scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.neteaseRecommendPlaylists(ctx) }.getOrNull()
            }
            recPls = r ?: emptyList()
        }
        if (newSongs == null) scope.launch {
            val r = withContext(Dispatchers.IO) {
                runCatching { Api.neteaseNewSongs(ctx) }.getOrNull()
            }
            newSongs = r ?: emptyList()
        }
    }

    fun loadMine() {
        if (!NeteaseAuth.loggedIn(ctx) || recent != null) return
        scope.launch {
            val (r, p) = withContext(Dispatchers.IO) {
                runCatching { Api.neteaseRecent(ctx) }.getOrDefault(emptyList()) to
                    runCatching { Api.neteasePlaylists(ctx) }.getOrDefault(emptyList())
            }
            recent = r
            pls = p
            val av = withContext(Dispatchers.IO) { runCatching { NeteaseAuth.fetchAvatar(ctx) }.getOrDefault("") }
            if (av.isNotEmpty()) avatar = av
        }
    }

    fun doSearch() {
        val k = kw.trim()
        if (k.isEmpty()) { note = "输入歌名或歌手"; return }
        busy = true; note = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) { runCatching { Api.searchMusic(k) }.getOrNull() }
            busy = false
            if (r == null) { note = "搜索失败，检查一下网络"; return@launch }
            search = r
            if (r.isEmpty()) note = "没搜到"
        }
    }

    fun play(t: Api.Track, list: List<Api.Track>? = null) {
        if (list != null) {
            queue = list
            queueIdx = list.indexOfFirst { it.id == t.id }
        }
        if (current?.id == t.id) {
            runCatching {
                if (player.isPlaying) {
                    player.pause(); playing = false
                    MediaContext.update("listen", t.name, "已暂停（已播至 ${fmtTime(posMs)}）\n" + buildDetail(t, lines, lineIdx, posMs))
                } else {
                    player.start(); playing = true
                    MediaContext.update("listen", t.name, buildDetail(t, lines, lineIdx, posMs))
                    openFull()
                }
                syncOverlay()
            }
            return
        }
        busy = true; note = ""
        scope.launch {
            val url = withContext(Dispatchers.IO) { runCatching { Api.musicUrl(t.id) }.getOrNull() }
            if (url.isNullOrEmpty()) { note = "拿不到播放地址（可能没版权或要会员）"; busy = false; return@launch }
            val (lrc, _) = withContext(Dispatchers.IO) { runCatching { Api.musicLyric(t.id) }.getOrDefault("" to "") }
            lines = parseLrc(lrc)
            lineIdx = 0
            posMs = 0
            runCatching {
                player.reset(); player.setDataSource(url)
                player.setOnPreparedListener {
                    it.start(); playing = true; current = t; liked = false
                    MediaContext.update("listen", t.name, buildDetail(t, lines, 0, 0))
                    syncOverlay()
                    // 点歌播放 → 直接全屏且 Dock 消失（对齐 iOS 整页播放页）
                    openFull()
                }
                player.setOnCompletionListener { playing = false; syncOverlay() }
                player.setOnErrorListener { _, _, _ -> note = "播放出错"; playing = false; true }
                player.prepareAsync()
            }.onFailure { note = "播放器打不开：" + (it.message ?: "") }
            busy = false
        }
    }

    fun next(step: Int) {
        if (queue.isEmpty()) return
        val i = (queueIdx + step + queue.size) % queue.size
        play(queue[i], queue)
    }

    LaunchedEffect(tab) {
        if (tab == 0) loadHot()
        if (tab == 2) loadMine()
    }

    DisposableEffect(Unit) {
        // 音乐页在场时，悬浮窗按钮操作完顺带刷新 Compose UI 状态；离场后恢复常驻播控
        MusicTransport.toggle = {
            MusicEngine.toggle(ctx) {
                playing = MusicEngine.playing
                posMs = runCatching { player.currentPosition }.getOrDefault(0)
            }
        }
        onDispose {
            MusicTransport.toggle = { MusicEngine.toggle(ctx) }
            MusicPlayerFull.active = false
            // 播放器是进程级单例：不 stop / 不 release，切 tab 或退后台音乐仍继续
            syncOverlay()
        }
    }

    LaunchedEffect(current?.id, playing) {
        syncOverlay()
        while (true) {
            val c = current
            if (c == null) break
            if (playing) {
                val pos = runCatching { player.currentPosition }.getOrDefault(0)
                posMs = pos
                val idx = lines.indexOfLast { it.first <= pos }.coerceAtLeast(0)
                if (idx != lineIdx) {
                    lineIdx = idx
                    MediaContext.update("listen", c.name, buildDetail(c, lines, idx, pos))
                    syncOverlay()
                }
            }
            kotlinx.coroutines.delay(500)
        }
    }

    if (showProfile) {
        androidx.activity.compose.BackHandler { showProfile = false }
        Column(
            Modifier.fillMaxSize().background(bg).statusBarsPadding().navigationBarsPadding().padding(horizontal = 22.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Row(Modifier.fillMaxWidth().padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.clip(CircleShape).tapable { showProfile = false }.padding(8.dp)) {
                    Text("‹", fontSize = 26.sp, color = ink)
                }
                Text("个人资料", fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = ink)
            }
            Spacer(Modifier.height(24.dp))
            if (avatar.isNotBlank()) BigImage(coverOf(avatar, 300), "头像", Modifier.size(110.dp).clip(CircleShape))
            else Box(Modifier.size(110.dp).clip(CircleShape).background(accent.copy(alpha = 0.15f)), contentAlignment = Alignment.Center) {
                Text(NeteaseAuth.nickName(ctx).take(1).ifEmpty { "?" }, fontSize = 40.sp, color = accent, fontWeight = FontWeight.SemiBold)
            }
            Spacer(Modifier.height(14.dp))
            Text(NeteaseAuth.nickName(ctx).ifEmpty { "网易云用户" }, fontSize = 19.sp, fontWeight = FontWeight.SemiBold, color = ink)
            Spacer(Modifier.height(4.dp))
            Text("网易云 UID：${NeteaseAuth.uid(ctx).ifEmpty { "—" }}", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
            Spacer(Modifier.height(24.dp))
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(ink.copy(alpha = 0.04f))) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text("歌单", fontSize = 14.sp, color = ink)
                    Text("${pls?.size ?: 0} 个", fontSize = 14.sp, color = ink.copy(alpha = 0.5f))
                }
                Box(Modifier.fillMaxWidth().height(0.7.dp).background(ink.copy(alpha = 0.08f)))
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text("最近播放", fontSize = 14.sp, color = ink)
                    Text("${recent?.size ?: 0} 首", fontSize = 14.sp, color = ink.copy(alpha = 0.5f))
                }
            }
            Spacer(Modifier.height(24.dp))
            Box(Modifier.clip(RoundedCornerShape(50)).background(accent.copy(alpha = 0.1f)).tapable { showProfile = false; showLogin = true }
                .padding(horizontal = 18.dp, vertical = 10.dp)) {
                Text("切换 / 重新登录网易云", fontSize = 13.sp, color = accent)
            }
        }
        return
    }

    if (showLogin) {
        NeteaseLoginDialog(onClose = { showLogin = false; recent = null; pls = null },
            onDone = { showLogin = false; recent = null; pls = null })
        return
    }

    if (showSource) {
        MusicSourceSheet(
            onClose = { showSource = false },
            onChanged = { s ->
                // 切音源即清空上一家的列表与队列，避免把旧曲库挂在新音源名下
                hot = null; recPls = null; newSongs = null; search = null
                queue = emptyList(); queueIdx = -1
                note = if (s.ready) tr("已切换到%s", s.title)
                       else tr("已选「%s」，曲库接入中，当前仍显示网易云内容", s.title)
            }
        )
    }

    if (full) {
        val c = current
        if (c == null) {
            closeFull()
        } else {
            var coverBmp by remember(c.id) { mutableStateOf<androidx.compose.ui.graphics.ImageBitmap?>(null) }
            LaunchedEffect(c.cover) {
                if (c.cover.isNotBlank()) {
                    val b = withContext(Dispatchers.IO) { runCatching { Api.fetchImage(coverOf(c.cover, 600)) }.getOrNull() }
                    if (b != null) coverBmp = b.asImageBitmap()
                }
            }
            // 返回键逐层退：分享页 → 队列 → 全屏播放页 → 音乐主页
            androidx.activity.compose.BackHandler(enabled = showShare) { showShare = false }
            androidx.activity.compose.BackHandler(enabled = !showShare && showQueue) { showQueue = false }
            androidx.activity.compose.BackHandler(enabled = !showShare && !showQueue) { closeFull() }

            if (showShare) {
                MusicShareSheet(
                    songName = c.name,
                    artist = c.artist.ifBlank { c.album },
                    coverUrl = c.cover,
                    coverBitmap = coverBmp,
                    sourceTitle = musicSource.title,
                    onClose = { showShare = false }
                )
            }
            val dur = c.durationMs.coerceAtLeast(1)
            AppleMusicPlayerScreen(
                title = c.name,
                artist = c.artist.ifBlank { c.album },
                cover = coverBmp,
                reproduciendo = playing,
                posicion = posMs / 1000f,
                duracion = dur / 1000f,
                onPlayPause = { play(c, queue) },
                onPosicionCambia = { sec ->
                    runCatching { player.seekTo((sec * 1000).toInt()); posMs = (sec * 1000).toInt() }
                },
                onAnterior = { next(-1) },
                onSiguiente = { next(1) },
                onLetra = { showLyrics = !showLyrics; showQueue = false },
                onCola = { showQueue = !showQueue },
                onShare = { showShare = true; showQueue = false },
                onClose = { closeFull() },
                subtitle = listOf(c.album, musicSource.title).filter { it.isNotBlank() }.joinToString(" · "),
                showLyrics = showLyrics,
                showQueue = showQueue,
                lyrics = lines,
                lineIdx = lineIdx,
                onSeekMs = { ms ->
                    runCatching { player.seekTo(ms); posMs = ms }
                },
                queueContent = {
                    Column(Modifier.fillMaxWidth()) {
                        Row(
                            Modifier.fillMaxWidth().padding(bottom = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                tr("播放队列") + "（${queue.size}）",
                                fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = Color.White
                            )
                            Spacer(Modifier.weight(1f))
                            Text(
                                tr("完成"), fontSize = 13.sp, color = Color.White.copy(alpha = 0.7f),
                                modifier = Modifier.tapable { showQueue = false }.padding(4.dp)
                            )
                        }
                        Column(Modifier.fillMaxWidth().heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                            if (queue.isEmpty()) {
                                Text(
                                    tr("队列是空的，先挑一首歌"),
                                    fontSize = 12.5.sp, color = Color.White.copy(alpha = 0.55f),
                                    modifier = Modifier.padding(vertical = 16.dp)
                                )
                            } else queue.forEachIndexed { i, t ->
                                val on = i == queueIdx
                                Row(
                                    Modifier.fillMaxWidth().tapable { play(t, queue); showQueue = false }
                                        .padding(vertical = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Text(
                                        (i + 1).toString(), fontSize = 12.sp,
                                        color = if (on) Color.White else Color.White.copy(alpha = 0.45f),
                                        modifier = Modifier.width(26.dp)
                                    )
                                    Column(Modifier.weight(1f)) {
                                        Text(
                                            t.name, fontSize = 14.sp,
                                            color = if (on) Color.White else Color.White.copy(alpha = 0.8f),
                                            maxLines = 1, overflow = TextOverflow.Ellipsis
                                        )
                                        Text(
                                            t.artist, fontSize = 11.sp,
                                            color = Color.White.copy(alpha = 0.5f),
                                            maxLines = 1, overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            )
        }
        return
    }

    // ---------- 主页面（2026-12-27：精简玻璃，改苹果风白卡 + 发丝线）----------
    Box(Modifier.fillMaxSize().background(bg)) {
        Column(
            Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()
        ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            // 2026-12-27 方案 A：音乐升为一级 tab 时不出返回键（对齐忆伴壳 page_music）
            if (!asTab) {
                Box(Modifier.clip(CircleShape).tapable { onBack() }.padding(8.dp)) {
                    Text("‹", fontSize = 26.sp, color = ink)
                }
            }
            Text(tr("音乐"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = ink)
            Spacer(Modifier.weight(1f))
            // 音源配置 / 切换入口（对齐 iOS 顶栏切换音源按钮）
            Row(
                Modifier.clip(squircle(16.dp))
                    .background(V2.cardLight)
                    .border(0.8.dp, V2.cardStroke, squircle(16.dp))
                    .tapable { showSource = true }
                    .padding(horizontal = 9.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(Modifier.size(7.dp).clip(CircleShape)
                    .background(Color(musicSource.colorHex)))
                Spacer(Modifier.width(5.dp))
                Text(musicSource.title, fontSize = 11.5.sp, color = ink,
                    fontWeight = FontWeight.Medium)
                Spacer(Modifier.width(2.dp))
                Text("⌄", fontSize = 11.sp, color = ink.copy(alpha = 0.45f))
            }
            Spacer(Modifier.width(6.dp))
            if (NeteaseAuth.loggedIn(ctx)) {
                Text(NeteaseAuth.nickName(ctx).ifEmpty { "已登录" }, fontSize = 11.5.sp, color = accent,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.clip(squircle(16.dp)).background(accent.copy(alpha = 0.1f))
                        .tapable { tab = 2 }.padding(horizontal = 10.dp, vertical = 5.dp))
            } else {
                Text("登录", fontSize = 11.5.sp, color = accent,
                    modifier = Modifier.clip(squircle(16.dp)).background(accent.copy(alpha = 0.1f))
                        .tapable { showLogin = true }.padding(horizontal = 10.dp, vertical = 5.dp))
            }
        }
        // 诚实状态：选了尚未接入的音源，如实说明曲库仍来自网易云，不把歌伪装成别家
        if (!musicSource.ready) {
            Text(
                tr("已选「%s」，安卓端曲库接入中，当前仍显示网易云内容", musicSource.title),
                fontSize = 11.sp, color = V2.textSecondary,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)
            )
        }

        // ── 顶部横条（对齐 iOS MusicView / MusicSheets 的 miniBar）：
        // 有播放歌曲时显示迷你播控（封面 + 歌名/歌手 + 播放/暂停 + 底部细进度），点整条进全屏；
        // 没有歌曲时显示可点的搜索横条，不放多余假按钮。
        val topTrack = current
        if (topTrack != null) {
            val frac = (posMs.toFloat() / topTrack.durationMs.coerceAtLeast(1).toFloat()).coerceIn(0f, 1f)
            Column(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp)
                    .motionAppear(
                        fromBlur = 0.dp, fromScale = 1f,
                        fromOffsetYDp = -10f, durationMillis = 300
                    )
                    .clip(squircle(16.dp))
                    .background(V2.cardLight)
                    .border(1.dp, V2.cardStroke, squircle(16.dp))
                    .tapable { openFull() }
            ) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (topTrack.cover.isNotBlank()) {
                        BigImage(
                            coverOf(topTrack.cover, 120), topTrack.name,
                            Modifier.size(40.dp).clip(squircle(10.dp))
                        )
                    } else {
                        Box(
                            Modifier.size(40.dp).clip(squircle(10.dp))
                                .background(accent.copy(alpha = 0.12f)),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                topTrack.name.take(1), fontSize = 14.sp,
                                color = accent, fontWeight = FontWeight.SemiBold
                            )
                        }
                    }
                    Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            topTrack.name, fontSize = 13.5.sp, color = ink,
                            maxLines = 1, overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            topTrack.artist.ifBlank { topTrack.album },
                            fontSize = 11.sp, color = ink.copy(alpha = 0.5f),
                            maxLines = 1, overflow = TextOverflow.Ellipsis
                        )
                    }
                    Box(
                        Modifier.size(34.dp).clip(CircleShape)
                            .background(accent.copy(alpha = 0.10f))
                            .tapable { play(topTrack, queue) },
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            if (playing) "❚❚" else "▶",
                            fontSize = 12.sp, color = accent
                        )
                    }
                }
                Box(Modifier.fillMaxWidth().height(2.dp).background(ink.copy(alpha = 0.06f))) {
                    Box(
                        Modifier.fillMaxWidth(frac).fillMaxHeight()
                            .background(accent)
                    )
                }
            }
        } else {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)
                    .clip(squircle(14.dp))
                    .background(V2.cardLight)
                    .border(1.dp, V2.cardStroke, squircle(14.dp))
                    .tapable { tab = 1 }
                    .padding(horizontal = 14.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    painter = painterResource(R.drawable.ic_search),
                    contentDescription = null,
                    tint = V2.textSecondary, modifier = Modifier.size(17.dp)
                )
                Spacer(Modifier.width(9.dp))
                Text(
                    tr("搜歌名 / 歌手 / 专辑"),
                    fontSize = 13.sp, color = ink.copy(alpha = 0.42f)
                )
            }
        }

        // 分段 tab（玻璃胶囊 + 滑动指示器，跟 Dock 一样滑过去）
        BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            val itemW = maxWidth / 3
            val off by animateDpAsState(targetValue = itemW * tab, label = "tabOff")
            Box(
                Modifier.fillMaxWidth().height(42.dp)
                    .clip(squircle(14.dp))
                    .background(V2.cardLight)
                    .border(1.dp, V2.cardStroke, squircle(14.dp))
            ) {
                Box(
                    Modifier.offset(x = off).width(itemW).fillMaxHeight().padding(3.dp)
                        .clip(RoundedCornerShape(50))
                        .background(Color.White.copy(alpha = 0.92f))
                )
                Row(Modifier.fillMaxWidth().fillMaxHeight()) {
                    listOf("推荐", "搜索", "我的").forEachIndexed { i, label ->
                        val on = tab == i
                        Box(
                            Modifier.weight(1f).fillMaxHeight().tapable { tab = i },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(label, fontSize = 13.sp, color = if (on) ink else ink.copy(alpha = 0.5f),
                                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal)
                        }
                    }
                }
            }
        }

        // 内容
        AnimatedContent(
            targetState = tab,
            transitionSpec = { (fadeIn(tween(180)) togetherWith fadeOut(tween(120))) },
            modifier = Modifier.weight(1f),
            label = "tab"
        ) { t ->
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
                Spacer(Modifier.height(10.dp))
                when (t) {
                    0 -> {
                        // 推荐歌单（横向卡片）
                        val rp = recPls
                        if (rp != null && rp.isNotEmpty()) {
                            Text("推荐歌单", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = ink)
                            Spacer(Modifier.height(8.dp))
                            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                rp.forEach { o ->
                                    val pid = o.optString("id"); val pname = o.optString("name")
                                    val cover = o.optString("picUrl").ifEmpty { o.optString("coverImgUrl") }
                                    Column(Modifier.width(108.dp).tapable {
                                        scope.launch {
                                            mineTitle = pname
                                            mineSongs = withContext(Dispatchers.IO) { runCatching { Api.neteasePlaylistTracks(ctx, pid) }.getOrDefault(emptyList()) }
                                            tab = 2
                                        }
                                    }) {
                                        if (cover.isNotBlank()) BigImage(coverOf(cover, 220), pname, Modifier.size(108.dp).clip(RoundedCornerShape(14.dp)))
                                        else Box(Modifier.size(108.dp).clip(RoundedCornerShape(14.dp)).background(accent.copy(alpha = 0.1f)))
                                        Spacer(Modifier.height(4.dp))
                                        Text(pname, fontSize = 11.5.sp, color = ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                    }
                                }
                            }
                            Spacer(Modifier.height(14.dp))
                        }
                        // 新歌
                        val ns = newSongs
                        if (ns != null && ns.isNotEmpty()) {
                            Text("推荐新歌", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = ink)
                            Spacer(Modifier.height(4.dp))
                            ns.forEachIndexed { i, t2 -> TrackRow(i + 1, t2, current, accent, ink) { play(t2, ns) } }
                            Spacer(Modifier.height(12.dp))
                        }
                        Text("热歌榜", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = ink)
                        Spacer(Modifier.height(4.dp))
                        val ls = hot
                        if (ls == null) Text("加载中…", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                        else if (ls.isEmpty()) Text("没拿到榜单（可能网络问题）", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                        else ls.forEachIndexed { i, t2 ->
                            TrackRow(i + 1, t2, current, accent, ink) { play(t2, ls) }
                        }
                    }
                    1 -> {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.weight(1f).clip(squircle(14.dp))
                                .background(V2.cardLight)
                                .border(1.dp, V2.cardStroke, squircle(14.dp))
                                .padding(horizontal = 14.dp, vertical = 11.dp)) {
                                if (kw.isEmpty()) Text("搜歌名 / 歌手", fontSize = 13.5.sp, color = ink.copy(alpha = 0.35f))
                                BasicTextField(kw, { kw = it }, textStyle = TextStyle(fontSize = 13.5.sp, color = ink), singleLine = true, modifier = Modifier.fillMaxWidth())
                            }
                            Spacer(Modifier.width(8.dp))
                            Box(Modifier.clip(RoundedCornerShape(50)).background(accent).tapable { doSearch() }.padding(horizontal = 16.dp, vertical = 11.dp)) {
                                Text(if (busy) "搜索中…" else "搜索", fontSize = 13.sp, color = Color.White, fontWeight = FontWeight.SemiBold)
                            }
                        }
                        if (note.isNotBlank()) { Spacer(Modifier.height(8.dp)); Text(note, fontSize = 12.5.sp, color = accent) }
                        Spacer(Modifier.height(10.dp))
                        val ls = search
                        if (ls == null) Text("搜一首歌开始", fontSize = 12.5.sp, color = ink.copy(alpha = 0.45f))
                        else ls.forEachIndexed { i, t2 -> TrackRow(i + 1, t2, current, accent, ink) { play(t2, ls) } }
                    }
                    else -> {
                        if (NeteaseAuth.loggedIn(ctx)) {
                            Row(Modifier.fillMaxWidth().tapable { showProfile = true }, verticalAlignment = Alignment.CenterVertically) {
                                if (avatar.isNotBlank()) BigImage(coverOf(avatar, 120), "头像", Modifier.size(46.dp).clip(CircleShape))
                                else Box(Modifier.size(46.dp).clip(CircleShape).background(accent.copy(alpha = 0.15f)), contentAlignment = Alignment.Center) {
                                    Text(NeteaseAuth.nickName(ctx).take(1).ifEmpty { "?" }, fontSize = 18.sp, color = accent, fontWeight = FontWeight.SemiBold)
                                }
                                Spacer(Modifier.width(12.dp))
                                Column(Modifier.weight(1f)) {
                                    Text(NeteaseAuth.nickName(ctx).ifEmpty { "网易云用户" }, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = ink)
                                    Text("网易云 UID：${NeteaseAuth.uid(ctx).ifEmpty { "—" }}", fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f))
                                }
                                Box(Modifier.clip(RoundedCornerShape(50)).background(accent.copy(alpha = 0.08f)).tapable {
                                    NeteaseAuth.logout(ctx); recent = null; pls = null; mineSongs = null; tab = 0
                                }.padding(horizontal = 12.dp, vertical = 7.dp)) {
                                    Text("退出登录", fontSize = 12.sp, color = accent)
                                }
                            }
                            Spacer(Modifier.height(16.dp))
                            Text("我的歌单", fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold, color = ink)
                            Spacer(Modifier.height(6.dp))
                            val pl = pls
                            if (pl == null) Text("加载中…", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                            else pl.forEach { o ->
                                val pid = o.optString("id"); val pname = o.optString("name")
                                val cnt = o.optInt("trackCount"); val cover = o.optString("coverImgUrl")
                                Row(Modifier.fillMaxWidth().tapable {
                                    scope.launch {
                                        mineTitle = pname
                                        mineSongs = withContext(Dispatchers.IO) { runCatching { Api.neteasePlaylistTracks(ctx, pid) }.getOrDefault(emptyList()) }
                                    }
                                }.padding(vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
                                    if (cover.isNotBlank()) BigImage(coverOf(cover, 100), pname, Modifier.size(44.dp).clip(RoundedCornerShape(12.dp)))
                                    else Box(Modifier.size(44.dp).clip(RoundedCornerShape(12.dp)).background(accent.copy(alpha = 0.1f)))
                                    Spacer(Modifier.width(10.dp))
                                    Column(Modifier.weight(1f)) {
                                        Text(pname, fontSize = 13.5.sp, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        Text("$cnt 首", fontSize = 11.sp, color = ink.copy(alpha = 0.5f))
                                    }
                                }
                            }
                            val ms = mineSongs
                            if (ms != null) {
                                Spacer(Modifier.height(14.dp))
                                Text(mineTitle.ifEmpty { "歌单" }, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold, color = ink)
                                Spacer(Modifier.height(6.dp))
                                if (ms.isEmpty()) Text("这个歌单还没歌", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                                else ms.forEachIndexed { i, t2 -> TrackRow(i + 1, t2, current, accent, ink) { play(t2, ms) } }
                            }
                            Spacer(Modifier.height(16.dp))
                            Text("最近播放", fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold, color = ink)
                            Spacer(Modifier.height(6.dp))
                            val rc = recent
                            if (rc == null) Text("加载中…", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                            else if (rc.isEmpty()) Text("还没有播放记录", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                            else rc.forEachIndexed { i, t2 -> TrackRow(i + 1, t2, current, accent, ink) { play(t2, rc) } }
                        } else {
                            Text("还没登录网易云", fontSize = 14.sp, color = ink)
                            Spacer(Modifier.height(6.dp))
                            Text("登录后可看「我的歌单」、最近播放", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                            Spacer(Modifier.height(14.dp))
                            Box(Modifier.clip(RoundedCornerShape(50)).background(accent).tapable { showLogin = true }.padding(horizontal = 18.dp, vertical = 11.dp)) {
                                Text("去登录网易云", fontSize = 13.5.sp, color = Color.White, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                }
                if (note.isNotBlank() && t != 1) {
                    Spacer(Modifier.height(8.dp)); Text(note, fontSize = 12.5.sp, color = accent)
                }
                Spacer(Modifier.height(20.dp))
            }
        }
        }
    }
}

@Composable
private fun TrackRow(no: Int, t: Api.Track, current: Api.Track?, accent: Color, ink: Color, onClick: () -> Unit) {
    val isCur = current?.id == t.id
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }.padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(no.toString(), fontSize = 12.sp, color = if (isCur) accent else ink.copy(alpha = 0.35f),
            modifier = Modifier.width(22.dp), textAlign = TextAlign.Center)
        if (t.cover.isNotBlank()) BigImage(coverOf(t.cover, 80), t.name, Modifier.size(42.dp).clip(RoundedCornerShape(10.dp)))
        else Box(Modifier.size(42.dp).clip(RoundedCornerShape(10.dp)).background(accent.copy(alpha = 0.1f)), contentAlignment = Alignment.Center) {
            Text(t.name.take(1), fontSize = 14.sp, color = accent, fontWeight = FontWeight.SemiBold)
        }
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(t.name, fontSize = 14.sp, color = if (isCur) accent else ink,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
                fontWeight = if (isCur) FontWeight.SemiBold else FontWeight.Normal)
            Text(t.artist.ifBlank { t.album }, fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f),
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

fun coverOf(url: String, size: Int): String {
    if (url.isBlank() || !url.startsWith("http")) return url
    val https = if (url.startsWith("http://")) "https://" + url.removePrefix("http://") else url
    val sep = if (https.contains("?")) "&" else "?"
    return https + sep + "param=${size}y${size}"
}

private fun parseLrc(lrc: String): List<Pair<Int, String>> {
    val out = ArrayList<Pair<Int, String>>()
    val re = Regex("\\[(\\d{1,2}):(\\d{2})(?:[.:](\\d{1,3}))?\\](.*)")
    for (raw in lrc.split('\n')) {
        val m = re.find(raw.trim()) ?: continue
        val mm = m.groupValues[1].toIntOrNull() ?: continue
        val ss = m.groupValues[2].toIntOrNull() ?: continue
        val t = m.groupValues[4].trim()
        if (t.isNotEmpty()) out.add((mm * 60 + ss) * 1000 to t)
    }
    out.sortBy { it.first }
    return out
}

private fun fmtTime(ms: Int): String =
    String.format("%02d:%02d", ms / 60000, (ms / 1000) % 60)

/**
 * 一起听 / 聊天共享的当前播放摘要（2026-12-27 精简）。
 * 旧版把整首带时间戳歌词（最多 4000 字）塞进 `MediaContext`，既拖慢逐句刷新，
 * 又让聊天侧拿到一大坨噪声。现在只给「歌名 - 歌手 · 进度 + 当前一句」。
 */
private fun buildDetail(t: Api.Track, lines: List<Pair<Int, String>>, idx: Int, posMs: Int): String {
    val base = "${t.name} - ${t.artist}（${fmtTime(posMs)} / ${fmtTime(t.durationMs)}）"
    if (lines.isEmpty()) return base
    val i = idx.coerceIn(0, lines.size - 1)
    val line = lines[i].second
    return if (line.isBlank()) base else "$base · 歌词：${line.take(80)}"
}
