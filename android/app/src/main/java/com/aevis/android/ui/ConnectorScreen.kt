package com.aevis.android.ui

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 连接器（2027-01-02，路由 `connectorbind`，对齐 iOS `Views/ConnectorView.swift`）。
 *
 * 服务端代理的小米生态绑定页（规格 docs/CONNECTOR-MI-SPEC.md §10），两张卡互相独立：
 * - **米家**：扫码绑定（零密码）。二维码本地画（zxing，与 ConnectorCenterScreen 同一套），
 *   2 秒轮询 waiting / scanned / confirmed / expired 四态；confirmed 后拉设备列表多选
 *   勾 AI 白名单（勾选变化即整表 POST whitelist，失败回滚）。已绑定态：userId 打码 +
 *   白名单勾选 + 解绑（确认弹窗）。
 * - **Zepp Life（原小米运动）**：账密绑定（该云无任何免密/扫码通道）；成功后加载近 7 天
 *   步数/睡眠/静息心率 + 解绑。
 *
 * 小米/Zepp 凭据只存服务端，手机上不落地；AI 控制由服务端在聊天 tools 里执行，
 * 本页只管绑定、白名单与解绑。
 */
@Composable
fun ConnectorScreen(onBack: () -> Unit) {
    BackHandler { onBack() }
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()

    var status by remember { mutableStateOf(Api.ConnectorStatus()) }
    var loadingStatus by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf("") }

    // ---------- 卡1 米家 ----------
    var miPhase by remember { mutableStateOf("idle") }   // idle/starting/waiting/scanned/confirmed/expired
    var qrBmp by remember { mutableStateOf<Bitmap?>(null) }
    var pollToken by remember { mutableStateOf("") }
    var secondsLeft by remember { mutableIntStateOf(0) }
    var miDevices by remember { mutableStateOf<List<Api.MiDevice>>(emptyList()) }
    var miBusy by remember { mutableStateOf(false) }
    var miError by remember { mutableStateOf("") }
    var askMiUnbind by remember { mutableStateOf(false) }

    // ---------- 卡2 Zepp Life ----------
    var zeppAccount by remember { mutableStateOf("") }
    var zeppPassword by remember { mutableStateOf("") }
    var zeppBusy by remember { mutableStateOf(false) }
    var zeppDays by remember { mutableStateOf<List<Api.ZeppDay>>(emptyList()) }
    var zeppError by remember { mutableStateOf("") }
    var askZeppUnbind by remember { mutableStateOf(false) }

    fun loadStatus() {
        loadingStatus = true
        errorText = ""
        scope.launch {
            val s = Api.connectorStatus()
            if (s != null) {
                status = s
                if (s.miBound) {
                    miBusy = true
                    miDevices = Api.miDevices()
                    miBusy = false
                }
                if (s.zeppBound) zeppDays = Api.zeppHealth(7)
            } else {
                errorText = "读取绑定状态失败，检查一下网络再试"
            }
            loadingStatus = false
        }
    }

    LaunchedEffect(Unit) { loadStatus() }

    // 出码：qr/start → 本地画码 → 进入 waiting
    fun startMiQr() {
        miError = ""
        miPhase = "starting"
        scope.launch {
            val s = Api.miQrStart()
            if (s.ok) {
                qrBmp = withContext(Dispatchers.Default) { makeConnectorQrBitmap(s.qrUrl) }
                pollToken = s.pollToken
                secondsLeft = s.expiresIn.coerceAtLeast(30)
                miPhase = "waiting"
            } else {
                miPhase = "idle"
                miError = s.msg
            }
        }
    }

    // 倒计时 + 2 秒轮询，直到 confirmed / expired / 用户取消
    LaunchedEffect(pollToken) {
        if (pollToken.isBlank()) return@LaunchedEffect
        while (miPhase == "waiting" || miPhase == "scanned") {
            delay(1000)
            if (secondsLeft <= 0) { miPhase = "expired"; break }
            secondsLeft -= 1
            if (secondsLeft % 2 == 0) {
                val r = Api.miQrPoll(pollToken)
                when (r.state) {
                    "scanned" -> miPhase = "scanned"
                    "expired" -> { miPhase = "expired"; break }
                    "confirmed" -> {
                        miPhase = "confirmed"
                        miBusy = true
                        miDevices = Api.miDevices()
                        miBusy = false
                        val s = Api.connectorStatus()
                        if (s != null) status = s
                        break
                    }
                    else -> Unit
                }
            }
        }
    }

    fun toggleWhitelist(d: Api.MiDevice) {
        val idx = miDevices.indexOfFirst { it.did == d.did }
        if (idx < 0) return
        val newDevice = miDevices[idx].copy(allowed = !miDevices[idx].allowed)
        miDevices = miDevices.toMutableList().also { it[idx] = newDevice }
        val dids = miDevices.filter { it.allowed }.map { it.did }
        scope.launch {
            val ok = Api.miWhitelist(dids)
            if (!ok) {
                // 回滚勾选，别让 UI 和服务端说两套话
                val back = miDevices.indexOfFirst { it.did == d.did }
                if (back >= 0) {
                    miDevices = miDevices.toMutableList().also {
                        it[back] = it[back].copy(allowed = !it[back].allowed)
                    }
                }
                miError = "白名单保存失败，检查一下网络再试"
            }
        }
    }

    fun unbindMi() {
        miError = ""
        scope.launch {
            if (Api.miUnbind()) {
                miDevices = emptyList()
                status = status.copy(miBound = false)
                miPhase = "idle"
                pollToken = ""
            } else {
                miError = "解绑失败，检查一下网络再试"
            }
        }
    }

    fun bindZepp() {
        zeppError = ""
        zeppBusy = true
        scope.launch {
            val err = Api.zeppBind(zeppAccount.trim(), zeppPassword)
            if (err.isBlank()) {
                zeppPassword = ""
                status = status.copy(zeppBound = true)
                zeppDays = Api.zeppHealth(7)
            } else {
                zeppError = err
            }
            zeppBusy = false
        }
    }

    fun unbindZepp() {
        zeppError = ""
        scope.launch {
            if (Api.zeppUnbind()) {
                zeppDays = emptyList()
                status = status.copy(zeppBound = false)
            } else {
                zeppError = "解绑失败，检查一下网络再试"
            }
        }
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding()) {
        SubPageHeader(title = "连接器", subtitle = "米家 · 运动健康", onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = V2.gutter)) {
            Spacer(Modifier.height(6.dp))
            Text(
                "绑定小米生态账号，让 AI 能控制你的米家设备、读懂你的手环健康数据。凭据只保存在 Aevis 服务端，手机上不落地；可随时解绑。",
                fontSize = V2.micro, color = ink.copy(alpha = 0.55f), lineHeight = 17.sp
            )
            if (loadingStatus) {
                Spacer(Modifier.height(8.dp))
                Text("正在读取绑定状态…", fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
            }
            if (errorText.isNotBlank()) {
                Spacer(Modifier.height(8.dp))
                Text(errorText, fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp)
            }

            // ---------- 卡1 米家 ----------
            Spacer(Modifier.height(12.dp))
            ConnectorCardLabel(icon = "🏠", title = "米家", bound = status.miBound)
            V2Card(modifier = Modifier.fillMaxWidth()) {
                when (miPhase) {
                    "waiting", "scanned", "expired" -> ConnectorQrBody(
                        phase = miPhase, qrBmp = qrBmp, secondsLeft = secondsLeft,
                        onRestart = { startMiQr() }, onCancel = { miPhase = "idle"; pollToken = "" }
                    )
                    "confirmed" -> ConnectorConfirmedBody(
                        devices = miDevices, busy = miBusy, onToggle = { toggleWhitelist(it) },
                        onDone = { miPhase = "idle"; loadStatus() }
                    )
                    else -> if (status.miBound && miPhase == "idle") {
                        ConnectorBoundMiBody(
                            userId = status.miUserId, devices = miDevices, busy = miBusy,
                            error = miError, onToggle = { toggleWhitelist(it) },
                            onRefresh = {
                                miBusy = true
                                scope.launch { miDevices = Api.miDevices(); miBusy = false }
                            },
                            onUnbind = { askMiUnbind = true }
                        )
                    } else {
                        ConnectorUnboundMiBody(
                            starting = miPhase == "starting", error = miError,
                            onStart = { startMiQr() }
                        )
                    }
                }
            }

            // ---------- 卡2 Zepp Life ----------
            Spacer(Modifier.height(12.dp))
            ConnectorCardLabel(icon = "🚶", title = "小米运动健康", bound = status.zeppBound)
            V2Card(modifier = Modifier.fillMaxWidth()) {
                if (status.zeppBound) {
                    ConnectorBoundZeppBody(
                        account = status.zeppAccount, days = zeppDays, error = zeppError,
                        onUnbind = { askZeppUnbind = true }
                    )
                } else {
                    ConnectorUnboundZeppBody(
                        account = zeppAccount, onAccount = { zeppAccount = it },
                        password = zeppPassword, onPassword = { zeppPassword = it },
                        busy = zeppBusy, error = zeppError, onBind = { bindZepp() }
                    )
                }
            }

            Spacer(Modifier.height(96.dp))
        }
    }

    if (askMiUnbind) {
        AlertDialog(
            onDismissRequest = { askMiUnbind = false },
            title = { Text("解绑米家账号？") },
            text = { Text("服务端会删除保存的小米凭据与设备白名单，AI 将无法再控制米家设备。") },
            confirmButton = {
                TextButton(onClick = { askMiUnbind = false; unbindMi() }) {
                    Text("解绑", color = V2.alert)
                }
            },
            dismissButton = { TextButton(onClick = { askMiUnbind = false }) { Text("取消") } }
        )
    }
    if (askZeppUnbind) {
        AlertDialog(
            onDismissRequest = { askZeppUnbind = false },
            title = { Text("解绑 Zepp Life 账号？") },
            text = { Text("服务端会删除保存的 Zepp 凭据，健康数据将不再同步。") },
            confirmButton = {
                TextButton(onClick = { askZeppUnbind = false; unbindZepp() }) {
                    Text("解绑", color = V2.alert)
                }
            },
            dismissButton = { TextButton(onClick = { askZeppUnbind = false }) { Text("取消") } }
        )
    }
}

