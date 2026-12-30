package com.aevis.android.ui

import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.aevis.android.core.HealthCenter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 健康数据（2026-12-31 / Android 2.0.12，连接器中心 → 健康数据）。
 *
 * 只读本机 Android Health Connect：
 *   - 本页必须由用户主动点「授权读取健康数据」，在系统 Health Connect 授权页逐项允许后才读取；
 *   - 只申请 READ_* 只读权限，不写健康数据、不申请后台/历史读取、不直接连手环手表、不做云端同步；
 *   - 页面数据只在本机内存展示，不缓存、不上传；
 *   - AI 工具开关（允许 AI 读取健康数据）只在有已授权权限时出现，关闭后聊天不再下发健康工具。
 */
@Composable
internal fun HealthConnectScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface

    var status by remember { mutableStateOf(HealthCenter.sdkStatus(ctx)) }
    var granted by remember { mutableStateOf<Set<String>>(emptySet()) }
    var snap by remember { mutableStateOf<HealthCenter.Snapshot?>(null) }
    var loading by remember { mutableStateOf(false) }
    var err by remember { mutableStateOf("") }
    var deniedNote by remember { mutableStateOf("") }
    var aiOn by remember { mutableStateOf(HealthCenter.aiControlEnabled(ctx)) }
    var tick by remember { mutableIntStateOf(0) }
    var updatedAt by remember { mutableStateOf("") }

    BackHandler { onBack() }

    val permLauncher = rememberLauncherForActivityResult(PermissionController.createRequestPermissionResultContract()) { res ->
        // 系统授权页返回的是已允许的权限集合；之后统一以 permissionController.getGrantedPermissions() 为准再刷新一次。
        val allowed = res.filter { it in HealthCenter.READ_PERMISSIONS }.toSet()
        if (allowed.isEmpty()) {
            deniedNote = "没有获得任何授权，Aevis 读不到健康数据。要开启请再点「授权读取健康数据」，在系统页面逐项允许；也可以稍后到 Health Connect 应用里为本应用开启。"
        } else {
            deniedNote = ""
        }
        tick += 1
    }

    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e -> if (e == Lifecycle.Event.ON_RESUME) tick += 1 }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }

    LaunchedEffect(tick) {
        loading = true
        err = ""
        try {
            val st = withContext(Dispatchers.IO) { HealthCenter.sdkStatus(ctx) }
            status = st
            if (st != HealthConnectClient.SDK_AVAILABLE) {
                granted = emptySet()
                snap = null
                loading = false
                return@LaunchedEffect
            }
            val g = withContext(Dispatchers.IO) {
                runCatching { runBlockingGranted(ctx) }.getOrDefault(emptySet())
            }.filter { it in HealthCenter.READ_PERMISSIONS }.toSet()
            granted = g
            // 授权页返回后以真实授权列表为准：只要还有任一已允许的项，就不算「被拒绝」。
            if (g.isNotEmpty()) deniedNote = ""
            if (g.isEmpty()) {
                snap = null
                loading = false
                return@LaunchedEffect
            }
            val s = try {
                withContext(Dispatchers.IO) { HealthCenter.snapshot(ctx) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                err = "读取健康数据出错：${(e.message ?: e.javaClass.simpleName).take(80)}"
                null
            }
            snap = s
            if (s != null) {
                updatedAt = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date())
            }
        } finally {
            loading = false
        }
    }

    fun askPermissions() {
        if (status != HealthConnectClient.SDK_AVAILABLE) return
        runCatching { permLauncher.launch(HealthCenter.READ_PERMISSIONS) }.onFailure {
            deniedNote = "打不开系统授权页：${it.message ?: "未知错误"}。请确认 Health Connect 已安装并启用后重试。"
        }
    }

    fun openHealthConnectManage() {
        val i = runCatching { HealthConnectClient.getHealthConnectManageDataIntent(ctx.applicationContext) }.getOrNull()
        if (i != null) {
            runCatching { ctx.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.onFailure {
                Toast.makeText(ctx, "没能打开 Health Connect，请到系统设置里手动打开", Toast.LENGTH_SHORT).show()
            }
        } else {
            Toast.makeText(ctx, "没能打开 Health Connect，请到系统设置里手动打开", Toast.LENGTH_SHORT).show()
        }
    }

    fun openStore() {
        val pkg = "com.google.android.apps.healthdata"
        val market = Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$pkg")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val web = Intent(Intent.ACTION_VIEW, Uri.parse("https://play.google.com/store/apps/details?id=$pkg")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val ok = runCatching { ctx.startActivity(market) }.isSuccess || runCatching { ctx.startActivity(web) }.isSuccess
        if (!ok) Toast.makeText(ctx, "没能打开应用商店，请手动搜索 Health Connect", Toast.LENGTH_SHORT).show()
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding()) {
        SubPageHeader(title = "健康数据", onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = V2.gutter)) {
            Spacer(Modifier.height(6.dp))

            if (status != HealthConnectClient.SDK_AVAILABLE) {
                // ---------- 本机没有可用的 Health Connect ----------
                V2Card(modifier = Modifier.fillMaxWidth()) {
                    Text("本机没有可用的 Health Connect", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                    Spacer(Modifier.height(8.dp))
                    Text(
                        if (status == HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED)
                            "Aevis 通过 Android Health Connect 读取本机健康数据，但系统里的 Health Connect（或健康数据模块）需要更新。请先把它更新到最新版，再回来授权。"
                        else "Aevis 通过 Android Health Connect 读取本机健康数据。当前设备上找不到可用的 Health Connect（或系统自带的健康数据模块）。请先安装并登录 Health Connect，或到系统设置里检查「健康 / Health Connect」是否已启用，再回来授权。",
                        fontSize = V2.sub, color = ink.copy(alpha = 0.6f), lineHeight = 20.sp
                    )
                    Spacer(Modifier.height(14.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        HealthAction("去应用商店安装 / 更新", primary = true) { openStore() }
                        HealthAction("重新检查", primary = false) { tick += 1 }
                    }
                }
            } else if (granted.isEmpty()) {
                // ---------- 尚未授权 ----------
                V2Card(modifier = Modifier.fillMaxWidth()) {
                    Text("读取本机健康数据（只读）", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "点下面的按钮后，系统会打开 Health Connect 授权页，逐项询问是否允许 Aevis 读取：\n\n· 步数、距离、活动消耗\n· 心率、静息心率\n· 睡眠、运动记录\n\n只读取、不写入，不申请后台或历史读取，不直接连接手环 / 手表，也不上传到 Aevis 服务器。你可以只允许其中几项。",
                        fontSize = V2.sub, color = ink.copy(alpha = 0.6f), lineHeight = 20.sp
                    )
                    Spacer(Modifier.height(16.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        HealthAction("授权读取健康数据", primary = true) { askPermissions() }
                        if (loading) CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))
                    }
                    if (deniedNote.isNotBlank()) {
                        Spacer(Modifier.height(10.dp))
                        Text(deniedNote, fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp)
                    }
                }
            } else {
                // ---------- 已授权：授权状态卡 ----------
                V2Card(modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                if (granted.containsAll(HealthCenter.READ_PERMISSIONS)) "已授权 · 只读本机健康数据"
                                else "已部分授权（${granted.size} / ${HealthCenter.READ_PERMISSIONS.size} 项）",
                                fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink
                            )
                            Spacer(Modifier.height(3.dp))
                            Text(
                                "来自手机 Health Connect" + (if (updatedAt.isNotBlank()) " · 上次读取 $updatedAt" else ""),
                                fontSize = V2.micro, color = ink.copy(alpha = 0.5f)
                            )
                        }
                        if (loading) CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
                    }
                    Spacer(Modifier.height(10.dp))
                    for ((perm, label) in HealthCenter.PERMISSION_LABELS) {
                        val ok = perm in granted
                        Row(Modifier.fillMaxWidth().padding(vertical = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(label, fontSize = V2.sub, color = ink.copy(alpha = if (ok) 0.85f else 0.45f), modifier = Modifier.weight(1f))
                            Text(if (ok) "已允许" else "未允许", fontSize = V2.micro, color = if (ok) V2.accent else ink.copy(alpha = 0.4f))
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        HealthAction("刷新数据", primary = true, enabled = !loading) { tick += 1 }
                        if (!granted.containsAll(HealthCenter.READ_PERMISSIONS)) {
                            HealthAction("补充授权", primary = false, enabled = !loading) { askPermissions() }
                        } else {
                            HealthAction("重新授权", primary = false, enabled = !loading) { askPermissions() }
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    HealthAction("在 Health Connect 中管理授权与数据", primary = false, enabled = !loading, modifier = Modifier.fillMaxWidth()) { openHealthConnectManage() }
                    if (deniedNote.isNotBlank()) {
                        Spacer(Modifier.height(10.dp))
                        Text(deniedNote, fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp)
                    }
                }

                // ---------- AI 读取开关 ----------
                Spacer(Modifier.height(10.dp))
                V2Card(modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("允许 AI 读取健康数据", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                            Spacer(Modifier.height(3.dp))
                            Text(
                                if (aiOn) "聊天时 AI 可以读取上面的健康摘要和运动记录（只读；每次调用都会在屏幕上提示）"
                                else "已关闭：AI 不会收到健康数据工具，也读不到你的健康数据",
                                fontSize = V2.micro, color = ink.copy(alpha = 0.5f), lineHeight = 17.sp
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        Switch(checked = aiOn, onCheckedChange = { v ->
                            aiOn = v
                            HealthCenter.setAiControlEnabled(ctx, v)
                        })
                    }
                }

                // ---------- 真实数据 ----------
                Spacer(Modifier.height(10.dp))
                val s = snap
                if (s != null) {
                    V2Card(modifier = Modifier.fillMaxWidth()) {
                        Text("健康摘要", fontSize = V2.body, fontWeight = FontWeight.SemiBold, color = ink)
                        Spacer(Modifier.height(3.dp))
                        Text(
                            "今日自 ${HealthCenter.formatTime(s.dayStart)} 起 · 读取于 ${HealthCenter.formatTime(s.at)}",
                            fontSize = V2.micro, color = ink.copy(alpha = 0.5f)
                        )
                        Spacer(Modifier.height(8.dp))
                        val miss = s.missing
                        HealthInfoRow("步数（今日）", when {
                            "步数" in miss -> "未授权"
                            s.steps != null -> "${s.steps} 步"
                            else -> "今天还没有读到记录"
                        }, muted = "步数" in miss || s.steps == null)
                        HealthInfoRow("距离（今日）", when {
                            "距离" in miss -> "未授权"
                            s.distanceKm != null -> HealthCenter.formatKm(s.distanceKm)
                            else -> "今天还没有读到记录"
                        }, muted = "距离" in miss || s.distanceKm == null)
                        HealthInfoRow("活动消耗（今日）", when {
                            "活动消耗（千卡）" in miss -> "未授权"
                            s.activeKcal != null -> HealthCenter.formatKcal(s.activeKcal)
                            else -> "今天还没有读到记录"
                        }, muted = "活动消耗（千卡）" in miss || s.activeKcal == null)
                        HealthInfoRow("最近心率", when {
                            "心率" in miss -> "未授权"
                            s.heartRate != null -> "${s.heartRate} 次/分" + (if (s.heartRateAt != null) " · ${HealthCenter.formatTime(s.heartRateAt)}" else "")
                            else -> "过去 24 小时没有读到记录"
                        }, muted = "心率" in miss || s.heartRate == null)
                        HealthInfoRow("最近静息心率", when {
                            "静息心率" in miss -> "未授权"
                            s.restingHeartRate != null -> "${s.restingHeartRate} 次/分" + (if (s.restingHeartRateAt != null) " · ${HealthCenter.formatTime(s.restingHeartRateAt)}" else "")
                            else -> "过去 14 天没有读到记录"
                        }, muted = "静息心率" in miss || s.restingHeartRate == null)
                        HealthInfoRow("睡眠（过去 24 小时）", when {
                            "睡眠" in miss -> "未授权"
                            s.sleepMinutes != null -> HealthCenter.formatDuration(s.sleepMinutes) + "（只统计已睡着阶段）"
                            else -> "过去 24 小时没有读到睡眠记录"
                        }, muted = "睡眠" in miss || s.sleepMinutes == null)
                        val w = s.lastWorkout
                        HealthInfoRow("最近运动（近 14 天）", when {
                            "运动记录" in miss -> "未授权"
                            w != null -> "${HealthCenter.exerciseName(w.exerciseType, w.title)} · ${HealthCenter.formatTime(w.start)} 开始 · 约 ${HealthCenter.formatDuration(w.minutes)}"
                            else -> "过去 14 天没有读到运动记录"
                        }, muted = "运动记录" in miss || w == null)
                        if (s.notes.isNotEmpty()) {
                            Spacer(Modifier.height(8.dp))
                            Text(s.notes.joinToString("；"), fontSize = V2.micro, color = V2.alert, lineHeight = 17.sp)
                        }
                        Spacer(Modifier.height(8.dp))
                        Text(
                            "「没有读到记录」表示 Health Connect 里这段时间没有数据，不是 0，也不代表身体没有活动。这里只展示手机记录到的数据，不做医疗判断。",
                            fontSize = V2.micro, color = ink.copy(alpha = 0.42f), lineHeight = 17.sp
                        )
                    }
                } else if (loading) {
                    V2Card(modifier = Modifier.fillMaxWidth()) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            CircularProgressIndicator(color = V2.accent, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(10.dp))
                            Text("正在读取健康数据…", fontSize = V2.sub, color = ink.copy(alpha = 0.6f))
                        }
                    }
                } else if (err.isNotBlank()) {
                    V2Card(modifier = Modifier.fillMaxWidth()) {
                        Text(err, fontSize = V2.sub, color = V2.alert, lineHeight = 20.sp)
                        Spacer(Modifier.height(10.dp))
                        HealthAction("重试", primary = false) { tick += 1 }
                    }
                }
            }

            Spacer(Modifier.height(14.dp))
            Text(
                "数据来自手机上的 Android Health Connect，Aevis 只读不写，也不会上传到 Aevis 服务器。Aevis 不直接连接手环 / 手表；小米运动健康、华为健康等云端同步暂未接入。",
                fontSize = V2.micro, color = ink.copy(alpha = 0.4f), lineHeight = 17.sp,
                modifier = Modifier.padding(horizontal = 4.dp)
            )
            Spacer(Modifier.height(96.dp))
        }
    }
}

/** 读取已授予权限（suspend）。放在 UI 文件里避免在主线程直调 runBlocking。 */
private suspend fun runBlockingGranted(ctx: android.content.Context): Set<String> = HealthCenter.grantedPermissions(ctx)

@Composable
private fun HealthAction(text: String, primary: Boolean, modifier: Modifier = Modifier, enabled: Boolean = true, onClick: () -> Unit) {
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
private fun HealthInfoRow(label: String, value: String, muted: Boolean) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
        Text(label, fontSize = V2.sub, color = ink.copy(alpha = 0.52f), modifier = Modifier.width(122.dp))
        Text(
            value,
            fontSize = V2.sub,
            color = if (muted) ink.copy(alpha = 0.45f) else ink,
            fontWeight = if (muted) FontWeight.Normal else FontWeight.Medium,
            modifier = Modifier.weight(1f)
        )
    }
}
