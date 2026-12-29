package com.aevis.android.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.aevis.android.call.CallManager
import com.aevis.android.call.CallNotifier
import kotlinx.coroutines.delay
import java.util.Locale

/**
 * 通话页（2026-12-19，对齐 iOS `CallView` / `VoIPCallCenter`；2026-12-30 修稳识别与播报）。
 *
 * 一个 Activity 两种形态：
 *  - 来电（`EXTRA_INCOMING=true`）：系统来电风格，接听 / 挂断；
 *  - 通话中：头像 + 名字 + 计时 + 状态 + 引擎口径 + 双字幕（含实时识别）+ 静音 / 挂断 / 最小化。
 *
 * 最小化 = 结束本 Activity，CallManager 继续跑；通知「正在通话」点一下回来。
 */
class CallActivity : ComponentActivity() {

    private val incomingState = mutableStateOf(false)
    private val pidState = mutableStateOf("")
    private val nameState = mutableStateOf("")
    private val avatarState = mutableStateOf("")

    companion object {
        const val EXTRA_INCOMING = "incoming"
        const val EXTRA_PID = "pid"
        const val EXTRA_NAME = "name"
        const val EXTRA_AVATAR = "avatar"

        fun incomingIntent(ctx: Context, pid: String, name: String, avatar: String): Intent =
            Intent(ctx, CallActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(EXTRA_INCOMING, true)
                putExtra(EXTRA_PID, pid)
                putExtra(EXTRA_NAME, name)
                putExtra(EXTRA_AVATAR, avatar)
            }

        fun callIntent(ctx: Context): Intent =
            Intent(ctx, CallActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }

        /** App 内直接拨出（不带来电态）：聊天页点「在 App 内直接通话」。 */
        fun outgoingIntent(ctx: Context, pid: String, name: String, avatar: String): Intent =
            Intent(ctx, CallActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(EXTRA_INCOMING, false)
                putExtra(EXTRA_PID, pid)
                putExtra(EXTRA_NAME, name)
                putExtra(EXTRA_AVATAR, avatar)
            }
    }