// =====================================================================================
// 卡片内容块
// =====================================================================================

@Composable
private fun ConnectorCardLabel(icon: String, title: String, bound: Boolean) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(Modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.size(26.dp).clip(squircle(8.dp))
                .background(V2.accent.copy(alpha = 0.12f)),
            contentAlignment = Alignment.Center
        ) { Text(icon, fontSize = 13.sp) }
        Spacer(Modifier.width(8.dp))
        Text(title, fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
        Spacer(Modifier.weight(1f))
        if (bound) Text("已绑定", fontSize = V2.micro, fontWeight = FontWeight.Medium, color = V2.accent)
    }
}

/// 未绑定米家：说明 + 「扫码绑定米家」
@Composable
private fun ConnectorUnboundMiBody(starting: Boolean, error: String, onStart: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column {
        Text(
            "用米家 App / 小米手机相机 / 微信扫一扫，确认后自动绑定。全程不需要输入小米账号密码。",
            fontSize = V2.micro, color = ink.copy(alpha = 0.55f), lineHeight = 17.sp
        )
        Spacer(Modifier.height(10.dp))
        ConnectorAction(
            if (starting) "正在出码…" else "扫码绑定米家",
            primary = true, enabled = !starting, onClick = onStart
        )
        if (error.isNotBlank()) {
            Spacer(Modifier.height(8.dp))
            Text(error, fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp)
        }
    }
}

