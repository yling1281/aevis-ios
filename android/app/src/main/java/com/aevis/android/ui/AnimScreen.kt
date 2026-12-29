package com.aevis.android.ui

import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.AnimPrefs
import com.aevis.android.core.ChatPrefs
import com.aevis.android.core.I18n.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 外观与显示（路由 `settings`，2026-12-27 从「外观与动效」扩成完整一页）。
 *
 * 用户原话：「外观与显示：结果是动效这些什么的…你全都是大乱配」——
 * 设置页那行写的叫「外观与显示」，点进去只有三根动效滑杆，没有「显示」。
 * 现在按行名对齐，只放**真的会生效**的项：
 *   1. 主题：当前版本固定浅色（Theme.kt 里 `dark = false`，不摆假的深色开关）；
 *   2. 显示：消息字号（`ChatPrefs.msgSize`，聊天页立刻生效）+ 字体入口（跳 `font`）；
 *   3. 动效：按压缩放 / 上浮位移 / 回弹力度（`AnimPrefs`，tappable 与页面转场现读）。
 */
@Composable
fun AnimScreen(onBack: () -> Unit, onOpenFont: () -> Unit = {}) {
    BackHandler { onBack() }
    val ink = MaterialTheme.colorScheme.onSurface
    var press by remember { mutableStateOf(AnimPrefs.pressPct) }
    var shift by remember { mutableStateOf(AnimPrefs.shiftDp) }
    var bounce by remember { mutableStateOf(AnimPrefs.bouncePct) }
    var msgSize by remember { mutableIntStateOf(ChatPrefs.msgSize) }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("外观与显示"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {

            // ---------- 主题 ----------
            // 2026-12-12 用户拍板：暗色模式整个掐掉，App 只跑浅色。
            // 留一个能选深色却没有任何效果的开关，是用户最恨的假功能。
            SectionLabel(tr("主题"))
            Row(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .clip(squircle(14.dp))
                    .background(ink.copy(alpha = 0.04f))
                    .padding(horizontal = 14.dp, vertical = 13.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    Modifier.size(22.dp).clip(squircle(7.dp)).background(V2.bgLight)
                        .then(Modifier.border(0.8.dp, ink.copy(alpha = 0.18f), squircle(7.dp)))
                )
                Text(
                    tr("浅色"), fontSize = 13.sp, color = ink,
                    modifier = Modifier.padding(start = 10.dp)
                )
                Spacer(Modifier.weight(1f))
                Text(tr("固定"), fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f))
            }
            Text(
                tr("当前版本固定浅色显示。"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.38f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 8.dp)
            )

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 显示 ----------
            SectionLabel(tr("显示"))
            Text(
                tr("消息字号：聊天里文字的大小，改完立刻生效。"),
                fontSize = 12.sp, color = ink.copy(alpha = 0.42f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)
            )
            Box(Modifier.padding(top = 4.dp, bottom = 6.dp)) {
                SegmentedTabs(
                    tabs = listOf(tr("小"), tr("标准"), tr("大")),
                    selected = msgSize,
                    onSelect = { v ->
                        msgSize = v
                        ChatPrefs.msgSize = v
                    }
                )
            }
            Spacer(Modifier.height(8.dp))
            Row(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .clip(squircle(14.dp))
                    .background(ink.copy(alpha = 0.04f))
                    .tapable { onOpenFont() }
                    .padding(horizontal = 14.dp, vertical = 13.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    painterResource(R.drawable.ic_font), null,
                    tint = V2.accent, modifier = Modifier.size(17.dp)
                )
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        tr("字体"), fontSize = 14.sp, color = ink,
                        fontWeight = FontWeight.Medium
                    )
                    Spacer(Modifier.height(2.dp))
                    Text(
                        tr("自己导入 .ttf / .otf，全 App 一起换字"),
                        fontSize = V2.micro, color = ink.copy(alpha = 0.45f)
                    )
                }
                Icon(
                    painterResource(R.drawable.ic_row_chevron), null,
                    tint = ink.copy(alpha = 0.28f), modifier = Modifier.size(14.dp)
                )
            }

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 动效 ----------
            SectionLabel(tr("动效"))
            Text(
                tr("觉得生硬就调这里：越往左越轻，越往右越弹。改完立刻生效。"),
                fontSize = 12.sp, color = ink.copy(alpha = 0.42f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)
            )

            SliderRow("按压缩放", "%.2f".format(press / 100f), press.toFloat(), 80f, 100f,
                ink) { press = it.toInt(); AnimPrefs.pressPct = press }
            SliderRow("上浮位移", "$shift dp", shift.toFloat(), 0f, 40f, ink) {
                shift = it.toInt(); AnimPrefs.shiftDp = shift
            }
            SliderRow("回弹力度", "%.2f".format(bounce / 100f), bounce.toFloat(), 25f, 90f,
                ink) { bounce = it.toInt(); AnimPrefs.bouncePct = bounce }

            Spacer(Modifier.height(8.dp))
            Text(
                tr("提示：回弹力度越小越像果冻，0.45 左右比较自然；0.90 就基本不弹了。"),
                fontSize = 11.sp, color = ink.copy(alpha = 0.32f),
                modifier = Modifier.padding(horizontal = V2.gutter)
            )
            Spacer(Modifier.height(28.dp))
        }
    }
}

