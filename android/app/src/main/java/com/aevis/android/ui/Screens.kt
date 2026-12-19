package com.aevis.android.ui

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.compose.BackHandler
import androidx.annotation.DrawableRes
// 转场（2026-11-16）：AnimatedContent / AnimatedVisibility 都在 BOM 2024.09.00 里，不需要新依赖
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.Dp
import kotlin.math.roundToInt
import androidx.compose.ui.unit.dp
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.unit.sp
import com.aevis.android.BuildConfig
import com.aevis.android.R
import com.aevis.android.core.NativeCore
import com.aevis.android.core.I18n
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.GroupStore
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.core.ConvOrderTick
import com.aevis.android.core.PersonaLib
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * iOS 那张「V2Card」：**连续圆角 + 无描边 + 极淡阴影**（2026-11-29 全量向 iOS 靠齐）。
 *
 * 对齐 iOS `AEGlass`：参考图卡片**无描边**，靠材质提亮 + 几乎看不见的阴影
 * （黑 0.05 / r22 / y9）做分离，而不是靠那圈 8% 描边——那是"安卓味"的来源。
 * 圆角用 squircle（超椭圆）对标 iOS `.continuous`。
 */
@Composable
fun V2Card(
    modifier: Modifier = Modifier,
    pad: Dp = V2.cardPad,
    content: @Composable ColumnScope.() -> Unit
) {
    val shape = squircle(V2.cardRadius)
    val skin = appSkin()
    val fill = skin?.cardFill ?: MaterialTheme.colorScheme.surface
    // 2026-12-17 照壳（mempan `background_card`）：**1dp 描边纸质卡、无阴影** ——
    // 原来是「无描边 + 极淡阴影」，换壳后改成暖白卡 + #EEEBE4 细描边。
    val stroke = skin?.cardStroke ?: V2.cardStroke
    Column(
        modifier
            .fillMaxWidth()
            .clip(shape)
            .background(fill)
            .border(1.dp, stroke, shape)
            .padding(pad),
        content = content
    )
}

/** 图标方块：40 圆角 13，淡色底。*/
@Composable
fun IconBox(@DrawableRes icon: Int, tint: Color = V2.accent) {
    Box(
        Modifier.size(V2.iconBox)
            .clip(CircleShape)
            .background(tint.copy(alpha = 0.13f)),
        contentAlignment = Alignment.Center
    ) { Icon(painterResource(icon), null, tint = tint, modifier = Modifier.size(18.dp)) }
}


/**
 * 点击但**不要 Material 的水波纹**。
 *
 * 用户一直说「一看就是安卓味」—— 水波纹是最典型的那个味。iOS 上是整行按下变淡，
 * 这里用 `indication = null` 把涟漪去掉，按下态交给 `Modifier.alpha`（见 RowItem）。
 */
/// 从扫码内容里抠出登录票号。
/// 和 iOS（`QRScan.ticket`）、网页、小程序用的是**同一套规则**，
/// 四端扫同一张码必须都能认出来。
private fun parseScanTicket(raw: String): String {
    if (raw.isEmpty()) return ""
    val m = Regex("[?&]t=([0-9a-fA-F]{16,64})").find(raw) ?: return ""
    return m.groupValues.getOrNull(1) ?: ""
}

/**
 * 全 App 唯一的可点修饰符：果冻按压 + 无水波纹。
 *
 * `onLongClick`（2026-11-16 加）：聊天列表要「长按清空对话」。
 * ⚠️ 它必须排在 `onClick` **前面** —— 尾随 lambda 永远绑定最后一个参数，
 *    放在后面会让全工程几百个 `tapable { ... }` 全部绑到长按上去。
 */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
fun Modifier.tapable(
    enabled: Boolean = true,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit
): Modifier {
    val src = remember { MutableInteractionSource() }
    // 2026-11-15 用户：「点按钮的话也可以像果冻一样弹跳一下」——
    // 按下缩到 0.94，松手用低阻尼 spring 弹回去（会轻微过冲，就是果冻感）。
    // 用 PressInteraction 自己收（老版本 foundation 没有 collectIsPressedAsState）
    var pressed by remember { mutableStateOf(false) }
    LaunchedEffect(src) {
        src.interactions.collect { it ->
            when (it) {
                is androidx.compose.foundation.interaction.PressInteraction.Press -> pressed = true
                is androidx.compose.foundation.interaction.PressInteraction.Release -> pressed = false
                is androidx.compose.foundation.interaction.PressInteraction.Cancel -> pressed = false
            }
        }
    }
    val sc by androidx.compose.animation.core.animateFloatAsState(
        targetValue = if (pressed && enabled)
            com.aevis.android.core.AnimPrefs.pressScale else 1f,
        animationSpec = androidx.compose.animation.core.spring(
            dampingRatio = com.aevis.android.core.AnimPrefs.damping,
            stiffness = androidx.compose.animation.core.Spring.StiffnessMedium
        ),
        label = "tap"
    )
    return this.then(
        Modifier.graphicsLayer { scaleX = sc; scaleY = sc }
            .let { base ->
                if (onLongClick == null) {
                    base.clickable(
                        interactionSource = src, indication = null,
                        enabled = enabled, onClick = onClick
                    )
                } else {
                    // 有长按才用 combinedClickable —— 没有长按的几百处保持原来的 clickable
                    base.combinedClickable(
                        interactionSource = src, indication = null, enabled = enabled,
                        onClick = onClick, onLongClick = onLongClick
                    )
                }
            }
    )
}

// ------------------------------------------------------------------ 主壳

/**
 * 用系统浏览器打开链接（2026-11-16）。
 *
 * 关于页 / 更新弹窗 / 官网都走这一个 —— 抽出来是为了统一兜底：
 * 设备上没有浏览器时 `ActivityNotFoundException` 会直接崩，必须 catch 并给一句人话。
 */
internal fun openUrl(ctx: android.content.Context, url: String) {
    if (url.isBlank()) return
    try {
        ctx.startActivity(
            Intent(Intent.ACTION_VIEW, Uri.parse(url))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    } catch (e: android.content.ActivityNotFoundException) {
        Toast.makeText(ctx, "没有可用的浏览器", Toast.LENGTH_SHORT).show()
    } catch (e: Exception) {
        Toast.makeText(ctx, "打不开这个链接", Toast.LENGTH_SHORT).show()
    }
}

/**
 * 更新弹窗（2026-11-16）—— 冷启动和「关于 → 检查更新」共用。
 *
 * `force == true`（服务端要求强更）时：**只留「去下载」**，返回键 / 点外面都关不掉。
 */
@Composable
internal fun UpdateDialog(info: com.aevis.android.data.Api.UpdateInfo, onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    var logs by remember { mutableStateOf<List<com.aevis.android.data.Api.ChangeLog>>(emptyList()) }
    // 只显示 <= 最新版本 的条目（比 latest 还新的不给用户看，那是没发布的）
    val shownLogs = remember(logs, info.latest) {
        logs.filter { cmpVersion(it.version, info.latest) <= 0 }
    }
    LaunchedEffect(Unit) {
        logs = withContext(Dispatchers.IO) {
            runCatching { com.aevis.android.data.Api.changeLog() }.getOrDefault(emptyList())
        }
    }

    // ---------- App 内下载安装 APK（2026-11-24）----------
    // 之前 confirmButton 是 openUrl(ctx, info.url) 跳浏览器，用户还得自己去下载目录找包。
    // 现在 App 内下载完直接调系统安装器。
    // phase：0 空闲 / 1 下载中 / 2 已拉起安装器 / 3 失败 / 4 等待开启「安装未知应用」权限
    var phase by remember { mutableIntStateOf(0) }
    var progress by remember { mutableIntStateOf(-1) } // -1 = 服务端没给长度，用不确定进度
    var errMsg by remember { mutableStateOf("") }
    var apkRef by remember { mutableStateOf<java.io.File?>(null) }
    val scope = rememberCoroutineScope()

    // 从「安装未知应用」设置页返回后接着装：权限开了就装，没开就留在错误态给人话
    val unknownSrcLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) {
        val apk = apkRef
        if (apk != null && com.aevis.android.core.ApkInstaller.canInstallUnknownApps(ctx)) {
            try {
                com.aevis.android.core.ApkInstaller.install(ctx, apk)
                phase = 2
            } catch (e: Exception) {
                errMsg = e.message ?: tr("安装失败")
                phase = 3
            }
        } else {
            errMsg = tr("未允许本 App 安装未知应用，无法安装更新")
            phase = 3
        }
    }

    /** 起下载协程：不阻塞主线程；进度和失败都留在弹窗里，不 Toast 一下就消失。 */
    fun startDownload() {
        if (phase == 1 || phase == 4) return // 下载中 / 等权限时禁重复点击
        phase = 1
        progress = -1
        errMsg = ""
        apkRef = null
        scope.launch {
            try {
                val file = com.aevis.android.core.ApkInstaller.download(ctx, info.url) { p ->
                    progress = p
                }
                apkRef = file
                if (!com.aevis.android.core.ApkInstaller.canInstallUnknownApps(ctx)) {
                    // 包先下好，再引导授权；回来在 launcher 回调里安装
                    phase = 4
                    try {
                        unknownSrcLauncher.launch(
                            com.aevis.android.core.ApkInstaller.unknownAppsSettingsIntent(ctx)
                        )
                    } catch (e: Exception) {
                        errMsg = tr("打不开设置页：%s", e.message ?: "请手动开启安装权限")
                        phase = 3
                    }
                } else {
                    com.aevis.android.core.ApkInstaller.install(ctx, file)
                    phase = 2
                }
            } catch (e: Exception) {
                errMsg = e.message ?: tr("下载失败")
                phase = 3
            }
        }
    }

    AlertDialog(
        // 下载中 / 等权限时不允许关弹窗，避免下载完找不到界面
        onDismissRequest = { if (!info.force && phase != 1 && phase != 4) onDismiss() },
        title = { Text(tr("发现新版本 %s", info.latest)) },
        text = {
            Column {
                Text(
                    info.notes.ifBlank { tr("有更新可用，建议升级到最新版本。") },
                    fontSize = V2.sub, lineHeight = 20.sp
                )
                // 更新日志（2026-11-16）：`GET /v1/app/changelog`，按版本分组，最高 180dp 可滚。
                // 拿不到就只显示 notes（不占位、不显示空块）。
                if (shownLogs.isNotEmpty()) {
                    Spacer(Modifier.height(10.dp))
                    Column(
                        Modifier.fillMaxWidth().heightIn(max = 180.dp)
                            .verticalScroll(rememberScrollState())
                    ) {
                        shownLogs.forEach { lg ->
                            Text(
                                (if (lg.version.isNotBlank()) lg.version else "") +
                                    (if (lg.date.isNotBlank()) "　" + lg.date else ""),
                                fontSize = 12.sp, fontWeight = FontWeight.Medium,
                                color = MaterialTheme.colorScheme.onSurface
                            )
                            lg.items.forEach { line ->
                                Text(
                                    "· $line", fontSize = 11.5.sp, lineHeight = 17.sp,
                                    color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.6f)
                                )
                            }
                            Spacer(Modifier.height(8.dp))
                        }
                    }
                }
                // 下载进度 / 结果（2026-11-24）：所有状态都留在弹窗内，失败可就地重试
                when (phase) {
                    1 -> {
                        Spacer(Modifier.height(12.dp))
                        LinearProgressIndicator(
                            modifier = Modifier.fillMaxWidth(),
                            color = V2.accent,
                            trackColor = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f)
                        )
                        Spacer(Modifier.height(6.dp))
                        Text(
                            if (progress >= 0) tr("正在下载更新 %d%%", progress)
                            else tr("正在连接服务器下载更新…"),
                            fontSize = 11.5.sp,
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.6f)
                        )
                    }
                    2 -> {
                        Spacer(Modifier.height(10.dp))
                        Text(
                            tr("已开始安装，请按系统提示完成"),
                            fontSize = 11.5.sp, color = V2.accent
                        )
                    }
                    3 -> {
                        Spacer(Modifier.height(10.dp))
                        Text(errMsg, fontSize = 11.5.sp, color = MaterialTheme.colorScheme.error)
                    }
                    4 -> {
                        Spacer(Modifier.height(10.dp))
                        Text(
                            tr("安装包已就绪，请在系统设置里允许本 App 安装未知应用，返回后会自动安装"),
                            fontSize = 11.5.sp, color = V2.accent
                        )
                    }
                }
            }
        },
        confirmButton = {
            when (phase) {
                1 -> TextButton(onClick = {}, enabled = false) {
                    Text(
                        if (progress >= 0) tr("下载中 %d%%", progress) else tr("下载中…"),
                        color = V2.accent
                    )
                }
                2 -> TextButton(onClick = {}, enabled = false) {
                    Text(tr("安装中"), color = V2.accent)
                }
                4 -> TextButton(onClick = {}, enabled = false) {
                    Text(tr("等待授权"), color = V2.accent)
                }
                3 -> TextButton(onClick = { startDownload() }) {
                    Text(tr("重试"), color = V2.accent)
                }
                else -> TextButton(onClick = { startDownload() }) {
                    Text(tr("去下载"), color = V2.accent)
                }
            }
        },
        dismissButton = if (info.force) {
            null
        } else {
            { TextButton(onClick = onDismiss) { Text(tr("稍后")) } }
        },
        containerColor = frostedSheetColor()
    )
}

/** 图标改成 name —— 用的是我们自己在 `AevisIcons.kt` 里画的那套（照搬 iOS）。*/
private data class Tab(val id: String, val title: String)