/// 扫码态：大码 + 说明 + 倒计时/状态行
@Composable
private fun ConnectorQrBody(
    phase: String, qrBmp: Bitmap?, secondsLeft: Int,
    onRestart: () -> Unit, onCancel: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
        if (phase == "expired") {
            Text("二维码已过期", fontSize = V2.sub, fontWeight = FontWeight.Medium, color = ink)
            Spacer(Modifier.height(10.dp))
            ConnectorAction("重新出码", primary = true, onClick = onRestart)
        } else {
            Box(
                Modifier.size(220.dp).clip(squircle(16.dp)).background(Color.White)
                    .border(1.dp, V2.cardStroke, squircle(16.dp)),
                contentAlignment = Alignment.Center
            ) {
                if (qrBmp != null) {
                    Image(
                        bitmap = qrBmp.asImageBitmap(), contentDescription = "米家绑定二维码",
                        modifier = Modifier.size(196.dp)
                    )
                } else {
                    Text("二维码生成中…", fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
                }
            }
            Spacer(Modifier.height(10.dp))
            Text(
                "用米家 App / 小米手机相机 / 微信扫一扫，确认后自动绑定",
                fontSize = V2.micro, color = ink.copy(alpha = 0.55f), lineHeight = 17.sp,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center
            )
            Spacer(Modifier.height(6.dp))
            if (phase == "scanned") {
                Text("已扫码，请在手机上确认", fontSize = V2.sub, fontWeight = FontWeight.SemiBold, color = V2.accent)
            } else {
                Text("二维码剩余 $secondsLeft 秒", fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
            }
            Spacer(Modifier.height(8.dp))
            ConnectorAction("取消", primary = false, onClick = onCancel)
        }
    }
}

/// 绑定成功：设备多选勾 AI 白名单
@Composable
private fun ConnectorConfirmedBody(
    devices: List<Api.MiDevice>, busy: Boolean,
    onToggle: (Api.MiDevice) -> Unit, onDone: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column {
        Text("绑定成功！勾选允许 AI 控制的设备：", fontSize = V2.sub, fontWeight = FontWeight.SemiBold, color = ink)
        Spacer(Modifier.height(8.dp))
        if (devices.isEmpty() && !busy) {
            Text(
                "没有读到设备。如果设备在共享家庭里，可能是该家庭没有开放给第三方。",
                fontSize = V2.micro, color = ink.copy(alpha = 0.5f), lineHeight = 17.sp
            )
        } else if (busy) {
            Text("正在读取设备…", fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
        }
        devices.forEach { ConnectorDeviceRow(it, onToggle) }
        Spacer(Modifier.height(10.dp))
        ConnectorAction("完成", primary = true, onClick = onDone)
    }
}

/// 已绑定米家：账号打码 + 白名单勾选 + 刷新 / 解绑
@Composable
private fun ConnectorBoundMiBody(
    userId: String, devices: List<Api.MiDevice>, busy: Boolean, error: String,
    onToggle: (Api.MiDevice) -> Unit, onRefresh: () -> Unit, onUnbind: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column {
        Text("绑定账号：${maskConnectorId(userId)}", fontSize = V2.micro, color = ink.copy(alpha = 0.55f))
        Spacer(Modifier.height(8.dp))
        if (devices.isEmpty()) {
            Text(
                if (busy) "正在读取设备…" else "没有读到设备。如果设备在共享家庭里，可能是该家庭没有开放给第三方。",
                fontSize = V2.micro, color = ink.copy(alpha = 0.5f), lineHeight = 17.sp
            )
        }
        devices.forEach { ConnectorDeviceRow(it, onToggle) }
        if (error.isNotBlank()) {
            Spacer(Modifier.height(6.dp))
            Text(error, fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp)
        }
        Spacer(Modifier.height(10.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
            Box(Modifier.weight(1f)) {
                ConnectorAction(if (busy) "同步中…" else "刷新设备", primary = false, enabled = !busy, onClick = onRefresh)
            }
            Box(Modifier.weight(1f)) {
                ConnectorAction("解绑", primary = false, danger = true, onClick = onUnbind)
            }
        }
    }
}

/// 单行设备：名称 + 白名单勾选（勾选变化即整表 POST whitelist）
@Composable
private fun ConnectorDeviceRow(d: Api.MiDevice, onToggle: (Api.MiDevice) -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth()
            .clip(squircle(10.dp))
            .tapable { onToggle(d) }
            .padding(horizontal = 4.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            Modifier.size(20.dp).clip(androidx.compose.foundation.shape.CircleShape)
                .background(if (d.allowed) V2.accent else ink.copy(alpha = 0.06f))
                .border(1.dp, if (d.allowed) V2.accent else ink.copy(alpha = 0.18f),
                    androidx.compose.foundation.shape.CircleShape),
            contentAlignment = Alignment.Center
        ) {
            if (d.allowed) Text("✓", fontSize = 12.sp, color = Color.White, fontWeight = FontWeight.Bold)
        }
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(d.name, fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = ink, maxLines = 1)
            if (d.model.isNotBlank()) {
                Text(d.model, fontSize = V2.micro, color = ink.copy(alpha = 0.45f), maxLines = 1)
            }
        }
    }
}

/// Zepp 未绑定：说明 + 账号/密码 + 绑定
@Composable
private fun ConnectorUnboundZeppBody(
    account: String, onAccount: (String) -> Unit,
    password: String, onPassword: (String) -> Unit,
    busy: Boolean, error: String, onBind: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column {
        Text(
            "需使用 Zepp Life（原小米运动）App 同步手环数据；账号密码将加密存储在服务端，仅用于连接 Zepp 云，可随时解绑。",
            fontSize = V2.micro, color = ink.copy(alpha = 0.55f), lineHeight = 17.sp
        )
        Spacer(Modifier.height(10.dp))
        ConnectorField("手机号或邮箱（Zepp Life 账号）", account, onAccount)
        Spacer(Modifier.height(8.dp))
        ConnectorField("Zepp Life 密码", password, onPassword, isPassword = true)
        Spacer(Modifier.height(10.dp))
        ConnectorAction(
            if (busy) "绑定中…" else "绑定",
            primary = true, enabled = !busy && account.isNotBlank() && password.isNotBlank(),
            onClick = onBind
        )
        if (error.isNotBlank()) {
            Spacer(Modifier.height(8.dp))
            Text(error, fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp)
        }
    }
}

/// Zepp 已绑定：账号打码 + 近 7 天数据 + 解绑
@Composable
private fun ConnectorBoundZeppBody(
    account: String, days: List<Api.ZeppDay>, error: String, onUnbind: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column {
        Text("绑定账号：${maskConnectorId(account)}", fontSize = V2.micro, color = ink.copy(alpha = 0.55f))
        Spacer(Modifier.height(8.dp))
        if (days.isEmpty()) {
            Text(
                "暂无健康数据。请确认手环已在 Zepp Life App 里同步。",
                fontSize = V2.micro, color = ink.copy(alpha = 0.5f), lineHeight = 17.sp
            )
        } else {
            Column(
                Modifier.fillMaxWidth().clip(squircle(10.dp))
                    .background(V2.accent.copy(alpha = 0.06f)).padding(10.dp)
            ) {
                days.forEach { day ->
                    Row(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
                        Text(day.date, fontSize = 12.sp, color = ink, modifier = Modifier.weight(1.1f))
                        Text("${day.steps} 步", fontSize = 12.sp, color = ink.copy(alpha = 0.65f),
                            modifier = Modifier.weight(0.8f))
                        Text(String.format("睡眠 %.1fh", day.sleepHours), fontSize = 12.sp,
                            color = ink.copy(alpha = 0.65f), modifier = Modifier.weight(0.8f))
                        Text(if (day.restingHr > 0) "静息 ${day.restingHr}" else "—",
                            fontSize = 12.sp, color = ink.copy(alpha = 0.65f),
                            modifier = Modifier.weight(0.7f))
                    }
                }
            }
        }
        if (error.isNotBlank()) {
            Spacer(Modifier.height(6.dp))
            Text(error, fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp)
        }
        Spacer(Modifier.height(10.dp))
        ConnectorAction("解绑", primary = false, danger = true, onClick = onUnbind)
    }
}

// =====================================================================================
// 小控件 / 工具（ConnectorCenterScreen.kt 里的 ConnectorAction 是 private，这里按同样式另写）
// =====================================================================================

@Composable
private fun ConnectorAction(
    text: String, primary: Boolean,
    modifier: Modifier = Modifier, enabled: Boolean = true, danger: Boolean = false,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val bg = when {
        !enabled -> ink.copy(alpha = 0.06f)
        danger -> V2.alert.copy(alpha = 0.12f)
        primary -> V2.accentDeep
        else -> ink.copy(alpha = 0.06f)
    }
    val fg = when {
        !enabled -> ink.copy(alpha = 0.35f)
        danger -> V2.alert.copy(alpha = 0.85f)
        primary -> Color.White
        else -> ink.copy(alpha = 0.85f)
    }
    Box(
        modifier
            .fillMaxWidth()
            .clip(squircle(12.dp))
            .background(bg)
            .then(if (enabled) Modifier.tapable { onClick() } else Modifier)
            .padding(horizontal = 18.dp, vertical = 11.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(text, color = fg, fontSize = 13.5.sp, fontWeight = FontWeight.Medium, maxLines = 1)
    }
}

@Composable
private fun ConnectorField(
    label: String, value: String, onChange: (String) -> Unit,
    modifier: Modifier = Modifier, isPassword: Boolean = false
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(modifier.fillMaxWidth()) {
        Text(label, fontSize = V2.micro, color = ink.copy(alpha = 0.5f), modifier = Modifier.padding(start = 2.dp, bottom = 5.dp))
        Box(
            Modifier.fillMaxWidth().clip(squircle(10.dp)).background(ink.copy(alpha = 0.05f))
                .padding(horizontal = 12.dp, vertical = 10.dp)
        ) {
            BasicTextField(
                value = value, onValueChange = onChange, singleLine = true,
                visualTransformation = if (isPassword) PasswordVisualTransformation()
                else androidx.compose.ui.text.input.VisualTransformation.None,
                textStyle = TextStyle(fontSize = 14.sp, color = ink),
                modifier = Modifier.fillMaxWidth()
            )
        }
    }
}

/** 账号 / userId 打码：保留首尾各 2 位，中间换 *（短的整串打码）。 */
private fun maskConnectorId(raw: String): String {
    val s = raw.trim()
    if (s.isEmpty()) return "—"
    if (s.length <= 4) return "*".repeat(s.length)
    return s.take(2) + "*".repeat(s.length - 4) + s.takeLast(2)
}

/** 本地画二维码（zxing，与 ConnectorCenterScreen.makeQrBitmap 同一套实现；那边是 private 所以这里另写）。 */
private fun makeConnectorQrBitmap(text: String, size: Int = 640): Bitmap? = runCatching {
    val hints: Map<com.google.zxing.EncodeHintType, Any> = mapOf(
        com.google.zxing.EncodeHintType.MARGIN to 1,
        com.google.zxing.EncodeHintType.CHARACTER_SET to "UTF-8"
    )
    val m = com.google.zxing.qrcode.QRCodeWriter().encode(
        text, com.google.zxing.BarcodeFormat.QR_CODE, size, size, hints)
    val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
    val px = IntArray(size * size)
    for (y in 0 until size) for (x in 0 until size) {
        px[y * size + x] = if (m.get(x, y)) android.graphics.Color.BLACK else android.graphics.Color.WHITE
    }
    bmp.setPixels(px, 0, size, 0, 0, size, size)
    bmp
}.getOrNull()
