package com.aevis.android.ui

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color as AndroidColor
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.provider.Settings
import android.widget.ImageView
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.aevis.android.core.AppLock
import com.aevis.android.core.ChatPrefs
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.PhoneLocker
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 锁 App 页面（build289 重做）：
 * 顶部「AI 要替你锁手机/锁 APP，需要这几项授权，由你手动打开一次」 +
 * 已锁应用列表（**App 自己的图标 + 名称 + AI 为它单独写好的台词 + 重写这句**） +
 * 选择要锁的 App。真正的拦截在 AevisAccessibilityService + AppLockOverlay。
 */
@Composable
fun AppLockScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()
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
    var aiOn by remember(resumeTick) { mutableStateOf(ChatPrefs.aiControl) }
    val accOn = remember(resumeTick) { AppLock.accessibilityOn(ctx) }
    val adminOn = remember(resumeTick) { PhoneLocker.adminActive(ctx) }
    val battOk = remember(resumeTick) { AppLock.batteryIgnored(ctx) }
    var locked by remember { mutableStateOf(AppLock.all(ctx)) }
    var rewriting by remember { mutableStateOf<String?>(null) }
    var apps by remember { mutableStateOf<List<Pair<String, String>>>(emptyList()) }

    LaunchedEffect(resumeTick) {
        val list = withContext(Dispatchers.IO) { AppLock.all(ctx) }
        locked = list
        // 旧数据没有台词：进页面时补写一次，之后就固定用落盘的那句
        val missing = list.filter { it.line.isBlank() }
        if (missing.isNotEmpty()) {
            withContext(Dispatchers.IO) {
                missing.forEach { runCatching { AppLock.ensureLine(ctx, it) } }
            }
            locked = withContext(Dispatchers.IO) { AppLock.all(ctx) }
        }
    }
    LaunchedEffect(Unit) {
        apps = withContext(Dispatchers.IO) { loadLauncherApps(ctx) }
    }

    fun go(intent: Intent) {
        runCatching { ctx.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    fun regenerate(l: AppLock.Locked) {
        if (rewriting != null) return
        rewriting = l.pkg
        scope.launch(Dispatchers.IO) {
            runCatching { AppLock.ensureLine(ctx, l, force = true) }
            locked = withContext(Dispatchers.IO) { AppLock.all(ctx) }
            rewriting = null
        }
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
            Text(
                tr("AI 要替你锁手机/锁 APP，需要这几项授权，由你手动打开一次。"),
                fontSize = 12.5.sp, color = V2.textSecondary, lineHeight = 19.sp,
                modifier = Modifier.padding(start = 4.dp, bottom = 10.dp)
            )
            Text(tr("手动授权"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                color = V2.textSecondary, modifier = Modifier.padding(start = 4.dp, bottom = 8.dp))
            V2Card(pad = 0.dp) {
                PermRow(
                    tr("AI 操控手机"), tr("打开后，聊天里的 AI 才能调用锁 APP / 锁手机工具"),
                    if (aiOn) tr("已开启") else tr("未开启"), aiOn,
                    switch = aiOn,
                    onSwitch = { want ->
                        aiOn = want
                        ChatPrefs.aiControl = want
                        if (want && !accOn) {
                            android.widget.Toast.makeText(
                                ctx, "再打开下面的无障碍服务，AI 才能真的替你锁 APP",
                                android.widget.Toast.LENGTH_LONG
                            ).show()
                        }
                    }
                ) {
                    go(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                }
                LockDivider()
                PermRow(
                    tr("无障碍服务（锁 APP）"), tr("识别被锁 App 打开、退回桌面并弹接管窗"),
                    if (accOn) tr("已授权") else tr("未授权 · 去开启"), accOn
                ) {
                    go(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                }
                LockDivider()
                PermRow(
                    tr("设备管理员（锁手机）"), tr("只需「强制锁屏」一项权限，让 AI 真能锁住手机"),
                    if (adminOn) tr("已授权") else tr("未授权 · 去授权"), adminOn
                ) {
                    if (!adminOn) PhoneLocker.requestAdmin(ctx)
                }
                LockDivider()
                PermRow(
                    tr("忽略电池优化"), tr("防止系统把守护服务杀掉"),
                    if (battOk) tr("已授权") else tr("未授权 · 去开启"), battOk
                ) {
                    go(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                }
                LockDivider()
                LockStatusRow(
                    tr("自启动 / 后台弹出界面"), tr("建议允许自启动与后台弹出界面，保证接管窗能弹出"),
                    tr("去设置"), false
                ) {
                    go(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:" + ctx.packageName)))
                }
            }

            Spacer(Modifier.height(16.dp))
            Text(tr("已锁定的 App"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                color = V2.textSecondary, modifier = Modifier.padding(start = 4.dp, bottom = 8.dp))
            if (locked.isEmpty()) {
                V2Card(pad = 0.dp) {
                    Text(
                        tr("还没有锁定的应用。在下面选一个 App 锁上，打开它就会自动退出，并显示它自己的图标和 AI 单独写好的台词。"),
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
                        val appLabel = l.name.ifBlank { l.pkg }
                        Column(Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 12.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                AppIcon(l.pkg, appLabel, 40.dp)
                                Spacer(Modifier.width(10.dp))
                                Column(Modifier.weight(1f)) {
                                    Text(appLabel, fontSize = 14.sp, color = ink,
                                        fontWeight = FontWeight.SemiBold)
                                    Text(tr("%s 的专属接管台词", appLabel), fontSize = 11.sp,
                                        color = V2.hint)
                                }
                                Text(tr("解除"), fontSize = 13.sp, color = V2.alert,
                                    modifier = Modifier.tapable {
                                        AppLock.unlock(ctx, l.pkg)
                                        locked = AppLock.all(ctx)
                                    })
                            }
                            Spacer(Modifier.height(8.dp))
                            Text(
                                l.line.ifBlank { tr("AI 正在为它写台词…") },
                                fontSize = 12.5.sp, color = ink.copy(alpha = 0.78f), lineHeight = 18.sp
                            )
                            Spacer(Modifier.height(6.dp))
                            Text(
                                if (rewriting == l.pkg) tr("重写中…") else tr("重写这句"),
                                fontSize = 12.sp, fontWeight = FontWeight.Medium,
                                color = if (rewriting == l.pkg) V2.hint else V2.accent,
                                modifier = Modifier.tapable(enabled = rewriting == null) {
                                    regenerate(l)
                                }
                            )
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
                    Row(Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        AppIcon(pkg, label, 36.dp)
                        Spacer(Modifier.width(10.dp))
                        Text(label, fontSize = 14.sp, color = ink, modifier = Modifier.weight(1f))
                        Text(if (isLocked) tr("解锁") else tr("锁上"), fontSize = 13.sp,
                            color = if (isLocked) V2.alert else V2.accent,
                            modifier = Modifier.tapable {
                                if (isLocked) {
                                    AppLock.unlock(ctx, pkg)
                                } else {
                                    // name 存 App 自己的名字；解锁台词由 AI 单独写、单独落盘
                                    val item = AppLock.Locked(pkg = pkg, name = label)
                                    AppLock.lock(ctx, item)
                                    scope.launch(Dispatchers.IO) {
                                        runCatching { AppLock.ensureLine(ctx, item, force = true) }
                                        locked = withContext(Dispatchers.IO) { AppLock.all(ctx) }
                                    }
                                }
                                locked = AppLock.all(ctx)
                            })
                    }
                }
            }
        }
    }
}

/** 被锁 App 自己的启动图标；取不到时显示名称首字圆形占位。*/
@Composable
private fun AppIcon(pkg: String, label: String, size: Dp) {
    Box(
        Modifier.size(size).clip(squircle(11.dp)).background(Color(0xFFEAEDF4)),
        contentAlignment = Alignment.Center
    ) {
        AndroidView(
            modifier = Modifier.fillMaxSize(),
            factory = { c -> ImageView(c).apply { scaleType = ImageView.ScaleType.CENTER_CROP } },
            update = { iv ->
                val d = runCatching { iv.context.packageManager.getApplicationIcon(pkg) }.getOrNull()
                iv.setImageDrawable(d ?: initialDrawable(iv.context, label))
            }
        )
    }
}

private fun initialDrawable(ctx: Context, label: String): BitmapDrawable {
    val size = 128
    val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
    val c = Canvas(bmp)
    GradientDrawable().apply {
        shape = GradientDrawable.OVAL
        setColor(AndroidColor.parseColor("#2F3A56"))
        setBounds(0, 0, size, size)
    }.draw(c)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = AndroidColor.WHITE
        textSize = 58f
        typeface = Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.CENTER
    }
    val fm = paint.fontMetrics
    c.drawText(label.trim().take(1).ifBlank { "?" }, size / 2f,
        size / 2f - (fm.ascent + fm.descent) / 2f, paint)
    return BitmapDrawable(ctx.resources, bmp)
}

@Composable
private fun PermRow(
    title: String, sub: String, value: String, on: Boolean,
    switch: Boolean? = null,
    onSwitch: (Boolean) -> Unit = {},
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(Modifier.fillMaxWidth().tapable { if (switch == null) onClick() }
        .padding(horizontal = V2.gutter, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 14.sp, color = ink, fontWeight = FontWeight.SemiBold)
            Text(sub, fontSize = 11.5.sp, color = ink.copy(alpha = 0.5f), lineHeight = 17.sp)
        }
        Spacer(Modifier.width(8.dp))
        if (switch == null) {
            Text(value, fontSize = 12.5.sp, color = if (on) V2.accent else V2.textSecondary)
        } else {
            Column(horizontalAlignment = Alignment.End) {
                Text(value, fontSize = 11.5.sp, color = if (on) V2.accent else V2.textSecondary)
                Switch(checked = switch, onCheckedChange = onSwitch)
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
