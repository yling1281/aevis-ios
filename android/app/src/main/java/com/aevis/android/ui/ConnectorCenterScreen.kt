package com.aevis.android.ui

import android.Manifest
import android.content.Intent
import android.graphics.Bitmap
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.aevis.android.R
import com.aevis.android.core.HealthCenter
import com.aevis.android.core.HongguoClient
import com.aevis.android.core.NeteaseAuth
import com.aevis.android.core.ProactiveService
import com.aevis.android.core.ReplyNotifier
import com.aevis.android.core.XiaomiCloud
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext

/**
 * 连接器中心（2026-12-31 / Android 2.0.11，路由 `connector`，对齐 iOS ConnectorCenterView）。
 *
 * 三块：
 *   1. 主动感知：真实读写 [ProactiveService] 的开关（关掉后前台服务停、TA 不再主动找你）；
 *   2. 已接入的账号：米家账号（云端，扫码登录 → 设备列表 → MIoT 属性读写）、网易云音乐（走现有登录弹窗）、红果短剧（进现有页面）；
 *   3. 系统权限：通知与推送、权限控制（进现有页面）。
 * 暂不可连接的（手环/运动健康、蓝牙、短信通讯录邮件、日历提醒照片）置灰写明，不做假开关。
 */
@Composable
fun ConnectorCenterScreen(onBack: () -> Unit, onOpenPage: (String) -> Unit) {
    BackHandler { onBack() }
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    var page by remember { mutableStateOf("") }

    var proactive by remember { mutableStateOf(runCatching { ProactiveService.isOn(ctx) }.getOrDefault(false)) }
    var notifOn by remember { mutableStateOf(ReplyNotifier.enabled(ctx)) }
    var neteaseIn by remember { mutableStateOf(NeteaseAuth.loggedIn(ctx)) }
    var neteaseName by remember { mutableStateOf(NeteaseAuth.nickName(ctx)) }
    var hongguoIn by remember { mutableStateOf(false) }
    var xiaomiIn by remember { mutableStateOf(XiaomiCloud.isLoggedIn(ctx)) }
    var hongguoNote by remember { mutableStateOf("") }
    var neteaseDialog by remember { mutableStateOf(false) }
    var neteaseLogoutAsk by remember { mutableStateOf(false) }
    // 2.0.12：健康数据（Health Connect）入口副标题与回到列表后的刷新计数
    var healthNote by remember { mutableStateOf("读取本机健康数据（只读）") }
    var healthTick by remember { mutableIntStateOf(0) }

    if (page == "xiaomi") {
        XiaomiCloudScreen(onBack = { page = "" }, onAccountChanged = { xiaomiIn = XiaomiCloud.isLoggedIn(ctx) })
        return
    }
    if (page == "health") {
        HealthConnectScreen(onBack = { page = ""; healthTick += 1 })
        return
    }

    // 2.0.12：健康数据入口副标题（Health Connect 可用性 / 已授权项数；不含任何健康数值）
    LaunchedEffect(healthTick) {
        healthNote = withContext(Dispatchers.IO) {
            runCatching { HealthCenter.listNote(ctx) }.getOrDefault("读取本机健康数据（只读）")
        }
    }

    val notifPerm = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        notifOn = ReplyNotifier.enabled(ctx)
        proactive = runCatching { ProactiveService.isOn(ctx) }.getOrDefault(proactive)
    }

    fun refreshLocal() {
        proactive = runCatching { ProactiveService.isOn(ctx) }.getOrDefault(proactive)
        notifOn = ReplyNotifier.enabled(ctx)
        neteaseIn = NeteaseAuth.loggedIn(ctx)
        neteaseName = NeteaseAuth.nickName(ctx)
        xiaomiIn = XiaomiCloud.isLoggedIn(ctx)
        healthTick += 1
    }

    LaunchedEffect(Unit) {
        val hg = withContext(Dispatchers.IO) { runCatching { HongguoClient.isLoggedIn() to "" }.getOrElse { false to (it.message ?: "") } }
        hongguoIn = hg.first
        if (!hg.first && hg.second.isNotBlank()) hongguoNote = "红果登录态检查失败：${hg.second.take(60)}"
    }

    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) refreshLocal()
        }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }

    fun applyProactive(on: Boolean) {
        runCatching { ProactiveService.setOn(ctx, on) }.onFailure {
            Toast.makeText(ctx, "设置失败：${it.message ?: "未知错误"}", Toast.LENGTH_SHORT).show()
        }
        proactive = runCatching { ProactiveService.isOn(ctx) }.getOrDefault(on)
        if (on && !ReplyNotifier.enabled(ctx)) {
            if (Build.VERSION.SDK_INT >= 33) {
                runCatching { notifPerm.launch(Manifest.permission.POST_NOTIFICATIONS) }
            } else {
                runCatching {
                    ctx.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(Settings.EXTRA_APP_PACKAGE, ctx.packageName))
                }
            }
        }
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding()) {
        SubPageHeader(title = "连接器中心", onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = V2.gutter)) {
            Spacer(Modifier.height(6.dp))

            // ---------- 主动感知 ----------
            V2Card(modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("主动感知", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                        Spacer(Modifier.height(3.dp))
                        Text(
                            if (proactive) "已开启：TA 会在合适的时候主动来找你" else "已关闭：TA 不会主动找你",
                            fontSize = V2.micro, color = ink.copy(alpha = 0.5f)
                        )
                    }
                    Spacer(Modifier.width(10.dp))
                    Switch(checked = proactive, onCheckedChange = { applyProactive(it) })
                }
                if (proactive && !notifOn) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "系统通知还没允许：主动感知的后台通知可能不显示。去「通知与推送」里打开通知权限。",
                        fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp
                    )
                }
            }

            // ---------- 账号 ----------
            HubGroup("账号")
            V2Card(modifier = Modifier.fillMaxWidth(), pad = 6.dp) {
                HubRow(
                    R.drawable.ic_cloud_off, "米家账号（云端）",
                    if (xiaomiIn) "已登录 · 点击管理云端设备与属性" else "未登录 · 扫码登录后读取米家设备",
                    onClick = { page = "xiaomi" }
                )
                HubSep()
                HubRow(
                    R.drawable.ic_row_music, "网易云音乐",
                    if (neteaseIn) "已登录" + (if (neteaseName.isNotBlank()) "：$neteaseName" else "") + " · 点击可退出" else "未登录 · 点击登录",
                    onClick = { if (neteaseIn) neteaseLogoutAsk = true else neteaseDialog = true }
                )
                HubSep()
                HubRow(
                    R.drawable.ic_play, "红果短剧",
                    if (hongguoIn) "已登录 · 点击进入红果短剧" else "未登录 · 进入红果短剧页登录",
                    onClick = { onOpenPage("hongguo") }
                )
                if (hongguoNote.isNotBlank()) {
                    Text(hongguoNote, fontSize = V2.micro, color = V2.alert, modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp))
                }
            }

            // ---------- 系统权限 ----------
            HubGroup("系统权限")
            V2Card(modifier = Modifier.fillMaxWidth(), pad = 6.dp) {
                HubRow(
                    R.drawable.ic_set_bell, "通知与推送",
                    if (notifOn) "系统通知已允许 · 提示音、横幅等设置" else "系统通知未允许 · 点击去开启",
                    onClick = { onOpenPage("notify") }
                )
                HubSep()
                HubRow(
                    R.drawable.ic_set_shield, "权限与隐私",
                    "通知、相机、麦克风、无障碍等系统权限",
                    onClick = { onOpenPage("permission") }
                )
            }

            // ---------- 健康数据（2.0.12）----------
            HubGroup("健康")
            V2Card(modifier = Modifier.fillMaxWidth(), pad = 6.dp) {
                HubRow(
                    R.drawable.ic_row_chart, "健康数据",
                    healthNote,
                    onClick = { page = "health" }
                )
            }

            // ---------- 暂不可连接 ----------
            HubGroup("暂不可连接")
            V2Card(modifier = Modifier.fillMaxWidth(), pad = 6.dp) {
                HubRow(R.drawable.ic_row_chart, "手环 / 手表直连", "小米运动健康 / 华为健康云端同步暂未接入 · 本机记录请用上方「健康数据」", onClick = null)
                HubSep()
                HubRow(R.drawable.ic_row_bolt, "蓝牙设备", "尚未接入 · 需扫描配对", onClick = null)
                HubSep()
                HubRow(R.drawable.ic_login_mail, "信息 / 通讯录 / 邮件", "尚未接入", onClick = null)
                HubSep()
                HubRow(R.drawable.ic_diary, "日历 / 提醒事项 / 照片", "尚未接入", onClick = null)
            }

            Spacer(Modifier.height(14.dp))
            Text(
                "米家云端控制走小米账号协议，凭据只保存在本机加密存储，不经过 Aevis 服务器。各型号设备的属性编号（siid / piid）不同，以设备返回为准。\n\n健康数据来自手机上的 Android Health Connect，Aevis 只读不写、不上传，也不直接连接手环 / 手表。",
                fontSize = V2.micro, color = ink.copy(alpha = 0.4f), lineHeight = 17.sp,
                modifier = Modifier.padding(horizontal = 4.dp)
            )
            Spacer(Modifier.height(96.dp))
        }
    }

    if (neteaseDialog) {
        NeteaseLoginDialog(
            onClose = { neteaseDialog = false; refreshLocal() },
            onDone = { neteaseDialog = false; refreshLocal() }
        )
    }
    if (neteaseLogoutAsk) {
        AlertDialog(
            onDismissRequest = { neteaseLogoutAsk = false },
            title = { Text("退出网易云音乐？") },
            text = { Text("只清除本机保存的网易云登录凭据，不会影响其他账号，也不会删除歌单或收藏。") },
            confirmButton = {
                TextButton(onClick = {
                    runCatching { NeteaseAuth.logout(ctx) }
                    neteaseLogoutAsk = false
                    refreshLocal()
                }) { Text("退出登录", color = V2.alert) }
            },
            dismissButton = { TextButton(onClick = { neteaseLogoutAsk = false }) { Text("取消") } }
        )
    }
}

