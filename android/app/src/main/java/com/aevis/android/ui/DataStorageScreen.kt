package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.CloudSync
import com.aevis.android.core.I18n.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 数据与存储（路由 `datastorage`，2026-12-27 新增）。
 *
 * 用户要求把设置页主列表里的「下载最新安装包」「记录」「权限控制」「导出聊天记录」
 * 「导入聊天记录」收拢到二级页。这里全部是那几项的原实现，一个功能没丢：
 *   · 本地缓存 + 云端同步：先显示本地，点「立即同步」走 `CloudSync.bump()`；
 *   · 导出 / 导入聊天记录：原 `exportChats` + 原 `FullBackup` / `ChatArchive` 预检与合并/覆盖弹窗；
 *   · 权限控制 / 更新记录 / 安装包：跳回原来的真页面。
 */
@Composable
fun DataStorageScreen(
    onBack: () -> Unit,
    onOpenPage: (String) -> Unit,
    onOpenPermission: () -> Unit,
    onOpenAbout: () -> Unit
) {
    BackHandler { onBack() }
    val ctx = LocalContext.current.applicationContext
    val scope = rememberCoroutineScope()
    val ink = MaterialTheme.colorScheme.onSurface
    var pendingArchive by remember { mutableStateOf<PendingImport?>(null) }

    val importLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val holder = withContext(Dispatchers.IO) {
                runCatching {
                    val full = com.aevis.android.core.FullBackup.prepare(ctx, uri)
                    if (full != null) {
                        PendingImport(
                            full = full, legacy = null,
                            roles = full.roles, convs = full.convs, msgs = full.msgs,
                            images = full.images, bgs = full.bgs,
                            note = tr("整机搬家包（角色 + 聊天 + 设置 + 背景）")
                        )
                    } else {
                        com.aevis.android.core.ChatArchive.prepare(ctx, uri)?.let { l ->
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
                    ctx, tr("不是 Aevis 的备份文件"), android.widget.Toast.LENGTH_SHORT
                ).show()
            } else {
                pendingArchive = holder
            }
        }
    }

    val pend = pendingArchive
    if (pend != null) {
        fun runImport(merge: Boolean) {
            pendingArchive = null
            scope.launch {
                val msg = withContext(Dispatchers.IO) {
                    if (pend.full != null) {
                        val r = com.aevis.android.core.FullBackup.apply(ctx, pend.full, merge)
                        if (r.err.isNotBlank()) tr("导入失败：%s", r.err)
                        else tr("导入完成（%s）：%d 个角色 · %d 个会话 · 本次写入 %d 条消息 · %d 张图片",
                            if (merge) tr("合并") else tr("恢复"),
                            r.roles, r.convs, r.msgs, r.images) +
                            if (r.bgs > 0) " · " + tr("背景图 %d 张", r.bgs) else ""
                    } else if (pend.legacy != null) {
                        val r = com.aevis.android.core.ChatArchive.apply(ctx, pend.legacy, merge)
                        if (r.err.isNotBlank()) tr("导入失败：%s", r.err)
                        else tr("导入完成（%s）：%d 个会话 · 本次写入 %d 条消息 · %d 张图片",
                            if (merge) tr("合并") else tr("覆盖"), r.convs, r.msgs, r.images)
                    } else tr("没有可导入的内容")
                }
                android.widget.Toast.makeText(ctx, msg, android.widget.Toast.LENGTH_LONG).show()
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
                            color = ink.copy(alpha = 0.45f)
                        )
                    }
                    Spacer(Modifier.height(10.dp))
                    Text(
                        tr("默认合并：只补新消息，重复的会按内容去重，本地不会丢。"),
                        fontSize = V2.tiny, lineHeight = 18.sp,
                        color = ink.copy(alpha = 0.55f)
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

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("数据与存储"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(6.dp))
            DataLabel(tr("本地与云端"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 16.dp) {
                Text(
                    tr("账号与个人资料先读本机缓存，进入 App 或下拉刷新时再与云端比对，有更新就拉最新一份覆盖本地。"),
                    fontSize = 12.sp, lineHeight = 19.sp, color = ink.copy(alpha = 0.62f)
                )
                Spacer(Modifier.height(10.dp))
                Row(
                    Modifier.fillMaxWidth().height(38.dp)
                        .clip(squircle(12.dp))
                        .background(V2.brandSoft)
                        .tapable { CloudSync.bump() },
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        tr("立即从云端同步"), fontSize = 13.sp,
                        fontWeight = FontWeight.Medium, color = V2.accent
                    )
                }
            }

            Spacer(Modifier.height(14.dp))
            DataLabel(tr("备份与恢复"))
            DataCard {
                DataRow(R.drawable.ic_export, tr("导出聊天记录"), tr("把角色、会话和图片打包保存到本机")) {
                    exportChats(ctx, scope)
                }
                DataDivider()
                DataRow(R.drawable.ic_import, tr("导入聊天记录"), tr("支持整机搬家包 / 聊天 ZIP / JSON")) {
                    runCatching {
                        importLauncher.launch(
                            arrayOf(
                                "application/zip", "application/json",
                                "application/octet-stream", "text/plain", "*/*"
                            )
                        )
                    }
                }
            }

            Spacer(Modifier.height(14.dp))
            DataLabel(tr("系统与权限"))
            DataCard {
                DataRow(R.drawable.ic_permission, tr("权限控制"), tr("相机、麦克风、通知与后台运行")) {
                    onOpenPermission()
                }
                DataDivider()
                DataRow(R.drawable.ic_info, tr("更新记录"), tr("查看版本更新说明")) {
                    onOpenPage("changes")
                }
                DataDivider()
                DataRow(R.drawable.ic_info, tr("下载最新安装包"), tr("检查并获取最新 APK")) {
                    onOpenAbout()
                }
            }
            Spacer(Modifier.height(28.dp))
        }
    }
}

@Composable
private fun DataLabel(text: String) {
    Text(
        text, fontSize = V2.sub, fontWeight = FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f),
        modifier = Modifier.padding(start = V2.gutter, end = V2.gutter, top = 6.dp, bottom = 8.dp)
    )
}

@Composable
private fun DataCard(content: @Composable ColumnScope.() -> Unit) {
    V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp, content = content)
}

@Composable
private fun DataDivider() {
    Box(
        Modifier.fillMaxWidth().padding(start = 52.dp).height(0.5.dp)
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.07f))
    )
}

@Composable
private fun DataRow(
    icon: Int,
    title: String,
    sub: String,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val sec = MaterialTheme.colorScheme.onSurfaceVariant
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = V2.gutter, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            Modifier.size(32.dp).clip(squircle(10.dp)).background(V2.brandSoft),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                painterResource(icon), null,
                tint = V2.accent, modifier = Modifier.size(17.dp)
            )
        }
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = V2.body, fontWeight = FontWeight.Medium, color = ink)
            Spacer(Modifier.height(2.dp))
            Text(
                sub, fontSize = V2.micro, color = ink.copy(alpha = 0.45f),
                maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
            )
        }
        Spacer(Modifier.width(4.dp))
        Icon(
            painterResource(R.drawable.ic_chevron), null,
            tint = sec.copy(alpha = 0.42f), modifier = Modifier.size(13.dp)
        )
    }
}
