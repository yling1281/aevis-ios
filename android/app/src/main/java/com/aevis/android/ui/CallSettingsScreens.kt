package com.aevis.android.ui

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.aevis.android.call.AutoCallScheduler
import com.aevis.android.call.CallManager
import com.aevis.android.call.MiniMaxVoice
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

// ===================== 公共小组件 =====================

@Composable
private fun CallSettingsScaffold(title: String, onBack: () -> Unit, content: @Composable () -> Unit) {
    BackHandler { onBack() }
    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        AppBackdrop(Modifier.fillMaxSize())
        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            SubPageHeader(title = title, onBack = onBack)
            Column(
                Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                    .padding(horizontal = V2.gutter).padding(bottom = 40.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Spacer(Modifier.height(2.dp))
                content()
            }
        }
    }
}

@Composable
private fun CallSettingsCard(content: @Composable () -> Unit) {
    val dark = isDarkTheme()
    GlassSurface(dark = dark, modifier = Modifier.fillMaxWidth(), corner = 16.dp) {
        Column(Modifier.fillMaxWidth().padding(14.dp)) { content() }
    }
}

@Composable
private fun CallSettingsInput(
    value: String,
    onChange: (String) -> Unit,
    placeholder: String,
    password: Boolean = false,
    singleLine: Boolean = true
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp))
            .background(if (isDarkTheme()) Color.White.copy(alpha = 0.10f) else Color.White.copy(alpha = 0.45f))
            .padding(horizontal = 10.dp, vertical = 9.dp)
    ) {
        if (value.isEmpty()) {
            Text(placeholder, fontSize = 13.sp, color = ink.copy(alpha = 0.4f))
        }
        BasicTextField(
            value = value,
            onValueChange = onChange,
            textStyle = TextStyle(fontSize = 13.sp, color = ink),
            singleLine = singleLine,
            cursorBrush = SolidColor(ink),
            visualTransformation = if (password) PasswordVisualTransformation() else VisualTransformation.None,
            modifier = Modifier.fillMaxWidth()
        )
    }
}