// ======================================================================
// 主题与背景（路由 `theme2`，2026-12-27 新增）
// ======================================================================

/** 主背景可选纯色（与 Settings2Screen 同一组低饱和色）。*/
private val themeBgSwatches = listOf(
    "#FAF7F1", "#F2EDE3", "#1B1D22", "#9B8AF0",
    "#6FA8E8", "#21A394", "#E05185", "#EB8C2E", "#669E33"
)

/**
 * 主题与背景（设置页「主题与背景」行 → 本页，路由 `theme2`，不依赖 plugins 开关）。
 *
 * 之前这行跳的是 `chatbg`（只有聊天背景），用户：「主题与背景…只能换聊天背景」。
 * 现在合成一页，全部是真实生效的项（都写 `ChatPrefs` 并自带 version 触发重组）：
 *   1. 主题：当前版本固定浅色（同「外观与显示」页口径）；
 *   2. 主背景：默认 / 纯色（色板）/ 相册（`AppBgStore.import` 压到 1440 宽存本机）；
 *   3. 蒙层 + 背景不透明度（`appTint` / `bgOpacity`）；
 *   4. 聊天背景 → `chatbg`、气泡与配色 → `chatlook`（各自仍走原来的真页面）。
 */
@Composable
fun ThemeBgScreen(onBack: () -> Unit, onOpenPage: (String) -> Unit) {
    BackHandler { onBack() }
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val ink = MaterialTheme.colorScheme.onSurface

    var bgType by remember { mutableStateOf(ChatPrefs.appBgType) }
    var bgValue by remember { mutableStateOf(ChatPrefs.appBgValue) }
    var tintOn by remember { mutableStateOf(ChatPrefs.appTint) }
    var opacity by remember { mutableIntStateOf(ChatPrefs.bgOpacity) }
    var importing by remember { mutableStateOf(false) }

    val bgPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia()
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            importing = true
            val path = withContext(Dispatchers.IO) { AppBgStore.import(ctx, uri) }
            importing = false
            if (path.isNullOrBlank()) {
                Toast.makeText(ctx, tr("这张图读不出来，换一张试试"), Toast.LENGTH_SHORT).show()
            } else {
                bgValue = path
                bgType = "image"
                // 先写 value 再写 type：两个 setter 都会 ++bgVersion，
                // 只改 type 的话会有一帧「type=image 但 value 还是旧色值」
                ChatPrefs.appBgValue = path
                ChatPrefs.appBgType = "image"
            }
        }
    }

    fun pickImage() {
        runCatching {
            bgPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
        }
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = tr("主题与背景"), onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(6.dp))

            // ---------- 主题 ----------
            SectionLabel(tr("主题"))
            Row(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .clip(squircle(14.dp))
                    .background(ink.copy(alpha = 0.04f))
                    .padding(horizontal = 14.dp, vertical = 13.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    Modifier.size(22.dp).clip(squircle(7.dp)).background(V2.bgLight)
                        .then(Modifier.border(0.8.dp, ink.copy(alpha = 0.18f), squircle(7.dp)))
                )
                Text(
                    tr("浅色"), fontSize = 13.sp, color = ink,
                    modifier = Modifier.padding(start = 10.dp)
                )
                Spacer(Modifier.weight(1f))
                Text(tr("固定"), fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f))
            }
            Text(
                tr("当前版本固定浅色显示。"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.38f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 8.dp)
            )

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 主背景 ----------
            SectionLabel(tr("主背景"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(tr("主背景"), fontSize = V2.body, fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(2.dp))
                        Text(
                            when {
                                importing -> tr("正在导入…")
                                bgType == "image" -> tr("图片已设置")
                                bgType == "solid" -> tr("纯色")
                                else -> tr("跟随主题的米白")
                            },
                            fontSize = V2.micro, color = ink.copy(alpha = 0.45f)
                        )
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        BgChip(tr("默认"), bgType == "default") {
                            bgType = "default"
                            ChatPrefs.appBgType = "default"
                        }
                        Spacer(Modifier.width(6.dp))
                        BgChip(tr("纯色"), bgType == "solid") {
                            if (bgValue.startsWith("#")) {
                                bgType = "solid"
                                ChatPrefs.appBgType = "solid"
                            } else {
                                // 第一次点「纯色」给一支能看的默认色，别让背景突然变透明
                                bgValue = "#FAF7F1"
                                bgType = "solid"
                                ChatPrefs.appBgValue = "#FAF7F1"
                                ChatPrefs.appBgType = "solid"
                            }
                        }
                        Spacer(Modifier.width(6.dp))
                        BgChip(tr("相册"), bgType == "image") { pickImage() }
                    }
                }

                if (bgType == "solid") {
                    Row(
                        Modifier.fillMaxWidth()
                            .horizontalScroll(rememberScrollState())
                            .padding(horizontal = V2.gutter)
                            .padding(bottom = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        themeBgSwatches.forEach { hex ->
                            val on = bgValue.equals(hex, true)
                            val c = parseBgColor(hex) ?: V2.bgLight
                            Box(
                                Modifier.size(30.dp).clip(CircleShape)
                                    .background(c)
                                    .then(
                                        if (on) Modifier.border(2.dp, V2.accent, CircleShape)
                                        else Modifier.border(
                                            0.5.dp, ink.copy(alpha = 0.18f), CircleShape
                                        )
                                    )
                                    .tapable {
                                        bgValue = hex
                                        ChatPrefs.appBgValue = hex
                                        ChatPrefs.appBgType = "solid"
                                    }
                            )
                        }
                    }
                }

                if (bgType == "image") {
                    Row(
                        Modifier.fillMaxWidth().padding(
                            start = V2.gutter, end = V2.gutter, bottom = 12.dp
                        ),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            tr("换一张"), fontSize = 12.sp, color = V2.accent,
                            modifier = Modifier.tapable { pickImage() }
                                .padding(vertical = 4.dp, horizontal = 2.dp)
                        )
                        Spacer(Modifier.weight(1f))
                        Text(
                            tr("去掉图片"), fontSize = 12.sp, color = V2.alert,
                            modifier = Modifier.tapable {
                                AppBgStore.clear()
                                bgValue = ""
                                bgType = "default"
                                ChatPrefs.appBgValue = ""
                                ChatPrefs.appBgType = "default"
                            }.padding(vertical = 4.dp, horizontal = 2.dp)
                        )
                    }
                }

                ThinLineLight()
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(tr("背景蒙层"), fontSize = V2.body, fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(2.dp))
                        Text(
                            tr("图片太花时压一层，字才看得清"),
                            fontSize = V2.micro, color = ink.copy(alpha = 0.45f)
                        )
                    }
                    Switch(
                        checked = tintOn,
                        onCheckedChange = {
                            tintOn = it
                            ChatPrefs.appTint = it
                        }
                    )
                }
                ThinLineLight()
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 10.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            tr("背景不透明度"), fontSize = V2.body,
                            fontWeight = FontWeight.Medium
                        )
                        Spacer(Modifier.weight(1f))
                        Text(
                            "$opacity%", fontSize = V2.tiny, fontWeight = FontWeight.Medium,
                            color = V2.accent
                        )
                    }
                    Spacer(Modifier.height(1.dp))
                    Text(
                        tr("100 完全实，30 很淡像水印；文字清楚优先"),
                        fontSize = V2.micro, color = ink.copy(alpha = 0.42f)
                    )
                    Slider(
                        value = opacity.toFloat(),
                        onValueChange = { v ->
                            val n = ((v / 5).toInt() * 5).coerceIn(10, 100)
                            opacity = n
                            ChatPrefs.bgOpacity = n
                        },
                        valueRange = 10f..100f,
                        colors = SliderDefaults.colors(
                            thumbColor = V2.accent,
                            activeTrackColor = V2.accent,
                            inactiveTrackColor = ink.copy(alpha = 0.10f)
                        ),
                        modifier = Modifier.fillMaxWidth().height(34.dp)
                    )
                }
            }

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 聊天背景 / 气泡 ----------
            SectionLabel(tr("聊天"))
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                SimpleLinkRow(
                    title = tr("聊天背景"),
                    sub = tr("换一张背景图 / 纯色 / 渐变")
                ) { onOpenPage("chatbg") }
                ThinLineLight()
                SimpleLinkRow(
                    title = tr("气泡与配色"),
                    sub = tr("头像大小、圆角、气泡颜色")
                ) { onOpenPage("chatlook") }
            }

            Spacer(Modifier.height(28.dp))
        }
    }
}