// `ModalBottomSheet`（云端记录恢复的半窗）在 material3 里还是 Experimental 的
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun Shell(onSignOut: () -> Unit) {
    // 2026-11-29（空壳化）：订阅「功能开关版本」。
    // 以前 `featureEnabled()` 读的是 SharedPreferences，服务端改了要等下次进页面才看见；
    // 现在读一下 `featureVer` 就等于订阅 —— 配置一刷新，下面这几行自动重算。
    val flagVer = Api.featureVer
    // 2026-11-15 按忆伴的 Dock 改：主页放第一位（用量额度 + 服务 + 发现 + 好友）
    // 2026-11-15 用户：「发现页的话就没必要了」→ 去掉，只留三个
    // 2026-11-25：chat flag 关时隐藏「聊天」tab；主页 + 我永远在。
    val chatTabOn = Api.featureEnabled("chat")
    // 2026-12-17 照壳（mempan `MainActivity` 5 tab）：主页 / 聊天 / 动态 / 音乐 / 设置。
    // · 聊天、音乐受现有云端功能开关控制 —— 关掉就整格不出现，不留空白；
    // · 动态：后端 `aevis_feature_def.py` 没有 moments 开关，属于本地功能，常驻；
    // · 设置：原「我」tab，入口位置对齐 mempan 底栏最后一格。
    val musicTabOn = Api.featureEnabled("music")
    val tabs = remember(flagVer, chatTabOn, musicTabOn) {
        buildList {
            add(Tab("home", "主页"))
            if (chatTabOn) add(Tab("chat", "聊天"))
            add(Tab("moments", "动态"))
            if (musicTabOn) add(Tab("music", "音乐"))
            add(Tab("settings", "设置"))
        }
    }
    var idx by remember { mutableIntStateOf(0) }
    // 开关中途变化导致 tab 数量变化时，别让下标越界落到空分支
    val tabIdx = idx.coerceIn(0, (tabs.size - 1).coerceAtLeast(0))
    val homeTabIdx = tabs.indexOfFirst { it.id == "home" }.coerceAtLeast(0)
    val chatTabIdx = tabs.indexOfFirst { it.id == "chat" }
    // 二级页面（2026-11-14）：商城 / 浏览器 / 站内信 / 关于。
    // 之前这些东西全是 Toast，用户：「你啥也不行」。
    var page by remember { mutableStateOf<String?>(null) }
    // 从聊天页进外观/模型/日记，返回时要回到**那个对话**，不是回列表
    var backTo by remember { mutableStateOf<String?>(null) }
    // BUG-B：Dock 的**实测高度**（不写死 96dp）—— 首页内容要让它，不然名字被压住
    var dockHeight by remember { mutableStateOf(0.dp) }
    val dockDensity = androidx.compose.ui.platform.LocalDensity.current

    // ---------- 更新检查（2026-11-16）----------
    // 之前打的是 `/v1/app/version`（服务端没这个路径，永远 404）→ **从来没弹过更新**。
    // 现在冷启动查一次 `/v1/app/update`；同一个 latest 每天最多提示一次
    // （用户点「稍后」记下当天日期，第二天再提醒）。
    var updateInfo by remember { mutableStateOf<com.aevis.android.data.Api.UpdateInfo?>(null) }
    // 2026-11-25：冷启动后台预拉广场/表情/商品/额度/余额/会员态落盘，
    // 各页冷启动先读缓存立即显示，断网也不白屏（对标 iOS HardCache）。
    val prefetchCtx = LocalContext.current
    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) {
            com.aevis.android.core.ColdCache.prefetch(prefetchCtx)
        }
    }

    // ---------- 配置热更新循环（2026-11-29）----------
    // 用户：「服务端改完立刻生效」。三个时机都要刷：冷启动（Api.init 已做）、
    // 回前台（MainActivity.onStart）、以及这里的 5 分钟一次。
    // `refreshConfig()` 内部有 20 秒节流，三个时机撞一起也只打一次。
    LaunchedEffect(Unit) {
        while (true) {
            kotlinx.coroutines.delay(5 * 60 * 1000L)
            withContext(Dispatchers.IO) { runCatching { Api.refreshConfig() } }
        }
    }

    // ---------- 离线只读态（2026-11-29）----------
    // 空壳模式下断网**只读**：缓存当骨架显示，写操作（发消息/下单/签到）在
    // `Api.call()` 里被挡住。这里只负责把这件事说清楚，别让用户以为 App 卡了。
    var online by remember { mutableStateOf(Api.online(prefetchCtx)) }
    LaunchedEffect(Unit) {
        while (true) {
            online = Api.online(prefetchCtx)
            kotlinx.coroutines.delay(4000)
        }
    }
    LaunchedEffect(Unit) {
        val u = withContext(Dispatchers.IO) { runCatching { Api.checkUpdate() }.getOrNull() }
        // 2026-11-24 强制更新门禁：force=true 必须真拦住 —— 绕过"今天已稍后"的抑制，
        // 每次冷启动都弹，且不给孩子 dismiss 按钮（UpdateDialog 里已处理）。
        if (u != null && u.update &&
            (u.force || !com.aevis.android.core.ChatPrefs.updateSkippedToday(u.latest))
        ) {
            updateInfo = u
        }
    }

    // ---------- 聊天云备份 / 自动恢复（2026-11-16，116）----------
    //
    // 用户最痛的点：删了重装、云端明明有备份（138KB / 23 段），却得自己进
    // 「云空间 → 从云端恢复」才回得来。现在分三种情况：
    //   ① 本地一条消息都没有 + 云端有 → **直接恢复**（开关默认开，不弹窗打断），恢复完 Toast；
    //   ② 本地一条消息都没有 + 用户关了「自动恢复」→ 半窗问一句；
    //   ③ 本地有数据 + 云端 `at` 比本地最后一条更新 → 半窗问「恢复云端 / 保留本地」，**绝不自动覆盖**；
    //   ④ 其它（本地更新 / 云端没有）→ 照旧把本地推上去。
    // 整个过程有进度态，失败会显示原因（HTTP 码 / 空备份），不静默。
    // stage：0 空闲 / 1 问一句 / 2 正在恢复 / 3 恢复失败
    var restoreStage by remember { mutableIntStateOf(0) }
    var restoreMeta by remember { mutableStateOf<Api.BackupMeta?>(null) }
    var restoreErr by remember { mutableStateOf("") }
    // 合并提示的累计（121）：对话恢复完一起报
    var restoredChats by remember { mutableIntStateOf(0) }
    // 本地是否一条消息都没有（决定要不要在恢复半窗里给「用恢复码」的后路）
    var restoreLocalEmpty by remember { mutableStateOf(false) }
    // 「用恢复码恢复」半窗（2026-11-16，119）
    var showRecoverSheet by remember { mutableStateOf(false) }
    val restoreScope = rememberCoroutineScope()
    val shellCtx = LocalContext.current
    // 2026-12-19：底栏 Dock 参数走 iOS/Android 共用的 /v1/theme/bubble 的 dock 段
    // （圆角/高度/玻璃透明度/描边/选中缩放），默认与协议缺省值一致。
    var shellTheme by remember { mutableStateOf(com.aevis.android.ui.bubble.BubbleThemeRepository.cached()) }
    val dockTheme = shellTheme.dock
    val shellTransition = shellTheme.transition
    LaunchedEffect(Unit) {
        val t = withContext(Dispatchers.IO) {
            runCatching {
                com.aevis.android.ui.bubble.BubbleThemeRepository.loadBlocking(shellCtx, "")
            }.getOrElse { com.aevis.android.ui.bubble.BubbleThemeRepository.cached() }
        }
        shellTheme = t
    }

    /** 统一提示：恢复完只弹**一条** Toast（2026-11-16，121）。
     *  1.1.120：人设不再云端恢复，这里只剩对话条数。*/
    fun flushRestoreToast() {
        val c = restoredChats
        if (c <= 0) return
        restoredChats = 0
        Toast.makeText(
            shellCtx, tr("已恢复 %d 段对话", c), Toast.LENGTH_LONG
        ).show()
    }

    /** 真正去拉云端对话：成功累计条数，失败进「失败态」并带上原因。*/
    fun startRestore(meta: Api.BackupMeta) {
        restoreMeta = meta
        restoreErr = ""
        restoreStage = 2
        restoreScope.launch {
            val n = withContext(Dispatchers.IO) {
                runCatching { Api.backupPull(force = true) }.getOrDefault(0)
            }
            if (n > 0) {
                restoredChats += n
                restoreStage = 0
                flushRestoreToast()
            } else {
                restoreErr = Api.lastRestoreError.ifBlank { tr("恢复失败，请稍后再试") }
                restoreStage = 3
            }
        }
    }

    LaunchedEffect(Unit) {
        // 1.1.120：**不再从云端恢复人设** —— 那一路走的是"我发布的"接口，已删除。
        // 会话 / 表情 / 设置的备份恢复保持原样（那是聊天记录，不是人设）。

        val meta = withContext(Dispatchers.IO) {
            runCatching { Api.backupMeta() }.getOrNull()
        }
        // 云端没备份（或没登录）：把本地推上去，什么都不问，但角色的提示要照发
        if (meta == null || meta.count <= 0) {
            withContext(Dispatchers.IO) { runCatching { Api.backupPush() } }
            flushRestoreToast()
            return@LaunchedEffect
        }
        val localEmpty = withContext(Dispatchers.IO) {
            runCatching { Api.packConvs().length() == 0 }.getOrDefault(true)
        }
        val localAt = withContext(Dispatchers.IO) { Api.lastLocalChatAt() }
        val auto = com.aevis.android.core.ChatPrefs.autoRestore
        // 2026-12-12：本机删过会话 → 本地为空是「用户删光了」，不是「新设备」，
        // 不能自动把云端的整包灌回来（用户报的「删了会话切个 tab 又回来」）。
        val hasDeletes = withContext(Dispatchers.IO) { Api.deletedConvPids().isNotEmpty() }
        restoreMeta = meta
        restoreLocalEmpty = localEmpty
        when {
            // ① 首次安装 / 清数据 → 自动恢复，不打断
            localEmpty && auto && !hasDeletes -> {
                // 等首页画完再动手，别跟启动动画抢主线程
                kotlinx.coroutines.delay(300)
                restoreMeta = meta
                restoreErr = ""
                restoreStage = 2
                val chats = withContext(Dispatchers.IO) {
                    runCatching { Api.backupPull(force = true) }.getOrDefault(0)
                }
                if (chats > 0) {
                    restoredChats = chats
                    restoreStage = 0
                    flushRestoreToast()
                } else {
                    restoreErr = Api.lastRestoreError.ifBlank { tr("恢复失败，请稍后再试") }
                    restoreStage = 3
                }
            }
            // ② 本地空但关了自动恢复
            localEmpty -> {
                restoreStage = 1
                flushRestoreToast()   // 角色已经恢复了，先让它报一声
            }
            // ③ 本地有数据 + 云端更新（`at` 为 0 = 服务端没记时间，不拿来比）
            meta.at > 0 && meta.at > localAt -> {
                restoreStage = 1
                flushRestoreToast()
            }
            // ④ 本地更新：保住本地，顺手推一份
            else -> {
                withContext(Dispatchers.IO) {
                    runCatching { Api.backupPull() }
                    runCatching { Api.backupPush() }
                }
                flushRestoreToast()
            }
        }
    }

    // ---------- 133：主动消息（横幅 / 角标）----------
    // 2026-12-14：不再傻等 3 分钟 —— bootstrap 每 2 秒带回服务端「有主动消息未读」指令
    // （ProactiveHint.seq 变化），这里看到新指令立刻去拉 /v1/proactive/pending；
    // 没指令时保持 3 分钟兜底；未读还没 ack 成功就每 15 秒重试一次。
    // 当前正打开的那个会话也照常拉：写完盘后自增 Api.convExternalTick，让 ChatScreen
    // 重新读盘（和悬浮窗写盘同一套机制），未读清零、不弹横幅。
    val bannerQueue = remember { androidx.compose.runtime.mutableStateListOf<BannerItem>() }
    LaunchedEffect(Unit) {
        var lastSeq = -1L
        var lastPollAt = 0L
        while (true) {
            val nowMs = System.currentTimeMillis()
            val seqNow = com.aevis.android.core.ProactiveHint.seq
            val hinted = seqNow != lastSeq
            val retry = com.aevis.android.core.ProactiveHint.unread > 0 &&
                nowMs - lastPollAt >= 15_000L
            if (hinted || retry || nowMs - lastPollAt >= 3 * 60 * 1000L) {
                lastSeq = seqNow
                lastPollAt = nowMs
                val openPid = page?.let {
                    if (it.startsWith("chat:")) it.removePrefix("chat:") else null
                }
                val targets = com.aevis.android.core.LocalPersonaStore.all()
                    .filter {
                        com.aevis.android.core.ChatPrefs.proactiveOn(it.id) ||
                            com.aevis.android.core.ProactiveHint.hasPid(it.id)
                    }
                // 服务端有未读、但本机已经没有这个人设（被删/换机）的角色：拉出来直接 ack 掉，
                // 否则服务端 unread 永远 >0，bootstrap 每 2 秒都在催。
                val localIds = targets.map { it.id }.toSet()
                com.aevis.android.core.ProactiveHint.pids()
                    .filter { it.isNotBlank() && it !in localIds }
                    .forEach { pid ->
                        val orphan = withContext(Dispatchers.IO) { Api.proactivePending(pid) }
                        if (orphan.isNotEmpty()) {
                            withContext(Dispatchers.IO) { Api.proactiveAck(orphan.map { it.id }) }
                        }
                    }
                targets.forEach { p ->
                    val items = withContext(Dispatchers.IO) { Api.proactivePending(p.id) }
                    if (items.isEmpty()) return@forEach
                    withContext(Dispatchers.IO) {
                        val conv = Api.loadConv(p.id).toMutableList()
                        items.forEach {
                            conv.add(Api.Msg(role = "assistant", content = it.text, proactive = true))
                        }
                        Api.saveConv(p.id, conv)
                        Api.proactiveAck(items.map { it.id })
                    }
                    if (openPid == p.id) {
                        // 正开着这个会话：通知聊天页重新读盘，不弹横幅/角标
                        runCatching { Api.convExternalTick.intValue++ }
                        com.aevis.android.core.ChatPrefs.clearProactiveUnread(p.id)
                    } else {
                        com.aevis.android.core.ChatPrefs.bumpProactiveUnread(p.id, items.size)
                        if (com.aevis.android.core.ChatPrefs.msgBanner &&
                            bannerQueue.size < 3 && items.isNotEmpty()
                        ) {
                            bannerQueue.add(
                                BannerItem(p.id, p.name, p.avatar, items.first().text)
                            )
                        }
                    }
                }
            }
            kotlinx.coroutines.delay(1_000L)
        }
    }

    // ---------- 二级页转场（2026-11-16）----------
    //
    // 用户：「整体界面动画呢，切换二级界面要优化」。
    // 以前这里是 `if (sub != null) { when { ... }; return }` —— 二级页是**硬切**，
    // 一点过渡都没有。现在改成「主页常驻 + 二级页覆盖层」：
    //   · 主页在二级页打开时轻微缩小 + 左移 + 变暗（iOS 卡片栈那种纵深）
    //   · 二级页从右侧滑入、带回弹；阻尼/位移读 `AnimPrefs`，用户在
    //     「更多 → 动效手感」里调完**立刻**影响转场（所以这些值在组合里现读，不能 remember 死）
    //
    // ⚠️ 坚持**不做 early return**：上一版 early return 把 BackHandler 弄挂过一次
    //    （enabled 从 false→true 时没真正挂上，按返回直接退出 App）。
    //    现在 BackHandler 在顶层、用 enabled 控制，结构始终稳定。
    val sub = page

    // 退场动画期间 `sub` 已经是 null，但内容不能跟着消失 —— 记住最后一个非空路由
    var lastSub by remember { mutableStateOf<String?>(null) }
    // 退场标记（2026-11-16）：滑出那 200ms 里 `sub` 已经是 null，BackHandler 一禁用，
    // 用户连按两次返回就会**直接退出 App**（真机上很容易按出来）。
    // 退场期间把返回键吞掉（什么都不做），退完恢复原样。
    var exiting by remember { mutableStateOf(false) }
    LaunchedEffect(sub) {
        if (sub != null) {
            lastSub = sub
            exiting = false
        } else if (lastSub != null) {
            exiting = true
            kotlinx.coroutines.delay(220)   // 比退场 200ms 多一点点，确保滑完了才放开
            exiting = false
        }
    }

    // ---------- 点一下 → 等按压弹回来 → 再跳（2026-11-16）----------
    //
    // 用户：「点击跳转的时候…你要等按下的这个弹跳的这个动作弄完才能转过去」。
    // `tapable` 是按下缩到 0.94、松手 spring 弹回，但 `clickable` 在**抬手那一瞬**
    // 就回调 → 页面立刻推入，回弹那一下根本看不见，观感是"点一下直接闪走"。
    //
    // 所以延迟放在**导航**这一层，**不动 `tapable`** —— 全 App 都在用它，
    // 还有大量非跳转的开关（切开关不该有 140ms 延迟）。
    val scope = rememberCoroutineScope()
    var navLock by remember { mutableStateOf(false) }
    // 每次发起导航 +1；真正执行前比对一次，用来"取消"已排队但还没跑的导航
    // （点了「聊天外观」又立刻按系统返回时，不能让 140ms 后那次跳转把人又拽进去）
    var navSeq by remember { mutableIntStateOf(0) }

    /**
     * 返回上一层（2026-11-16，115）。
     *
     * ⚠️ 这就是「返回自己叠自己」的根因修法：**返回不等于"去某个路由"**。
     * 以前全面写成 `go(backTo)`，而 `go` 里又会「进二级页就记 backTo = 当前页」——
     * 于是 `go(backTo)` 把 backTo 记成了当前页自己，下一次返回又回到这一页，
     * 表现就是「更多 → 服务器状态 → 返回 → 还是服务器状态」。
     * 现在返回只做两件事：`page = backTo`、`backTo = null`，**绝不记新的一层**。
     */
    fun goBack() {
        navSeq++          // 取消还没执行的排队导航
        navLock = false
        val t = backTo
        backTo = null
        page = t          // t 为 null = 回到 tab 根
    }

    /** 点一下 → 等按压的果冻弹回来 → 再跳。系统返回键不走这里（必须即回）。*/
    fun goLater(route: String?) {
        if (navLock) return
        navLock = true
        val mine = ++navSeq
        scope.launch {
            // delay 只接受 Long：navDelayMs 是 Int，必须显式转（字面量能隐式升，变量不行）
            delay(com.aevis.android.core.AnimPrefs.navDelayMs.toLong())
            if (mine == navSeq) {
                // #3（99/100）：进二级页时记住"从哪来"，返回时用 `back()` 回到那一层。
                // 115：**自引用防护** —— 要去的正好是 backTo（说明这是一次"回上一层"），
                // 就直接把它消费掉，不要再把当前页记成新的 backTo（否则原地打转）。
                if (route != null && route == backTo) {
                    backTo = null
                } else if (route != null) {
                    backTo = page
                }
                page = route
            }
            // ⚠️ 一定要在 page 赋值**之后**才解锁，否则 140ms 内连点会进两次
            navLock = false
        }
    }

    /**
     * 立即跳转（2026-11-29）：三点菜单这类「弹层收起 → 直接进下一页」的场景不走 140ms 回弹等待。
     * 用户反馈「点角色设置为什么要反应一下再点进来」——菜单收起本身就是过渡，再叠加 140ms 就是卡顿感。
     * 导航状态处理与 goLater 一致，只是不 delay。
     */
    fun goNow(route: String?) {
        navSeq++
        navLock = false
        if (route != null && route == backTo) backTo = null
        else if (route != null) backTo = page
        page = route
    }

    /** Dock 切 tab 同理：先让按压和胶囊动效走完再换内容。*/
    fun tabLater(i: Int) {
        if (navLock || i == tabIdx) return
        navLock = true
        val mine = ++navSeq
        scope.launch {
            delay(com.aevis.android.core.AnimPrefs.navDelayMs.toLong())
            if (mine == navSeq) idx = i
            navLock = false
        }
    }

    // 只吞返回键、不做事：根状态下 `lastSub == null` → `exiting` 恒为 false，
    // 根页面的"返回即退出 App"行为一点没变。
    // 115：系统返回也走 `goBack()` —— 一级一级退，不会原地打转，也不会顺手记新的一层。
    BackHandler(enabled = sub != null || exiting) {
        if (sub != null) goBack()
    }

    // 2026-12-12：从 `by` 改成显式持有 State —— 只有这样才能把 `openState.value`
    // 交给 `depthBlur` 的 progress lambda（deferred read，不触发重组）。
    val openState = animateFloatAsState(
        targetValue = if (sub != null) 1f else 0f,
        animationSpec = spring(dampingRatio = 0.82f, stiffness = 320f),
        label = "pageOpen"
    )

    // 2026-11-29：页面转场统一走 AEMotion（左右翻页），不再用 AnimPrefs.shiftDp
    // 折算 px，故删掉这里的 density/shiftPx。用户可调的「上浮位移」仍作用于 tapable 按压。

    Box(Modifier.fillMaxSize()) {
        // 主背景在 `MainActivity` 最外层画（整个 App 只画一次，登录页也吃同一张）；
        // 这里不再重复铺 —— 重复铺等于把背景图解码两遍。

        // ---------- 主页（常驻，二级页打开时后退一点）----------
        // 2026-12-12：二级页盖上来时主页**临时**糊一下（depthBlur），到位自动撤掉
        // （progress > 0.98 或 < 0.02 时 renderEffect 置 null，滚动不重采样）。
        Box(
            Modifier.fillMaxSize()
                .depthBlur({ openState.value })
                .graphicsLayer {
                    val s = 1f - 0.035f * openState.value
                    scaleX = s
                    scaleY = s
                    translationX = -26.dp.toPx() * openState.value
                    alpha = 1f - 0.32f * openState.value
                }
        ) {
            Scaffold(
                containerColor = MaterialTheme.colorScheme.background,
                // 2026-11-14 用户：「屏幕上面它肯定有一个东西吧…你肯定是要搞一下呀」——
                // enableEdgeToEdge 之后内容会顶到状态栏底下，标题被时间和信号压住。
                // 这里把 Scaffold 自带的 inset 关掉（bottomBar 自己已经 navigationBarsPadding，
                // 不关会双倍），改由内容层显式 statusBarsPadding。
                contentWindowInsets = WindowInsets(0, 0, 0, 0),
                bottomBar = dock@{
                    // 2026-12-03：QQ 接入是**独立页**。用户原话：「点 QQ 接入下面那个
                    // Doc 栏居然还在，这不是单独的吗」—— 进这一页就把 Dock 收起来。
                    if (sub?.startsWith("qqbind") == true) return@dock
                    // iOS 的**悬浮胶囊 Dock**。
                    // 2026-11-14 用户：「下面那个圆圈拉长一点」「下面那个 Dock 栏可以拉长一点」——
                    // 通栏底栏 + 细分割线是最"安卓"的两个特征，所以改成：
                    // 左右留 20dp、整体 66dp 高、33dp 圆角（纯胶囊）、选中项一块淡紫胶囊。
                    // 悬浮胶囊 Dock + **流动指示器**（2026-11-15）
                    //
                    // 用户：「跟那个小白条一样直接滑过去，然后还有弹跳、果冻那种」。
                    // 所以不是每个 tab 自己画一块底色，而是**一块**指示块在两格之间滑，
                    // 滑动时横向拉长、纵向压扁（squash & stretch），停下时 spring 回弹。
                    Box(
                        Modifier.fillMaxWidth()
                            .navigationBarsPadding()
                            .padding(horizontal = 28.dp, vertical = 10.dp)
                            .onGloballyPositioned { co ->
                                val h = with(dockDensity) { co.size.height.toDp() }
                                if (h > dockHeight) dockHeight = h
                            }
                    ) {
                        // dock 也要玻璃化（2026-11-16，112）：它是贴着背景浮着的一块，
                        // 不透明的话在照片上就是一个白膏药；玻璃时字/图标仍然有对比基底。
                        val dockSkin = appSkin()
                        BoxWithConstraints(
                            Modifier.fillMaxWidth()
                                .height(dockTheme.heightDp.dp.coerceIn(56.dp, 80.dp))
                                .clip(squircle(dockTheme.cornerDp.dp))
                                // 2026-11-24「Dock 怪怪的」：非玻璃模式下也用语义磨砂底，
                                // 跟弹窗/卡片一套质感，不再是突兀的一条实色胶囊。
                                .background(
                                    (dockSkin?.barFill ?: frostedSheetColor())
                                        .copy(alpha = dockTheme.glassOpacity.coerceIn(0.5f, 1f))
                                )
                                // 照壳：白底/磨砂 + 1dp 暖灰描边（#EEEBE4）
                                .border(
                                    1.dp,
                                    dockSkin?.cardStroke
                                        ?: Color(
                                            com.aevis.android.ui.bubble.BubblePainter.parseColor(
                                                dockTheme.glassStrokeColor
                                            )
                                        ),
                                    squircle(dockTheme.cornerDp.dp)
                                )
                                .padding(horizontal = 6.dp)
                        ) {
                            val itemW: Dp = maxWidth / tabs.size
                            // 2026-11-24：指示器改"稳一点"的滑动 —— 原来的果冻
                            // `scaleY = 2 - sx` 过冲太夸张（用户：「怪怪的」），
                            // 保留一点弹性但不再纵向压扁变形。
                            val pos by androidx.compose.animation.core.animateFloatAsState(
                                targetValue = idx.toFloat(),
                                animationSpec = androidx.compose.animation.core.spring(
                                    dampingRatio = 0.7f,
                                    stiffness = androidx.compose.animation.core.Spring.StiffnessMedium
                                ),
                                label = "dockPos"
                            )
                            // 2026-12-17 照壳：选中指示块不再是淡紫透明胶囊，
                            // 改成 mempan `background_nav_indicator` —— 底部 1.5~2dp 圆头绿短下划线，
                            // 仍然跟着 `pos` 在两格之间滑动（保留原果冻位移）。
                            Row(
                                Modifier.fillMaxSize(),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                tabs.forEachIndexed { i, t ->
                                    val on = tabIdx == i
                                    val tint = if (on) V2.accent
                                    else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.42f)
                                    // 2026-11-24：选中放大收敛到 1.08、阻尼调高，
                                    // 不再一跳一跳地过冲（"怪怪的"主要就来自这里）
                                    val iconScale by androidx.compose.animation.core.animateFloatAsState(
                                        targetValue = if (on) dockTheme.selectedScale.coerceIn(1f, 1.25f) else 1f,
                                        animationSpec = androidx.compose.animation.core.spring(
                                            dampingRatio = dockTheme.selectedDamping.coerceIn(0.2f, 1f),
                                            stiffness = dockTheme.selectedStiffness.coerceAtLeast(50f)
                                        ),
                                        label = "iconScale"
                                    )
                                    Box(
                                        // 切 tab 也等按压走完（tabLater）：先让图标/胶囊的
                                        // 动效起步，再换内容，不然切 tab 是"瞬移"
                                        Modifier.weight(1f).fillMaxHeight()
                                            // 底下留给 2dp 绿色短下划线
                                            .padding(bottom = 11.dp)
                                            .tapable { tabLater(i) },
                                        contentAlignment = Alignment.Center
                                    ) {
                                        // 照壳 mempan 底栏：图标在上、文案在下（5 格都带字），
                                        // 选中 = 鼠尾草绿 + SemiBold，未选中 = onSurface 42%
                                        Column(
                                            horizontalAlignment = Alignment.CenterHorizontally,
                                            verticalArrangement = Arrangement.Center
                                        ) {
                                            Box(Modifier.graphicsLayer {
                                                scaleX = iconScale; scaleY = iconScale
                                            }) {
                                                // 「设置」tab（原「我」）的未读小红点
                                                if (t.id == "settings" && com.aevis.android.core.InboxBadge.hasUnread) {
                                                    Box(
                                                        Modifier.align(Alignment.TopEnd)
                                                            .offset(x = 4.dp, y = (-2).dp)
                                                            .size(6.dp)
                                                            .clip(CircleShape)
                                                            .background(V2.alert)
                                                    )
                                                }
                                                when (t.id) {
                                                    "home" -> IcHome(tint, 22.dp)
                                                    "chat" -> IcChat(tint, 22.dp)
                                                    "moments" -> IcMoments(tint, 22.dp)
                                                    "music" -> IcMusic(tint, 22.dp)
                                                    else -> IcGear(tint, 22.dp)
                                                }
                                            }
                                            Spacer(Modifier.height(3.dp))
                                            Text(
                                                tr(t.title),
                                                fontSize = 11.sp,
                                                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium,
                                                color = tint,
                                                maxLines = 1,
                                                softWrap = false
                                            )
                                        }
                                    }
                                }
                            }

                            // 选中项底部的绿色短下划线（mempan navigation indicator）
                            Box(
                                Modifier
                                    .align(Alignment.BottomCenter)
                                    .offset {
                                        androidx.compose.ui.unit.IntOffset(
                                            (itemW * pos).roundToPx(), 0
                                        )
                                    }
                                    .width(itemW)
                                    .padding(bottom = 7.dp),
                                contentAlignment = Alignment.BottomCenter
                            ) {
                                Box(
                                    Modifier.width(20.dp).height(2.dp)
                                        .clip(RoundedCornerShape(1.dp))
                                        .background(V2.accent)
                                )
                            }
                        }
                    }
                }
            ) { pad ->
                Box(Modifier.padding(pad).fillMaxSize().statusBarsPadding()) {
                    // 断网提示条（2026-11-29）：浮在 Dock 上方，不占布局高度
                    if (!online) {
                        OfflineBar(Modifier.align(Alignment.BottomCenter))
                    }
                    AnimatedContent(
                        targetState = tabIdx,
                        transitionSpec = {
                            // 2026-12-12：用户「切换的那些动效，我们都感觉好怪怪的」——
                            // 之前的 1/12 宽横移被否掉了。改成**零位移**的淡 + 微缩放，
                            // 真正的主体动作交给内容层的 `motionAppear`（糊 → 清）。
                            (
                                fadeIn(tween(shellTransition.fadeContent.durationMs.coerceIn(120, 400), easing = Motion.easeOut)) +
                                    scaleIn(
                                        initialScale = 0.985f,
                                        animationSpec = tween(220, easing = Motion.easeOut)
                                    )
                                ).togetherWith(
                                    fadeOut(tween((shellTransition.fadeContent.durationMs * 2 / 3).coerceIn(80, 300))) +
                                        scaleOut(
                                            targetScale = 0.995f,
                                            animationSpec = tween(120, easing = Motion.easeIn)
                                        )
                                )
                        },
                        label = "tab"
                    ) { i ->
                      // 125：**每个 tab 自己铺背景**（跟二级页同一套），切 tab 时跟着重绘
                      // 2026-12-12：外层套 motionAppear —— 新 tab 从 12dp 糊到清晰，
                      // 只跑 220ms，滚动态里没有常驻 blur。
                      Box(
                          Modifier.fillMaxSize().motionAppear(
                              fromBlur = 12.dp, fromScale = 0.99f,
                              fromOffsetYDp = 0f,
                              durationMillis = shellTransition.fadeContent.durationMs.coerceIn(120, 400)
                          )
                      ) {
                        PageBackdrop {
                        // 2026-12-17 照壳：按 tab id 分发（不再按下标 —— 开关会让下标漂移）
                        when (tabs.getOrNull(i)?.id) {
                            // 所有"点了就跳"的入口都走 goLater：等按压的果冻弹回来再推页
                            // （用户原话是点通知时的观感，所以首页/设置页这几行尤其要对）
                            "home" -> HomeTab(
                                onOpenPage = { goLater(it) },
                                // 「查看全部 N 个 →」跳到聊天 tab（首页自己切不了 tab）
                                onOpenChatList = { if (chatTabIdx >= 0) tabLater(chatTabIdx) },
                                chatTabOn = chatTabOn,
                                onOpenSettings = {
                                    val si = tabs.indexOfFirst { it.id == "settings" }
                                    if (si >= 0) tabLater(si)
                                },
                                bottomInset = dockHeight
                            )
                            // 「去人设广场」必须跳 `plaza`（标题「人设广场」），
                            // 别跳 `mall` —— 那是「商城」的入口，点了「去广场」看到「商城」是同一类错位
                            "chat" -> ChatTab(
                                onFindMore = { goLater("plaza") },
                                onOpenChat = { pid -> goLater("chat:" + pid) },
                                onCreatePersona = { goLater("personanew") },
                                onCreateGroup = { goLater("groupnew") },
                                onOpenGroup = { gid -> goLater("group:" + gid) },
                                // 群资料从**列表**进来：返回目标是列表本身（backTo 清空）
                                onOpenGroupProfile = { gid ->
                                    backTo = null
                                    goLater("groupprofile:" + gid)
                                }
                            )
                            // 动态：原二级页 `moments` 升为一级 tab（asTab 去掉返回键、标题「动态」）；
                            // 页内返回箭头（若有）回主页 tab，二级页路由 `page="moments"` 仍可直达。
                            "moments" -> MomentsScreen(
                                onBack = { tabLater(homeTabIdx) },
                                asTab = true
                            )
                            // 音乐：原二级页 `music` 升为一级 tab；顶栏返回回主页 tab，
                            // 二级页路由 `page="music"` 仍可直达（SubPageHost 未动）。
                            "music" -> MusicScreen(
                                onBack = { tabLater(homeTabIdx) }
                            )
                            // 设置：原「我」tab 内容（账号 / 配置 / 系统 分组卡）直接复用
                            else -> MeTab(
                                onSignOut = onSignOut,
                                onOpenInbox = { goLater("inbox") },
                                onOpenAbout = { goLater("about") },
                                onOpenAccount = { goLater("account") },
                                onOpenPermission = { goLater("permission") },
                                onOpenDiary = { goLater("diary") },
                                onOpenFont = { goLater("font") },
                                onOpenModels = { goLater("models") },
                                onOpenRecharge = { goLater("recharge") },
                                onOpenPage = { goLater(it) }
                            )
                        }
                        }
                      }
                    }
                }
            }
        }

        // ---------- 二级页覆盖层 ----------
        // 2026-12-12：用户「二级页横着甩过来怪怪的」—— 去掉整页横向滑动，
        // 改成 淡 + 从 0.94 收到 1 的缩放，页面本身再由 motionAppear 做「糊 → 清」。
        AnimatedVisibility(
            visible = sub != null,
            enter = fadeIn(tween(Motion.PAGE, easing = Motion.easeOut)) +
                scaleIn(
                    initialScale = 0.94f,
                    animationSpec = tween(Motion.PAGE, easing = Motion.easeOut)
                ),
            exit = fadeOut(tween(180)) +
                scaleOut(
                    targetScale = 0.97f,
                    animationSpec = tween(180, easing = Motion.easeIn)
                )
        ) {
            // 兜一层底色：滑动过程中不能透出下面的主页。
            // ChatScreen / GroupChatScreen 自己带背景，设置类页面靠这层兜底。
            // 2026-12-12：底色外面再挂 motionAppear —— 二级页进场时整页从 16dp 糊到清晰，
            // 这才是用户要的「渐渐对焦」；`Motion.PAGE`(300ms) 跑完即回 null，不留常驻 blur。
            Box(
                Modifier.fillMaxSize()
                    .background(MaterialTheme.colorScheme.background)
                    .motionAppear(
                        fromBlur = Motion.ENTER_BLUR_DP.dp, fromScale = 0.98f,
                        fromOffsetYDp = 0f, durationMillis = Motion.PAGE
                    )
            ) {
                // 页面内再套一层：chat → chatlook / persona → personaedit 这种「页中页」
                // 也要有过渡，不能硬切。⚠️ 只认 `lastSub`，**不要再读 `sub`** ——
                // 退场时 sub 已经是 null，读了就白屏。
                AnimatedContent(
                    targetState = lastSub,
                    transitionSpec = {
                        // 2026-12-12：页中页也去掉横向位移，改淡 + 微缩放（同主转场一套口径）
                        (
                            fadeIn(tween(Motion.PAGE, easing = Motion.easeOut)) +
                                scaleIn(
                                    initialScale = 0.97f,
                                    animationSpec = tween(Motion.PAGE, easing = Motion.easeOut)
                                )
                            ).togetherWith(
                                fadeOut(tween(180)) +
                                    scaleOut(
                                        targetScale = 0.98f,
                                        animationSpec = tween(180, easing = Motion.easeIn)
                                    )
                            )
                    },
                    label = "subPage"
                ) { route ->
                    if (route != null) {
                        SubPageHost(
                            route = route,
                            // go / back 也走延迟：二级页里点「模型」「查看人设」这些
                            // 同样是"点了就跳"，弹回来那一下一样要看得见
                            go = { goLater(it) },
                            // 三点菜单进子页立即跳（2026-11-29）：菜单收起已是过渡，
                            // 再等 140ms 回弹只会显得"点了没反应"
                            goNow = { goNow(it) },
                            // 返回**不再**走 goLater（那会记 backTo）；统一 goBack()
                            back = { goBack() },
                            setBackTo = { backTo = it },
                            onSignOut = onSignOut
                        )
                    }
                }
            }
        }
    }

    // 站内信未读（2026-11-16，104）：进 Shell 拉一次（App 回前台时 MainActivity 也会再拉）
    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) { runCatching { com.aevis.android.core.InboxBadge.refresh() } }
    }

    // 支付半窗（2026-11-16，100）：任何地方 payOrder() 都会落到这里
    PaySheetHost()

    // ---------- 云端记录恢复半窗（2026-11-16，116）----------
    // 三态共用同一个半窗：
    //   1 = 问（云端更新 / 关了自动恢复）
    //   2 = 正在恢复（进度条，不可点外面关掉）
    //   3 = 恢复失败（原因 + 重试）
    if (restoreStage != 0) {
        val meta = restoreMeta
        ModalBottomSheet(
            onDismissRequest = {
                // 恢复中不允许滑掉 —— 不然用户会以为没在干活
                if (restoreStage != 2) restoreStage = 0
            },
            containerColor = frostedSheetColor(),
            scrimColor = frostedScrimColor()
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .padding(horizontal = V2.gutter)
                    .navigationBarsPadding()
            ) {
                when (restoreStage) {
                    2 -> {
                        Text(
                            tr("正在恢复聊天记录…"),
                            fontSize = 17.sp, fontWeight = FontWeight.SemiBold
                        )
                        Spacer(Modifier.height(8.dp))
                        Text(
                            if (meta != null && meta.count > 0)
                                tr("云端有 %d 段对话，正在写回这台设备", meta.count)
                            else tr("正在从云端拉取"),
                            fontSize = V2.tiny,
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f)
                        )
                        Spacer(Modifier.height(16.dp))
                        LinearProgressIndicator(
                            modifier = Modifier.fillMaxWidth(),
                            color = V2.accent,
                            trackColor = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f)
                        )
                        Spacer(Modifier.height(20.dp))
                    }
                    3 -> {
                        Text(
                            tr("没能恢复聊天记录"),
                            fontSize = 17.sp, fontWeight = FontWeight.SemiBold
                        )
                        Spacer(Modifier.height(6.dp))
                        Text(
                            restoreErr.ifBlank { tr("稍后再试一次") },
                            fontSize = V2.tiny,
                            color = V2.alert.copy(alpha = 0.9f),
                            lineHeight = 18.sp
                        )
                        Spacer(Modifier.height(16.dp))
                        PrimarySheetButton(
                            tr("再试一次"), V2.accent, Color.White
                        ) {
                            if (meta != null) startRestore(meta) else restoreStage = 1
                        }
                        Spacer(Modifier.height(10.dp))
                        PrimarySheetButton(
                            tr("先不用"), null,
                            MaterialTheme.colorScheme.onSurface.copy(alpha = 0.7f)
                        ) { restoreStage = 0 }
                        Spacer(Modifier.height(16.dp))
                    }
                    else -> {
                        Text(
                            tr("云端备份比这台设备新"),
                            fontSize = 17.sp, fontWeight = FontWeight.SemiBold
                        )
                        Spacer(Modifier.height(6.dp))
                        Text(
                            buildString {
                                if (meta != null && meta.count > 0) {
                                    append(tr("%d 段对话", meta.count))
                                    if (meta.bytes > 0) append(" · " + fmtBackupSize(meta.bytes))
                                    if (meta.at > 0) append(" · " + fmtBackupTime(meta.at))
                                } else {
                                    append(tr("云端有你的聊天记录"))
                                }
                            },
                            fontSize = V2.tiny,
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f)
                        )
                        Spacer(Modifier.height(16.dp))
                        PrimarySheetButton(
                            tr("恢复云端"), V2.accent, Color.White
                        ) {
                            if (meta != null) startRestore(meta) else restoreStage = 0
                        }
                        Spacer(Modifier.height(10.dp))
                        PrimarySheetButton(
                            tr("保留本地"), null,
                            MaterialTheme.colorScheme.onSurface.copy(alpha = 0.7f)
                        ) { restoreStage = 0 }
                        // 119：本地空、云端这条也没拉到（或用户不敢点）时，给一个「用恢复码」的后路。
                        // **只是提示，不强制** —— 不点它就等于关掉这个半窗。
                        if (restoreLocalEmpty) {
                            Spacer(Modifier.height(10.dp))
                            Text(
                                tr("有恢复码？点这里"),
                                fontSize = V2.tiny, color = V2.accent,
                                textAlign = TextAlign.Center,
                                modifier = Modifier.fillMaxWidth()
                                    .tapable {
                                        restoreStage = 0
                                        showRecoverSheet = true
                                    }
                                    .padding(vertical = 8.dp)
                            )
                        }
                        Spacer(Modifier.height(16.dp))
                    }
                }
            }
        }
    }

    // 「用恢复码恢复」半窗（2026-11-16，119）：启动流程和云空间页共用同一个组件
    if (showRecoverSheet) {
        RecoverCodeSheet(
            onDismiss = { showRecoverSheet = false },
            onRecovered = { n ->
                showRecoverSheet = false
                Toast.makeText(
                    shellCtx, tr("已从恢复码恢复 %d 个会话", n), Toast.LENGTH_LONG
                ).show()
            }
        )
    }

    // 133：应用内新消息横幅（浮在最上层，不抢焦点）
    MessageBannerHost(bannerQueue) { pid ->
        com.aevis.android.core.ChatPrefs.clearProactiveUnread(pid)
        if (chatTabIdx >= 0) tabLater(chatTabIdx)
        goLater("chat:" + pid)
    }

    // ---------- 更新弹窗（2026-11-16）----------
    // 冷启动查出来的；「稍后」会把当天日期记下来，同一个版本一天只弹一次。
    updateInfo?.let { u ->
        UpdateDialog(u) {
            com.aevis.android.core.ChatPrefs.markUpdateSkipped(u.latest)
            updateInfo = null
        }
    }
}