@Composable
private fun CallSettingsButton(
    label: String,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    Box(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
            .background(if (enabled) V2.accentDeep else V2.accentDeep.copy(alpha = 0.4f))
            .clickable(enabled = enabled) { onClick() }
            .padding(vertical = 11.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(label, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
    }
}

@Composable
private fun CallSettingsTip(text: String) {
    if (text.isBlank()) return
    Text(
        text, fontSize = 12.sp,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f)
    )
}

@Composable
private fun CallSettingsTitle(text: String) {
    Text(
        text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.onSurface
    )
}

// ===================== MiniMax 语音通话设置 =====================

@Composable
fun MiniMaxVoiceScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    var key by remember { mutableStateOf(MiniMaxVoice.apiKey) }
    var group by remember { mutableStateOf(MiniMaxVoice.groupId) }
    var model by remember { mutableStateOf(MiniMaxVoice.model) }
    var voice by remember { mutableStateOf(MiniMaxVoice.voiceId) }
    var voices by remember { mutableStateOf<List<Api.TtsVoice>>(emptyList()) }
    var loadingVoices by remember { mutableStateOf(false) }
    var toast by remember { mutableStateOf("") }

    var cloneFile by remember { mutableStateOf<File?>(null) }
    var cloneText by remember { mutableStateOf("") }
    var cloneVoiceID by remember { mutableStateOf("") }
    var cloning by remember { mutableStateOf(false) }
    var previewPlaying by remember { mutableStateOf(false) }
    var demoAudio by remember { mutableStateOf("") }
    var player by remember { mutableStateOf<MediaPlayer?>(null) }
    var micOk by remember { mutableStateOf(CallManager.hasMicPermission(ctx)) }
    val micLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { ok ->
        micOk = ok
        toast = if (ok) "麦克风权限已开，可以识别语音了" else "没给麦克风权限，通话时听不到你说话"
    }

    fun playUrl(url: String) {
        runCatching {
            player?.release()
            player = MediaPlayer().apply {
                setDataSource(url)
                setOnPreparedListener { it.start() }
                setOnCompletionListener { p -> runCatching { p.release() }; player = null }
                setOnErrorListener { p, _, _ -> runCatching { p.release() }; player = null; true }
                prepareAsync()
            }
        }.onFailure { toast = "播放失败" }
    }

    val pickAudio = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val f = withContext(Dispatchers.IO) {
                runCatching {
                    val tmp = File(ctx.cacheDir, "aevis_clone_sample_" + System.currentTimeMillis() + ".mp3")
                    ctx.contentResolver.openInputStream(uri)?.use { input ->
                        tmp.outputStream().use { out -> input.copyTo(out) }
                    }
                    tmp
                }.getOrNull()
            }
            if (f != null) {
                cloneFile = f
                cloneText = ""
                cloneVoiceID = ""
                demoAudio = ""
                toast = "已选择音频样本，点「克隆并试听」"
            } else {
                toast = "读取音频失败"
            }
        }
    }

    fun startClone() {
        val f = cloneFile ?: return
        if (cloning) return
        if (!MiniMaxVoice.directConfigured) { toast = "先填 MiniMax API Key 和 GroupId"; return }
        if (cloneText.isBlank()) { toast = "先填一下音频里的文字（可不填，但填了更准）"; }
        cloning = true
        toast = ""
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    val fid = MiniMaxVoice.uploadSample(f)
                    val vid = "aevis_clone_" + System.currentTimeMillis() / 1000
                    val r = MiniMaxVoice.cloneVoice(fid, vid, cloneText)
                    vid to r.second
                }
            }
            cloning = false
            res.onSuccess { pair ->
                cloneVoiceID = pair.first
                demoAudio = pair.second
                toast = if (demoAudio.isEmpty()) "已克隆，可点「试听克隆音色」" else "克隆成功，正在试听…"
                if (demoAudio.isNotEmpty()) {
                    previewPlaying = true
                    playUrl(demoAudio)
                    previewPlaying = false
                }
            }.onFailure { toast = "克隆失败：" + (it.message ?: "") }
        }
    }

    fun activateCloned() {
        if (cloneVoiceID.isEmpty() || cloning) return
        cloning = true
        scope.launch {
            val feeOk = withContext(Dispatchers.IO) { Api.voiceCloneFee() }
            if (!feeOk) {
                cloning = false
                toast = "手续费扣款失败（100 墨点，未登录或墨点不足）"
                return@launch
            }
            val res = withContext(Dispatchers.IO) {
                runCatching { MiniMaxVoice.synth("你好呀，我是你的伙伴。", cloneVoiceID) }
            }
            cloning = false
            res.onSuccess {
                voice = cloneVoiceID
                MiniMaxVoice.voiceId = cloneVoiceID
                MiniMaxVoice.addClonedVoice(cloneVoiceID)
                toast = "已启用克隆音色"
            }.onFailure { toast = "启用失败：" + (it.message ?: "") }
        }
    }

    CallSettingsScaffold("语音通话 · MiniMax", onBack) {
        CallSettingsCard {
            CallSettingsTitle("通话语音状态")
            Spacer(Modifier.height(6.dp))
            CallSettingsTip(
                "当前语音输出：" + MiniMaxVoice.engineLabel() +
                    if (MiniMaxVoice.directConfigured) "（花你自己的 MiniMax 额度）"
                    else "（没填 Key，自动用系统中文语音兜底，不会静默不说话）"
            )
            Spacer(Modifier.height(6.dp))
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                CallSettingsTip(
                    "麦克风识别：" + if (micOk) "已授权" else "未授权（通话听不到你说话）"
                )
                Spacer(Modifier.weight(1f))
                if (!micOk) {
                    Text(
                        "去授权", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = V2.accent,
                        modifier = Modifier.clickable { micLauncher.launch(Manifest.permission.RECORD_AUDIO) }
                    )
                }
            }
        }

        CallSettingsCard {
            CallSettingsTitle("MiniMax 配置")
            Spacer(Modifier.height(8.dp))
            CallSettingsInput(key, { key = it }, "MiniMax API Key", password = true)
            Spacer(Modifier.height(8.dp))
            CallSettingsInput(group, { group = it }, "GroupId")
            Spacer(Modifier.height(8.dp))
            CallSettingsInput(model, { model = it }, "模型（默认 speech-02-hd）")
            Spacer(Modifier.height(8.dp))
            CallSettingsTip("填了 Key + GroupId 就用 MiniMax 音色（花你自己的额度）；没填或合成失败时自动兜底系统中文语音。")
            Spacer(Modifier.height(8.dp))
            CallSettingsButton("保存") {
                MiniMaxVoice.apiKey = key
                MiniMaxVoice.groupId = group
                MiniMaxVoice.model = model
                toast = "已保存"
            }
            CallSettingsTip(toast)
        }

        CallSettingsCard {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                CallSettingsTitle("我的音色")
                Spacer(Modifier.weight(1f))
                Text(
                    if (loadingVoices) "获取中…" else "获取音色",
                    fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = V2.accent,
                    modifier = Modifier.clickable(enabled = !loadingVoices) {
                        loadingVoices = true
                        toast = ""
                        scope.launch {
                            val list = withContext(Dispatchers.IO) { runCatching { Api.ttsVoiceItems() }.getOrElse { emptyList() } }
                            voices = list
                            loadingVoices = false
                            if (list.isEmpty()) toast = "获取音色失败（未登录或服务端没返回）"
                        }
                    }
                )
            }
            if (voices.isEmpty()) {
                Spacer(Modifier.height(6.dp))
                CallSettingsTip("点「获取音色」拉取音色；点一个就选中并保存。")
            }
            voices.forEach { v ->
                Row(
                    Modifier.fillMaxWidth().clickable {
                        voice = v.id
                        MiniMaxVoice.voiceId = v.id
                        toast = "已选音色：" + v.name
                    }.padding(vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(v.name, fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurface)
                    if (v.tag.isNotBlank()) {
                        Spacer(Modifier.width(6.dp))
                        Text(v.tag, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f))
                    }
                    Spacer(Modifier.weight(1f))
                    if (voice == v.id) Text("✓", fontSize = 14.sp, color = V2.accent)
                }
            }
        }

        CallSettingsCard {
            CallSettingsTitle("克隆音色")
            Spacer(Modifier.height(8.dp))
            CallSettingsButton(if (cloneFile == null) "选择音频样本" else "重新选择音频") {
                pickAudio.launch("audio/*")
            }
            if (cloneFile != null) {
                Spacer(Modifier.height(8.dp))
                CallSettingsTip("识别到的文字（可改，可不填）")
                Spacer(Modifier.height(4.dp))
                CallSettingsInput(cloneText, { cloneText = it }, "音频里的文字")
                Spacer(Modifier.height(6.dp))
                CallSettingsTip(
                    "点「克隆并试听」：MiniMax 先生成一个试听音频（只按字数计费，不扣 9.9）。" +
                        "试听满意后再点「使用」——那时 MiniMax 才扣 ¥9.9，我们另收 ¥1 手续费。"
                )
                Spacer(Modifier.height(8.dp))
                CallSettingsButton(if (cloning) "克隆中…" else "克隆并试听", enabled = !cloning) { startClone() }
            }
            if (cloneVoiceID.isNotEmpty()) {
                Spacer(Modifier.height(8.dp))
                CallSettingsButton(
                    if (previewPlaying) "播放中…" else "试听克隆音色",
                    enabled = !previewPlaying
                ) {
                    if (demoAudio.isNotEmpty()) playUrl(demoAudio)
                    else if (!cloning) {
                        cloning = true
                        scope.launch {
                            val res = withContext(Dispatchers.IO) {
                                runCatching { MiniMaxVoice.synth("你好呀，我是你的伙伴。今天想聊点什么？", cloneVoiceID) }
                            }
                            cloning = false
                            res.onSuccess { bytes ->
                                runCatching {
                                    val tmp = File(ctx.cacheDir, "aevis_clone_preview.mp3")
                                    tmp.writeBytes(bytes)
                                    player?.release()
                                    player = MediaPlayer().apply {
                                        setDataSource(tmp.absolutePath)
                                        setOnCompletionListener { p -> runCatching { p.release() }; player = null }
                                        setOnErrorListener { p, _, _ -> runCatching { p.release() }; player = null; true }
                                        prepare(); start()
                                    }
                                }.onFailure { toast = "试听失败：" + (it.message ?: "") }
                            }.onFailure { toast = "试听失败：" + (it.message ?: "") }
                        }
                    }
                    toast = "试听不扣 9.9。满意后点「使用」：先扣 1 元手续费（100 墨点），再用这个音色首次合成（MiniMax 这时才扣 ¥9.9）。"
                }
                Spacer(Modifier.height(8.dp))
                CallSettingsButton(
                    "使用这个音色（¥1 手续费 + MiniMax ¥9.9）",
                    enabled = !cloning
                ) { activateCloned() }
            }
        }
    }

    androidx.compose.runtime.DisposableEffect(Unit) {
        onDispose { runCatching { player?.release() }; player = null }
    }
}