    private fun readIntent(i: Intent?) {
        incomingState.value = i?.getBooleanExtra(EXTRA_INCOMING, false) ?: false
        pidState.value = i?.getStringExtra(EXTRA_PID).orEmpty()
        nameState.value = i?.getStringExtra(EXTRA_NAME).orEmpty()
        avatarState.value = i?.getStringExtra(EXTRA_AVATAR).orEmpty()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 2026-12-24: 通话页真全屏（edge-to-edge，隐藏状态栏/导航栏，内容按安全区避让）
        runCatching {
            WindowCompat.setDecorFitsSystemWindows(window, false)
            WindowInsetsControllerCompat(window, window.decorView).apply {
                hide(WindowInsetsCompat.Type.systemBars())
                systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
            window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        readIntent(intent)
        setContent {
            AevisTheme {
                CallActivityScreen(
                    incoming = incomingState.value,
                    pid0 = pidState.value,
                    name0 = nameState.value,
                    avatar0 = avatarState.value,
                    onClose = { finish() }
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        readIntent(intent)
    }
}

@Composable
private fun CallActivityScreen(
    incoming: Boolean,
    pid0: String,
    name0: String,
    avatar0: String,
    onClose: () -> Unit
) {
    val ctx = LocalContext.current
    val phase = CallManager.phase
    var ringing by remember { mutableStateOf(incoming && phase != CallManager.PHASE_CONNECTED) }
    var started by remember { mutableStateOf(false) }
    var permTip by remember { mutableStateOf("") }
    var showVoiceSettings by remember { mutableStateOf(false) }

    val startConnected: () -> Unit = {
        CallNotifier.onCallStarting(ctx, name0.ifBlank { CallManager.personaName })
        CallManager.start(ctx, pid0, name0, avatar0)
        ringing = false
        permTip = ""
    }
    val permLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { ok ->
        if (ok) {
            permTip = ""
            if (ringing) {
                startConnected()
            } else {
                CallManager.onMicPermissionGranted(ctx)
                if (CallManager.phase != CallManager.PHASE_CONNECTED && !incoming) startConnected()
            }
        } else {
            permTip = "没给麦克风权限，听不到你说话。点「去授权」再试；若已选「不再询问」，请到系统设置开启。"
        }
    }

    // 从聊天页拨出时 CallManager 已经 start；这里兜底：只开了页面没接通就补一次。
    // 权限没开时 CallManager.start 返回 false 并落到「权限未开」状态，立即弹一键授权。
    LaunchedEffect(Unit) {
        if (!incoming && !started && CallManager.phase != CallManager.PHASE_CONNECTED) {
            started = true
            val ok = CallManager.start(ctx, pid0, name0, avatar0)
            if (ok) CallNotifier.onCallStarting(ctx, name0)
            else permLauncher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    // 通话结束 → 自动关页（只有「确实接通过」才关：来电界面还没接听、刚拨出还没接通都不能关）
    var everConnected by remember {
        mutableStateOf(CallManager.phase == CallManager.PHASE_CONNECTED)
    }
    LaunchedEffect(CallManager.phase) {
        if (CallManager.phase == CallManager.PHASE_CONNECTED) everConnected = true
        else if (everConnected) onClose()
    }

    val acceptNow: () -> Unit = {
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO)
            == PackageManager.PERMISSION_GRANTED
        ) startConnected()
        else permLauncher.launch(Manifest.permission.RECORD_AUDIO)
    }

    if (showVoiceSettings) {
        MiniMaxVoiceScreen(onBack = { showVoiceSettings = false })
    } else if (ringing) {
        RingingScreen(
            name = name0.ifBlank { CallManager.personaName },
            pid = pid0,
            avatar = avatar0,
            permTip = permTip,
            onAccept = acceptNow,
            onDecline = {
                CallNotifier.onCallEnded(ctx)
                onClose()
            }
        )
    } else {
        ActiveCallScreen(
            pid = CallManager.personaId.ifBlank { pid0 },
            name = CallManager.personaName.ifBlank { name0 }.ifBlank { "Aevis" },
            avatar = CallManager.personaAvatar.ifBlank { avatar0 },
            permTip = permTip,
            onGrantMic = { permLauncher.launch(Manifest.permission.RECORD_AUDIO) },
            onOpenMicSettings = {
                runCatching {
                    ctx.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                        data = Uri.parse("package:" + ctx.packageName)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    })
                }
            },
            onOpenMiniMaxSettings = { showVoiceSettings = true },
            onMinimize = {
                CallManager.toggleMinimized(true)
                CallNotifier.showOngoing(ctx, CallManager.personaName.ifBlank { name0 })
                onClose()
            },
            onEnd = {
                CallManager.end()
                onClose()
            }
        )
    }
}

@Composable
private fun CallBackdrop(content: @Composable () -> Unit) {
    Box(
        Modifier.fillMaxSize().background(
            Brush.verticalGradient(
                listOf(Color(0xEB000000), Color(0xC7000000), Color(0xFF171A29))
            )
        )
    ) { content() }
}

@Composable
private fun RingingScreen(
    name: String,
    pid: String,
    avatar: String,
    permTip: String,
    onAccept: () -> Unit,
    onDecline: () -> Unit
) {
    CallBackdrop {
        Column(
            Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 20.dp, vertical = 24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.SpaceBetween
        ) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Spacer(Modifier.height(48.dp))
                PersonaAvatar(pid, avatar, name, 132.dp)
                Spacer(Modifier.height(18.dp))
                Text(
                    name.ifBlank { "AI" }, fontSize = 26.sp, fontWeight = FontWeight.SemiBold,
                    color = Color.White
                )
                Spacer(Modifier.height(6.dp))
                Text("AI 来电…", fontSize = 14.sp, color = Color.White.copy(alpha = 0.65f))
                if (permTip.isNotBlank()) {
                    Spacer(Modifier.height(12.dp))
                    Text(permTip, fontSize = 12.sp, color = Color(0xFFFFD180))
                }
            }
            Row(
                Modifier.fillMaxWidth().padding(bottom = 20.dp),
                horizontalArrangement = Arrangement.SpaceEvenly
            ) {
                CallRoundButton("挂断", Color(0xFFE54242)) { onDecline() }
                CallRoundButton("接听", Color(0xFF2DB45A)) { onAccept() }
            }
        }
    }
}

@Composable
private fun CallRoundButton(label: String, bg: Color, onClick: () -> Unit) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier.size(68.dp).clip(CircleShape).background(bg).clickable { onClick() },
            contentAlignment = Alignment.Center
        ) {
            Text(label.take(1), fontSize = 22.sp, color = Color.White, fontWeight = FontWeight.Bold)
        }
        Spacer(Modifier.height(6.dp))
        Text(label, fontSize = 12.sp, color = Color.White.copy(alpha = 0.75f))
    }
}