@Composable
private fun BgChip(label: String, on: Boolean, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Text(
        label, fontSize = 11.5.sp,
        color = if (on) V2.accent else ink.copy(alpha = 0.55f),
        modifier = Modifier.clip(squircle(9.dp))
            .background(if (on) V2.accent.copy(alpha = 0.13f) else ink.copy(alpha = 0.05f))
            .tapable { onClick() }
            .padding(horizontal = 9.dp, vertical = 5.dp)
    )
}

@Composable
private fun ThinLineLight() {
    Box(
        Modifier.fillMaxWidth().height(0.5.dp)
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.07f))
    )
}

@Composable
private fun SimpleLinkRow(title: String, sub: String, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = V2.gutter, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = V2.body, fontWeight = FontWeight.Medium)
            Spacer(Modifier.height(2.dp))
            Text(sub, fontSize = V2.micro, color = ink.copy(alpha = 0.45f))
        }
        Icon(
            painterResource(R.drawable.ic_chevron), null,
            tint = ink.copy(alpha = 0.25f), modifier = Modifier.size(15.dp)
        )
    }
}

/** 区块标题（跟聊天外观页同一个观感）。*/
@Composable
private fun SectionLabel(text: String) {
    Text(
        text, fontSize = V2.sub, fontWeight = FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f),
        modifier = Modifier.padding(start = V2.gutter, end = V2.gutter, top = 6.dp, bottom = 8.dp)
    )
}

@Composable
private fun SliderRow(
    name: String, value: String, v: Float, from: Float, to: Float,
    ink: Color, onChange: (Float) -> Unit
) {
    Column(Modifier.padding(horizontal = V2.gutter, vertical = 10.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(tr(name), fontSize = 14.sp, color = ink.copy(alpha = 0.72f))
            Spacer(Modifier.weight(1f))
            Text(value, fontSize = 13.sp, fontWeight = FontWeight.Medium)
        }
        Slider(value = v, onValueChange = onChange, valueRange = from..to)
    }
}
