package com.aevis.android.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.aevis.android.R
import com.aevis.android.core.AeviService
import com.aevis.android.core.ChatPrefs
import com.aevis.android.core.CloudSync
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.MusicOverlayService
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * 通知与推送（路由 `notify`，2026-12-27 新增）。
 *
 * 用户原话：「通知与推送：点击进去结果是通知。」—— 设置页那行之前跳的是 `inbox`（站内信列表），
 * 不是通知设置。现在按行名对齐，放的都是**真会生效**的开关（全部读写 `ChatPrefs` 现役字段）：
 *   1. 系统通知权限：真实读 `NotificationManagerCompat.areNotificationsEnabled()`，
 *      没开就请求权限（Android 13+ `POST_NOTIFICATIONS`）或跳系统通知设置页；
 *   2. 提示音 `soundOn`：收到回复且不在那个会话页时响一声；
 *   3. 新消息弹窗 `msgBanner`：TA 主动找你时顶部弹横幅；
 *   4. 常驻通知 `keepAlive`：切完立刻 `AeviService.apply()` 起/停前台服务。
 * 站内信 / 公告的列表仍在收件箱（`inbox`），本页只留一行「通知中心」入口 + 未读数。
 */
@Composable
fun NotifySettingsScreen(onBack: () -> Unit, onOpenInbox: () -> Unit = {}) {
    BackHandler { onBack() }
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val sec = MaterialTheme.colorScheme.onSurfaceVariant

    var sound by remember { mutableStateOf(ChatPrefs.soundOn) }
    var banner by remember { mutableStateOf(ChatPrefs.msgBanner) }
    var keepAlive by remember { mutableStateOf(ChatPrefs.keepAlive) }
    var musicOverlay by remember { mutableStateOf(MusicOverlayService.enabled) }
    var unread by remember { mutableIntStateOf(0) }
    var sysOn by remember { mutableStateOf(notifyPermissionOn(ctx)) }

    // Android 13+ 请求 POST_NOTIFICATIONS：结果回来重新读系统真实状态（不自己写 true）
    val permLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { sysOn = notifyPermissionOn(ctx) }

    // 从系统通知设置页回来 / 回前台时重新读权限状态
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) sysOn = notifyPermissionOn(ctx)
        }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }

    val syncEpoch = CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch) {
        sysOn = notifyPermissionOn(ctx)
        val u = withContext(Dispatchers.IO) { runCatching { Api.inbox().second }.getOrNull() }
        if (u != null) unread = u
    }

    fun openSystemNotifySettings() {
        runCatching {
            val i = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, ctx.packageName)
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:" + ctx.packageName))
            }
            ctx.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }.onFailure {
            runCatching {
                ctx.startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                        .setData(Uri.parse("package:" + ctx.packageName))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }
        }
    }

    fun fixPermission() {
        if (Build.VERSION.SDK_INT >= 33 && !sysOn) {
            runCatching { permLauncher.launch(Manifest.permission.POST_NOTIFICATIONS) }
        } else {
            openSystemNotifySettings()
        }
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("通知与推送"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(6.dp))

            // ---------- 系统通知权限（真实状态）----------
            if (!sysOn) {
                V2Card(Modifier.padding(horizontal = V2.gutter, vertical = 4.dp), pad = 0.dp) {
                    Row(
                        Modifier.fillMaxWidth().tapable { fixPermission() }
                            .padding(horizontal = V2.gutter, vertical = 13.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                tr("系统通知权限未开启"),
                                fontSize = V2.body, fontWeight = FontWeight.Medium
                            )
                            Spacer(Modifier.height(2.dp))
                            Text(
                                tr("没开的话，通知栏和推送都收不到；点这里去开启"),
                                fontSize = V2.micro, color = V2.alert.copy(alpha = 0.85f)
                            )
                        }
                        Icon(
                            painterResource(R.drawable.ic_chevron_right), null,
                            tint = V2.alert.copy(alpha = 0.7f), modifier = Modifier.size(16.dp)
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
            }

            // ---------- 提醒方式 ----------
            NotifySectionLabel(tr("提醒方式"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                NotifySwitchRow(
                    title = tr("提示音"),
                    sub = tr("收到回复时响一声（正在看这个会话时不响）"),
                    checked = sound,
                    onChange = {
                        sound = it
                        ChatPrefs.soundOn = it
                    }
                )
                NotifyDivider()
                NotifySwitchRow(
                    title = tr("新消息弹窗"),
                    sub = tr("TA 主动找你时，顶部弹一条横幅"),
                    checked = banner,
                    onChange = {
                        banner = it
                        ChatPrefs.msgBanner = it
                    }
                )
                NotifyDivider()
                NotifySwitchRow(
                    title = tr("常驻通知"),
                    sub = tr("通知栏留一条「Aevi 在等你」，点开回 App"),
                    checked = keepAlive,
                    onChange = {
                        keepAlive = it
                        ChatPrefs.keepAlive = it
                        runCatching { AeviService.apply(ctx.applicationContext) }
                    }
                )
                NotifyDivider()
                NotifySwitchRow(
                    title = tr("音乐悬浮窗"),
                    sub = tr("播放时在屏幕上悬一条可拖动的迷你播放条"),
                    checked = musicOverlay,
                    onChange = { on ->
                        if (on) {
                            if (!MusicOverlayService.canDraw(ctx)) {
                                Toast.makeText(ctx, tr("先允许「显示在其他应用上层」"), Toast.LENGTH_SHORT).show()
                                runCatching {
                                    ctx.startActivity(
                                        Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                            Uri.parse("package:" + ctx.packageName))
                                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    )
                                }
                            } else {
                                musicOverlay = MusicOverlayService.start(ctx)
                            }
                        } else {
                            MusicOverlayService.stop(ctx)
                            musicOverlay = false
                        }
                    }
                )
            }

            Spacer(Modifier.height(12.dp))

            // ---------- 系统与收件箱 ----------
            NotifySectionLabel(tr("系统"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                Row(
                    Modifier.fillMaxWidth().tapable { fixPermission() }
                        .padding(horizontal = V2.gutter, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(tr("系统通知权限"), fontSize = V2.body, fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(2.dp))
                        Text(
                            if (sysOn) tr("已开启 · 点这里去系统里改")
                            else tr("未开启 · 点这里去开启"),
                            fontSize = V2.micro,
                            color = if (sysOn) ink.copy(alpha = 0.45f) else V2.alert
                        )
                    }
                    Text(
                        if (sysOn) tr("已开启") else tr("未开启"),
                        fontSize = V2.tiny,
                        color = if (sysOn) sec else V2.alert
                    )
                    Spacer(Modifier.width(6.dp))
                    Icon(
                        painterResource(R.drawable.ic_chevron), null,
                        tint = sec.copy(alpha = 0.42f), modifier = Modifier.size(13.dp)
                    )
                }
                NotifyDivider()
                Row(
                    Modifier.fillMaxWidth().tapable { onOpenInbox() }
                        .padding(horizontal = V2.gutter, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(tr("通知中心"), fontSize = V2.body, fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(2.dp))
                        Text(
                            tr("站内通知、公告与活动消息"),
                            fontSize = V2.micro, color = ink.copy(alpha = 0.45f)
                        )
                    }
                    if (unread > 0) {
                        Text(
                            tr("%d 条未读", unread),
                            fontSize = V2.tiny, color = V2.accent
                        )
                        Spacer(Modifier.width(6.dp))
                    }
                    Icon(
                        painterResource(R.drawable.ic_chevron), null,
                        tint = sec.copy(alpha = 0.42f), modifier = Modifier.size(13.dp)
                    )
                }
            }

            Spacer(Modifier.height(10.dp))
            Text(
                tr("以上开关改完立刻生效。系统通知权限由系统设置控制，App 只负责读取和带你去开启。"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.38f),
                modifier = Modifier.padding(horizontal = V2.gutter)
            )
            Spacer(Modifier.height(28.dp))
        }
    }
}

/** 系统层通知是否允许（App 级）。读不到时按「允许」处理，避免误报红字。*/
private fun notifyPermissionOn(ctx: Context): Boolean = runCatching {
    NotificationManagerCompat.from(ctx).areNotificationsEnabled()
}.getOrDefault(true)

@Composable
private fun NotifySectionLabel(text: String) {
    Text(
        text, fontSize = V2.sub, fontWeight = FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f),
        modifier = Modifier.padding(start = V2.gutter, end = V2.gutter, top = 6.dp, bottom = 8.dp)
    )
}

@Composable
private fun NotifyDivider() {
    Box(
        Modifier.fillMaxWidth().padding(start = V2.gutter).height(0.5.dp)
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.07f))
    )
}

@Composable
private fun NotifySwitchRow(
    title: String,
    sub: String,
    checked: Boolean,
    onChange: (Boolean) -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = V2.body, fontWeight = FontWeight.Medium)
            Spacer(Modifier.height(2.dp))
            Text(sub, fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
        }
        Spacer(Modifier.width(10.dp))
        Switch(checked = checked, onCheckedChange = onChange)
    }
}