// =====================================================================================
// 米家云端：账号页
// =====================================================================================

@Composable
private fun XiaomiCloudScreen(onBack: () -> Unit, onAccountChanged: () -> Unit = {}) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    var acc by remember { mutableStateOf(XiaomiCloud.load(ctx)) }
    var showQr by remember { mutableStateOf(false) }
    var detail by remember { mutableStateOf<XiaomiCloud.Device?>(null) }
    var devices by remember { mutableStateOf<List<XiaomiCloud.Device>>(emptyList()) }
    var homeCount by remember { mutableIntStateOf(0) }
    var skipped by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(false) }
    var err by remember { mutableStateOf("") }
    var loadedAt by remember { mutableStateOf("") }
    var reload by remember { mutableIntStateOf(0) }
    var askLogout by remember { mutableStateOf(false) }
    var aiOn by remember { mutableStateOf(XiaomiCloud.aiControlEnabled(ctx)) }

    BackHandler { onBack() }

    if (showQr) {
        XiaomiQrLoginScreen(
            onClose = { showQr = false },
            onLoggedIn = { a ->
                showQr = false
                acc = a
                reload += 1
                onAccountChanged()
            }
        )
        return
    }

    val cur = acc
    if (cur != null && detail != null) {
        XiaomiDevicePanel(a = cur, device = detail!!, onBack = { detail = null })
        return
    }

    LaunchedEffect(cur?.userId, reload) {
        val a = cur ?: return@LaunchedEffect
        loading = true
        err = ""
        try {
            val dl = runInterruptible(Dispatchers.IO) { XiaomiCloud.devices(a) }
            devices = dl.devices
            homeCount = dl.homes.size
            skipped = dl.skippedHomes
            loadedAt = java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault()).format(java.util.Date())
            if (dl.skippedHomes > 0 && dl.devices.isEmpty()) err = "有 ${dl.skippedHomes} 个家庭的设备列表没取到，可能在别处退出了登录或网络异常"
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            err = e.message ?: "网络错误"
        }
        loading = false
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding()) {
        SubPageHeader(title = "米家账号（云端）", onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = V2.gutter)) {
            Spacer(Modifier.height(6.dp))

            if (cur == null) {
                V2Card(modifier = Modifier.fillMaxWidth()) {
                    Text("用米家 App 扫码登录小米账号", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "登录后，Aevis 直接向小米云端读取你的家庭与设备列表；你可以按设备的 MIoT 属性编号读写属性、执行动作。\n\n凭据只保存在本机加密存储里，不经过 Aevis 服务器；可随时在本页退出登录清除。",
                        fontSize = V2.sub, color = ink.copy(alpha = 0.6f), lineHeight = 20.sp
                    )
                    Spacer(Modifier.height(16.dp))
                    ConnectorAction("扫码登录", primary = true, modifier = Modifier.fillMaxWidth()) { showQr = true }
                }
            } else {
                V2Card(modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(cur.name.ifBlank { "小米账号" }, fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                            Spacer(Modifier.height(3.dp))
                            Text("UID ${cur.userId}", fontSize = V2.micro, color = ink.copy(alpha = 0.5f))
                            Spacer(Modifier.height(3.dp))
                            Text(
                                "家庭 $homeCount 个 · 设备 ${devices.size} 台" + (if (loadedAt.isNotBlank()) " · 上次同步 $loadedAt" else ""),
                                fontSize = V2.micro, color = ink.copy(alpha = 0.5f)
                            )
                        }
                        if (loading) CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
                    }
                    Spacer(Modifier.height(12.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        ConnectorAction("刷新设备", primary = true, enabled = !loading) { reload += 1 }
                        ConnectorAction("退出登录", primary = false, enabled = !loading) { askLogout = true }
                    }
                }

                Spacer(Modifier.height(10.dp))
                V2Card(modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("允许 AI 控制米家设备", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                            Spacer(Modifier.height(3.dp))
                            Text(
                                if (aiOn) "聊天时 AI 可查看设备、读/写属性和执行动作（每次操作都会在屏幕上提示）"
                                else "已关闭：AI 不会收到米家工具，也无法读写米家设备",
                                fontSize = V2.micro, color = ink.copy(alpha = 0.5f), lineHeight = 17.sp
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        Switch(checked = aiOn, onCheckedChange = { v ->
                            aiOn = v
                            XiaomiCloud.setAiControlEnabled(ctx, v)
                        })
                    }
                }

                Spacer(Modifier.height(12.dp))

                if (err.isNotBlank()) {
                    V2Card(modifier = Modifier.fillMaxWidth()) {
                        Text("没能读到设备列表", fontSize = V2.sub, fontWeight = FontWeight.SemiBold, color = V2.alert)
                        Spacer(Modifier.height(4.dp))
                        Text(err, fontSize = V2.micro, color = ink.copy(alpha = 0.6f), lineHeight = 17.sp)
                        Spacer(Modifier.height(6.dp))
                        Text("如果提示登录失效或 HTTP 401/403，请退出登录后重新扫码。", fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
                    }
                    Spacer(Modifier.height(10.dp))
                }

                if (!loading && err.isBlank() && devices.isEmpty()) {
                    V2Card(modifier = Modifier.fillMaxWidth()) {
                        Text("这个米家账号下没有找到设备（家庭 $homeCount 个）。", fontSize = V2.sub, color = ink.copy(alpha = 0.6f))
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    devices.forEach { d ->
                        V2Card(modifier = Modifier.fillMaxWidth().tapable { detail = d }) {
                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                Text(d.name, fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink, modifier = Modifier.weight(1f), maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    if (d.isOnline) "在线" else "离线",
                                    fontSize = V2.micro, fontWeight = FontWeight.Medium,
                                    color = if (d.isOnline) Color(0xFF2E9E5B) else ink.copy(alpha = 0.4f)
                                )
                            }
                            Spacer(Modifier.height(3.dp))
                            Text(
                                "型号 ${d.model.ifBlank { "未知" }}" +
                                    (if (d.homeName.isNotBlank()) " · ${d.homeName}" else "") +
                                    (if (d.roomName.isNotBlank()) " · ${d.roomName}" else ""),
                                fontSize = V2.micro, color = ink.copy(alpha = 0.5f)
                            )
                            if (d.localip.isNotBlank()) {
                                Spacer(Modifier.height(2.dp))
                                Text("局域网 IP ${d.localip}", fontSize = V2.micro, color = ink.copy(alpha = 0.4f))
                            }
                        }
                    }
                }

                if (devices.isNotEmpty()) {
                    Spacer(Modifier.height(12.dp))
                    Text(
                        "点设备卡片可读写它的 MIoT 属性。属性编号（siid / piid）因型号而异，不确定时请查设备对应型号的 MIoT 规范。",
                        fontSize = V2.micro, color = ink.copy(alpha = 0.42f), lineHeight = 17.sp,
                        modifier = Modifier.padding(horizontal = 4.dp)
                    )
                }
            }
            Spacer(Modifier.height(96.dp))
        }
    }

    if (askLogout) {
        AlertDialog(
            onDismissRequest = { askLogout = false },
            title = { Text("退出米家账号？") },
            text = { Text("会清除本机保存的小米登录凭据，Aevis 将不能再读取或控制你的米家设备。不会影响米家 App 本身。") },
            confirmButton = {
                TextButton(onClick = {
                    runCatching { XiaomiCloud.logout(ctx) }
                    askLogout = false
                    acc = null
                    devices = emptyList()
                    homeCount = 0
                    skipped = 0
                    err = ""
                    loadedAt = ""
                    onAccountChanged()
                }) { Text("退出登录", color = V2.alert) }
            },
            dismissButton = { TextButton(onClick = { askLogout = false }) { Text("取消") } }
        )
    }
}

