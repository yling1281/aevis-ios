package com.aevis.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Slider
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.ui.draw.rotate
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.LiveUpdate
import com.aevis.android.core.MediaContext
import com.aevis.android.core.NeteaseAuth
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** 音乐专区（2026-12-26 重做）：推荐 / 搜索 / 我的 + 迷你播放条 + 全屏歌词页。 */
@Composable
fun MusicHome(onBack: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    var tab by remember { mutableStateOf(0) }            // 0 推荐 1 搜索 2 我的
    var kw by remember { mutableStateOf("") }
    var hot by remember { mutableStateOf<List<Api.Track>?>(null) }
    var search by remember { mutableStateOf<List<Api.Track>?>(null) }
    var current by remember { mutableStateOf<Api.Track?>(null) }
    var playing by remember { mutableStateOf(false) }
    var lyric by remember { mutableStateOf("") }
    var lines by remember { mutableStateOf<List<Pair<Int, String>>>(emptyList()) }
    var lineIdx by remember { mutableStateOf(0) }
    var posMs by remember { mutableStateOf(0) }
    var full by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf("") }
    var showLogin by remember { mutableStateOf(false) }
    var recent by remember { mutableStateOf<List<Api.Track>?>(null) }
    var pls by remember { mutableStateOf<List<JSONObject>?>(null) }
    var mineSongs by remember { mutableStateOf<List<Api.Track>?>(null) }
    var mineTitle by remember { mutableStateOf("") }
    var queue by remember { mutableStateOf<List<Api.Track>>(emptyList()) }
    var queueIdx by remember { mutableStateOf(-1) }
    var drag by remember { mutableStateOf<Float?>(null) }
    val scope = rememberCoroutineScope()
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val player = remember { android.media.MediaPlayer() }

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
            val album = (o.optJSONObject("album") ?: o.optJSONObject("al"))
            val cover = (album?.optString("picUrl") ?: "").let { if (it.startsWith("http://")) "https://" + it.removePrefix("http://") else it }
            out.add(Api.Track(id, name, artist, album?.optString("name") ?: "", cover, o.optInt("duration", o.optInt("dt"))))
        }
        return out
    }

    fun loadHot() {
        if (hot != null) return
        scope.launch {
            val r = withContext(Dispatchers.IO) { runCatching { parseSongs(Api.musicHotList()) }.getOrNull() }
            hot = r ?: emptyList()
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
                }
            }
            return
        }
        busy = true; note = ""
        scope.launch {
            val url = withContext(Dispatchers.IO) { runCatching { Api.musicUrl(t.id) }.getOrNull() }
            if (url.isNullOrEmpty()) { note = "拿不到播放地址（可能没版权或要会员）"; busy = false; return@launch }
            val (lrc, _) = withContext(Dispatchers.IO) { runCatching { Api.musicLyric(t.id) }.getOrDefault("" to "") }
            lyric = lrc
            lines = parseLrc(lrc)
            lineIdx = 0
            posMs = 0
            runCatching {
                player.reset(); player.setDataSource(url)
                player.setOnPreparedListener {
                    it.start(); playing = true; current = t
                    MediaContext.update("listen", t.name, buildDetail(t, lines, 0, 0))
                    runCatching { LiveUpdate.start(ctx, "正在播放", t.name, -1, android.R.drawable.ic_media_play) }
                }
                player.setOnCompletionListener { playing = false; LiveUpdate.stop(ctx) }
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
        if (tab == 2 && NeteaseAuth.loggedIn(ctx) && recent == null) {
            val (r, p) = withContext(Dispatchers.IO) {
                runCatching { Api.neteaseRecent(ctx) }.getOrDefault(emptyList()) to
                    runCatching { Api.neteasePlaylists(ctx) }.getOrDefault(emptyList())
            }
            recent = r
            pls = p
        }
    }
    DisposableEffect(Unit) {
        onDispose {
            runCatching { if (player.isPlaying) player.stop() }
            runCatching { player.release() }
            MediaContext.clear()
            LiveUpdate.stop(ctx)
        }
    }

    LaunchedEffect(current?.id, playing) {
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
                }
            }
            kotlinx.coroutines.delay(500)
        }
    }

    if (showLogin) {
        NeteaseLoginDialog(onClose = { showLogin = false }, onDone = { showLogin = false })
        return
    }

    if (full) {
        val c = current
        if (c == null) full = false else {
            androidx.activity.compose.BackHandler { full = false }
            Column(
                Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)
                    .statusBarsPadding().navigationBarsPadding().padding(horizontal = 24.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.clip(CircleShape).tapable { full = false }.padding(8.dp)) {
                        Text("‹", fontSize = 26.sp, color = ink)
                    }
                    Text("正在播放", fontSize = 14.sp, color = ink.copy(alpha = 0.6f))
                }
                Spacer(Modifier.height(6.dp))
                val spin = rememberInfiniteTransition(label = "spin").animateFloat(
                    initialValue = 0f, targetValue = 360f, label = "spin",
                    animationSpec = infiniteRepeatable(tween(18000, easing = LinearEasing), RepeatMode.Restart)
                )
                val coverMod = Modifier.size(210.dp).clip(CircleShape).rotate(if (playing) spin.value else 0f)
                if (c.cover.isNotBlank()) {
                    BigImage(coverOf(c.cover, 400), c.name, coverMod)
                } else {
                    Box(Modifier.size(210.dp).clip(CircleShape).background(V2.accent.copy(alpha = 0.1f)))
                }
                Spacer(Modifier.height(12.dp))
                Text(c.name, fontSize = 19.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Spacer(Modifier.height(2.dp))
                Text(c.artist, fontSize = 12.5.sp, color = ink.copy(alpha = 0.55f))
                // 进度条 + 时间
                val dur = c.durationMs.coerceAtLeast(1)
                val frac = drag ?: (posMs.toFloat() / dur).coerceIn(0f, 1f)
                Slider(
                    value = frac,
                    onValueChange = { drag = it },
                    onValueChangeFinished = {
                        drag?.let { f -> runCatching { player.seekTo((f * dur).toInt()); posMs = (f * dur).toInt() } }
                        drag = null
                    },
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp)
                )
                Row(Modifier.fillMaxWidth().padding(horizontal = 6.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(fmtTime((frac * dur).toInt()), fontSize = 11.sp, color = ink.copy(alpha = 0.5f))
                    Text(fmtTime(dur), fontSize = 11.sp, color = ink.copy(alpha = 0.5f))
                }
                Spacer(Modifier.height(6.dp))
                val sc = rememberScrollState()
                val lh = with(androidx.compose.ui.platform.LocalDensity.current) { 30.dp.toPx() }
                LaunchedEffect(lineIdx) { runCatching { sc.animateScrollTo((lineIdx * lh).toInt()) } }
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(sc)) {
                    if (lines.isEmpty()) {
                        Text(lyric.ifBlank { "暂无歌词" }, fontSize = 14.sp, color = ink.copy(alpha = 0.8f), lineHeight = 24.sp)
                    } else {
                        lines.forEachIndexed { i, l ->
                            val on = i == lineIdx
                            Text(l.second,
                                fontSize = if (on) 17.sp else 14.sp,
                                fontWeight = if (on) FontWeight.Bold else FontWeight.Normal,
                                color = if (on) V2.accent else ink.copy(alpha = 0.75f),
                                modifier = Modifier.padding(vertical = 6.dp))
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(22.dp)) {
                    Box(Modifier.size(50.dp).clip(CircleShape).background(V2.accent.copy(alpha = 0.1f)).tapable { next(-1) }, contentAlignment = Alignment.Center) {
                        Text("⏮", fontSize = 18.sp, color = V2.accent)
                    }
                    Box(
                        Modifier.size(66.dp).clip(CircleShape).background(V2.accent).tapable { play(c, queue) },
                        contentAlignment = Alignment.Center
                    ) {
                        Text(if (playing) "❚❚" else "▶", fontSize = 22.sp, color = Color.White)
                    }
                    Box(Modifier.size(50.dp).clip(CircleShape).background(V2.accent.copy(alpha = 0.1f)).tapable { next(1) }, contentAlignment = Alignment.Center) {
                        Text("⏭", fontSize = 18.sp, color = V2.accent)
                    }
                }
                Spacer(Modifier.height(10.dp))
                Text("点 ⌘ 迷你播放条可收起/展开", fontSize = 10.5.sp, color = ink.copy(alpha = 0.35f))
                Spacer(Modifier.height(8.dp))
            }
        }
        return
    }

    Column(
        Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)
            .statusBarsPadding().navigationBarsPadding()
    ) {
        SubPageHeader(title = tr("音乐"), onBack = onBack)
        // tabs
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("推荐", "搜索", "我的").forEachIndexed { i, label ->
                val on = tab == i
                Box(
                    Modifier.weight(1f).background(if (on) V2.accent else V2.accent.copy(alpha = 0.08f), CircleShape)
                        .tapable { tab = i }.padding(vertical = 9.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(label, fontSize = 13.sp, color = if (on) Color.White else V2.accent, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal)
                }
            }
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            Spacer(Modifier.height(12.dp))
            when (tab) {
                0 -> {
                    Text("热歌榜", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = ink)
                    Spacer(Modifier.height(8.dp))
                    val ls = hot
                    if (ls == null) Text("加载中…", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                    else if (ls.isEmpty()) Text("没拿到榜单（可能网络问题）", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                    else ls.forEach { t -> TrackRow(t, current, playing, ink) { play(t, ls) } }
                }
                1 -> {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.weight(1f).background(V2.accent.copy(alpha = 0.06f), CircleShape).padding(horizontal = 14.dp, vertical = 11.dp)) {
                            if (kw.isEmpty()) Text("搜歌名 / 歌手", fontSize = 13.5.sp, color = ink.copy(alpha = 0.35f))
                            BasicTextField(kw, { kw = it }, textStyle = TextStyle(fontSize = 13.5.sp, color = ink), singleLine = true, modifier = Modifier.fillMaxWidth())
                        }
                        Spacer(Modifier.width(8.dp))
                        Box(Modifier.background(V2.accent, CircleShape).tapable { doSearch() }.padding(horizontal = 16.dp, vertical = 11.dp)) {
                            Text(if (busy) "搜索中…" else "搜索", fontSize = 13.sp, color = Color.White, fontWeight = FontWeight.SemiBold)
                        }
                    }
                    if (note.isNotBlank()) { Spacer(Modifier.height(8.dp)); Text(note, fontSize = 12.5.sp, color = V2.accent) }
                    Spacer(Modifier.height(10.dp))
                    val ls = search
                    if (ls == null) Text("搜一首歌开始", fontSize = 12.5.sp, color = ink.copy(alpha = 0.45f))
                    else ls.forEach { t -> TrackRow(t, current, playing, ink) { play(t, ls) } }
                }
                else -> {
                    if (NeteaseAuth.loggedIn(ctx)) {
                        // 个人资料
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.size(46.dp).clip(CircleShape).background(V2.accent.copy(alpha = 0.15f)), contentAlignment = Alignment.Center) {
                                Text(NeteaseAuth.nickName(ctx).take(1).ifEmpty { "?" }, fontSize = 18.sp, color = V2.accent, fontWeight = FontWeight.SemiBold)
                            }
                            Spacer(Modifier.width(12.dp))
                            Column(Modifier.weight(1f)) {
                                Text(NeteaseAuth.nickName(ctx).ifEmpty { "网易云用户" }, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = ink)
                                Text("网易云 UID：${NeteaseAuth.uid(ctx).ifEmpty { "—" }}", fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f))
                            }
                            Box(Modifier.background(V2.accent.copy(alpha = 0.08f), CircleShape).tapable {
                                NeteaseAuth.logout(ctx); recent = null; pls = null; mineSongs = null; tab = 0
                            }.padding(horizontal = 12.dp, vertical = 7.dp)) {
                                Text("退出登录", fontSize = 12.sp, color = V2.accent)
                            }
                        }
                        Spacer(Modifier.height(16.dp))
                        // 歌单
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
                                if (cover.isNotBlank()) BigImage(cover, pname, Modifier.size(40.dp).clip(CircleShape)) else Box(Modifier.size(40.dp).clip(CircleShape).background(V2.accent.copy(alpha = 0.1f)))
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
                            else ms.forEach { t -> TrackRow(t, current, playing, ink) { play(t, ms) } }
                        }
                        Spacer(Modifier.height(16.dp))
                        // 最近播放
                        Text("最近播放", fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold, color = ink)
                        Spacer(Modifier.height(6.dp))
                        val rc = recent
                        if (rc == null) Text("加载中…", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                        else if (rc.isEmpty()) Text("还没有播放记录", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                        else rc.forEach { t -> TrackRow(t, current, playing, ink) { play(t, rc) } }
                    } else {
                        Text("还没登录网易云", fontSize = 14.sp, color = ink)
                        Spacer(Modifier.height(6.dp))
                        Text("登录后可看「我喜欢的」、歌单和最近播放", fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
                        Spacer(Modifier.height(14.dp))
                        Box(Modifier.background(V2.accent, CircleShape).tapable { showLogin = true }.padding(horizontal = 18.dp, vertical = 11.dp)) {
                            Text("去登录网易云", fontSize = 13.5.sp, color = Color.White, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
            Spacer(Modifier.height(90.dp))
        }
        // 迷你播放条
        val c = current
        if (c != null) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp)
                    .background(V2.accent.copy(alpha = 0.08f), CircleShape).tapable { full = true }
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (c.cover.isNotBlank()) {
                    BigImage(coverOf(c.cover, 120), c.name, Modifier.size(36.dp).clip(CircleShape))
                } else {
                    Box(Modifier.size(36.dp).clip(CircleShape).background(V2.accent.copy(alpha = 0.15f)), contentAlignment = Alignment.Center) {
                        Text(c.name.take(1), fontSize = 13.sp, color = V2.accent, fontWeight = FontWeight.SemiBold)
                    }
                }
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(c.name, fontSize = 13.5.sp, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(c.artist, fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Box(Modifier.size(34.dp).clip(CircleShape).background(V2.accent.copy(alpha = 0.14f)).tapable { play(c) }, contentAlignment = Alignment.Center) {
                    Text(if (playing) "❚❚" else "▶", fontSize = 12.sp, color = V2.accent)
                }
            }
        }
    }
}

@Composable
private fun TrackRow(t: Api.Track, current: Api.Track?, playing: Boolean, ink: Color, onClick: () -> Unit) {
    val isCur = current?.id == t.id
    Row(Modifier.fillMaxWidth().tapable { onClick() }.padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        if (t.cover.isNotBlank()) {
            BigImage(coverOf(t.cover, 80), t.name, Modifier.size(40.dp).clip(CircleShape))
        } else {
            Box(Modifier.size(40.dp).clip(CircleShape).background(V2.accent.copy(alpha = 0.1f)), contentAlignment = Alignment.Center) {
                Text(t.name.take(1), fontSize = 14.sp, color = V2.accent, fontWeight = FontWeight.SemiBold)
            }
        }
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(t.name, fontSize = 14.sp, color = if (isCur) V2.accent else ink, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = if (isCur) FontWeight.SemiBold else FontWeight.Normal)
            Text(t.artist.ifBlank { t.album }, fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

private fun coverOf(url: String, size: Int): String {
    if (url.isBlank() || !url.startsWith("http")) return url
    val sep = if (url.contains("?")) "&" else "?"
    return url + sep + "param=${size}y${size}"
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

/** 一起听隐藏上下文：播放描述 + 整首带时间戳歌词 + 当前句（前后各一句）。 */
private fun buildDetail(t: Api.Track, lines: List<Pair<Int, String>>, idx: Int, posMs: Int): String {
    val sb = StringBuilder()
    sb.append("歌名：${t.name} - ${t.artist}（${fmtTime(posMs)} / ${fmtTime(t.durationMs)}）\n")
    if (lines.isEmpty()) {
        sb.append("（暂无歌词）")
        return sb.toString()
    }
    sb.append("整首歌（带时间戳）：\n")
    lines.take(150).forEach { sb.append("[${fmtTime(it.first)}] ${it.second}\n") }
    val i = idx.coerceIn(0, lines.size - 1)
    val from = maxOf(0, i - 1)
    val to = minOf(lines.size - 1, i + 1)
    sb.append("【当前正在播放的歌词】\n")
    for (j in from..to) sb.append((if (j == i) ">> " else "   ") + "[${fmtTime(lines[j].first)}] ${lines[j].second}\n")
    return sb.toString().take(4000)
}