// ===================== 角色设置 → 声音 =====================

@Composable
fun VoicePickScreen(pid: String, personaName: String, onBack: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var voices by remember { mutableStateOf<List<Api.TtsVoice>>(emptyList()) }
    var selected by remember { mutableStateOf(MiniMaxVoice.voiceFor(ctx, pid)) }
    var loading by remember { mutableStateOf(true) }
    var tip by remember { mutableStateOf("") }
    var playingId by remember { mutableStateOf("") }
    var player by remember { mutableStateOf<MediaPlayer?>(null) }

    LaunchedEffect(pid) {
        val list = withContext(Dispatchers.IO) {
            val base = runCatching { Api.ttsVoiceItems() }.getOrElse { emptyList() }
            val out = base.toMutableList()
            MiniMaxVoice.clonedVoices().forEach { cid ->
                if (out.none { it.id == cid }) out.add(Api.TtsVoice(cid, "我的克隆音色", "克隆"))
            }
            out
        }
        voices = list
        loading = false
        if (list.isEmpty()) tip = "没拿到音色列表（未登录或服务端没返回）"
    }

    fun preview(id: String) {
        playingId = id
        val url = Api.baseUrl().trimEnd('/') + "/v1/tts/preview/" + id + ".mp3"
        runCatching {
            player?.release()
            player = MediaPlayer().apply {
                setDataSource(url)
                setOnPreparedListener { it.start() }
                setOnCompletionListener { p -> runCatching { p.release() }; player = null; playingId = "" }
                setOnErrorListener { p, _, _ -> runCatching { p.release() }; player = null; playingId = ""; true }
                prepareAsync()
            }
        }.onFailure { playingId = ""; tip = "试听失败" }
    }

    CallSettingsScaffold("声音 · " + (personaName.ifBlank { "角色" }), onBack) {
        CallSettingsTip(
            "这个人设打电话时用的声音（当前输出：" + MiniMaxVoice.engineLabel() +
                "）。点一行选中；右边「试听」听一下。没填 MiniMax Key 时会用系统语音播报。"
        )
        if (loading) CallSettingsTip("正在获取音色…")
        voices.forEach { v ->
            CallSettingsCard {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f).clickable {
                        selected = v.id
                        MiniMaxVoice.setVoiceFor(pid, v.id)
                        tip = "已为「" + personaName.ifBlank { "角色" } + "」选择：" + v.name
                    }) {
                        Text(v.name, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurface)
                        if (v.tag.isNotBlank()) {
                            Text(v.tag, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f))
                        }
                    }
                    if (selected == v.id) {
                        Text("✓", fontSize = 14.sp, color = V2.accent)
                        Spacer(Modifier.width(8.dp))
                    }
                    Box(
                        Modifier.clip(RoundedCornerShape(10.dp))
                            .background(if (isDarkTheme()) Color.White.copy(alpha = 0.10f) else Color.White.copy(alpha = 0.45f))
                            .clickable { preview(v.id) }
                            .padding(horizontal = 10.dp, vertical = 6.dp)
                    ) {
                        Text(
                            if (playingId == v.id) "播放中" else "试听",
                            fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = V2.accent
                        )
                    }
                }
            }
        }
        CallSettingsTip(tip)
    }

    androidx.compose.runtime.DisposableEffect(Unit) {
        onDispose { runCatching { player?.release() }; player = null }
    }
}