// =====================================================================================
// 米家云端：单设备属性读写面板
// =====================================================================================

@Composable
private fun XiaomiDevicePanel(a: XiaomiCloud.Account, device: XiaomiCloud.Device, onBack: () -> Unit) {
    BackHandler { onBack() }
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()
    var siid by remember { mutableStateOf("") }
    var piid by remember { mutableStateOf("") }
    var writeText by remember { mutableStateOf("") }
    var result by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var lastWasError by remember { mutableStateOf(false) }

    fun doRead() {
        val s = siid.trim().toIntOrNull()
        val p = piid.trim().toIntOrNull()
        if (s == null || p == null || s < 0 || p < 0) { result = "请先填写 siid 和 piid（非负整数）"; lastWasError = true; return }
        if (busy) return
        if (!device.isOnline) { result = "设备「${device.name}」当前离线，读不到属性。"; lastWasError = true; return }
        scope.launch {
            busy = true; result = ""; lastWasError = false
            val (text, bad) = try {
                runInterruptible(Dispatchers.IO) {
                    val r = XiaomiCloud.getProps(a, device.did, s, p)
                    if (r.code == 0) "属性 ($s,$p) = ${XiaomiCloud.describeValue(r.value)}" to false
                    else "读取失败：${r.message}" to true
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                ("读取失败：${e.message ?: "网络错误"}" to true)
            }
            result = text; lastWasError = bad; busy = false
        }
    }

    fun doWrite() {
        val s = siid.trim().toIntOrNull()
        val p = piid.trim().toIntOrNull()
        if (s == null || p == null || s < 0 || p < 0) { result = "请先填写 siid 和 piid（非负整数）"; lastWasError = true; return }
        if (writeText.trim().isEmpty()) { result = "请填写要写入的值（如 true / false / 数字 / 文本）"; lastWasError = true; return }
        if (busy) return
        if (!device.isOnline) { result = "设备「${device.name}」当前离线，无法写入属性。"; lastWasError = true; return }
        val v = parsePropValue(writeText)
        scope.launch {
            busy = true; result = ""; lastWasError = false
            val (text, bad) = try {
                runInterruptible(Dispatchers.IO) {
                    val r = XiaomiCloud.setProp(a, device.did, s, p, v)
                    if (r.code == 0) "已写入：属性 ($s,$p) = ${XiaomiCloud.describeValue(v)}" to false
                    else "写入失败：${r.message}" to true
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                ("写入失败：${e.message ?: "网络错误"}" to true)
            }
            result = text; lastWasError = bad; busy = false
        }
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding()) {
        SubPageHeader(title = device.name, onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = V2.gutter)) {
            Spacer(Modifier.height(6.dp))
            V2Card(modifier = Modifier.fillMaxWidth()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("设备信息", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink, modifier = Modifier.weight(1f))
                    Text(if (device.isOnline) "在线" else "离线", fontSize = V2.micro, fontWeight = FontWeight.Medium, color = if (device.isOnline) Color(0xFF2E9E5B) else ink.copy(alpha = 0.4f))
                }
                Spacer(Modifier.height(8.dp))
                ConnectorInfoLine("型号", device.model.ifBlank { "未知" })
                ConnectorInfoLine("家庭 / 房间", (device.homeName.ifBlank { "—" }) + (if (device.roomName.isNotBlank()) " / ${device.roomName}" else ""))
                ConnectorInfoLine("Did", device.did)
                if (device.localip.isNotBlank()) ConnectorInfoLine("局域网 IP", device.localip)
            }

            Spacer(Modifier.height(10.dp))
            V2Card(modifier = Modifier.fillMaxWidth()) {
                Text("读 / 写属性", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                Spacer(Modifier.height(4.dp))
                Text("按 MIoT 规范填 siid（服务）和 piid（属性）。不同型号的属性编号不一样，例如开关类常见 siid=2、piid=1；请以你的设备型号为准。", fontSize = V2.micro, color = ink.copy(alpha = 0.5f), lineHeight = 17.sp)
                Spacer(Modifier.height(12.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ConnectorField("siid", siid, { siid = it.filter { c -> c.isDigit() }.take(4) }, Modifier.weight(1f), "如 2")
                    ConnectorField("piid", piid, { piid = it.filter { c -> c.isDigit() }.take(4) }, Modifier.weight(1f), "如 1")
                }
                Spacer(Modifier.height(10.dp))
                ConnectorField("写入值（仅写入时使用）", writeText, { writeText = it }, Modifier.fillMaxWidth(), "true / false / 数字 / 文本")
                Spacer(Modifier.height(14.dp))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ConnectorAction("读取属性", primary = true, enabled = !busy) { doRead() }
                    ConnectorAction("写入属性", primary = false, enabled = !busy) { doWrite() }
                    if (busy) CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))
                }
                if (result.isNotBlank()) {
                    Spacer(Modifier.height(12.dp))
                    Box(
                        Modifier.fillMaxWidth().clip(squircle(12.dp))
                            .background((if (lastWasError) V2.alert else V2.accent).copy(alpha = 0.08f))
                            .padding(horizontal = 12.dp, vertical = 10.dp)
                    ) {
                        Text(result, fontSize = V2.sub, color = if (lastWasError) V2.alert else ink, lineHeight = 20.sp)
                    }
                }
            }

            Spacer(Modifier.height(12.dp))
            Text(
                "写属性和执行动作会真实改变设备状态；设备和云端不支持时会把小米返回的错误原因显示在上面。",
                fontSize = V2.micro, color = ink.copy(alpha = 0.42f), lineHeight = 17.sp, modifier = Modifier.padding(horizontal = 4.dp)
            )
            Spacer(Modifier.height(96.dp))
        }
    }
}

