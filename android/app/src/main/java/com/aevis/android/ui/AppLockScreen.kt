package com.aevis.android.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.aevis.android.core.AppLock
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.PersonaLib
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * 锁 App 页面（2026-12-19）：照「已锁定的应用」那套 ——
 * 守护状态（无障碍 / 忽略电池优化 / 自启动 / 后台弹出界面）+ 已锁应用列表（解除）
 * + 选择要锁的应用。真正的拦截在 AevisAccessibilityService + AppLockOverlay。
 */
@Composable
fun AppLockScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var tick by remember { mutableIntStateOf(0) }
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) tick++
        }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }
    val resumeTick = tick
    val accOn = remember(resumeTick) { AppLock.accessibilityOn(ctx) }
    val battOk = remember(resumeTick) { AppLock.batteryIgnored(ctx) }
    var locked by remember { mutableStateOf(AppLock.all(ctx)) }
    LaunchedEffect(resumeTick) { locked = AppLock.all(ctx) }
    var apps by remember { mutableStateOf<List<Pair<String, String>>>(emptyList()) }
    LaunchedEffect(Unit) {
        apps = withContext(Dispatchers.IO) { loadLauncherApps(ctx) }
    }
    val persona = remember { runCatching { PersonaLib.localList().firstOrNull() }.getOrNull() }

    fun go(intent: Intent) {
        runCatching { ctx.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(tr("已锁定的应用"), onBack)
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(horizontal = V2.gutter).padding(bottom = 28.dp)
        ) {
            Spacer(Modifier.height(4.dp))
            Text(tr("守护状态"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                color = V2.textSecondary, modifier = Modifier.padding(start = 4.dp, bottom = 8.dp))
            V2Card(pad = 0.dp) {
                LockStatusRow(
                    tr("强力守护（无障碍）"),
                    tr("只看前台是哪个 App，不给别的、不读屏幕内容。"),
                    if (accOn) tr("已开启") else tr("去开启"), accOn
                ) {
                    go(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                }
                LockDivider()
                LockStatusRow(
                    tr("忽略电池优化"), tr("防止系统把守护服务杀掉"),
                    if (battOk) tr("已开启") else tr("去开启"), battOk
                ) {
                    go(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                }
                LockDivider()
                LockStatusRow(
                    tr("自启动"), tr("建议：允许自启动、允许后台弹出界面、后台高耗电"),
                    tr("去设置"), false
                ) {
                    go(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:" + ctx.packageName)))
                }
                LockDivider()
                LockStatusRow(
                    tr("后台弹出界面"), tr("退回桌面后弹出「接管」提示"),
                    tr("去设置"), false
                ) {
                    go(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                        Uri.parse("package:" + ctx.packageName)))
                }
            }

            Spacer(Modifier.height(16.dp))
            Text(
                tr("当前守护角色：%s（在角色设置里可切）", persona?.name?.ifBlank { "TA" } ?: "TA"),
                fontSize = 11.5.sp, color = V2.hint, modifier = Modifier.padding(start = 4.dp, bottom = 6.dp)
            )
            if (locked.isEmpty()) {
                V2Card(pad = 0.dp) {
                    Text(
                        tr("还没有锁定的应用。在下面选一个 App 锁上，打开它就会自动退出并弹「接管」提示。"),
                        fontSize = 12.5.sp, color = ink.copy(alpha = 0.55f), lineHeight = 19.sp,
                        modifier = Modifier.padding(16.dp)
                    )
                }
            } else {
                V2Card(pad = 0.dp) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Text(tr("已锁 %d 个", locked.size), fontSize = 12.sp, color = V2.textSecondary,
                            modifier = Modifier.weight(1f))
                        Text(tr("全部解除"), fontSize = 12.sp, color = V2.alert,
                            modifier = Modifier.tapable {
                                AppLock.unlockAll(ctx); locked = emptyList()
                            })
                    }
                    locked.forEach { l ->
                        LockDivider()
                        Row(Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(l.name, fontSize = 14.sp, color = ink, fontWeight = FontWeight.SemiBold)
                                Text(tr("被 %s 锁上", l.name.ifBlank { "TA" }), fontSize = 11.5.sp,
                                    color = ink.copy(alpha = 0.5f))
                            }
                            Text(tr("解除"), fontSize = 13.sp, color = V2.accent,
                                modifier = Modifier.tapable {
                                    AppLock.unlock(ctx, l.pkg)
                                    locked = AppLock.all(ctx)
                                })
                        }
                    }
                }
            }

            Spacer(Modifier.height(16.dp))
            Text(tr("选择要锁的 App"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                color = V2.textSecondary, modifier = Modifier.padding(start = 4.dp, bottom = 8.dp))
            V2Card(pad = 0.dp) {
                apps.forEachIndexed { i, (pkg, label) ->
                    if (i > 0) LockDivider()
                    val isLocked = locked.any { it.pkg == pkg }
                    Row(Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Text(label, fontSize = 14.sp, color = ink, modifier = Modifier.weight(1f))
                        Text(if (isLocked) tr("解锁") else tr("锁上"), fontSize = 13.sp,
                            color = if (isLocked) V2.alert else V2.accent,
                            modifier = Modifier.tapable {
                                if (isLocked) {
                                    AppLock.unlock(ctx, pkg)
                                } else {
                                    AppLock.lock(ctx, AppLock.Locked(
                                        pkg = pkg,
                                        pid = persona?.id.orEmpty(),
                                        name = persona?.name?.ifBlank { "TA" } ?: "TA",
                                        avatar = persona?.avatar.orEmpty()
                                    ))
                                }
                                locked = AppLock.all(ctx)
                            })
                    }
                }
            }
        }
    }
}

@Composable
private fun LockStatusRow(
    title: String, sub: String, value: String, on: Boolean, onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(Modifier.fillMaxWidth().tapable { onClick() }
        .padding(horizontal = V2.gutter, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 14.sp, color = ink, fontWeight = FontWeight.SemiBold)
            Text(sub, fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f), lineHeight = 17.sp)
        }
        Spacer(Modifier.width(8.dp))
        Text(value, fontSize = 12.5.sp, color = if (on) V2.accent else V2.textSecondary)
    }
}

@Composable
private fun LockDivider() {
    HorizontalDivider(Modifier.padding(horizontal = V2.gutter), thickness = 0.5.dp,
        color = Color.Black.copy(alpha = 0.06f))
}

private fun loadLauncherApps(ctx: Context): List<Pair<String, String>> = runCatching {
    val pm = ctx.packageManager
    val intent = Intent(Intent.ACTION_MAIN, null).addCategory(Intent.CATEGORY_LAUNCHER)
    @Suppress("DEPRECATION")
    pm.queryIntentActivities(intent, 0)
        .map { it.activityInfo.packageName to it.loadLabel(pm).toString() }
        .filter { it.first != ctx.packageName }
        .distinctBy { it.first }
        .sortedBy { it.second.lowercase() }
}.getOrDefault(emptyList())