/**
 * 断网「只读模式」提示条（2026-11-29）。
 *
 * 空壳化的副作用之一是：断网时页面**还能看**（签名骨架），但**什么都写不了**
 * （发消息 / 下单 / 签到在 `Api.call()` 里就被挡了）。不解释一句的话，
 * 用户会以为「点了没反应」。所以这里用一条很短的话把边界说清楚。
 */
@Composable
private fun OfflineBar(modifier: Modifier = Modifier) {
    Box(
        modifier
            .padding(bottom = 10.dp)
            .clip(squircle(12.dp))
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.86f))
            .padding(horizontal = 14.dp, vertical = 7.dp)
    ) {
        Text(
            tr("连不上服务器 · 只读模式"),
            fontSize = 11.5.sp,
            fontWeight = FontWeight.Medium,
            color = MaterialTheme.colorScheme.surface
        )
    }
}

/**
 * 半窗里的整宽按钮（2026-11-16，116）。
 *
 * ⚠️ 高度走 `heightIn(min = 48.dp)` + 上下 padding，**不写死 `height`**：
 * 用户把系统字号调到最大时，写死高度的按钮会把文字裁掉一半。
 */
@Composable
private fun PrimarySheetButton(
    text: String,
    bg: Color?,
    fg: Color,
    onClick: () -> Unit
) {
    Box(
        Modifier.fillMaxWidth()
            .clip(squircle(14.dp))
            .background(bg ?: MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f))
            .tapable { onClick() }
            .padding(horizontal = 16.dp, vertical = 14.dp)
            .heightIn(min = 48.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text, fontSize = V2.body, fontWeight = FontWeight.Medium,
            color = fg, textAlign = TextAlign.Center
        )
    }
}

/** 138.5 KB / 1.2 MB —— 云备份大小的人话写法。*/
internal fun fmtBackupSize(bytes: Long): String = when {
    bytes >= 1024L * 1024L -> "%.1f MB".format(bytes / 1048576.0)
    bytes >= 1024L -> "%.1f KB".format(bytes / 1024.0)
    bytes > 0 -> "$bytes B"
    else -> "—"
}

/** 11-16 23:26（备份时间）。*/
internal fun fmtBackupTime(at: Long): String = runCatching {
    java.text.SimpleDateFormat("MM-dd HH:mm", java.util.Locale.US)
        .format(java.util.Date(at))
}.getOrDefault("—")

/**
 * 二级页路由表（2026-11-16 从 `Shell` 里抽出来）。
 *
 * 为什么要抽：转场要给 `AnimatedContent` 一个「当前路由」去驱动它。
 * 如果把 `when (sub)` 留在 Shell 里，退场那 200ms 内 `sub` 已经是 null，
 * 内容会跟着消失（滑到一半白屏）。这里只认传进来的 `route`。
 *
 * `page = x` 一律换成 `go(x)`，`page = null` 换成 `back()` —— 行为完全不变，
 * 只是把"改路由"这件事收口，以后要加守卫（未登录 / 未保存提示）只改一处。
 */
/**
 * 2026-11-25 模块开关门禁：flag 关时页面不渲染，给一句说明而不是白屏。
 * 入口列表（tab / 首页宫格 / 设置行）各自也会按同一个 flag 隐藏，这里是第二道闸。
 * ⚠️ 登录 / 协议 / 线路状态**不走**这里，避免开关配错把自己锁死。
 */
@Composable
internal fun FeatureGate(flag: String, onBack: () -> Unit, content: @Composable () -> Unit) {
    // 2026-11-29：读一下开关版本，服务端把某个模块关掉时这一页会**当场**变成
    // 「该功能已关闭」，而不是等用户重进。二级页拦截 + tab 隐藏是同一套口径
    // （tab 在 Shell 里，入口在 HomeTab / MeTab / SettingsMoreScreen 里）。
    val v = com.aevis.android.data.Api.featureVer
    val on = remember(v, flag) { com.aevis.android.data.Api.featureEnabled(flag) }
    if (on) content()
    else ComingSoonScreen(com.aevis.android.core.I18n.tr("该功能已关闭"), onBack = onBack)
}