// ===================== 不定时打电话 =====================

@Composable
fun AutoCallScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var loaded by remember { mutableStateOf(false) }
    var enabled by remember { mutableStateOf(false) }
    var minMinutes by remember { mutableStateOf(60) }
    var maxMinutes by remember { mutableStateOf(240) }
    var windowStart by remember { mutableStateOf(9) }
    var windowEnd by remember { mutableStateOf(22) }
    var saving by remember { mutableStateOf(false) }
    var tip by remember { mutableStateOf("") }

    val freqChoices = listOf(15, 30, 60, 120, 240, 480, 720, 1440)

    fun minuteText(m: Int): String = when {
        m < 60 -> "$m 分钟"
        m % 60 == 0 -> "${m / 60} 小时"
        else -> String.format(java.util.Locale.US, "%.1f 小时", m / 60.0)
    }

    val notifPerm = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        tip = if (ok) "通知权限已开" else "没给通知权限，来电弹不出来"
    }

    LaunchedEffect(Unit) {
        val c = withContext(Dispatchers.IO) { runCatching { Api.autocallSelfGet() }.getOrNull() }
        if (c != null) {
            enabled = c.enabled
            minMinutes = c.minMinutes
            maxMinutes = c.maxMinutes
            windowStart = c.windowStart
            windowEnd = c.windowEnd
        } else {
            val l = AutoCallScheduler.load(ctx)
            enabled = l.enabled
            minMinutes = l.minMinutes
            maxMinutes = l.maxMinutes
            windowStart = l.windowStart
            windowEnd = l.windowEnd
            tip = "没拉到云端配置，已用本机上次的设置"
        }
        loaded = true
    }

    fun save() {
        if (saving) return
        saving = true
        scope.launch {
            val c = withContext(Dispatchers.IO) {
                runCatching {
                    Api.autocallSelfSet(enabled, minMinutes, maxMinutes, windowStart, windowEnd)
                }.getOrNull()
            }
            val cfg = AutoCallScheduler.Config(
                enabled = enabled,
                minMinutes = minMinutes,
                maxMinutes = maxMinutes,
                windowStart = windowStart,
                windowEnd = windowEnd,
                nextAt = c?.nextAt ?: 0L
            )
            if (enabled) AutoCallScheduler.scheduleNext(ctx, cfg) else AutoCallScheduler.cancel(ctx)
            saving = false
            tip = when {
                enabled && c != null -> "已保存：AI 会按这个频率不定时打给你"
                enabled -> "已保存到本机并排好下次来电（云端没连上）"
                else -> "已保存：不定时来电已关闭"
            }
        }
    }

    CallSettingsScaffold("不定时打电话", onBack) {
        CallSettingsCard {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    CallSettingsTitle("开启不定时打电话")
                    Text(
                        "AI 会在这个时间段里，按频率随机打给你",
                        fontSize = 11.5.sp, color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f)
                    )
                }
                Switch(checked = enabled, onCheckedChange = { want ->
                    enabled = want
                    if (want && Build.VERSION.SDK_INT >= 33 &&
                        ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS)
                        != PackageManager.PERMISSION_GRANTED
                    ) {
                        notifPerm.launch(Manifest.permission.POST_NOTIFICATIONS)
                    }
                })
            }
        }

        CallSettingsCard {
            CallSettingsTitle("频率")
            Spacer(Modifier.height(8.dp))
            Text("最短间隔 · " + minuteText(minMinutes), fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.6f))
            Spacer(Modifier.height(4.dp))
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                freqChoices.forEach { m ->
                    FreqChip(minuteText(m), minMinutes == m) {
                        minMinutes = m
                        if (maxMinutes < m) maxMinutes = m
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
            Text("最长间隔 · " + minuteText(maxMinutes), fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.6f))
            Spacer(Modifier.height(4.dp))
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                freqChoices.filter { it >= minMinutes }.forEach { m ->
                    FreqChip(minuteText(m), maxMinutes == m) { maxMinutes = m }
                }
            }
            Spacer(Modifier.height(6.dp))
            CallSettingsTip("每次在你选的区间里随机挑一个时间")
        }

        CallSettingsCard {
            CallSettingsTitle("时间段")
            Spacer(Modifier.height(8.dp))
            HourStepper("开始", windowStart) { windowStart = it.coerceIn(0, 23) }
            Spacer(Modifier.height(8.dp))
            HourStepper("结束", windowEnd) {
                windowEnd = it.coerceIn(0, 24)
                if (windowEnd < windowStart) windowStart = windowEnd
            }
            Spacer(Modifier.height(6.dp))
            CallSettingsTip("按北京时间（UTC+8）")
        }

        CallSettingsButton(if (saving) "保存中…" else "保存", enabled = loaded && !saving) { save() }
        CallSettingsTip(tip)
    }
}