@Composable
private fun ConnectorInfoLine(label: String, value: String) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(Modifier.fillMaxWidth().padding(vertical = 3.dp)) {
        Text(label, fontSize = V2.micro, color = ink.copy(alpha = 0.45f), modifier = Modifier.width(88.dp))
        Text(value, fontSize = V2.micro, color = ink.copy(alpha = 0.8f), modifier = Modifier.weight(1f))
    }
}

private fun parsePropValue(raw: String): Any {
    val s = raw.trim()
    return when {
        s.equals("true", true) -> true
        s.equals("false", true) -> false
        s.toLongOrNull() != null -> s.toLong()
        s.toDoubleOrNull() != null -> s.toDouble()
        else -> s
    }
}

// =====================================================================================
// 米家云端：扫码登录
// =====================================================================================

@Composable
private fun XiaomiQrLoginScreen(onClose: () -> Unit, onLoggedIn: (XiaomiCloud.Account) -> Unit) {
    BackHandler { onClose() }
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()
    var job by remember { mutableStateOf<Job?>(null) }
    var phase by remember { mutableStateOf("starting") }
    var qrBmp by remember { mutableStateOf<Bitmap?>(null) }
    var message by remember { mutableStateOf("正在获取登录二维码…") }
    var attempt by remember { mutableIntStateOf(0) }

    LaunchedEffect(attempt) {
        job?.cancel()
        phase = "starting"; qrBmp = null; message = "正在获取登录二维码…"
        job = scope.launch {
            try {
                val ticket = withContext(Dispatchers.IO) { XiaomiCloud.fetchLoginTicket() }
                val bmp = withContext(Dispatchers.Default) { makeQrBitmap(ticket.loginUrl) }
                if (bmp == null) { phase = "failed"; message = "二维码生成失败，请点击重试"; return@launch }
                qrBmp = bmp
                phase = "waiting"
                message = "请用米家 App 扫一扫，并在手机上确认登录"
                val deadline = System.currentTimeMillis() + ticket.timeoutSeconds * 1000L
                while (isActive && System.currentTimeMillis() < deadline) {
                    val grant = try {
                        runInterruptible(Dispatchers.IO) { XiaomiCloud.pollOnce(ticket) }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        null
                    }
                    if (grant != null) {
                        phase = "exchanging"
                        message = "已确认，正在获取登录凭据…"
                        val acc = withContext(Dispatchers.IO) { XiaomiCloud.exchange(grant.location, grant.userId, grant.ssecurity) }
                        XiaomiCloud.save(ctx, acc)
                        phase = "success"
                        message = "登录成功"
                        delay(500)
                        onLoggedIn(acc)
                        return@launch
                    }
                    if (!isActive) return@launch
                    delay(250)
                }
                if (phase == "waiting") { phase = "expired"; message = "二维码已过期，请点击刷新重新获取" }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                phase = "failed"
                message = e.message ?: "登录失败，请重试"
            }
        }
    }

    DisposableEffect(Unit) {
        onDispose { job?.cancel() }
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding()) {
        SubPageHeader(title = "米家扫码登录", onBack = onClose)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = V2.gutter), horizontalAlignment = Alignment.CenterHorizontally) {
            Spacer(Modifier.height(10.dp))
            V2Card(modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                    Box(
                        Modifier.size(260.dp).clip(squircle(16.dp)).background(Color.White),
                        contentAlignment = Alignment.Center
                    ) {
                        when (phase) {
                            "starting" -> CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp)
                            "waiting", "exchanging", "success" -> {
                                val b = qrBmp
                                if (b != null) {
                                    Image(bitmap = b.asImageBitmap(), contentDescription = "米家登录二维码", modifier = Modifier.fillMaxSize().padding(14.dp))
                                } else CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp)
                            }
                            "expired" -> Text("二维码已过期", fontSize = V2.sub, color = Color(0xFF6B7183))
                            else -> Text("二维码获取失败", fontSize = V2.sub, color = Color(0xFF6B7183))
                        }
                        if (phase == "exchanging" || phase == "success") {
                            Box(Modifier.fillMaxSize().background(Color.White.copy(alpha = 0.86f)), contentAlignment = Alignment.Center) {
                                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                    if (phase == "exchanging") CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp, modifier = Modifier.size(26.dp))
                                    Spacer(Modifier.height(10.dp))
                                    Text(if (phase == "success") "登录成功" else "正在登录…", fontSize = V2.sub, color = Color(0xFF1C2231), fontWeight = FontWeight.Medium)
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(16.dp))
                    Text(message, fontSize = V2.sub, color = if (phase == "failed" || phase == "expired") V2.alert else ink.copy(alpha = 0.75f), lineHeight = 20.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    Spacer(Modifier.height(6.dp))
                    Text(
                        if (phase == "waiting") "二维码仅用于本次小米账号登录；确认后返回本页即可。" else "",
                        fontSize = V2.micro, color = ink.copy(alpha = 0.45f), lineHeight = 17.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center
                    )
                    if (phase == "failed" || phase == "expired") {
                        Spacer(Modifier.height(14.dp))
                        ConnectorAction("刷新二维码", primary = true) { attempt += 1 }
                    } else if (phase == "waiting") {
                        Spacer(Modifier.height(14.dp))
                        ConnectorAction("换一张二维码", primary = false) { attempt += 1 }
                    }
                }
            }
            Spacer(Modifier.height(12.dp))
            Text(
                "提示：请用手机上的米家 App 扫码（同一部手机可先保存截图再在米家扫一扫里从相册识别）。扫码登录与云端读写走公开的小米账号协议，凭据只保存在本机。",
                fontSize = V2.micro, color = ink.copy(alpha = 0.42f), lineHeight = 17.sp, modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp)
            )
            Spacer(Modifier.height(96.dp))
        }
    }
}