@Composable
private fun SubPageHost(
    route: String,
    go: (String?) -> Unit,
    goNow: (String?) -> Unit = {},
    back: () -> Unit,
    setBackTo: (String?) -> Unit,
    onSignOut: () -> Unit
) {
    // 125：每个二级页**自己铺背景**（不再是根容器垫一张、各页透出来）。
    // 切页时这层跟着该页重绘；图只解一次，走 `AppBackdropCache`。
    PageBackdrop {
    when {
        // 人设详情：下载 → 留在详情页（按钮变「开始聊天」）；
        //             已下载 → 进对话；「编辑这个角色」→ 本地编辑页
        // #3：返回进入前那一层（不是直接回主界面）
        route.startsWith("persona:") ->
            PersonaDetailScreen(
                pid = route.removePrefix("persona:"),
                onBack = back,
                onStartChat = { go("chat:" + it) },
                onEdit = { go("personaedit:" + it) }
            )
        // 2026-11-16 创建 / 编辑人设：同一个页面，用 existingId 区分。
        // 保存完直接进对话 —— 用户刚写完一个角色，下一步一定是想跟它说话。
        route == "personanew" ->
            PersonaEditScreen(existingId = null, onBack = back, onSaved = { go("chat:" + it) })
        // 角色设置（2026-11-16，88）：聊天页右上角 ⋯ 直接进这页
        route.startsWith("roleset:") -> {
            val rp = route.removePrefix("roleset:")
            RoleSetScreen(
                pid = rp,
                onBack = back,
                onOpenPersona = { go("personaedit:" + rp) },
                onOpenLibrary = { go("library") }
            )
        }
        route.startsWith("personaedit:") ->
            PersonaEditScreen(
                existingId = route.removePrefix("personaedit:"),
                onBack = back,
                onSaved = { go("chat:" + it) }
            )
        // 群聊（2026-11-16）：建群 / 群聊 / 加人。
        // `groupadd:` 放在 `group:` 前面判 —— 两个前缀目前互不包含，
        // 但先判"更长更像的"是稳的写法，以后再加 `groupxxx` 也不会踩。
        route == "groupnew" ->
            GroupCreateScreen(onBack = back, onCreate = { go("group:" + it) })
        route.startsWith("groupadd:") ->
            GroupAddMemberScreen(
                gid = route.removePrefix("groupadd:"),
                // 加完/返回都回到群聊页：进这页时 backTo 已经就是那个群，
                // 所以走 `back()` 即可 —— 115 起不再用 `go("group:…")`（那会把它记成新的一层）
                onBack = back,
                onDone = back
            )
        // 群资料（2026-11-16，95）：头像 + 群名。两个入口：
        //   · 聊天列表（点头像 / 长按「群资料」）→ 返回列表
        //   · 群聊里（顶栏群头像 / ⋯ 菜单）→ 返回**那个群**，不是回列表
        // 两个入口各自把 `backTo` 写好（列表那侧写 null），这里只认 `backTo`。
        route.startsWith("groupprofile:") ->
            GroupProfileScreen(
                gid = route.removePrefix("groupprofile:"),
                onBack = back
            )
        route.startsWith("group:") ->
            GroupChatScreen(
                gid = route.removePrefix("group:"),
                onBack = back,
                onAddMember = { go("groupadd:" + route.removePrefix("group:")) },
                onOpenPersona = { go("persona:" + it) },
                onOpenProfile = { gid ->
                    setBackTo("group:" + gid)
                    go("groupprofile:" + gid)
                }
            )
        // 同一个 MallScreen，两个入口用两个标题：从「商城」进来的叫商城，
        // 从「广场」进来的叫人设广场（用户得能对上自己点的是哪个）
        // 商城 / 广场（2026-11-16 起是**两套分段**，同一个 composable）：
        //   `mall`  = 商城：会员 / 音色包 / 墨点
        //   `mallpt`= 商城·墨点那一段（首页额度卡的「充值」直接落这儿）
        //   `plaza` = 广场：人设 / 表情包
        route == "mall" -> FeatureGate("shop", back) {
            MallScreen(
                onBack = back, onOpenPersona = { go("persona:" + it) },
                title = "商城", isPlaza = false
            )
        }
        // 2026-12-04：首页「用量提升」直接落到**额度**分类（用户明确反对跳会员）
        route == "mallquota" -> FeatureGate("shop", back) {
            MallScreen(
                onBack = back, onOpenPersona = { go("persona:" + it) },
                title = "商城", isPlaza = false, startTab = 1
            )
        }
        route == "mallpt" -> FeatureGate("shop", back) {
            MallScreen(
                onBack = back, onOpenPersona = { go("persona:" + it) },
                title = "商城", isPlaza = false, startTab = 2
            )
        }
        route == "browser" -> BrowserScreen(onBack = back)
        route == "inbox" -> InboxScreen(onBack = back)
        route == "about" -> AboutScreen(
            onBack = back,
            // 2026-11-25：线路状态基础入口永远可达，不受 serverStatus 开关影响
            onOpenServerStatus = { go("serverstatus") },
            // 2026-12-03：法律文档在 App 内用 WebView(UTF-8) 渲染，不再跳浏览器
            onOpenLegal = { key -> go("legal:" + key) }
        )
        // 隐私政策 / 用户协议 / 第三方 SDK 清单（2026-12-03）
        route.startsWith("legal:") -> {
            val key = route.removePrefix("legal:")
            LegalScreen(
                key = key,
                title = when (key) {
                    "privacy" -> tr("隐私政策")
                    "terms" -> tr("用户协议")
                    "sdk" -> tr("第三方 SDK 清单")
                    else -> tr("文档")
                },
                onBack = back
            )
        }
        route == "music" -> MusicScreen(onBack = back)
        route == "chatlook" ->
            ChatSettingsScreen(onBack = back, onOpenBackground = { go("chatbg") })
        // 聊天背景是从「聊天外观」进来的：返回走 back()，别再 go("chatlook") ——
        // 那会把 backTo 记成 chatbg 自己，于是 chatbg ⇄ chatlook 互相弹（115 修）
        route == "chatbg" -> ChatBgScreen(onBack = back)
        route == "diary" -> DiaryScreen(onBack = back)
        route.startsWith("diary:") ->
            DiaryScreen(onBack = back, onlyPid = route.removePrefix("diary:"))
        // 2026-12-12：字体从「单文件（只影响日记）」升级成**本地字体库** ——
        // 可导入多个、可删、换完全 App 立刻生效（`FontStore.version` 在 MainActivity 根节点订阅）。
        route == "font" -> FontSettingsScreen(onBack = back)
        route == "models" -> FeatureGate("modelStatus", back) { ModelScreen(onBack = back) }
        route == "wxbind" -> WxBindScreen(onBack = back)
        // 2026-11-28：QQ 接入（扫码出六位码 → QQ 会话内发码确认 → 自动变已绑定）
        // 2026-12-11：页内「可用工具」那行跳全局工具页（工具不分机器人）
        route == "qqbind" -> QQBindScreen(onBack = back, onOpenTools = { go("tools") })
        // 2026-12-11：全局「工具」（所有角色 + QQ 回复统一生效）
        route == "tools" -> ToolsScreen(onBack = back)
        route == "checkin" -> FeatureGate("growth", back) { CheckinScreen(onBack = back) }
        route == "recharge" -> FeatureGate("member", back) { RechargeScreen(onBack = back) }
        route.startsWith("chat:") -> FeatureGate("chat", back) {
            ChatScreen(
                pid = route.removePrefix("chat:"),
                onBack = back,
                // 2026-12-12 用户口径：聊天页右上角三点**直接跳角色设置整页**，
                // 原来那条 `chatset:`（ChatSettingsSheet 半窗二级菜单）已整块删除，
                // 只留这一条主路径 —— 聊天设置本身仍在角色设置页的「聊天模式」里。
                onOpenRoleSet = { goNow("roleset:" + it) },
                onOpenPersona = { goNow("persona:" + it) },
                onOpenLook = { setBackTo("chat:" + it); goNow("chatlook") },
                onOpenDiary = { setBackTo("chat:" + it); goNow("diary:" + it) },
                onOpenModels = { setBackTo("chat:" + it); goNow("models") }
            )
        }
        // 个人账号页（2026-11-16，92）：头像+昵称点进来
        route == "account" -> AccountCardScreen(
            onBack = back,
            onOpenCloud = { go("cloud") },
            onOpenLang = { go("lang") },
            onSignOut = onSignOut
        )
        route == "lang" -> LangScreen(onBack = back)
        route == "permission" -> PermissionScreen(onBack = back)
        // 2026-11-15：这几条之前没有分支，点进去就是一片白
        route == "cloud" -> CloudScreen(onBack = back)
        route == "settingsmore" -> SettingsMoreScreen(
            onBack = back,
            onOpen = { go(it) }
        )
        // 2026-11-25：社区与活动（增长链接热更新 / 邀请码 / 活动 / 对话日志）
        route == "growth" -> FeatureGate("growth", back) {
            GrowthScreen(onBack = back, onOpenLogs = { go("chatlogs") })
        }
        // 2026-12-04：对话日志数据看板（统计 / 趋势 / 模型占比 / 每轮日志）
        route == "chatlogs" -> ChatLogScreen(onBack = back)
        // 线路状态属于基础入口：不受 serverStatus 开关隐藏，否则配错会把自己锁死
        route == "serverstatus" -> ServerStatusScreen(onBack = back)
        route == "settings2" -> FeatureGate("plugins", back) {
            Settings2Screen(onBack = back, onOpenPage = { go(it) })
        }
        route == "plaza" -> FeatureGate("plaza", back) {
            MallScreen(
                onBack = back, onOpenPersona = { go("persona:" + it) },
                // 2026-11-24「创建」入口：广场里能自己搓人设（本地创建）
                onCreatePersona = { go("personanew") },
                title = "广场", isPlaza = true
            )
        }
        // 2026-11-24：首页用量卡「按次计费」直接落到商城的按次 tab（index 3）
        route == "mallcall" -> FeatureGate("shop", back) {
            MallScreen(
                onBack = back, onOpenPersona = { go("persona:" + it) },
                title = "商城", isPlaza = false, startTab = 3
            )
        }
        route == "group" -> ComingSoonScreen(tr("群聊"), onBack = back)
        // 2026-12-11：主页「服务」宫格新增的四个入口（用户：「有些功能可以在主页
        // 那个服务那里去加」）。落地页都是占位页（只有图标 + 「正在接入，稍后开放」），
        // 门禁 flag 与入口那格用的是同一个，后台关掉就进不来。
        route == "emojipack" -> FeatureGate("stickers", back) { EmojiPackScreen(onBack = back) }
        route == "invite" -> FeatureGate("invite", back) { InviteScreen(onBack = back) }
        route == "promotion" -> FeatureGate("growth", back) { PromotionScreen(onBack = back) }
        route == "importdeepseek" -> FeatureGate("chat", back) {
            ImportDeepSeekScreen(onBack = back, onOpenChat = { go("chat:" + it) })
        }
        // 2026-11-16：表情包不再是「即将上线」，接的是能看的那一版
        route == "emoji" -> FeatureGate("stickers", back) { EmojiScreen(onBack = back) }
        // 资源库（2026-11-16，129）：本地消息里的照片 / 视频 / 文档
        route == "library" -> LibraryScreen(onBack = back)
        route == "moments" -> MomentsScreen(onBack = back)
        route == "settings" -> AnimScreen(onBack = back)
        // 兜底：路由写错 / 已下线，别留一张白屏
        else -> ComingSoonScreen(tr("这个页面"), onBack = back)
    }
    }
}

/**
 * 列表首屏入场（2026-11-16）：「整体动画」的另一半。
 *
 * 每行错峰 26ms 淡入 + 上浮 10dp，用 spring 而不是 tween，落下来才有重量感。
 *
 * ⚠️ key 用**条目 id**，不用 index：
 *   · 滚出屏幕再滚回来、数据刷新时不该重播；
 *   · 每次切 tab 都从头演一遍会让人以为界面在闪。
 * 前 12 行错峰，后面的跟第 12 行一起进 —— 长列表不该让人等 3 秒才看到全部。
 */
@Composable
internal fun EnterOnce(key: Any, index: Int, content: @Composable () -> Unit) {
    var shown by remember(key) { mutableStateOf(false) }
    LaunchedEffect(key) {
        // 2026-11-29 对齐 iOS AEMotion.staggerDelay：每级 50ms（原 26ms），封顶 12 级
        kotlinx.coroutines.delay(index.coerceAtMost(12) * AEMotion.STAGGER_STEP_MS.toLong())
        shown = true
    }
    val p by animateFloatAsState(
        targetValue = if (shown) 1f else 0f,
        // 对齐 iOS riseAnimation：spring(response 0.5, damping 0.86)，几乎不弹
        animationSpec = AEMotion.riseSpec,
        label = "enterOnce"
    )
    Box(
        Modifier.graphicsLayer {
            alpha = p.coerceIn(0f, 1f)
            // 对齐 iOS StaggerIn.distance = 14pt（原 10dp）
            translationY = (1f - p) * AEMotion.RISE_DISTANCE_DP.dp.toPx()
        }
    ) { content() }
}

/**
 * 本地图片地址 → 真实文件路径。
 *
 * 2026-11-16：用户自己创建/下载的角色，头像存在 `filesDir/personas/<id>.jpg`，
 * 记的是**绝对路径**（`/data/user/0/…`）。也可能有人给 `file://` 形态，
 * 两种都得能认。
 */
internal fun localImagePath(url: String): String =
    if (url.startsWith("file:")) android.net.Uri.parse(url).path.orEmpty() else url

/**
 * 这个地址是不是**本机文件**。
 *
 * ⚠️ 2026-11-16 回归 bug（用户真机截图：广场六个人设头像全是"沈/温/顾…"首字占位）：
 * 服务器返回的头像是**相对路径** `/v1/media/9f4c…jpg`，也以 `/` 开头。
 * 上一版只判 `url.startsWith("/")` 就当本地文件去 `decodeFile`，
 * 结果是 `/v1/media/x.jpg` 这种路径根本不存在 → 必然 null → 全站头像退回首字母。
 *
 * 所以这里只认**真·本地前缀**：
 *   · `file:`                                   —— 我们自己可能写成 file:// 形态
 *   · `/data/`   —— filesDir 真实路径 `/data/user/0/com.aevis.android/files/personas/x.jpg`
 *   · `/storage/`、`/sdcard/` —— 万一以后改成存外部目录
 * 其余（尤其 `/v1/media/...` 这种服务端相对路径）一律**走网络**。
 *
 * 新增本地图片目录时，记得往这里补前缀，别再图省事写 `startsWith("/")`。
 */
internal fun isLocalFile(url: String): Boolean =
    url.startsWith("file:") ||
        url.startsWith("/data/") ||
        url.startsWith("/storage/") ||
        url.startsWith("/sdcard/")

/**
 * 头像。有 URL 就真加载，没有/加载失败就用名字首字母 ——
 * 用户 2026-11-14：「这个账号的头像也不行」——之前永远是首字母，因为从来没拉过 avatar。
 *
 * 1.1.120：加 `seed` —— 人设头像走 [PersonaAvatar] 传 id，首字兜底按哈希取色
 * （同一个角色跨页面同色），不再一律浅紫。
 */
@Composable
fun Avatar(url: String, name: String, size: Dp, seed: String = "") {
    // 动图优先（2026-11-16，94）：本地文件 / 网络 URL 都支持 GIF、animated WebP。
    // 解码失败或不是动图就落回下面的静态位图路径（原逻辑不变）。
    val animated = rememberAnimatedAvatar(url)
    if (animated != null) {
        AvatarAnimated(animated, name, size)
        return
    }
    val appCtx = LocalContext.current.applicationContext
    var bmp by remember(url) { mutableStateOf<android.graphics.Bitmap?>(null) }
    LaunchedEffect(url) {
        if (url.isEmpty()) { bmp = null; return@LaunchedEffect }
        // 2026-11-16：只有**真·本地路径**才读文件（用户在编辑页选的头像）。
        // ⚠️ 不能再简单判 `startsWith("/")` —— 服务端头像 `/v1/media/xxx.jpg`
        // 也以 / 开头，那样会被当成本地文件 decodeFile → null → 全站头像变首字母。
        if (isLocalFile(url)) {
            bmp = withContext(Dispatchers.IO) {
                val b = runCatching {
                    android.graphics.BitmapFactory.decodeFile(localImagePath(url))
                }.getOrNull()
                // 本地图坏了（文件被删、不是合法图片）要能一眼看出来 ——
                // 否则用户只看到首字母，分不清是"路径判错"还是"图没了"
                if (b == null) android.util.Log.w("AevisAvatar", "local decode null: $url")
                b
            }
            return@LaunchedEffect
        }
        bmp = withContext(Dispatchers.IO) {
            // 2026-11-14 用户：「你要缓存在本地…你不要每次都要拉取，要缓存在本地加密」
            // 先看加密缓存，没有再下载；下载到的转 JPEG 存回去。
            val ck = "img:" + url
            val cached = com.aevis.android.core.SecureCache.getBytes(appCtx, ck)
            if (cached != null) {
                android.graphics.BitmapFactory.decodeByteArray(cached, 0, cached.size)
            } else {
                val b = runCatching { Api.fetchImage(url) }
                    .onFailure { android.util.Log.e("AevisAvatar", "load fail: " + url, it) }
                    .getOrNull()
                if (b != null) {
                    runCatching {
                        val out = java.io.ByteArrayOutputStream()
                        b.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, out)
                        com.aevis.android.core.SecureCache.putBytes(appCtx, ck, out.toByteArray())
                    }
                }
                b
            }
        }
    }
    val f = bmp
    val tint = if (seed.isBlank()) V2.accent else avatarSeedColor(seed)
    Box(
        Modifier.size(size).clip(CircleShape)
            .background(tint.copy(alpha = 0.14f)),
        contentAlignment = Alignment.Center
    ) {
        if (f != null) {
            Image(
                bitmap = f.asImageBitmap(), contentDescription = name,
                contentScale = ContentScale.Crop,
                modifier = Modifier.size(size).clip(CircleShape)
            )
        } else {
            // 只有真的没图、也没名字时才什么都不画（**不再固定显示 "A"**）
            val initial = name.take(1)
            if (initial.isNotBlank()) {
                Text(
                    initial, fontSize = (size.value * 0.40f).sp, color = tint,
                    fontWeight = FontWeight.Medium
                )
            }
        }
    }
}

/**
 * 页头 —— 对 iOS 的 `V2TopBar`。
 *
 * 2026-11-14 修：之前用 `V2.display`(28) + Bold 当页标题，而 iOS 是
 * `V2.title`(20) + semibold，光这一处就差 8pt，一进页面就"不是那个味"。
 * 副标题也从 14 收到 12（iOS 的 V2.tiny），透明度 0.42 对齐。
 */
@Composable
private fun Header(
    title: String,
    sub: String? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    // 2026-11-16：从 Column 改成 Row —— 「聊天」页要在标题右边放一颗 ＋，
    // 原来纯 Column 的结构塞不进去，各处只能把按钮塞到下面的内容区里。
    Row(
        Modifier.fillMaxWidth().padding(
            // 2026-11-14 用户第二次说「顶部还是没有安全区」——
            // statusBarsPadding 是生效的（标题没被状态栏压住），但 Header 自己只留了 6dp，
            // 视觉上就是"贴着状态栏"。iOS 那边顶栏在 NavigationStack 的安全区之下、
            // 再叠 6pt，安卓这边没有那层，得自己补上。
            start = V2.gutter, end = V2.gutter, top = 16.dp, bottom = 10.dp
        ),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text(tr(title), fontSize = V2.title, fontWeight = FontWeight.SemiBold)
            if (sub != null) {
                Spacer(Modifier.height(2.dp))
                Text(
                    tr(sub), fontSize = V2.tiny,
                    color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.42f)
                )
            }
        }
        if (trailing != null) trailing()
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(
        tr(text),
        fontSize = V2.sub, fontWeight = FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f),
        modifier = Modifier.padding(
            start = V2.gutter, top = V2.sectionGap, bottom = 8.dp
        )
    )
}

/** 一行：图标 + 标题/副标题 + 右箭头。点不开的会如实说「正在接入」。*/
@Composable
private fun RowItem(
    @DrawableRes icon: Int,
    title: String,
    sub: String? = null,
    tint: Color = V2.accent,
    trailing: String? = null,
    onClick: (() -> Unit)? = null
) {
    val ctx = LocalContext.current
    Row(
        Modifier.fillMaxWidth().heightIn(min = V2.rowHeight)
            .tapable {
                if (onClick != null) onClick()
                else Toast.makeText(ctx, "「$title」正在接入安卓版", Toast.LENGTH_SHORT).show()
            }
            // 🔴 2026-11-15 用户第三次说：「我小箭头点的这些按钮直接往右边移一点…
            //    你往右边移一点会死吗」——
            //    前两次我都以为是按钮形状的问题，实际上根因在这里：**RowItem 只有纵向
            //    内边距，横向是 0**，所以圆形图标直接贴着卡片左边缘。补上 gutter。
            .padding(horizontal = V2.gutter, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        IconBox(icon, tint)
        Spacer(Modifier.width(13.dp))
        Column(Modifier.weight(1f)) {
            Text(tr(title), fontSize = V2.body, fontWeight = FontWeight.Medium)
            if (sub != null) {
                Spacer(Modifier.height(2.dp))
                Text(tr(sub), fontSize = V2.tiny,
                    color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f))
            }
        }
        if (trailing != null) {
            Text(trailing, fontSize = V2.tiny,
                color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.35f))
            Spacer(Modifier.width(6.dp))
        }
        Icon(
            painterResource(R.drawable.ic_row_chevron), null,
            tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.22f),
            modifier = Modifier.size(14.dp)
        )
    }
}

/** 一张卡里若干行，行间一条淡分割线。*/
@Composable
private fun CardGroup(content: @Composable ColumnScope.() -> Unit) {
    V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) { content() }
}

@Composable
private fun RowDivider() {
    HorizontalDivider(
        Modifier.padding(start = 66.dp),
        thickness = 0.5.dp,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f)
    )
}

// ------------------------------------------------------------------ 主页

/**
 * 主页（2026-11-15，按忆伴的结构重做）。
 *
 * 用户给了 30 张截图，明确说「人家的 UI 其实做的是很完美的那种」。结构：
 *   问候头 → 用量额度卡（带进度条和折算次数）→ 服务网格 → 发现网格 → 好友横排
 *
 * 「用量额度」这块是用户反复提的「积分也看不了」——现在把墨点数和能聊几次都摊开写。
 */
/** 首页顶栏图标（2026-12-19 照壳忆伴 homeTopBar：40dp 触区 + 20dp 线稿图标）。 */
@Composable
private fun HomeTopIcon(@DrawableRes icon: Int, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.size(40.dp).clip(CircleShape).tapable { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Icon(
            painterResource(icon), null,
            tint = ink.copy(alpha = 0.68f),
            modifier = Modifier.size(20.dp)
        )
    }
}