@Composable
private fun ActiveCallScreen(
    pid: String,
    name: String,
    avatar: String,
    permTip: String,
    onGrantMic: () -> Unit,
    onOpenMicSettings: () -> Unit,
    onOpenMiniMaxSettings: () -> Unit,
    onMinimize: () -> Unit,
    onEnd: () -> Unit
) {
    val connectedAt = CallManager.connectedAt
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(500)
            now = System.currentTimeMillis()
        }
    }
    val elapsed = if (connectedAt > 0) ((now - connectedAt) / 1000L).toInt().coerceAtLeast(0) else 0

    val statusText = when {
        CallManager.status == CallManager.STATUS_NO_PERMISSION -> "权限未开 · 无法识别语音"
        CallManager.status == CallManager.STATUS_RECOGNIZER_UNAVAILABLE -> "识别不可用"
        CallManager.status == CallManager.STATUS_THINKING -> "思考中…"
        CallManager.status == CallManager.STATUS_SPEAKING -> "正在说话 · ${CallManager.ttsEngine}"
        CallManager.muted -> "已静音"
        CallManager.status == CallManager.STATUS_LISTENING -> CallManager.stage.ifBlank { "正在听" }
        else -> CallManager.stage.ifBlank { "通话中" }
    }

    CallBackdrop {
        Column(
            Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 20.dp, vertical = 26.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Spacer(Modifier.height(20.dp))
            PersonaAvatar(pid, avatar, name, 116.dp)
            Spacer(Modifier.height(12.dp))
            Text(name, fontSize = 24.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
            Spacer(Modifier.height(4.dp))
            Text(
                String.format(Locale.US, "%02d:%02d", elapsed / 60, elapsed % 60),
                fontSize = 15.sp, color = Color.White.copy(alpha = 0.72f)
            )
            Spacer(Modifier.height(2.dp))
            Text(statusText, fontSize = 13.sp, color = Color.White.copy(alpha = 0.78f))
            Spacer(Modifier.height(2.dp))
            Text(
                "语音输出：" + CallManager.ttsEngine,
                fontSize = 11.sp, color = Color.White.copy(alpha = 0.5f)
            )
            Spacer(Modifier.height(12.dp))

            // 可操作提示：权限未开 / MiniMax Key 不足或失败 / 其它错误
            val bannerText = CallManager.errorText.ifBlank { permTip }
            val needMic = CallManager.status == CallManager.STATUS_NO_PERMISSION ||
                permTip.isNotBlank() ||
                bannerText.contains("麦克风") ||
                bannerText.contains("权限")
            val needMiniMax = bannerText.contains("MiniMax") || bannerText.contains("Key")
            if (bannerText.isNotBlank()) {
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                        .background(Color(0xFFFFB74D).copy(alpha = 0.14f))
                        .padding(horizontal = 10.dp, vertical = 8.dp)
                ) {
                    Text(bannerText, fontSize = 12.sp, color = Color(0xFFFFD180))
                    if (needMic) {
                        Spacer(Modifier.height(8.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            CallBannerButton("去授权") { onGrantMic() }
                            CallBannerButton("系统设置") { onOpenMicSettings() }
                        }
                    }
                    if (needMiniMax) {
                        Spacer(Modifier.height(8.dp))
                        Column {
                            CallBannerButton("去填 MiniMax Key") { onOpenMiniMaxSettings() }
                            Spacer(Modifier.height(4.dp))
                            Text(
                                "不填也能通话，自动用系统语音",
                                fontSize = 11.sp, color = Color.White.copy(alpha = 0.65f)
                            )
                        }
                    }
                    if (!needMic && !needMiniMax) {
                        Spacer(Modifier.height(6.dp))
                        CallBannerButton("知道了") { CallManager.clearError() }
                    }
                }
                Spacer(Modifier.height(10.dp))
            }

            // 双字幕（含实时识别中的文字）
            val listState = rememberLazyListState()
            val count = CallManager.captions.size
            val partial = CallManager.partialText
            LaunchedEffect(count, partial) {
                if (count > 0) runCatching { listState.scrollToItem(count - 1) }
            }
            Box(
                Modifier.fillMaxWidth().weight(1f)
                    .clip(RoundedCornerShape(16.dp))
                    .background(Color.White.copy(alpha = 0.06f))
            ) {
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize().padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    itemsIndexed(CallManager.captions) { _, c ->
                        Row(Modifier.fillMaxWidth()) {
                            Text(
                                if (c.speaker == 0) "我" else name,
                                fontSize = 10.sp, fontWeight = FontWeight.Bold,
                                color = if (c.speaker == 0) Color.White.copy(alpha = 0.55f)
                                else Color(0xFF8FD6A8),
                                modifier = Modifier.width(52.dp),
                                maxLines = 1, overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                c.text, fontSize = 14.sp,
                                color = Color.White.copy(alpha = 0.92f),
                                modifier = Modifier.weight(1f)
                            )
                        }
                    }
                    if (partial.isNotBlank()) {
                        item {
                            Row(Modifier.fillMaxWidth()) {
                                Text(
                                    "我", fontSize = 10.sp, fontWeight = FontWeight.Bold,
                                    color = Color.White.copy(alpha = 0.55f),
                                    modifier = Modifier.width(52.dp)
                                )
                                Text(
                                    partial + "…", fontSize = 14.sp,
                                    color = Color.White.copy(alpha = 0.6f),
                                    modifier = Modifier.weight(1f)
                                )
                            }
                        }
                    }
                }
            }

            Spacer(Modifier.height(14.dp))
            Row(
                Modifier.fillMaxWidth().padding(bottom = 16.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically
            ) {
                CallControl(
                    label = if (CallManager.muted) "取消静音" else "静音",
                    bg = Color.White.copy(alpha = 0.14f)
                ) { CallManager.toggleMute() }
                CallRoundButton("挂断", Color(0xFFE54242)) { onEnd() }
                CallControl(
                    label = "最小化",
                    bg = Color.White.copy(alpha = 0.14f)
                ) { onMinimize() }
            }
        }
    }
}

@Composable
private fun CallBannerButton(label: String, onClick: () -> Unit) {
    Box(
        Modifier.clip(RoundedCornerShape(8.dp))
            .background(Color.White.copy(alpha = 0.16f))
            .clickable { onClick() }
            .padding(horizontal = 10.dp, vertical = 5.dp)
    ) {
        Text(label, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
    }
}

@Composable
private fun CallControl(label: String, bg: Color, onClick: () -> Unit) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier.size(56.dp).clip(CircleShape).background(bg).clickable { onClick() },
            contentAlignment = Alignment.Center
        ) {
            Text(label.take(1), fontSize = 18.sp, color = Color.White, fontWeight = FontWeight.SemiBold)
        }
        Spacer(Modifier.height(6.dp))
        Text(label, fontSize = 11.sp, color = Color.White.copy(alpha = 0.75f))
    }
}