private fun makeQrBitmap(text: String, size: Int = 640): Bitmap? = runCatching {
    val hints: Map<com.google.zxing.EncodeHintType, Any> = mapOf(
        com.google.zxing.EncodeHintType.MARGIN to 1,
        com.google.zxing.EncodeHintType.CHARACTER_SET to "UTF-8"
    )
    val m = com.google.zxing.qrcode.QRCodeWriter().encode(text, com.google.zxing.BarcodeFormat.QR_CODE, size, size, hints)
    val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
    val px = IntArray(size * size)
    for (y in 0 until size) {
        for (x in 0 until size) {
            px[y * size + x] = if (m.get(x, y)) android.graphics.Color.BLACK else android.graphics.Color.WHITE
        }
    }
    bmp.setPixels(px, 0, size, 0, 0, size, size)
    bmp
}.getOrNull()

// =====================================================================================
// 小控件
// =====================================================================================

@Composable
private fun ConnectorAction(text: String, primary: Boolean, modifier: Modifier = Modifier, enabled: Boolean = true, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        modifier
            .clip(squircle(12.dp))
            .background(if (primary) V2.accent.copy(alpha = if (enabled) 1f else 0.4f) else ink.copy(alpha = 0.06f))
            .then(if (enabled) Modifier.tapable { onClick() } else Modifier)
            .padding(horizontal = 18.dp, vertical = 11.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text,
            color = if (primary) Color.White else ink.copy(alpha = if (enabled) 0.85f else 0.35f),
            fontSize = 13.5.sp, fontWeight = FontWeight.Medium, maxLines = 1
        )
    }
}

@Composable
private fun ConnectorField(label: String, value: String, onChange: (String) -> Unit, modifier: Modifier = Modifier, hint: String = "") {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(modifier) {
        Text(label, fontSize = V2.micro, color = ink.copy(alpha = 0.5f), modifier = Modifier.padding(start = 2.dp, bottom = 5.dp))
        Box(
            Modifier.fillMaxWidth().clip(squircle(10.dp)).background(ink.copy(alpha = 0.05f))
                .padding(horizontal = 12.dp, vertical = 10.dp)
        ) {
            if (value.isEmpty() && hint.isNotEmpty()) Text(hint, fontSize = 14.sp, color = ink.copy(alpha = 0.3f))
            BasicTextField(
                value = value, onValueChange = onChange, singleLine = true,
                textStyle = TextStyle(fontSize = 14.sp, color = ink),
                modifier = Modifier.fillMaxWidth()
            )
        }
    }
}