@Composable
private fun HomeTab(
    onOpenPage: (String) -> Unit,
    onOpenChatList: () -> Unit,
    // 2026-11-25：chat 关时「好友」区块不渲染，避免 tab 下标错位
    chatTabOn: Boolean = true,
    // 2026-12-19：顶栏「设置」图标切到设置 tab（mempan homeTopBar 右上的 homeSettingsButton）
    onOpenSettings: () -> Unit = {},
    // BUG-B：Dock 的实际高度（由 Shell 用 onGloballyPositioned 量出来传进来，不写死）
    bottomInset: androidx.compose.ui.unit.Dp = 0.dp
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val homeCtx = LocalContext.current
    var me by remember { mutableStateOf<Api.MeInfo?>(Api.cachedMe()) }
    // 2026-11-25：冷启动先读硬缓存立即显示，再联网刷新（对标 iOS HardCache）
    val cachedWallet = remember { com.aevis.android.core.ColdCache.loadWallet(homeCtx) }
    var points by remember { mutableIntStateOf(cachedWallet?.points ?: -1) }
    // 会员周额度（2026-11-16）：wallet 拿不到就是 null → 会员那块显示「—」，不显示 0
    var member by remember { mutableStateOf<Api.MemberQuota?>(cachedWallet?.member) }
    // 2026-11-24 用量卡：本周额度百分比（真实来自 /v1/quota/state，取不到为 null → 显示「—」）
    var quota by remember {
        mutableStateOf<Api.QuotaState?>(com.aevis.android.core.ColdCache.loadQuota(homeCtx))
    }
    var persons by remember { mutableStateOf<List<Api.Persona>>(emptyList()) }
    // 群聊入口：后台配了群号/群链接就直接跳，没配才弹说明（2026-11-28 接上）
    var qqGroupAsk by remember { mutableStateOf(false) }
    // 主页公告（2026-12-12，热配置 `homeUi.notice` / `welcome`）：关掉只在**本次运行**生效
    var noticeClosed by remember { mutableStateOf(false) }
    val qqScope = rememberCoroutineScope()

    // 2026-12-12（Phase 2）：回前台重拉云端数据的信号。**先读值再当 key**，
    // 不能写成 `LaunchedEffect(CloudSync.epoch.intValue)` 里再去读（那样不会重组）。
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    // 2026-12-13：账号变化信号。换账号后首页的昵称 / 头像 / 墨点 / 好友列表都要重读，
    // 否则 B 登录第一眼看到的是 A 的名字和余额（本地缓存现在都按账号分，重读就是 B 的）。
    val scopeTick = com.aevis.android.core.AccountScope.epoch

    LaunchedEffect(scopeTick) {
        me = Api.cachedMe()
        val w0 = runCatching { com.aevis.android.core.ColdCache.loadWallet(homeCtx) }.getOrNull()
        points = w0?.points ?: -1
        member = w0?.member
        quota = runCatching { com.aevis.android.core.ColdCache.loadQuota(homeCtx) }.getOrNull()
        persons = withContext(Dispatchers.IO) {
            runCatching { PersonaLib.localList() }.getOrElse { emptyList() }
        }
    }

    LaunchedEffect(syncEpoch, scopeTick) {
        // ⚠️ 刷新失败一律**不写 state**（保留上一次的值）：用户最不能接受的是「刷一下变空白」。
        runCatching { Api.me() }.getOrNull()?.let { m ->
            me = m
            Api.saveMe(m)
        }
        // 2026-11-24：额度百分比独立取，不串行等钱包（用户进主页第一眼要看到的是它）
        val freshQuota = withContext(Dispatchers.IO) { runCatching { Api.quotaState() }.getOrNull() }
        if (freshQuota != null) {
            quota = freshQuota
            withContext(Dispatchers.IO) {
                com.aevis.android.core.ColdCache.saveQuota(homeCtx, freshQuota)
            }
        }
        // 钱包：一次拿墨点 + 会员周额度。拿不到就退回 balance() 只刷新墨点
        val w = withContext(Dispatchers.IO) { runCatching { Api.wallet() }.getOrNull() }
        if (w != null) {
            points = w.points
            member = w.member
            withContext(Dispatchers.IO) {
                com.aevis.android.core.ColdCache.saveWallet(homeCtx, w)
            }
        } else {
            // 2026-12-12：以前失败会把 points 写成 -1 → 界面闪一下「—」。
            // 现在只在拿到合法值（>= 0）时才覆盖，失败保留旧墨点、member 也不清空。
            val b = withContext(Dispatchers.IO) { runCatching { Api.balance() }.getOrNull() }
            if (b != null && b >= 0) points = b
        }
        // 2026-11-16：「好友」= 我的角色（本地下载的 + 我创建的），
        // 不再用 `Api.contacts()` —— 那是老口径，会把广场的人也带进来。
        // 2026-12-12：读失败保留旧列表，不置空。
        val freshPersons = withContext(Dispatchers.IO) {
            runCatching { PersonaLib.localList() }.getOrNull()
        }
        if (freshPersons != null) persons = freshPersons
    }

    // 底部留出 Dock 实际高度 + 16dp：否则最后一行（好友名字）被悬浮 Dock 压住
    Column(
        Modifier.fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(bottom = bottomInset + 28.dp)   // 180：16 → 28，最后一行与 Dock 至少留 20dp
    ) {

        // ---------- 顶部浮层栏 homeTopBar（2026-12-19 照壳忆伴 §3.2：46dp 图标行） ----------
        // 左：工具 / 站内信 / 外观；右：模型 / 设置（对应 mempan 的 docs/support/decor + announcement/settings）
        EnterOnce("home-topbar", 0) {
            Row(
                Modifier.fillMaxWidth().height(46.dp).padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                HomeTopIcon(R.drawable.ic_set_sliders) { onOpenPage("tools") }
                HomeTopIcon(R.drawable.ic_row_bell) { onOpenPage("inbox") }
                HomeTopIcon(R.drawable.ic_set_layers) { onOpenPage("settings") }
                Spacer(Modifier.weight(1f))
                // 保留原来的手动刷新（回忆伴的 topbar 没有，但用户之前加过，别丢）
                Box(
                    Modifier.size(40.dp).clip(CircleShape).tapable { com.aevis.android.core.CloudSync.bump() },
                    contentAlignment = Alignment.Center
                ) {
                    Text("↻", fontSize = 17.sp, color = ink.copy(alpha = 0.62f), fontWeight = FontWeight.Medium)
                }
                HomeTopIcon(R.drawable.ic_row_chart) { onOpenPage("models") }
                HomeTopIcon(R.drawable.ic_set_shield) { onOpenSettings() }
            }
        }

        // ---------- 个人资料头（mempan homeProfileEntry：22sp 粗体名 + 会员徽章 + 天气行 + 编辑资料胶囊 + 54dp 头像在右） ----------
        EnterOnce("home-profile", 0) {
            val envLine = runCatching {
                com.aevis.android.core.RealityEnv.envText()
                    .substringBefore("。").removePrefix("当前环境：")
            }.getOrDefault("").ifBlank { tr("在线") }
            val memberLabel = me?.membership.orEmpty().let { v ->
                val s = v.trim().lowercase()
                if (s.isEmpty() || s == "free" || s == "none" || s == "basic" || s == "0") "" else tr("会员")
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(Modifier.weight(1f)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            me?.nickname?.ifBlank { tr("我") } ?: tr("我"),
                            fontSize = 22.sp, fontWeight = FontWeight.Bold, maxLines = 1,
                            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        if (memberLabel.isNotBlank()) {
                            Spacer(Modifier.width(8.dp))
                            Row(
                                Modifier.height(20.dp).clip(CircleShape)
                                    .background(V2.accent.copy(alpha = 0.12f))
                                    .padding(horizontal = 6.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(memberLabel, fontSize = 11.sp, color = V2.accentDeep)
                            }
                        }
                    }
                    Spacer(Modifier.height(4.dp))
                    Text(
                        envLine, fontSize = 13.sp, color = ink.copy(alpha = 0.55f),
                        maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                    )
                    Spacer(Modifier.height(6.dp))
                    Row(
                        Modifier.height(24.dp).clip(CircleShape).background(V2.searchSurface)
                            .tapable { onOpenPage("account") }
                            .padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(tr("编辑资料"), fontSize = 11.sp, color = ink.copy(alpha = 0.6f))
                    }
                }
                Spacer(Modifier.width(12.dp))
                Avatar(me?.avatar.orEmpty(), me?.nickname?.ifBlank { "我" } ?: "我", 54.dp)
            }
        }

        // ---------- 搜索框（mempan homeSearchField：36dp 胶囊，点击进聊天列表搜索） ----------
        EnterOnce("home-search", 0) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .padding(top = 10.dp, bottom = 4.dp)
                    .height(36.dp).clip(CircleShape).background(V2.searchSurface)
                    .tapable { onOpenChatList() }
                    .padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    painterResource(R.drawable.ic_search), null,
                    tint = ink.copy(alpha = 0.45f), modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text(tr("搜索聊天记录"), fontSize = 13.sp, color = ink.copy(alpha = 0.45f))
            }
        }

        // ---------- 公告条（热配置 homeUi.notice / welcome，2026-12-12）----------
        // 后台填了就显示一行，右上角 ✕ 关掉只在本次运行生效（不写盘，重启再出现）。
        // 两段都空 → 整条不渲染，位置回到原来的间距，不影响老布局。
        run {
            val notice = com.aevis.android.core.HotConfig.homeNotice()
            val welcome = com.aevis.android.core.HotConfig.homeWelcome()
            if (!noticeClosed && (notice.isNotBlank() || welcome.isNotBlank())) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = V2.gutter, vertical = 6.dp)
                        .clip(squircle(14.dp))
                        .background(ink.copy(alpha = 0.045f))
                        .padding(start = 14.dp, top = 10.dp, end = 6.dp, bottom = 10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        if (notice.isNotBlank()) Text(
                            notice, fontSize = 12.5.sp, lineHeight = 18.sp,
                            color = ink.copy(alpha = 0.78f)
                        )
                        if (welcome.isNotBlank()) {
                            if (notice.isNotBlank()) Spacer(Modifier.height(3.dp))
                            Text(
                                welcome, fontSize = 11.5.sp, lineHeight = 17.sp,
                                color = ink.copy(alpha = 0.5f)
                            )
                        }
                    }
                    Box(
                        Modifier.size(28.dp).tapable { noticeClosed = true },
                        contentAlignment = Alignment.Center
                    ) {
                        // 用字形当关闭键：既不加资源、也不会被各家 ROM 描边成方块
                        Text("✕", fontSize = 13.sp, color = ink.copy(alpha = 0.45f))
                    }
                }
            }
        }

        // ---------- 用量额度卡（2026-11-24 对标参考图重做）----------
        // 大数字 = 剩余百分比；横条满时蓝色渐变、用掉部分变灰、猫头随剩余量滑动；
        // 免费用量条数 + 重置时间单独一行；墨点是独立单位，拆开显示、不参与本周额度。
        EnterOnce("home-usage", 1) {
        V2Card(Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)) {
            // 标题行 + 两个入口胶囊
            Row(verticalAlignment = Alignment.CenterVertically) {
                // 2026-12-19 照壳忆伴 usageTitle：15sp 主文字（原来 13sp 次文字）
                Text(tr("用量额度"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    color = ink)
                Icon(
                    painterResource(R.drawable.ic_chevron), null,
                    tint = ink.copy(alpha = 0.35f), modifier = Modifier.size(14.dp)
                )
                Spacer(Modifier.weight(1f))
                // 2026-11-25：会员 / 商城入口按 flag 门禁（默认关）
                if (Api.featureEnabled("member")) {
                    // 用量提升：黄底猫头 —— 2026-12-04 改成跳**额度**分类（用户反对跳会员）
                    Row(
                        Modifier.clip(squircle(9.dp))
                            .background(Color(0xFFFFD66B))
                            .tapable { onOpenPage("mallquota") }
                            .padding(horizontal = 8.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_cat_line), null,
                            tint = Color(0xFF6B4E00), modifier = Modifier.size(15.dp)
                        )
                        Spacer(Modifier.width(4.dp))
                        Text(tr("用量提升"), fontSize = 10.5.sp,
                            fontWeight = FontWeight.SemiBold, color = Color(0xFF4A3600))
                    }
                    Spacer(Modifier.width(6.dp))
                }
                if (Api.featureEnabled("shop")) {
                    // 按次计费：黄底 + NEW 红标，跳商城「按次」tab
                    Box(
                        Modifier.clip(squircle(9.dp))
                            .background(Color(0xFFFFD66B))
                            .tapable { onOpenPage("mallcall") }
                            .padding(horizontal = 8.dp, vertical = 5.dp)
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(tr("按次计费"), fontSize = 10.5.sp,
                                fontWeight = FontWeight.SemiBold, color = Color(0xFF4A3600))
                            Spacer(Modifier.width(4.dp))
                            Text(
                                "NEW", fontSize = 7.5.sp, fontWeight = FontWeight.Bold,
                                color = Color.White,
                                modifier = Modifier.clip(squircle(4.dp))
                                    .background(Color(0xFFE5484D))
                                    .padding(horizontal = 3.dp, vertical = 1.dp)
                            )
                        }
                    }
                }
            }
            Spacer(Modifier.height(12.dp))

            // 大数字：剩余百分比（真实来自 quota；取不到显示「—」）
            val q = quota
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom) {
                Text(
                    if (q != null) "${q.leftPct}%" else "—",
                    fontSize = 40.sp, fontWeight = FontWeight.Bold,
                    color = ink, letterSpacing = (-2).sp
                )
                Spacer(Modifier.width(10.dp))
                Text(
                    if (q != null) tr("已用 %d%%", q.percent) else tr("额度暂时取不到"),
                    fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f),
                    modifier = Modifier.padding(bottom = 7.dp)
                )
            }
            Spacer(Modifier.height(12.dp))

            // 横条：满（剩余 100%）蓝色渐变满色；已用部分变灰；猫头末端随剩余量滑动
            val leftFrac = if (q != null) (q.leftPct.coerceIn(0, 100)) / 100f else 1f
            BoxWithConstraints(
                Modifier.fillMaxWidth().height(12.dp)
                    .clip(squircle(7.dp))
                    .background(ink.copy(alpha = 0.10f))
            ) {
                // 用掉的部分（右侧）灰色：整条是灰底，左侧覆盖蓝色渐变 = 剩余
                Box(
                    Modifier.fillMaxWidth(leftFrac).fillMaxHeight()
                        .clip(squircle(7.dp))
                        .background(
                            androidx.compose.ui.graphics.Brush.horizontalGradient(
                                listOf(Color(0xFF6FA8E8), Color(0xFF9B8AF0))
                            )
                        )
                )
                // 猫头终点：随剩余量滑动
                Icon(
                    painterResource(R.drawable.ic_cat_line), null,
                    tint = Color.White,
                    modifier = Modifier
                        .offset(x = with(LocalDensity.current) {
                            (maxWidth * leftFrac).toPx().toDp() - 14.dp
                        }.coerceAtLeast(0.dp))
                        .size(14.dp)
                        .align(Alignment.CenterStart)
                )
            }
            Spacer(Modifier.height(10.dp))

            // 底部：左 = 本周额度剩余百分比 + token 当量，右 = 重置时间（取不到不显示）
            // 2026-11-27 用户：「额度是百分比，按 token 来，和模型」——
            // 百分比是进度真源，token 是当量参考；条数口径已废弃（随模型浮动太大）。
            val leftTokens = q?.tokensLeft ?: 0
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    when {
                        q == null -> tr("本周额度 —")
                        leftTokens > 0 -> tr(
                            "本周额度剩 %d%% · 约 %d 万 token",
                            q.leftPct, leftTokens / 10000
                        )
                        else -> tr("本周额度剩 %d%%", q.leftPct)
                    },
                    fontSize = V2.tiny, color = ink.copy(alpha = 0.62f)
                )
                Spacer(Modifier.weight(1f))
                val reset = q?.resetAt.orEmpty()
                if (reset.isNotEmpty()) {
                    Text(
                        tr("%s 重置", reset),
                        fontSize = V2.micro, color = ink.copy(alpha = 0.42f)
                    )
                }
            }

            // 墨点：独立单位，拆开显示，不参与本周额度计算
            HorizontalDivider(
                Modifier.padding(vertical = 10.dp),
                thickness = 0.5.dp, color = ink.copy(alpha = 0.08f)
            )
            if (Api.featureEnabled("shop")) {
                Row(
                    Modifier.fillMaxWidth().tapable { onOpenPage("mallpt") },
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    // 2026-12-12：货币名走热配置 `texts.pointsName`，后台改名这里跟着改
                    Text(
                        tr("%s 余额", com.aevis.android.core.HotConfig.pointsName()),
                        fontSize = V2.tiny, color = ink.copy(alpha = 0.55f)
                    )
                    Spacer(Modifier.weight(1f))
                    // 2026-12-11：「小鱼干」改「墨点」，数字旁边统一挂那颗小墨点
                    InkDot(16.dp)
                    Spacer(Modifier.width(5.dp))
                    Text(
                        if (points >= 0) "$points" else "—",
                        fontSize = V2.sub, fontWeight = FontWeight.SemiBold,
                        color = pointAccentColor()
                    )
                    Spacer(Modifier.width(8.dp))
                    // 2026-12-19 照壳忆伴 usageRecharge：「去充值」软绿小按钮
                    if (Api.featureEnabled("member")) {
                        Box(
                            Modifier.clip(CircleShape).background(V2.brandSoft)
                                .tapable { onOpenPage("recharge") }
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        ) {
                            Text(
                                tr("去充值"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold,
                                color = V2.accentDeep
                            )
                        }
                        Spacer(Modifier.width(4.dp))
                    }
                    Icon(
                        painterResource(R.drawable.ic_chevron_right), null,
                        tint = ink.copy(alpha = 0.3f), modifier = Modifier.size(14.dp)
                    )
                }
            }
        }
        }

        Spacer(Modifier.height(16.dp))

        // ---------- 服务 ----------
        EnterOnce("home-service", 2) {
        SectionTitle(tr("服务"))
        V2Card(Modifier.padding(horizontal = V2.gutter)) {
            // 2026-12-11：先按功能开关过滤出可见项，再交给 HomeIconGrid 自动重排。
            // 关闭任意项后剩余项自动前移补位、均分整行，不留空洞。
            // 路由口径：`mall` = 商城、`plaza` = 广场、`cloud` = 云空间。
            //
            // 2026-12-12：**再叠一层后台热配置**（`hotcfg.homeUi.services`）。
            // key 必须与后端一致；后端没配这一段时 [applyHomeUi] 原样返回默认，
            // 所以「后台没动过」= 现在这排样子，一点不变。
            val serviceItems = mutableListOf<HomeServiceItem>()
            if (Api.featureEnabled("shop"))
                serviceItems.add(HomeServiceItem("shop", tr("商城"), R.drawable.ic_tab_contacts, dog = DogIcon.Shop) { onOpenPage("mall") })
            // 2026-12-12：用户「头像框啥的你就先去掉，因为这个功能我们现在不上」——
            // 首页「装扮」（`look` → chatlook）整块入口删除。气泡外观属于**聊天内**，
            // 仍在「我 → 聊天配置」「设置 → 气泡与配色」里，不算个人资料装扮。
            serviceItems.add(HomeServiceItem("diary", tr("日记"), R.drawable.ic_row_diary) { onOpenPage("diary") })
            if (Api.featureEnabled("modelStatus"))
                serviceItems.add(HomeServiceItem("models", tr("模型"), R.drawable.ic_row_chart) { onOpenPage("models") })
            serviceItems.add(HomeServiceItem("cloud", tr("云空间"), R.drawable.ic_row_layers) { onOpenPage("cloud") })
            // 2026-12-11：用户「在我们主页就是单独做一个工具，这个东西它是所有全局的」
            serviceItems.add(HomeServiceItem("tools", tr("工具"), R.drawable.ic_set_sliders, dog = DogIcon.Tools) { onOpenPage("tools") })
            // 「会员」跟「商城」进同一个页面（商城第一段就是会员）
            if (Api.featureEnabled("member"))
                serviceItems.add(HomeServiceItem("member", tr("会员"), R.drawable.ic_row_persona, dog = DogIcon.Member) { onOpenPage("mall") })
            serviceItems.add(HomeServiceItem("font", tr("字体"), R.drawable.ic_row_emoji) { onOpenPage("font") })
            // 2026-12-11 用户：「有些功能可以在主页那个服务那里去加，知道吗？」
            // 四项都放在原有项**之后**，不打乱上面已经习惯了的位置；
            // 每项各挂自己的开关，后台关掉就自动补位（HomeIconGrid 会重排）。
            if (Api.featureEnabled("stickers"))
                serviceItems.add(HomeServiceItem("emojiPack", tr("表情包"), R.drawable.ic_row_emoji, dog = DogIcon.Emoji) { onOpenPage("emojipack") })
            if (Api.featureEnabled("invite"))
                serviceItems.add(HomeServiceItem("invite", tr("邀请好友"), R.drawable.ic_row_addfriend, dog = DogIcon.Invite) { onOpenPage("invite") })
            if (Api.featureEnabled("growth"))
                serviceItems.add(HomeServiceItem("promo", tr("宣传活动"), R.drawable.ic_row_bolt) { onOpenPage("promotion") })
            if (Api.featureEnabled("chat"))
                serviceItems.add(HomeServiceItem("deepseekImport", tr("导入 DeepSeek"), R.drawable.ic_import, dog = DogIcon.ImportDeepSeek) { onOpenPage("importdeepseek") })
            // 「更多」是基础设置入口，保持可达（里面有线路状态）
            serviceItems.add(HomeServiceItem("more", tr("更多"), R.drawable.ic_row_status) { onOpenPage("settingsmore") })
            HomeIconGrid(applyHomeUi(serviceItems))
        }
        }

        Spacer(Modifier.height(16.dp))

        // ---------- 发现 ----------
        SectionTitle(tr("发现"))
        V2Card(Modifier.padding(horizontal = V2.gutter)) {
            // 2026-12-11：同样按开关过滤后自动重排，关闭项不留空缺。
            // 2026-12-12：跟「服务」一样叠一层 `homeUi.services`（`plaza` / `group` 就在后端默认表里）
            val discoverItems = mutableListOf<HomeServiceItem>()
            if (Api.featureEnabled("plaza"))
                discoverItems.add(HomeServiceItem("plaza", tr("广场"), R.drawable.ic_tab_contacts, dog = DogIcon.Plaza) { onOpenPage("plaza") })
            discoverItems.add(HomeServiceItem("moments", tr("朋友圈"), R.drawable.ic_tab_chat) { onOpenPage("moments") })
            if (Api.featureEnabled("growth"))
                discoverItems.add(HomeServiceItem("checkin", tr("签到"), R.drawable.ic_row_bell) { onOpenPage("checkin") })
            // 群聊：2026-11-28 接上后台配置的官方群（群号 → mqqapi，链接 → 浏览器）
            discoverItems.add(HomeServiceItem("group", tr("群聊"), R.drawable.ic_tab_chat) {
                qqScope.launch {
                    val g = withContext(Dispatchers.IO) {
                        runCatching { Api.qqStatus()?.qqGroup }.getOrNull().orEmpty()
                    }
                    if (g.isBlank()) {
                        qqGroupAsk = true
                        return@launch
                    }
                    val uri = if (g.startsWith("http")) Uri.parse(g)
                    else Uri.parse(
                        "mqqapi://card/show_pslcard?src_type=internal&version=1" +
                            "&uin=" + g + "&card_type=group")
                    val ok = runCatching {
                        homeCtx.startActivity(Intent(Intent.ACTION_VIEW, uri))
                    }.isSuccess
                    if (!ok) {
                        // 没装 QQ / 深链被拦：退化成浏览器打开
                        val web = if (g.startsWith("http")) g
                        else "https://qun.qq.com/m/qun/qunmanage/index.html?gc=" + g
                        runCatching { homeCtx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(web))) }
                            .onFailure { qqGroupAsk = true }
                    }
                }
            })
            HomeIconGrid(applyHomeUi(discoverItems))
        }

        Spacer(Modifier.height(16.dp))

        // ---------- 好友（2026-11-16 改成一行一个）----------
        // 用户：横排头像只看得见小字，认不出谁是谁 → 换成聊天列表那种行：
        // 44dp 头像 + 名字（15sp Medium）+ chevron，行高 60dp，卡内 0.5dp 分割线。
        // 最多 5 行，多的收成「查看全部 N 个 →」（跳到聊天 tab）。
        if (chatTabOn && persons.isNotEmpty()) {
            SectionTitle(tr("好友"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                persons.take(5).forEachIndexed { i, p ->
                    if (i > 0) Box(
                        Modifier.fillMaxWidth().height(0.5.dp)
                            .background(ink.copy(alpha = 0.07f))
                    )
                    Row(
                        // 116：60dp 是"正常字号下的好看高度"，改成最小高度 + 上下留白，
                        // 系统字号拉满时两行字才不会被裁掉。
                        Modifier.fillMaxWidth().heightIn(min = 60.dp)
                            .tapable { onOpenPage("chat:" + p.id) }
                            .padding(horizontal = V2.gutter, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        PersonaAvatar(p.id, p.avatar, p.name, 44.dp)
                        Spacer(Modifier.width(12.dp))
                        Text(
                            p.name, fontSize = 15.sp, fontWeight = FontWeight.Medium,
                            maxLines = 1, modifier = Modifier.weight(1f)
                        )
                        Icon(
                            painterResource(R.drawable.ic_row_chevron), null,
                            tint = ink.copy(alpha = 0.25f),
                            modifier = Modifier.size(14.dp).rotate(180f)
                        )
                    }
                }
                if (persons.size > 5) {
                    Box(
                        Modifier.fillMaxWidth().height(0.5.dp)
                            .background(ink.copy(alpha = 0.07f))
                    )
                    Row(
                        Modifier.fillMaxWidth()
                            .tapable { onOpenChatList() }
                            .padding(horizontal = V2.gutter, vertical = 13.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            tr("查看全部 %d 个 →", persons.size),
                            fontSize = V2.tiny, color = V2.accent,
                            fontWeight = FontWeight.Medium
                        )
                    }
                }
            }
        }

        Spacer(Modifier.height(28.dp))
    }

    // ---------- 群聊入口（2026-11-16 先占位）----------
    // 用户要「发现 → 群聊」进 QQ 群。**群号和链接还没给**，所以这里只弹一句说明，
    // 绝不编一个群号 —— 编了用户点进去是个空群 / 错群，比没有入口更糟。
    // 拿到真实群号后把 `知道了` 换成 `Intent(ACTION_VIEW, Uri.parse("mqqapi://…"))` 即可。
    if (qqGroupAsk) {
        AlertDialog(
            onDismissRequest = { qqGroupAsk = false },
            title = { Text(tr("去 QQ 群聊？")) },
            text = {
                Text(
                    tr("群号和链接还在配，配好就放上来。"),
                    fontSize = V2.sub
                )
            },
            confirmButton = {
                TextButton(onClick = { qqGroupAsk = false }) { Text(tr("知道了")) }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }
}

/**
 * 首页九宫格里的一格（2026-11-16 改版）。
 *
 * 用户截图指出的问题：「一看就是安卓味」的来源之一是那排**彩色圆角底**图标
 * （商城黄 / 装扮紫 / 日记蓝…），八个颜色一起很花。现在改成：
 *   · **透明底**，只有一个线性单色图标 22dp；
 *   · 颜色用 `onSurface@0.82` —— 深色自动白、浅色自动黑，跟着主题走；
 *   · 整格 56dp 高、由外层 Row 用 `weight(1f)` 保证四列等宽。
 */
/**
 * 首页宫格自动重排（2026-12-11）：先按功能开关过滤出可见项，再每 4 个一行、
 * 每行用 weight(1f) 均分。关闭任意项后剩余项自动前移补位、填满整行，
 * 不留中间空洞或边缘空缺。用户原话：「藏入口后自动优化当前页面，别显得怪」。
 */
/**
 * 首页宫格里的一项（2026-12-12）。
 *
 * `key` 与后端热配置 `hotcfg.homeUi.services[].key` **一一对应**：
 * `shop` / `member` / `plaza` / `emojiPack` / `tools` / `invite` / `promo` /
 * `deepseekImport` / `qq` / `group` 是后端默认表里已有的；`diary`、
 * `models`、`cloud`、`font`、`more`、`moments`、`checkin` 是客户端本地项，
 * 后端哪天想管它们，按这些 key 下发就会生效。
 * （`look`（装扮）已于 2026-12-12 按用户要求整块砍掉，后端再下发也不会出现。）
 */
private data class HomeServiceItem(
    val key: String,
    val label: String,
    val icon: Int,
    /**
     * 2026-12-12：这一格改画**小狗矢量图标**（见 `DogIcons.kt`）。
     * 非空时 [HomeIcon] 优先走 `DogIconView`，[icon]（本地 drawable）只作为兜底/占位保留 ——
     * 这样后端 `homeUi.services[].icon` 将来要下发图片也不会跟这里的字段打架。
     * 没指定的项（日记 / 模型 / 云空间 / 字体 / 更多…）继续用原 drawable，先不动。
     *
     * 位置刻意放在 [action] **前面**：这样 `HomeServiceItem(..., dog = DogIcon.Shop) { ... }`
     * 的尾随 lambda 仍然落到 `action` 上，二十几处老调用一行都不用改。
     */
    val dog: DogIcon? = null,
    val action: () -> Unit
)

/**
 * 用热配置 `homeUi.services` 调整默认宫格（2026-12-12）。
 *
 * 规则（与后端 `aevis_hotcfg` 的 homeUi 契约一致）：
 * 1. 后端声明过、客户端也认识的项：按 `sort` 升序排在前；`enabled=false` 直接不显示；
 *    `label` 非空就覆盖默认文案（图标仍用本地 drawable，`icon` 字段先不收 URL）。
 * 2. 后端没声明的项：保持默认相对顺序接在后面 —— 后端漏配一项也不会把功能弄丢。
 * 3. `homeUi` 整段缺失 / `services` 为空 / 解析炸了：**原样返回默认列表**，
 *    即「后台没动过」时这排宫格跟以前一模一样。
 * 4. 全部被后端关掉（算出空表）：仍旧回落到默认，绝不出现空宫格。
 */
private fun applyHomeUi(defaults: List<HomeServiceItem>): List<HomeServiceItem> {
    val declared = runCatching { com.aevis.android.core.HotConfig.homeServices() }
        .getOrElse { emptyList() }
    if (declared.isEmpty()) return defaults

    val byKey = defaults.associateBy { it.key }
    val touched = HashSet<String>(declared.size)
    val head = ArrayList<HomeServiceItem>(declared.size)
    declared.sortedBy { it.sort }.forEach { s ->
        val d = byKey[s.key] ?: return@forEach      // 客户端不认识的 key：跳过，不崩
        if (!touched.add(d.key)) return@forEach     // 后端重复下发同一个 key：只认第一条
        if (!s.enabled) return@forEach              // 关掉的不显示
        head.add(d.copy(label = s.label.ifBlank { d.label }))
    }
    val tail = defaults.filter { it.key !in touched }
    val out = head + tail
    return out.ifEmpty { defaults }
}

@Composable
private fun HomeIconGrid(items: List<HomeServiceItem>) {
    if (items.isEmpty()) return
    items.chunked(4).forEach { row ->
        Row(Modifier.fillMaxWidth()) {
            row.forEach { item ->
                HomeIcon(item.label, item.icon, Modifier.weight(1f), item.dog, item.action)
            }
            // 2026-12-11：不足 4 个的末行补**等宽空位**。以前末行只有 1 项时
            // 它会撑满整行（图标孤零零居中），加了四个服务入口后正好碰到这种情况。
            repeat(4 - row.size) { Spacer(Modifier.weight(1f)) }
        }
        Spacer(Modifier.height(6.dp))
    }
}

@Composable
private fun HomeIcon(
    label: String,
    icon: Int,
    modifier: Modifier = Modifier,
    dog: DogIcon? = null,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
        // 四列等宽靠调用方传 `Modifier.weight(1f)`（`weight` 是 RowScope 的，
        // 这里拿不到，也不该在这里假设自己一定在 Row 里）
        // 116：最小高度而不是固定高度 —— 字号拉满时图标 + 一行字会超 56dp。
        modifier = modifier.heightIn(min = 56.dp).tapable { onClick() }
            .padding(vertical = 6.dp)
    ) {
        // 2026-12-12：有狗图标的格子画狗，没有的继续用原 drawable。
        // 狗是描边矢量、自带墨蓝/腮红/点缀色，所以**不 tint**（tint 会毁掉设计稿）；
        // 原来那 22dp 的 Icon 统一灰一档，狗给到 26dp 才和它视觉配平。
        if (dog != null) {
            DogIconView(dog, size = 26.dp)
        } else {
            Icon(
                painterResource(icon), null,
                tint = ink.copy(alpha = 0.82f), modifier = Modifier.size(22.dp)
            )
        }
        Spacer(Modifier.height(5.dp))
        Text(
            label, fontSize = 11.sp, color = ink.copy(alpha = 0.62f),
            maxLines = 1
        )
    }
}

// ------------------------------------------------------------------ 聊天

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
private fun ChatTab(
    onFindMore: () -> Unit,
    onOpenChat: (String) -> Unit,
    onCreatePersona: () -> Unit,
    onCreateGroup: () -> Unit,
    onOpenGroup: (String) -> Unit,
    // 群资料（头像 / 群名）——2026-11-16，95
    onOpenGroupProfile: (String) -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var list by remember { mutableStateOf<List<Api.Persona>?>(null) }
    // 群（2026-11-16）：纯本地数据，不用等网络
    var groups by remember { mutableStateOf<List<GroupStore.Group>>(emptyList()) }
    var q by remember { mutableStateOf("") }
    // 「＋」的下拉菜单（2026-11-16）
    var plusMenu by remember { mutableStateOf(false) }
    // 长按某行 → 动作菜单 / 二次确认（2026-11-16）
    var askDelete by remember { mutableStateOf<ChatListRow?>(null) }
    var rowConfirm by remember { mutableStateOf<ConfirmAsk?>(null) }
    // 清空后要重排列表：`mixed` 的 remember 靠它变化才会重算
    var sortTick by remember { mutableIntStateOf(0) }

    // 扫一扫：跟「我」页那一行同一个入口（扫电脑上的登录码，给网页授权）。
    // 这里复制一份 launcher 是刻意的 —— 它是 `remember` 出来的，没法跨 Composable 复用。
    val scanLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        if (res.resultCode == Activity.RESULT_OK) {
            val raw = res.data?.getStringExtra("code").orEmpty()
            val ticket = parseScanTicket(raw)
            if (ticket.isEmpty()) {
                Toast.makeText(ctx, tr("这不是 Aevis 的登录码"), Toast.LENGTH_LONG).show()
            } else {
                (ctx as? com.aevis.android.MainActivity)?.handleScanTicket(ticket)
            }
        }
    }

    // 2026-11-15：以前这里是**一张空卡片**（"还没有会话"），点了没反应 ——
    // 整个聊天功能是断的。现在列「群 + 我的角色」，点进去就是对话。
    //
    // 2026-11-16：数据源从 `Api.contacts()` 换成 `PersonaLib.localList()` ——
    // 用户要求「广场只浏览，下载才进我的」，所以这里只该有
    // **下载到本地的 + 我自己创建的**，广场上没下载的一个都不该出现。
    // 1.1.120：订阅本地人设版本 —— 编辑页改完名字/头像回到列表，标题和头像立刻重读。
    // 2026-12-13：再订阅「账号变化」—— A 退出 / B 登录后，这里必须**重新从本机读**，
    // 否则列表里还挂着 A 的会话（本地数据已按账号分键，重读拿到的就是 B 那份）。
    val personaStoreVer = LocalPersonaStore.version
    val scopeTick = com.aevis.android.core.AccountScope.epoch
    LaunchedEffect(personaStoreVer, scopeTick) {
        groups = GroupStore.all()
        list = withContext(Dispatchers.IO) {
            runCatching { PersonaLib.localList() }.getOrElse { emptyList() }
        }
    }

    // 群资料页改完头像/群名返回时要能立刻看到（2026-11-16，95）：
    // 二级页关闭时这个 Composable 不会重建，只能靠 `GroupStore.version` 主动通知。
    val groupsVer = GroupStore.version
    LaunchedEffect(groupsVer) {
        groups = GroupStore.all()
    }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        // 右上角「＋」：新建群聊 / 创建人设 / 扫一扫。
        // 注意**没有**「加人」—— 加人必须有个群做上下文，列表页没有，
        // 放一个灰的选项只会让人点不动还不知道为什么。加人只在群聊页的 ⋯ 菜单里。
        Header("聊天", "点一个人就进对话", trailing = {
            Box {
                Box(
                    Modifier.size(38.dp).clip(CircleShape)
                        .background(ink.copy(alpha = 0.045f))
                        .tapable { plusMenu = true },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        painterResource(R.drawable.ic_tab_plus), null,
                        tint = ink.copy(alpha = 0.62f),
                        modifier = Modifier.size(18.dp)
                    )
                }
                DropdownMenu(expanded = plusMenu, onDismissRequest = { plusMenu = false }) {
                    DropdownMenuItem(
                        text = { Text(tr("新建群聊"), fontSize = V2.body) },
                        onClick = { plusMenu = false; onCreateGroup() }
                    )
                    DropdownMenuItem(
                        text = { Text(tr("创建人设"), fontSize = V2.body) },
                        onClick = { plusMenu = false; onCreatePersona() }
                    )
                    DropdownMenuItem(
                        text = { Text(tr("扫一扫"), fontSize = V2.body) },
                        onClick = {
                            plusMenu = false
                            scanLauncher.launch(
                                Intent(ctx, com.aevis.android.ui.CameraScanActivity::class.java)
                            )
                        }
                    )
                }
            }
        })

        // 搜索（95 起左侧带一颗放大镜 —— 只有一个灰框的输入框在真机上认不出是搜索）
        Row(
            Modifier.padding(horizontal = V2.gutter, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                Modifier.weight(1f).clip(squircle(12.dp))
                    .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f))
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    painterResource(R.drawable.ic_search), null,
                    tint = ink.copy(alpha = 0.3f),
                    modifier = Modifier.size(16.dp)
                )
                Spacer(Modifier.width(8.dp))
                BasicTextField(
                    value = q, onValueChange = { q = it }, singleLine = true,
                    textStyle = androidx.compose.ui.text.TextStyle(
                        fontSize = 14.5.sp, color = ink
                    ),
                    decorationBox = { inner ->
                        if (q.isEmpty()) {
                            Text(tr("搜名字"), fontSize = 14.5.sp,
                                color = ink.copy(alpha = 0.32f))
                        }
                        inner()
                    },
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }

        // ---------- 会话列表（2026-11-16 改成微信那种混排）----------
        // 用户明确要求：群和人**混在一起**，按最后聊天时间倒序，不要分组标题。
        // 排序 key：有会话 → `Api.convAt(id)`（每次 saveConv 记一次）；
        //           没会话 → 群用 `group.updatedAt`、人用本地角色 `updatedAt`，垫在后面。
        val persons = list.orEmpty()
        // 会话顺序信号（2026-12-12）：saveConv 每写一次 ++，下面 mixed 和「最后一句」都靠它破缓存。
        // ⚠️ 必须加进 remember 的 key，否则聊完回来 persons/groups/q 都没变 → 缓存命中 → 顺序冻住。
        val orderTick = ConvOrderTick.value
        // 2026-12-13：`scopeTick` 也要进 key —— 两个账号人设列表都为空时 persons/groups 相等，
        // 光靠它们破不了缓存，列表会保留上一个账号的排序和预览。
        val mixed = remember(persons, groups, q, sortTick, orderTick, scopeTick) {
            val out = ArrayList<ChatListRow>()
            // 删过的会话（2026-12-12）：读一次就够，别每行都解一遍 JSON
            val dead = Api.deletedConvPids().toSet()
            groups.forEach { g ->
                if (q.isNotBlank() && !g.name.contains(q, true)) return@forEach
                // 2026-12-12：删过的会话不再出现在列表里（消息又聊出来后标记自动清掉）
                if (dead.contains(g.id) && Api.loadConv(g.id).isEmpty()) return@forEach
                val conv = Api.convAt(g.id)
                out.add(ChatListRow(g.id, g, null, if (conv > 0) conv else g.updatedAt))
            }
            persons.forEach { p ->
                if (q.isNotBlank() && !p.name.contains(q, true)) return@forEach
                // 2026-12-12：同上 —— 用户删掉的会话，切 tab 回来也不能再冒出来
                if (dead.contains(p.id) && Api.loadConv(p.id).isEmpty()) return@forEach
                val conv = Api.convAt(p.id)
                val fallback = LocalPersonaStore.find(p.id)?.updatedAt ?: 0L
                out.add(ChatListRow(p.id, null, p, if (conv > 0) conv else fallback))
            }
            out.sortedByDescending { it.at }
        }

        when {
            list == null -> V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Text(tr("正在加载…"), fontSize = V2.tiny, color = ink.copy(alpha = 0.4f),
                    modifier = Modifier.padding(vertical = 20.dp))
            }

            // 群也没有、人也没有 —— 这才是真正的空（要给出去广场的引导）
            mixed.isEmpty() && q.isBlank() -> V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = 26.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Text(tr("还没有自己的角色"), fontSize = V2.body,
                        fontWeight = FontWeight.Medium)
                    Spacer(Modifier.height(6.dp))
                    // 2026-11-16 改了引导语：现在的流程是「广场下载 → 才进这里」，
                    // 让人先知道去哪儿、点什么，而不是停在一句没有出路的空话上
                    Text(tr("去广场挑一个，点「下载到本地」就出现在这里"),
                        fontSize = V2.tiny, color = ink.copy(alpha = 0.45f))
                    Spacer(Modifier.height(14.dp))
                    Text(
                        tr("去人设广场"),
                        fontSize = V2.sub, fontWeight = FontWeight.Medium,
                        color = V2.accent,
                        modifier = Modifier
                            .clip(squircle(14.dp))
                            .background(V2.accent.copy(alpha = 0.12f))
                            .tapable { onFindMore() }
                            .padding(horizontal = 18.dp, vertical = 9.dp)
                    )
                }
            }

            // 搜索没命中
            mixed.isEmpty() -> V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Text(tr("没搜到"), fontSize = V2.tiny, color = ink.copy(alpha = 0.45f),
                    modifier = Modifier.padding(vertical = 20.dp))
            }

            else -> V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                mixed.forEachIndexed { i, row ->
                    if (i > 0) Box(
                        Modifier.fillMaxWidth().height(0.5.dp)
                            .background(ink.copy(alpha = 0.07f))
                    )
                    // 首屏错峰淡入（2026-11-16）：key 用 id，滚动/刷新不重播
                    EnterOnce(row.id, i) {
                        val g = row.group
                        if (g != null) {
                            GroupRow(
                                g = g, persons = persons,
                                onOpen = { onOpenGroup(row.id) },
                                onLong = { askDelete = row },
                                onProfile = { onOpenGroupProfile(row.id) }
                            )
                        } else {
                            PersonRow(
                                p = row.person ?: return@EnterOnce,
                                orderTick = orderTick,
                                onOpen = { onOpenChat(row.id) },
                                onLong = { askDelete = row }
                            )
                        }
                    }
                }
            }
        }
        Spacer(Modifier.height(24.dp))

        // ---------- 长按 → 小菜单（2026-11-16）----------
        // 用户原话：「删除好友要加」。所以不只清空聊天记录，还要能真删：
        //   群行：清空聊天记录 / 解散群聊
        //   人行：清空聊天记录 / 删除这个角色
        // 两个删除动作都再过一道 `AlertDialog` 二次确认（文案写清后果），
        // 因为这两件事都不可逆 —— 误触长按不该直接删掉东西。
        val menuRow = askDelete
        if (menuRow != null) {
            val isGroup = menuRow.group != null
            ModalBottomSheet(
                onDismissRequest = { askDelete = null },
                containerColor = frostedSheetColor(),
                scrimColor = frostedScrimColor()
            ) {
                Column(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = V2.gutter)
                        .navigationBarsPadding()
                ) {
                    Text(
                        menuRow.group?.name ?: menuRow.person?.name.orEmpty(),
                        fontSize = 15.sp, fontWeight = FontWeight.Medium, maxLines = 1
                    )
                    Spacer(Modifier.height(10.dp))
                    MenuAction(tr("清空聊天记录")) {
                        rowConfirm = ConfirmAsk(menuRow, RowAction.CLEAR)
                        askDelete = null
                    }
                    // 群资料（2026-11-16，95）：换群头像 / 改群名
                    if (isGroup) {
                        MenuAction(tr("群资料")) {
                            askDelete = null
                            onOpenGroupProfile(menuRow.id)
                        }
                    }
                    MenuAction(
                        if (isGroup) tr("解散群聊") else tr("删除这个角色"),
                        danger = true
                    ) {
                        rowConfirm = ConfirmAsk(
                            menuRow, if (isGroup) RowAction.DISSOLVE else RowAction.REMOVE
                        )
                        askDelete = null
                    }
                    MenuAction(tr("取消")) { askDelete = null }
                    Spacer(Modifier.height(14.dp))
                }
            }
        }

        // 二次确认
        val ask = rowConfirm
        if (ask != null) {
            val isGroup = ask.row.group != null
            AlertDialog(
                onDismissRequest = { rowConfirm = null },
                title = {
                    Text(
                        when (ask.action) {
                            RowAction.CLEAR ->
                                if (isGroup) tr("清空这个群聊？") else tr("清空这个对话？")
                            RowAction.DISSOLVE -> tr("解散这个群聊？")
                            RowAction.REMOVE -> tr("删除这个角色？")
                        }
                    )
                },
                text = {
                    Text(
                        when (ask.action) {
                            RowAction.CLEAR ->
                                tr("只删聊天记录，%s 还留在这里。",
                                    if (isGroup) tr("群") else tr("角色"))
                            RowAction.DISSOLVE ->
                                tr("群和里面的聊天记录都会删掉，删了就找不回来了。")
                            RowAction.REMOVE ->
                                tr("只删本地这份，广场上的人设还在；这个对话记录也一起删掉。")
                        },
                        fontSize = V2.sub
                    )
                },
                confirmButton = {
                    TextButton(onClick = {
                        val id = ask.row.id
                        when (ask.action) {
                            RowAction.CLEAR -> Api.clearConv(id)
                            RowAction.DISSOLVE -> {
                                GroupStore.remove(id)   // 里面已经 deleteConv
                            }
                            RowAction.REMOVE -> {
                                LocalPersonaStore.remove(id)
                                Api.deleteConv(id)      // 本地 + 云端一起删（2026-12-12）
                                // 立刻从「我的角色」里拿掉，不等重新进页面
                                list = list?.filterNot { it.id == id }
                            }
                        }
                        rowConfirm = null
                        // 时间戳/条目变了 → 排序要重算
                        sortTick++
                        groups = GroupStore.all()
                    }) {
                        Text(
                            if (ask.action == RowAction.CLEAR) tr("清空") else tr("删除"),
                            color = V2.alert
                        )
                    }
                },
                dismissButton = {
                    TextButton(onClick = { rowConfirm = null }) { Text(tr("取消")) }
                },
                containerColor = MaterialTheme.colorScheme.surface
            )
        }
    }
}