@Composable
private fun FreqChip(label: String, selected: Boolean, onClick: () -> Unit) {
    val bg = if (selected) V2.accentDeep else if (isDarkTheme()) Color.White.copy(alpha = 0.10f) else Color.White.copy(alpha = 0.45f)
    val fg = if (selected) Color.White else MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.clip(RoundedCornerShape(10.dp)).background(bg).clickable { onClick() }
            .padding(horizontal = 10.dp, vertical = 6.dp)
    ) {
        Text(label, fontSize = 12.5.sp, color = fg)
    }
}

@Composable
private fun HourStepper(label: String, value: Int, onChange: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.7f))
        Spacer(Modifier.weight(1f))
        StepBtn("−") { onChange(value - 1) }
        Text(
            String.format(java.util.Locale.US, "%02d:00", value % 24),
            fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.padding(horizontal = 12.dp)
        )
        StepBtn("+") { onChange(value + 1) }
    }
}

@Composable
private fun StepBtn(label: String, onClick: () -> Unit) {
    Box(
        Modifier.size(30.dp).clip(CircleShape)
            .background(if (isDarkTheme()) Color.White.copy(alpha = 0.10f) else Color.White.copy(alpha = 0.5f))
            .clickable { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Text(label, fontSize = 16.sp, color = MaterialTheme.colorScheme.onSurface)
    }
}

// ===================== AI 工具权限（12 项，与 iOS 对齐） =====================

private data class AIToolDef(val key: String, val title: String, val detail: String)

private val AI_TOOLS = listOf(
    AIToolDef("device", "设备信息", "型号、系统版本、电量（只读）"),
    AIToolDef("lockApp", "锁 App", "让 AI 把指定的 App 锁上"),
    AIToolDef("clipboard", "剪贴板", "读取你复制的文字 / 写入剪贴板"),
    AIToolDef("calculator", "计算器", "让 AI 帮你算数"),
    AIToolDef("calendarRead", "查询日历", "读取你的日历事件"),
    AIToolDef("calendarWrite", "创建日历", "往日历里加日程"),
    AIToolDef("location", "当前位置", "获取定位（需要定位权限）"),
    AIToolDef("weather", "天气", "查当前 / 未来天气"),
    AIToolDef("remindersRead", "查询提醒", "读取系统提醒事项"),
    AIToolDef("remindersWrite", "创建提醒", "往提醒事项里加一条"),
    AIToolDef("logs", "日志 / 日记", "读写 App 内的日记与记录"),
    AIToolDef("localNotify", "本地提醒", "让 AI 帮你设定时本地通知"),
    AIToolDef("lockScreen", "锁屏", "让 AI 帮你锁上手机屏幕")
)

private const val AI_TOOL_PREFS = "aevis_ai_tools"

private fun aiToolPrefs(ctx: Context) =
    ctx.applicationContext.getSharedPreferences(AI_TOOL_PREFS, Context.MODE_PRIVATE)

@Composable
fun AIToolsScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var states by remember {
        mutableStateOf(AI_TOOLS.associate { it.key to aiToolPrefs(ctx).getBoolean(it.key, false) })
    }
    var tip by remember { mutableStateOf("") }
    var pendingKey by remember { mutableStateOf("") }

    val permLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        val key = pendingKey
        pendingKey = ""
        if (ok) {
            states = states + (key to true)
            aiToolPrefs(ctx).edit().putBoolean(key, true).apply()
            tip = ""
        } else {
            tip = "「" + (AI_TOOLS.firstOrNull { it.key == key }?.title ?: key) + "」系统权限未开启，请到系统设置里允许后重试。"
        }
    }

    fun requestFor(key: String): String? = when (key) {
        "calendarRead" -> Manifest.permission.READ_CALENDAR
        "calendarWrite" -> Manifest.permission.WRITE_CALENDAR
        "location", "weather" -> Manifest.permission.ACCESS_FINE_LOCATION
        "localNotify" -> if (Build.VERSION.SDK_INT >= 33) Manifest.permission.POST_NOTIFICATIONS else null
        else -> null
    }

    fun setTool(key: String, on: Boolean) {
        if (!on) {
            states = states + (key to false)
            aiToolPrefs(ctx).edit().putBoolean(key, false).apply()
            tip = ""
            return
        }
        val perm = requestFor(key)
        if (perm == null) {
            states = states + (key to true)
            aiToolPrefs(ctx).edit().putBoolean(key, true).apply()
            tip = ""
            return
        }
        if (ContextCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED) {
            states = states + (key to true)
            aiToolPrefs(ctx).edit().putBoolean(key, true).apply()
            tip = ""
        } else {
            pendingKey = key
            permLauncher.launch(perm)
        }
    }

    CallSettingsScaffold("AI 工具权限", onBack) {
        CallSettingsTip("每个权限单独开关；开了 AI 才能用对应的工具，没开的会被拒绝。默认全部关闭。")
        AI_TOOLS.forEach { tool ->
            CallSettingsCard {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            tool.title, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                        Text(
                            tool.detail, fontSize = 11.5.sp,
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f)
                        )
                    }
                    Spacer(Modifier.width(8.dp))
                    Switch(checked = states[tool.key] == true, onCheckedChange = { setTool(tool.key, it) })
                }
            }
        }
        CallSettingsTip(tip)
    }
}
