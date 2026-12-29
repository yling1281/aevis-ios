package com.aevis.android.ui

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.BackgroundStore
import com.aevis.android.core.ChatPrefs
import com.aevis.android.core.I18n.tr

/**
 * 聊天背景（2026-12-27 重做，苹果风：入口 / 选择 / 预览 / 生效一屏闭环）。
 *
 * 用户：「重做背景设置与自定义背景模块，包括入口、选择、预览和生效逻辑」。
 * 现在一进来就是「实时预览 + 纯色 / 图片 / 渐变三段 + 对应色板或选图 + 模糊遮罩」，
 * 每点一下都直接写 `ChatPrefs`（`bgVersion++`），聊天页当场生效，不用另找「保存」按钮；
 * 底部「恢复默认」一键回主题底色。
 *
 * `BackgroundStore.renderBg` 与聊天页共用同一套渲染，保证预览就是实际效果。
 */
@Composable
fun ChatBgScreen(onBack: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val ctx = LocalContext.current

    var kind by remember { mutableIntStateOf(ChatPrefs.bgKind) }
    var blur by remember { mutableIntStateOf(ChatPrefs.bgBlur) }
    var dim by remember { mutableIntStateOf(ChatPrefs.bgDim) }
    var preset by remember { mutableIntStateOf(ChatPrefs.bgPreset) }
    var imgVer by remember { mutableIntStateOf(0) }
    val imgPath = ChatPrefs.bgImagePath

    // 选「图片」时直接拉起相册（之前只切了个 tab，用户还得再点一次按钮）
    val pick = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri: Uri? ->
        if (uri == null) {
            // 取消选图：若本机还没有图，退回纯色，别留一个空白的图片 tab
            if (!BackgroundStore.has()) {
                kind = 0
                ChatPrefs.bgKind = 0
            }
            return@rememberLauncherForActivityResult
        }
        val ok = BackgroundStore.import(ctx, uri)
        if (ok) {
            kind = 1
            ChatPrefs.bgKind = 1
            imgVer++
        }
    }

    BackHandler { onBack() }

    fun setKind(v: Int) {
        kind = v
        ChatPrefs.bgKind = v
        if (v == 1 && !BackgroundStore.has()) {
            runCatching { pick.launch(arrayOf("image/*")) }
        }
    }

    fun reset() {
        BackgroundStore.clear(ctx)
        kind = 0
        preset = 0
        blur = 0
        dim = 0
        ChatPrefs.bgKind = 0
        ChatPrefs.bgPreset = 0
        ChatPrefs.bgBlur = 0
        ChatPrefs.bgDim = 0
        imgVer++
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("聊天背景"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(6.dp))

            // ---- 实时预览：直接复用聊天页那套渲染，下面叠示例气泡 ----
            BgLabel(tr("实时预览"))
            Box(
                Modifier.fillMaxWidth().height(176.dp)
                    .padding(horizontal = V2.gutter)
                    .clip(squircle(V2.cardRadius))
                    .border(1.dp, V2.cardStroke, squircle(V2.cardRadius))
            ) {
                BackgroundStore.renderBg(ctx, kind, preset, blur, dim, imgVer,
                    Modifier.fillMaxSize())
                Column(Modifier.fillMaxSize().padding(14.dp)) {
                    Box(
                        Modifier.clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.surface.copy(alpha = 0.9f))
                            .padding(horizontal = 11.dp, vertical = 8.dp)
                    ) { Text(tr("这样看得清吗"), fontSize = 13.sp, color = ink) }
                    Spacer(Modifier.height(10.dp))
                    Box(
                        Modifier.align(Alignment.End)
                            .clip(RoundedCornerShape(14.dp))
                            .background(V2.accent.copy(alpha = 0.9f))
                            .padding(horizontal = 11.dp, vertical = 8.dp)
                    ) { Text(tr("挺清楚的"), fontSize = 13.sp, color = Color.White) }
                    Spacer(Modifier.weight(1f))
                    Text(
                        tr("点选即刻生效，聊天页同步更新"),
                        fontSize = 10.5.sp, color = ink.copy(alpha = 0.42f),
                        modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center
                    )
                }
            }

            Spacer(Modifier.height(16.dp))

            // ---- 背景类型 ----
            BgLabel(tr("背景类型"))
            Row(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .clip(squircle(13.dp))
                    .background(ink.copy(alpha = 0.045f))
                    .padding(3.dp)
            ) {
                listOf(tr("纯色"), tr("图片"), tr("渐变")).forEachIndexed { i, label ->
                    val on = kind == i
                    Box(
                        Modifier.weight(1f).height(36.dp)
                            .clip(squircle(10.dp))
                            .background(if (on) V2.cardLight else Color.Transparent)
                            .tapable { setKind(i) },
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            label, fontSize = 13.sp,
                            fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                            color = if (on) V2.accent else ink.copy(alpha = 0.55f)
                        )
                    }
                }
            }

            // ---- 纯色色板（第 0 项 = 跟随主题）----
            if (kind == 0) {
                Spacer(Modifier.height(12.dp))
                BgLabel(tr("选择纯色"))
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
                        .padding(horizontal = V2.gutter),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    BackgroundStore.solidPresets.forEachIndexed { i, c ->
                        val on = preset == i
                        Box(
                            Modifier.size(46.dp)
                                .clip(squircle(13.dp))
                                .background(
                                    c ?: MaterialTheme.colorScheme.background
                                )
                                .border(
                                    if (on) 2.dp else 1.dp,
                                    if (on) V2.accent else V2.cardStroke,
                                    squircle(13.dp)
                                )
                                .tapable {
                                    preset = i
                                    ChatPrefs.bgPreset = i
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            if (on) {
                                Text("✓", fontSize = 16.sp, fontWeight = FontWeight.Bold,
                                    color = V2.accent)
                            } else if (i == 0) {
                                Text(tr("默认"), fontSize = 9.5.sp,
                                    color = ink.copy(alpha = 0.42f))
                            }
                        }
                    }
                }
            }

            // ---- 自定义图片 ----
            if (kind == 1) {
                Spacer(Modifier.height(12.dp))
                BgLabel(if (imgPath.isBlank() || !BackgroundStore.has()) tr("自定义背景图") else tr("当前背景图"))
                V2Card(Modifier.padding(horizontal = V2.gutter), pad = 14.dp) {
                    Row(
                        Modifier.fillMaxWidth().height(42.dp)
                            .clip(squircle(12.dp))
                            .background(V2.accent)
                            .tapable { pick.launch(arrayOf("image/*")) },
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            if (imgPath.isBlank() || !BackgroundStore.has()) tr("从相册选择图片")
                            else tr("换一张图片"),
                            fontSize = 14.sp, color = Color.White, fontWeight = FontWeight.Medium
                        )
                    }
                    if (BackgroundStore.has()) {
                        Spacer(Modifier.height(8.dp))
                        Text(
                            tr("移除背景图"), fontSize = 12.5.sp, color = V2.alert,
                            modifier = Modifier.fillMaxWidth()
                                .tapable { reset() }
                                .padding(vertical = 8.dp),
                            textAlign = TextAlign.Center
                        )
                    } else {
                        Spacer(Modifier.height(6.dp))
                        Text(
                            tr("图片会压缩后保存在本机，不会上传到云端。"),
                            fontSize = 11.sp, color = ink.copy(alpha = 0.42f),
                            textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth()
                        )
                    }
                }
            }

            // ---- 渐变预设 ----
            if (kind == 2) {
                Spacer(Modifier.height(12.dp))
                BgLabel(tr("选择渐变"))
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
                        .padding(horizontal = V2.gutter),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    BackgroundStore.presets.forEachIndexed { i, colors ->
                        val on = preset == i
                        Box(
                            Modifier.size(58.dp, 42.dp)
                                .clip(squircle(11.dp))
                                .background(Brush.linearGradient(colors))
                                .border(
                                    if (on) 2.dp else 1.dp,
                                    if (on) V2.accent else V2.cardStroke,
                                    squircle(11.dp)
                                )
                                .tapable {
                                    preset = i
                                    ChatPrefs.bgPreset = i
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            if (on) Text("✓", fontSize = 15.sp, fontWeight = FontWeight.Bold,
                                color = V2.accent)
                        }
                    }
                }
            }

            Spacer(Modifier.height(18.dp))

            // ---- 调节 ----
            BgLabel(tr("展示调节"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 14.dp) {
                BgSlider(tr("模糊强度"), blur, 0f..24f, "") { v ->
                    blur = v; ChatPrefs.bgBlur = v
                }
                Spacer(Modifier.height(8.dp))
                BgSlider(tr("遮罩浓度"), dim, 0f..60f, "%") { v ->
                    dim = v; ChatPrefs.bgDim = v
                }
                Spacer(Modifier.height(4.dp))
                Text(
                    tr("模糊在 Android 12 以上为真实背景模糊，低版本自动降级为半透明遮罩。"),
                    fontSize = 10.5.sp, color = ink.copy(alpha = 0.38f), lineHeight = 15.sp
                )
            }

            Spacer(Modifier.height(14.dp))
            Box(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .height(44.dp)
                    .clip(squircle(13.dp))
                    .background(ink.copy(alpha = 0.05f))
                    .tapable { reset() },
                contentAlignment = Alignment.Center
            ) {
                Text(tr("恢复默认背景"), fontSize = 13.5.sp,
                    fontWeight = FontWeight.Medium, color = V2.textSecondary)
            }
            Spacer(Modifier.height(32.dp))
        }
    }
}

@Composable
private fun BgLabel(text: String) {
    Text(
        text, fontSize = 11.5.sp, fontWeight = FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f),
        modifier = Modifier.padding(start = V2.gutter + 2.dp, end = V2.gutter, bottom = 7.dp)
    )
}

@Composable
private fun BgSlider(
    title: String,
    value: Int,
    range: ClosedFloatingPointRange<Float>,
    unit: String,
    onChange: (Int) -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(title, fontSize = 13.sp, color = ink)
        Spacer(Modifier.weight(1f))
        Text("$value$unit", fontSize = 12.sp, color = V2.accent,
            fontWeight = FontWeight.Medium)
    }
    Slider(
        value = value.toFloat(),
        onValueChange = { onChange(it.toInt()) },
        valueRange = range,
        colors = SliderDefaults.colors(
            thumbColor = V2.accent,
            activeTrackColor = V2.accent,
            inactiveTrackColor = ink.copy(alpha = 0.10f)
        ),
        modifier = Modifier.fillMaxWidth().height(34.dp)
    )
}