/** 长按菜单里的一行（2026-11-16）。*/
@Composable
private fun MenuAction(label: String, danger: Boolean = false, onClick: () -> Unit) {
    Text(
        label, fontSize = V2.body,
        color = if (danger) V2.alert else MaterialTheme.colorScheme.onSurface,
        modifier = Modifier.fillMaxWidth()
            .clip(squircle(12.dp))
            .tapable { onClick() }
            .padding(horizontal = 12.dp, vertical = 14.dp)
    )
}

/** 长按菜单里的动作（2026-11-16）。*/
private enum class RowAction { CLEAR, DISSOLVE, REMOVE }

/** 「哪个会话 + 要做什么」——二次确认弹窗用。*/
private data class ConfirmAsk(val row: ChatListRow, val action: RowAction)

/**
 * 导入预检的统一载体（2026-11-16，124）。
 *
 * `full != null` = 整机搬家包（manifest.ver == 2，走 `FullBackup.apply`）；
 * 否则 `legacy` = 117 那版聊天 ZIP / 更老的 JSON（走 `ChatArchive.apply`）。
 */
private class PendingImport(
    val full: com.aevis.android.core.FullBackup.Plan?,
    val legacy: com.aevis.android.core.ChatArchive.Plan?,
    val roles: Int,
    val convs: Int,
    val msgs: Int,
    val images: Int,
    val bgs: Int,
    val note: String
)

/** 聊天列表的一行：群或人（2026-11-16 混排用，两者共用一套排序）。*/
private data class ChatListRow(
    val id: String,
    val group: GroupStore.Group?,
    val person: Api.Persona?,
    val at: Long
)

/**
 * 人设会话行（2026-11-16 从 ChatTab 里抽出来）：头像 + 名字 + 最后一句 + 箭头。
 * 长按 = 清空这个对话（跟群行同一个交互）。
 */
@Composable
private fun PersonRow(
    p: Api.Persona,
    orderTick: Int,
    onOpen: () -> Unit,
    onLong: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth()
            .tapable(onLongClick = onLong) { onOpen() }
            .padding(horizontal = V2.gutter, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        PersonaAvatar(p.id, p.avatar, p.name, 46.dp)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(p.name, fontSize = V2.body, fontWeight = FontWeight.Medium, maxLines = 1)
                // 123：恢复出来的「孤儿角色」（只有消息、没有人设）标一个浅色「待完善」，
                // 提示用户去补人设；不弹窗、不拦路。
                val needFill = remember(p.id) {
                    LocalPersonaStore.find(p.id)?.origin == "restore"
                }
                // 132：「TA 找你了」——主动唤醒投递过来还没看的那几条
                @Suppress("UNUSED_VARIABLE")
                val pv = com.aevis.android.core.ChatPrefs.proactiveVersion
                val hit = com.aevis.android.core.ChatPrefs.proactiveUnread(p.id)
                if (hit > 0) {
                    Spacer(Modifier.width(6.dp))
                    Text(
                        tr("TA 找你了"), fontSize = 9.5.sp, color = V2.accent,
                        maxLines = 1,
                        modifier = Modifier.clip(squircle(5.dp))
                            .background(V2.accent.copy(alpha = 0.12f))
                            .padding(horizontal = 5.dp, vertical = 1.5.dp)
                    )
                }
                if (needFill) {
                    Spacer(Modifier.width(6.dp))
                    Text(
                        tr("待完善"), fontSize = 9.5.sp, color = ink.copy(alpha = 0.55f),
                        maxLines = 1,
                        modifier = Modifier.clip(squircle(5.dp))
                            .background(ink.copy(alpha = 0.07f))
                            .padding(horizontal = 5.dp, vertical = 1.5.dp)
                    )
                }
            }
            // 聊天回来要更新「最后一句」：orderTick 变了（= 又落盘过一次会话）就重读一遍
            val last = remember(p.id, orderTick) {
                runCatching { Api.loadConv(p.id).lastOrNull() }.getOrNull()
            }
            Text(
                // 表情包消息 content 是空的，显示成「[表情]」比空白好。
                // ⚠️ 没有会话时**不要回落 tagline** —— 本地角色的 tagline 是人设提示词原文，
                //    显示在列表里就是把系统提示词漏给用户（2026-11-16 修）。
                when {
                    last == null -> tr("还没有聊过")
                    last.img.isNotEmpty() -> tr("[表情]")
                    else -> last.content
                },
                fontSize = V2.tiny, maxLines = 1,
                color = ink.copy(alpha = 0.45f)
            )
        }
        Icon(
            painterResource(R.drawable.ic_row_chevron), null,
            tint = ink.copy(alpha = 0.25f),
            modifier = Modifier.size(14.dp).rotate(180f)
        )
    }
}

/**
 * 群会话行（2026-11-16）。
 *
 * 结构跟人那行一致（左头像 / 中名字 + 副标题 / 右箭头）。
 *
 * 左边（95 起）：设过群头像就用群头像；没设过才退回「叠三个成员头像」的画法
 * —— 群没有单一形象时用成员拼出来最快认出是哪个群，但一旦用户自己设了头像，
 * 那个头像才是他认群的第一眼。点头像直接进群资料（改头像 / 名字）。
 *
 * 长按 = 清空这个群的会话 / 解散 / 进群资料（跟人那行同一个交互）。
 */
@Composable
private fun GroupRow(
    g: GroupStore.Group,
    persons: List<Api.Persona>,
    onOpen: () -> Unit,
    onLong: () -> Unit,
    onProfile: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val members = g.memberIds.mapNotNull { id -> persons.firstOrNull { it.id == id } }
    // 最后一条消息读一次就够（群被改过 `updatedAt` 才重读）
    val last = remember(g.id, g.updatedAt) {
        runCatching { Api.loadConv(g.id).lastOrNull() }.getOrNull()
    }
    val sub = if (last == null) {
        tr("%d 人 · 还没有聊过", g.memberIds.size)
    } else {
        // 「谁：说了什么」，截 20 字 —— 跟微信的会话列表一个读法。
        // 表情包消息 content 是空的，显示「[表情]」而不是一对空冒号。
        val who = if (last.role == "user") tr("我")
        else members.firstOrNull { it.id == last.who }?.name.orEmpty().ifEmpty { tr("有人") }
        val body = if (last.img.isNotEmpty()) tr("[表情]")
        else last.content.replace("\n", " ").take(20)
        "$who：$body"
    }

    Row(
        Modifier.fillMaxWidth()
            .tapable(onLongClick = onLong) { onOpen() }
            .padding(horizontal = V2.gutter, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.tapable { onProfile() }) {
            if (g.avatar.isNotEmpty()) {
                Avatar(g.avatar, g.name, 46.dp)
            } else {
                GroupStack(members)
            }
        }
        Spacer(Modifier.width(12.dp))

        Column(Modifier.weight(1f)) {
            Text(
                g.name, fontSize = V2.body, fontWeight = FontWeight.Medium, maxLines = 1,
                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
            )
            Text(
                sub, fontSize = V2.tiny, maxLines = 1,
                color = ink.copy(alpha = 0.45f),
                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
            )
        }
        Icon(
            painterResource(R.drawable.ic_row_chevron), null,
            tint = ink.copy(alpha = 0.25f),
            modifier = Modifier.size(14.dp).rotate(180f)
        )
    }
}

/** 群的头像拼贴：最多三个，压住 9dp；多出来的折成「+n」小方块。*/
@Composable
private fun GroupStack(members: List<Api.Persona>) {
    val ink = MaterialTheme.colorScheme.onSurface
    if (members.isEmpty()) {
        Box(
            Modifier.size(46.dp).clip(squircle(14.dp)).background(ink.copy(alpha = 0.07f)),
            contentAlignment = Alignment.Center
        ) { Text(tr("群"), fontSize = 14.sp, color = ink.copy(alpha = 0.5f)) }
        return
    }
    val shown = members.take(3)
    val size = 26.dp
    val step = 17.dp          // 26 - 9 = 每个压住 9dp
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(width = size + step * (shown.size - 1), height = size)) {
            shown.forEachIndexed { i, m ->
                Box(
                    Modifier.offset(x = step * i).size(size).clip(CircleShape)
                        .border(1.2.dp, MaterialTheme.colorScheme.surface, CircleShape)
                ) { PersonaAvatar(m.id, m.avatar, m.name, size) }
            }
        }
        if (members.size > shown.size) {
            Spacer(Modifier.width(5.dp))
            // 「+n」用小圆角方块而不是圆：一排圆头像后面再来一个圆，
            // 会被当成"第 4 个成员"，方形一眼就知道是计数
            Box(
                Modifier.size(24.dp).clip(squircle(8.dp)).background(ink.copy(alpha = 0.10f)),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    "+${members.size - shown.size}", fontSize = 9.sp,
                    color = ink.copy(alpha = 0.6f), fontWeight = FontWeight.Medium
                )
            }
        }
    }
}

@Composable
private fun ContactsTab(onFindMore: () -> Unit) {
    var list by remember { mutableStateOf<List<Api.Persona>?>(null) }
    val ink = MaterialTheme.colorScheme.onSurface

    LaunchedEffect(Unit) {
        // 2026-11-16：这页目前 Shell 没挂（`ContactsTab` 是死代码），
        // 但数据源也一并改成「我的角色」—— 留着 `Api.contacts()` 就是留个口径不一致的坑
        list = withContext(Dispatchers.IO) {
            runCatching { PersonaLib.localList() }.getOrElse { emptyList() }
        }
    }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Header("通讯录", "你的 AI 伙伴")

        val items = list
        when {
            items == null -> {
                V2Card(Modifier.padding(horizontal = V2.gutter)) {
                    Text(tr("正在加载…"), fontSize = V2.tiny,
                        color = ink.copy(alpha = 0.45f),
                        modifier = Modifier.padding(vertical = 18.dp))
                }
            }

            items.isEmpty() -> {
                V2Card(Modifier.padding(horizontal = V2.gutter)) {
                    Column(
                        Modifier.fillMaxWidth().padding(vertical = 26.dp),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Box(
                            Modifier.size(56.dp).clip(CircleShape)
                                .background(V2.accent.copy(alpha = 0.10f)),
                            contentAlignment = Alignment.Center
                        ) { IcPeople(V2.accent, 24.dp) }
                        Spacer(Modifier.height(12.dp))
                        Text(tr("还没有 AI 伙伴"), fontSize = V2.body,
                            fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(5.dp))
                        Text(tr("去广场挑一个，导入后就在这儿"),
                            fontSize = V2.tiny, color = ink.copy(alpha = 0.45f))
                        Spacer(Modifier.height(14.dp))
                        Text(
                            "去人设广场",
                            fontSize = V2.sub, fontWeight = FontWeight.Medium,
                            color = V2.accent,
                            modifier = Modifier
                                .clip(squircle(14.dp))
                                .background(V2.accent.copy(alpha = 0.12f))
                                .tapable { onFindMore() }
                                .padding(horizontal = 18.dp, vertical = 9.dp)
                        )
                    }
                }
            }

            else -> {
                CardGroup {
                    items.forEachIndexed { i, p ->
                        if (i > 0) RowDivider()
                        PersonaRow(p) { }
                    }
                }
            }
        }
        Spacer(Modifier.height(24.dp))
    }
}

/** 通讯录里的一行：头像 + 名字 + 一句话。 */
@Composable
private fun PersonaRow(p: Api.Persona, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = V2.gutter, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        PersonaAvatar(p.id, p.avatar, p.name, 44.dp)
        Spacer(Modifier.width(13.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(p.name, fontSize = V2.body, fontWeight = FontWeight.Medium)
                if (p.official) {
                    Spacer(Modifier.width(6.dp))
                    Text(
                        "官方",
                        fontSize = 9.5.sp, color = V2.accent,
                        modifier = Modifier
                            .clip(squircle(5.dp))
                            .background(V2.accent.copy(alpha = 0.13f))
                            .padding(horizontal = 5.dp, vertical = 1.5.dp)
                    )
                }
            }
            if (p.tagline.isNotEmpty()) {
                Spacer(Modifier.height(2.dp))
                Text(p.tagline, fontSize = V2.tiny, maxLines = 1,
                    color = ink.copy(alpha = 0.45f))
            }
        }
    }
}

// ------------------------------------------------------------------ 发现

/**
 * 发现。
 *
 * 2026-11-14 用户逐条点过：「商城正在接入安卓版，朋友圈打不开，情侣空间打不开，
 * 日记什么…浏览器打不开，实时通话也打不开」——**点哪儿都是弹提示**，这是最招骂的形态。
 *
 * 处置原则：**能真开的才留**。
 * - 商城 → 真人设/表情列表（`/v1/psquare/list`、`/v1/emoji/list`）
 * - 浏览器 → 真 WebView
 * - 网易云音乐 / 苹果音乐 → 用户点名「可以删掉」
 * - 朋友圈 / 情侣空间 / 日记 / 一起做的事 / 实时通话 → iOS 那边是纯本地功能，
 *   安卓没有对应实现，**先不摆出来**，做好再放回来。
 */
@Composable

private fun DiscoverTab(
    onOpenMall: () -> Unit,
    onOpenBrowser: () -> Unit,
    onOpenMusic: () -> Unit
) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Header("发现", "商城 · 网易云 · 浏览器")

        // 商城入口（对 iOS 的 ShopEntryCard）
        Row(
            Modifier.padding(horizontal = V2.gutter).fillMaxWidth()
                .clip(squircle(V2.cardRadius))
                .background(MaterialTheme.colorScheme.surface)
                .border(
                    0.5.dp,
                    MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f),
                    squircle(V2.cardRadius)
                )
                .tapable { onOpenMall() }
                .padding(horizontal = V2.gutter, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                Modifier.size(46.dp).clip(squircle(13.dp))
                    .background(V2.accent.copy(alpha = 0.14f)),
                contentAlignment = Alignment.Center
            ) { IcBag(V2.accent, 19.dp) }
            Spacer(Modifier.width(13.dp))
            Column(Modifier.weight(1f)) {
                Text(tr("商城"), fontSize = V2.body, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(3.dp))
                Text(
                    "人设 · 表情包",
                    fontSize = V2.tiny,
                    color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f)
                )
            }
            Icon(
                painterResource(R.drawable.ic_row_chevron), null,
                tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.28f),
                modifier = Modifier.size(14.dp)
            )
        }

        // 2026-11-14 用户：「发现页把网易云接上」（前一轮他说苹果音乐可以删，
        // 网易云要留）——这一条现在是真能搜、真能播。
        SectionTitle("听点东西")
        CardGroup {
            RowItem(R.drawable.ic_row_music, "网易云音乐", "搜歌、播放",
                Color(0xFFE05185),
                onClick = { onOpenMusic() })
        }

        SectionTitle("其它")
        CardGroup {
            RowItem(R.drawable.ic_row_globe, "浏览器", "打开网页", V2.accent,
                onClick = { onOpenBrowser() })
        }

        Spacer(Modifier.height(28.dp))
    }
}

// ------------------------------------------------------------------ 我

@Composable
private fun MeTab(
    onSignOut: () -> Unit,
    onOpenInbox: () -> Unit,
    onOpenAbout: () -> Unit,
    onOpenAccount: () -> Unit,
    onOpenPermission: () -> Unit,
    onOpenDiary: () -> Unit,
    onOpenFont: () -> Unit,
    onOpenModels: () -> Unit,
    // 「积分」那一行点进充值页（2026-11-16，95）
    onOpenRecharge: () -> Unit,
    // 2026-12-12：配置 / 系统两组里有些入口是二级页路由（存储、主题、工具、服务器、SDK 清单…），
    // 直接复用首页同一个 `goLater`，不在这里再包一层专用回调。
    onOpenPage: (String) -> Unit
) {
    // 「我」页自己的 Context（函数后面那个 `val ctx` 声明得太晚，这里要提前用）
    val mctx = androidx.compose.ui.platform.LocalContext.current.applicationContext
    var balance by remember { mutableStateOf<Int?>(null) }
    // 导入预检结果（117 起是"压缩包"，124 起多了「整机搬家 v2」这一种）
    var pendingArchive by remember { mutableStateOf<PendingImport?>(null) }
    // 清理云备份（2026-11-16）
    var clearCloud by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    val importLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val holder = withContext(Dispatchers.IO) {
                runCatching {
                    // 124：先按「整机搬家」认（manifest.ver == 2）；认不出再回落到聊天 ZIP / JSON
                    val full = com.aevis.android.core.FullBackup.prepare(mctx, uri)
                    if (full != null) {
                        PendingImport(
                            full = full, legacy = null,
                            roles = full.roles, convs = full.convs, msgs = full.msgs,
                            images = full.images, bgs = full.bgs,
                            note = "整机搬家包（角色 + 聊天 + 设置 + 背景）"
                        )
                    } else {
                        com.aevis.android.core.ChatArchive.prepare(mctx, uri)?.let { l ->
                            PendingImport(
                                full = null, legacy = l,
                                roles = 0, convs = l.convs, msgs = l.msgs,
                                images = l.images, bgs = 0, note = l.note
                            )
                        }
                    }
                }.getOrNull()
            }
            if (holder == null) {
                android.widget.Toast.makeText(
                    mctx, "不是 Aevis 的备份文件", android.widget.Toast.LENGTH_SHORT
                ).show()
            } else {
                pendingArchive = holder
            }
        }
    }

    if (clearCloud) {
        AlertDialog(
            onDismissRequest = { clearCloud = false },
            title = { Text(tr("清理云端备份？")) },
            text = {
                Text(
                    tr("云端那份聊天记录会被删掉，这台设备上的记录不受影响。"),
                    fontSize = V2.sub, lineHeight = 20.sp
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    clearCloud = false
                    scope.launch {
                        val ok = withContext(Dispatchers.IO) {
                            runCatching { Api.deleteBackup() }.getOrDefault(false)
                        }
                        android.widget.Toast.makeText(
                            mctx, if (ok) "已清理" else "清理失败",
                            android.widget.Toast.LENGTH_SHORT
                        ).show()
                    }
                }) { Text(tr("清理"), color = V2.alert) }
            },
            dismissButton = {
                TextButton(onClick = { clearCloud = false }) { Text(tr("取消")) }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }

    // 导入确认（117 / 124）：先报数量，再让用户选「合并 / 覆盖」——默认合并。
    val pend = pendingArchive
    if (pend != null) {
        /** 真正执行导入（v2 走 FullBackup，其它走 ChatArchive）。返回一句给人看的结果。*/
        fun runImport(merge: Boolean) {
            pendingArchive = null
            scope.launch {
                val msg = withContext(Dispatchers.IO) {
                    if (pend.full != null) {
                        val r = com.aevis.android.core.FullBackup.apply(mctx, pend.full, merge)
                        if (r.err.isNotBlank()) "导入失败：${r.err}"
                        else "导入完成（" + (if (merge) "合并" else "恢复") + "）：" +
                            "${r.roles} 个角色 · ${r.convs} 个会话 · " +
                            "本次写入 ${r.msgs} 条消息 · ${r.images} 张图片" +
                            if (r.bgs > 0) " · 背景 ${r.bgs} 张" else ""
                    } else if (pend.legacy != null) {
                        val r = com.aevis.android.core.ChatArchive.apply(mctx, pend.legacy, merge)
                        if (r.err.isNotBlank()) "导入失败：${r.err}"
                        else "导入完成（" + (if (merge) "合并" else "覆盖") + "）：" +
                            "${r.convs} 个会话 · 本次写入 ${r.msgs} 条消息 · ${r.images} 张图片"
                    } else "没有可导入的内容"
                }
                android.widget.Toast.makeText(mctx, msg, android.widget.Toast.LENGTH_LONG).show()
            }
        }

        AlertDialog(
            onDismissRequest = { pendingArchive = null },
            title = { Text(if (pend.full != null) tr("整机搬家，导入这份备份？") else tr("导入聊天记录？")) },
            text = {
                Column {
                    Text(
                        buildString {
                            if (pend.roles > 0) append(tr("%d 个角色", pend.roles)).append(" · ")
                            append(tr("%d 个会话", pend.convs)).append(" · ")
                            append(tr("%d 条消息", pend.msgs)).append(" · ")
                            append(tr("%d 张图片", pend.images))
                            if (pend.bgs > 0) append(" · " + tr("背景图 %d 张", pend.bgs))
                        },
                        fontSize = V2.body, fontWeight = FontWeight.Medium
                    )
                    if (pend.note.isNotBlank()) {
                        Spacer(Modifier.height(4.dp))
                        Text(
                            pend.note, fontSize = V2.micro,
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f)
                        )
                    }
                    Spacer(Modifier.height(10.dp))
                    Text(
                        tr("默认合并：只补新消息，重复的会按内容去重，本地不会丢。"),
                        fontSize = V2.tiny, lineHeight = 18.sp,
                        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f)
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = { runImport(true) }) {
                    Text(tr("合并导入"), fontWeight = FontWeight.Medium)
                }
            },
            dismissButton = {
                Row {
                    TextButton(onClick = { runImport(false) }) {
                        Text(tr("覆盖"), color = V2.alert)
                    }
                    TextButton(onClick = { pendingArchive = null }) {
                        Text(tr("取消"))
                    }
                }
            },
            containerColor = MaterialTheme.colorScheme.surface
        )
    }
    // 先上本地缓存（头像/名字立刻有），再后台刷新
    var me by remember { mutableStateOf<Api.MeInfo?>(Api.cachedMe()) }
    var unread by remember { mutableIntStateOf(0) }
    val ctx = LocalContext.current
    // 原生扫一扫（2026-11-13）：扫电脑上的登录码，回来给网页授权。
    // 用系统 Camera + zxing 解码，不依赖 CameraX / ML Kit。
    val scanLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        if (res.resultCode == Activity.RESULT_OK) {
            val raw = res.data?.getStringExtra("code").orEmpty()
            val ticket = parseScanTicket(raw)
            if (ticket.isEmpty()) {
                Toast.makeText(ctx, tr("这不是 Aevis 的登录码"), Toast.LENGTH_LONG).show()
            } else {
                (ctx as? com.aevis.android.MainActivity)?.handleScanTicket(ticket)
            }
        }
    }
    // 2026-12-12（Phase 2）：回前台重拉。失败**不写 state**，保留上一次的值 ——
    // 以前 `Api.me()` 失败会写 null，昵称/头像瞬间掉回邮箱首字母。
    val syncEpoch = com.aevis.android.core.CloudSync.epoch.intValue
    LaunchedEffect(syncEpoch) {
        // 2026-11-16（95）：导入聊天记录已经不限会员，「我」页不再需要 wallet() 那一跳，
        // 少一次网络请求（会员状态在「账号」页里看）。
        val b = withContext(Dispatchers.IO) { runCatching { Api.balance() }.getOrNull() }
        if (b != null) balance = b
        // 2026-11-14：昵称/头像一直是首字母，因为从来没调过 /v1/me。
        val m = withContext(Dispatchers.IO) {
            runCatching { Api.me() }.getOrNull()?.also { runCatching { Api.saveMe(it) } }
        }
        if (m != null) me = m
        val u = withContext(Dispatchers.IO) {
            runCatching { Api.inbox().second }.getOrNull()
        }
        if (u != null) unread = u
    }
    val ink = MaterialTheme.colorScheme.onSurface
    val displayName = me?.nickname?.takeIf { it.isNotBlank() }
        ?: Api.email().substringBefore("@").ifEmpty { "未登录" }
    // 第二行摘要：邮箱 + 平台 ID（`UID xxxx`）。两个都没有就如实说没登录。
    val accountSummary = run {
        val mail = me?.email?.takeIf { it.isNotBlank() } ?: Api.email()
        val uid = me?.uid?.takeIf { it.isNotBlank() } ?: Api.uid()
        val parts = ArrayList<String>(2)
        if (mail.isNotBlank()) parts.add(mail)
        if (uid.isNotBlank()) parts.add("UID " + uid.take(10))
        if (parts.isEmpty()) tr("未登录") else parts.joinToString(" · ")
    }
    // 2026-12-12：货币名走热配置（后台把「墨点」改成别的字，这里立刻跟着变）
    val pointsName = com.aevis.android.core.HotConfig.pointsName()

    // 2026-11-16 修：真机上头像 /「当前余额」被状态栏压掉 —— 这一页原来没吃状态栏 inset
    // （HomeTab / ChatTab 的 Header 自己处理了，MeTab 用的是同一套 Header 但外层漏了 padding）。
    //
    // 2026-11-16（95）重做：原来是一长条 11 行的平铺列表 + emoji 图标，
    // 图标全部换成 24dp 线条矢量图（不再是彩色方块 + 图形字符）。
    //
    // 2026-12-12 重排：按产品口径收成**三组**「账号 / 配置 / 系统」——
    //   账号 = 我是谁、我的钱、绑了哪些第三方；
    //   配置 = 聊天 / 存储 / 主题 / 工具 + 通知、权限、模型、字体这些偏好；
    //   系统 = 线路、版本、合规清单，以及导出导入这类数据级操作。
    // 条目本身一行都没删（只是换组、换顺序），退出登录保持最底部红字。
    Column(
        Modifier.fillMaxSize()
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
    ) {
        // 2026-12-12：右上角「刷新」—— 手动重拉云端数据（Header 本来就有 trailing 槽，没改布局）。
        // 2026-12-17 照壳：底栏最后一格是「设置」（原「我」），标题跟着换
        Header("设置", trailing = {
            Box(
                Modifier.size(34.dp).clip(CircleShape)
                    .background(ink.copy(alpha = 0.045f))
                    .tapable { com.aevis.android.core.CloudSync.bump() },
                contentAlignment = Alignment.Center
            ) {
                Text("↻", fontSize = 16.sp, color = ink.copy(alpha = 0.62f),
                    fontWeight = FontWeight.Medium)
            }
        })

        // ---------- 组 1：账号 ----------
        MeGroupLabel("账号")
        MeCard {
            Row(
                Modifier.fillMaxWidth()
                    .tapable { onOpenAccount() }
                    .padding(horizontal = V2.gutter, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Avatar(me?.avatar.orEmpty(), displayName, 56.dp)
                Spacer(Modifier.width(14.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        displayName, fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                    )
                    Spacer(Modifier.height(3.dp))
                    Text(
                        accountSummary,
                        fontSize = 11.5.sp, maxLines = 1,
                        color = ink.copy(alpha = 0.55f),
                        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                    )
                }
                Spacer(Modifier.width(8.dp))
                Icon(
                    painterResource(R.drawable.ic_chevron), null,
                    tint = ink.copy(alpha = 0.22f),
                    modifier = Modifier.size(15.dp)
                )
            }
            MeDivider()
            MeRow(R.drawable.ic_set_person, "个人资料", tr("头像、昵称、简介、会员")) {
                onOpenAccount()
            }
            MeDivider()
            // 「我的墨点」：名字取自热配置 texts.pointsName，右值就是余额数字
            MeRow(
                R.drawable.ic_points, tr("我的%s", pointsName),
                sub = if (balance == null) tr("正在读取…") else tr("当前余额"),
                value = NativeCore.formatPointsSafe(balance?.toLong()),
                onClick = { onOpenRecharge() }
            )
            MeDivider()
            MeRow(R.drawable.ic_set_shield, "第三方账号", tr("微信 / QQ / 邮箱绑定与解绑")) {
                onOpenPage("account")
            }
            MeDivider()
            // 多语言（2026-11-14）：点一下在中文 / English 之间切，选完会记住
            MeRow(
                R.drawable.ic_globe, "语言", null,
                value = I18n.label(),
                onClick = { I18n.setLang(ctx, if (I18n.lang == "zh") "en" else "zh") }
            )
        }

        // ---------- 组 2：偏好设置（2026-12-19 照壳忆伴 settingsPage 三组：偏好设置 / 数据管理 / 软件设置） ----------
        Spacer(Modifier.height(12.dp))
        MeGroupLabel("偏好设置")
        MeCard {
            // 聊天配置：聊天模式/回复风格都在**角色设置**里，所以优先直接进角色设置；
            // 本地还没有任何角色时退到「聊天外观」页（那里也能调气泡/字号/背景）。
            MeRow(R.drawable.ic_chat_mode, "聊天配置", tr("聊天模式、回复风格、外观")) {
                val pid = runCatching {
                    com.aevis.android.core.PersonaLib.localList().firstOrNull()?.id
                }.getOrNull()
                onOpenPage(if (pid.isNullOrBlank()) "chatlook" else "roleset:$pid")
            }
            MeDivider()
            MeRow(R.drawable.ic_set_sliders, "主题配置", tr("主题、背景、弹窗")) {
                onOpenPage("settings2")
            }
            MeDivider()
            MeRow(R.drawable.ic_set_sliders, "工具", tr("所有角色 + QQ 回复统一生效")) {
                onOpenPage("tools")
            }
            MeDivider()
            MeRow(
                R.drawable.ic_bell, "通知",
                // 未读条数写在副标题里就够，右侧只留 chevron（不然数字会重复两遍）
                if (unread > 0) tr("%d 条未读", unread) else tr("没有新消息"),
                onClick = { onOpenInbox() }
            )
            MeDivider()
            MeRow(R.drawable.ic_scan, "扫一扫", tr("扫电脑上的登录码，给网页授权")) {
                scanLauncher.launch(Intent(ctx, CameraScanActivity::class.java))
            }
            // 2026-11-25：模型状态区按 flag 门禁
            if (Api.featureEnabled("modelStatus")) {
                MeDivider()
                MeRow(R.drawable.ic_cpu, "模型", tr("用哪个模型聊天，看在线状态")) { onOpenModels() }
            }
            MeDivider()
            MeRow(R.drawable.ic_font, "字体", tr("日记用哪个字体，可导入")) { onOpenFont() }
            MeDivider()
            MeRow(R.drawable.ic_diary, "日记", tr("它每天自己写的那一篇")) { onOpenDiary() }
        }

        // ---------- 组 3：数据管理（存储 / 权限控制 / 导入导出） ----------
        Spacer(Modifier.height(12.dp))
        MeGroupLabel("数据管理")
        MeCard {
            MeRow(R.drawable.ic_set_layers, "存储配置", tr("云空间、清理云端备份")) {
                onOpenPage("cloud")
            }
            MeDivider()
            MeRow(R.drawable.ic_permission, "权限控制", tr("通知、相机、麦克风、位置等")) {
                onOpenPermission()
            }
            MeDivider()
            // 聊天记录导出所有人都能用；导入**不限会员**。
            MeRow(R.drawable.ic_export, "导出聊天记录", tr("打包成 zip，图片也一起带走")) {
                exportChats(mctx, scope)
            }
            MeDivider()
            MeRow(R.drawable.ic_import, "导入聊天记录", tr("支持 zip（含图片）与旧版 JSON")) {
                runCatching {
                    // 117：zip 优先；老用户手里的 .json 也还能选
                    importLauncher.launch(
                        arrayOf(
                            "application/zip", "application/json",
                            "application/octet-stream", "text/plain", "*/*"
                        )
                    )
                }
            }
            MeDivider()
            MeRow(R.drawable.ic_cloud_off, "清理云备份", tr("只删云端那份，这台设备上的记录不动")) {
                clearCloud = true
            }
        }

        // ---------- 组 4：软件设置 ----------
        Spacer(Modifier.height(12.dp))
        MeGroupLabel("软件设置")
        MeCard {
            MeRow(R.drawable.ic_set_monitor, "服务器", tr("线路延迟、模型成功率")) {
                onOpenPage("serverstatus")
            }
            MeDivider()
            MeRow(R.drawable.ic_info, "关于 Aevis", tr("版本与协议")) { onOpenAbout() }
            MeDivider()
            // 合规清单（2026-12-03 起在 App 内 WebView 渲染）
            MeRow(R.drawable.ic_shield, "第三方 SDK 清单", tr("用了哪些 SDK、各自能关能开")) {
                onOpenPage("legal:sdk")
            }
        }

        // ---------- 退出登录（保持最下、红字）----------
        // 退出登录原来是卡片里的一行红字，被底部 Dock 压住了 —— 现在放进列表内容里，
        // 并在整页末尾补 96dp 内边距，任何机型都不会再被 Dock 盖住。
        Spacer(Modifier.height(12.dp))
        MeCard {
            Row(
                Modifier.fillMaxWidth()
                    .tapable { Api.signOut(); onSignOut() }
                    .padding(horizontal = V2.gutter, vertical = 16.dp),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    painterResource(R.drawable.ic_logout), null,
                    tint = V2.alert, modifier = Modifier.size(19.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text(tr("退出登录"), fontSize = 15.sp, color = V2.alert)
            }
        }

        // 版本号常驻在底部 —— 用户 2026-11-13：「APK 的版本呢？」
        // 2026-11-16（112）：只显示 `1.1.02` 这种版本名，**不再拼 build 号**。
        Spacer(Modifier.height(22.dp))
        Text(
            "Aevis Android ${BuildConfig.VERSION_NAME}" +
                " · core ${runCatching { NativeCore.version() }.getOrElse { "—" }}",
            fontSize = V2.micro,
            color = ink.copy(alpha = 0.32f),
            textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth()
        )
        // 底部悬浮 Dock 的保险垫 —— 比 Dock 实际高度（66 + 上下 10 + 系统栏）再宽一点
        Spacer(Modifier.height(96.dp))
    }
}

/** 「我」页的分组标题：11sp、onSurface 45%、字距 .04em（跟聊天设置半窗一套）。*/
@Composable
private fun MeGroupLabel(text: String) {
    Text(
        tr(text), fontSize = 11.sp, fontWeight = FontWeight.Medium,
        letterSpacing = 0.44.sp,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f),
        modifier = Modifier.padding(
            start = V2.gutter, end = V2.gutter, top = 4.dp, bottom = 7.dp
        )
    )
}

/** 分组卡片：跟 `V2Card` 同材质，只有圆角按「我」页的规格收到 18dp。*/
@Composable
private fun MeCard(content: @Composable ColumnScope.() -> Unit) {
    // 照壳：圆角 16 + 1dp 暖灰描边（#EEEBE4），与 V2Card 同一套纸质卡材质
    val shape = squircle(V2.cardRadius)
    val skin = appSkin()
    Column(
        Modifier.fillMaxWidth()
            .padding(horizontal = V2.gutter)
            .clip(shape)
            .background(skin?.cardFill ?: MaterialTheme.colorScheme.surface)
            .border(
                1.dp,
                skin?.cardStroke ?: V2.cardStroke,
                shape
            ),
        content = content
    )
}

/** 卡片内的分割线：从文字左边起（24 图标 + 14 间距 + 18 gutter）。*/
@Composable
private fun MeDivider() {
    HorizontalDivider(
        Modifier.padding(start = 56.dp),
        thickness = 0.5.dp,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f)
    )
}

/**
 * 「我」页的一行：24dp 线条图标 + 标题/副标题 + 右值 + chevron，行高 56dp。
 *
 * 跟老的 `RowItem` 不是一回事：那个左侧是彩色圆形图标底（`IconBox`），
 * 是「一眼安卓」的观感；这一版图标没有底色，靠线条本身表达。
 */
@Composable
private fun MeRow(
    @DrawableRes icon: Int,
    title: String,
    sub: String? = null,
    value: String? = null,
    onClick: (() -> Unit)? = null
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp)
            .tapable(enabled = onClick != null) { onClick?.invoke() }
            .padding(horizontal = V2.gutter),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            painterResource(icon), null,
            tint = ink.copy(alpha = 0.72f),
            modifier = Modifier.size(24.dp)
        )
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            Text(tr(title), fontSize = 14.sp, fontWeight = FontWeight.Medium, maxLines = 1)
            if (sub != null) {
                Spacer(Modifier.height(2.dp))
                Text(
                    sub, fontSize = 11.5.sp, maxLines = 1,
                    color = ink.copy(alpha = 0.55f),
                    overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                )
            }
        }
        if (value != null) {
            Spacer(Modifier.width(10.dp))
            Text(
                value, fontSize = 13.sp,
                fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace,
                color = ink.copy(alpha = 0.7f), maxLines = 1
            )
        }
        if (onClick != null) {
            Spacer(Modifier.width(4.dp))
            Icon(
                painterResource(R.drawable.ic_chevron), null,
                tint = ink.copy(alpha = 0.22f),
                modifier = Modifier.size(15.dp)
            )
        }
    }
}

/**
 * 还没做的页面先用它顶着。
 *
 * 2026-11-15 用户连续点了三个入口全是白屏 —— 白屏比"还没做"更难受，
 * 至少这里能看出来是哪儿、能返回。
 */
@Composable
fun ComingSoonScreen(title: String, onBack: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    BackHandler { onBack() }
    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        Row(
            Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                Modifier.size(44.dp).clip(CircleShape).tapable { onBack() },
                contentAlignment = Alignment.Center
            ) {
                Text("‹", fontSize = 26.sp, color = ink.copy(alpha = 0.75f))
            }
            Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text(tr("这一页还在做"), fontSize = 15.sp, color = ink.copy(alpha = 0.55f))
                Spacer(Modifier.height(6.dp))
                Text(tr("功能接好就会出现在这里"), fontSize = 12.sp,
                    color = ink.copy(alpha = 0.32f))
            }
        }
    }
}

/**
 * 导出聊天记录（2026-11-16，117：改成 **ZIP**，图片一起打进去）。
 *
 * 写 `cacheDir/exports/aevis-chat-YYYYMMDD-HHmm.zip`，再通过系统分享发出去 ——
 * 只弹个 Toast 说"已导出"等于没给用户文件（用户根本拿不到）。
 * FileProvider authority 用 `${applicationId}.fileprovider`，
 * `file_paths.xml` 里 `cache-path path="."` 已经覆盖 `exports/`。
 *
 * 图片取不到（网络失败 / 本地文件被删）不中断整包，只提示「N 张没取到」。
 */
internal fun exportChats(ctx: android.content.Context, scope: kotlinx.coroutines.CoroutineScope) {
    scope.launch {
        // 117：打包要下载图片，可能几秒到几十秒 —— 先给一句，别让人以为点了没反应
        android.widget.Toast.makeText(
            ctx, "正在打包（含图片）…", android.widget.Toast.LENGTH_SHORT
        ).show()
        // 124：改成「整机搬家」——角色 / 我的资料 / 聊天 / 图片 / 设置 / 背景原图一起打
        val res = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            com.aevis.android.core.FullBackup.export(ctx)
        }
        val file = res.file
        if (file == null) {
            android.widget.Toast.makeText(
                ctx, "导出失败：${res.err.ifBlank { "未知错误" }}",
                android.widget.Toast.LENGTH_LONG
            ).show()
            return@launch
        }
        val extra = if (res.missing > 0) "，${res.missing} 张图片没取到" else ""
        android.widget.Toast.makeText(
            ctx,
            "已导出 ${res.roles} 个角色 · ${res.convs} 个会话 · ${res.images} 张图片$extra",
            android.widget.Toast.LENGTH_LONG
        ).show()
        runCatching {
            val uri = androidx.core.content.FileProvider.getUriForFile(
                ctx, ctx.packageName + ".fileprovider", file
            )
            val send = android.content.Intent(android.content.Intent.ACTION_SEND).apply {
                // 117：zip
                type = "application/zip"
                putExtra(android.content.Intent.EXTRA_STREAM, uri)
                putExtra(android.content.Intent.EXTRA_SUBJECT, "Aevis 聊天记录")
                addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            ctx.startActivity(
                android.content.Intent.createChooser(send, "导出聊天记录")
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }.onFailure {
            android.widget.Toast.makeText(
                ctx, "没有可用的分享方式", android.widget.Toast.LENGTH_SHORT
            ).show()
        }
    }
}

/** 版本号比较（2026-11-16）： "1.10" > "1.9"，逐段按数字比，非数字段按字符串。 */
internal fun cmpVersion(a: String, b: String): Int {
    if (a.isBlank()) return -1
    if (b.isBlank()) return 1
    val pa = a.split(".")
    val pb = b.split(".")
    for (i in 0 until maxOf(pa.size, pb.size)) {
        val x = pa.getOrNull(i).orEmpty()
        val y = pb.getOrNull(i).orEmpty()
        val nx = x.toIntOrNull()
        val ny = y.toIntOrNull()
        val c = if (nx != null && ny != null) nx.compareTo(ny) else x.compareTo(y)
        if (c != 0) return c
    }
    return 0
}

/**
 * 解码"动图头像"（2026-11-16，94）。
 *
 * 只认真的动图（`AnimatedImageDrawable`）：GIF / animated WebP。
 * 静态图返回 null，让原来的位图路径去处理（保留加密缓存那条优化）。
 * API < 28 没有 ImageDecoder，直接返回 null。
 */
@Composable
private fun rememberAnimatedAvatar(url: String): android.graphics.drawable.Drawable? {
    if (android.os.Build.VERSION.SDK_INT < 28) return null
    if (url.isBlank()) return null
    var d by remember(url) { mutableStateOf<android.graphics.drawable.Drawable?>(null) }
    LaunchedEffect(url) {
        d = withContext(Dispatchers.IO) {
            runCatching {
                val src = if (isLocalFile(url)) {
                    val f = java.io.File(localImagePath(url))
                    if (!f.exists()) return@runCatching null
                    android.graphics.ImageDecoder.createSource(f)
                } else {
                    val bytes = com.aevis.android.data.Api.fetchImageRaw(url)
                        ?: return@runCatching null
                    android.graphics.ImageDecoder.createSource(java.nio.ByteBuffer.wrap(bytes))
                }
                android.graphics.ImageDecoder.decodeDrawable(src)
            }.getOrNull()?.takeIf {
                it is android.graphics.drawable.AnimatedImageDrawable
            }
        }
    }
    return d
}

/**
 * 把动图按帧画在圆里（2026-11-16，94）。
 * Compose 没有现成的 animated-drawable 支持，这里用 Canvas + 33ms 的 tick 驱动重绘，
 * `clip(CircleShape)` 在外面，确保动图不会溢出圆形。
 */
@Composable
private fun AvatarAnimated(
    d: android.graphics.drawable.Drawable,
    name: String,
    size: Dp
) {
    var tick by remember(d) { mutableIntStateOf(0) }
    LaunchedEffect(d) {
        // R-01：静态图**一次循环都不跑**（以前所有头像都在 30fps 空转，列表里 5 个静态头像
        // 就是 5 条 33ms 的重绘循环 → 掉帧 + 耗电）
        val anim = d as? android.graphics.drawable.Animatable ?: return@LaunchedEffect
        anim.start()
        while (kotlin.coroutines.coroutineContext[kotlinx.coroutines.Job]?.isActive != false) {
            kotlinx.coroutines.delay(33)
            tick++
        }
    }
    Box(
        Modifier.size(size).clip(CircleShape)
            .background(V2.accent.copy(alpha = 0.14f)),
        contentAlignment = Alignment.Center
    ) {
        val t = tick   // 读一下，保证 tick 变化会触发重组重绘
        androidx.compose.foundation.Canvas(Modifier.fillMaxSize()) {
            val px = size.toPx().toInt()
            d.setBounds(0, 0, px, px)
            d.draw(drawContext.canvas.nativeCanvas)
            if (t < 0) { /* 占位，避免 unused 警告 */ }
        }
    }
}
