package com.aevis.android.ui

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.FontStore
import com.aevis.android.core.I18n.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 字体（2026-12-12 第三版：单字体 → **本地字体库**）。
 *
 * 用户原话：「我希望 APP 就是自定义字体也可以用，到时候自己挂好一下……
 * 就是那个导入的那些」—— 也就是**用户自己导字体、自己挑**，App 不内置（省体积、避授权）。
 *
 * 这一版的差别：
 *   ① 能存**多个**字体文件，列表里随时切换、可删（上一版只能存一个 `custom.ttf`）；
 *   ② 切完全 App 生效、**不用重启** —— `FontStore.version` 在 MainActivity 根节点被读，
 *      换字体整棵树重组（`LocalTextStyle` 覆盖 `fontFamily`，1036 处字号没动一行）；
 *   ③ 导入走系统 SAF（[ActivityResultContracts.OpenDocument]），不引第三方文件选择库，
 *      也不加任何 Gradle 依赖；
 *   ④ 失败**一定**给一行提示（「这个文件不是字体 / 读不出来」），不静默。
 */
@Composable
fun FontSettingsScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()

    // 读 version = 订阅「字体变了」（导入 / 切换 / 删除都会 +1）
    val ver = FontStore.version
    val fonts = remember(ver) { FontStore.installed(ctx) }
    val curId = remember(ver) { FontStore.currentId(ctx) }
    val curFamily = remember(ver) { FontStore.fontFamily(ctx) }

    var busy by remember { mutableStateOf(false) }
    var tip by remember { mutableStateOf("") }

    // MIME 各家厂商支持不一致（有的只认 font/ttf，有的啥都不认），必须带 */* 兜底，
    // 真正的过滤放回调里按后缀 + 文件头再做一次。
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        busy = true
        tip = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) { FontStore.importFrom(ctx, uri) }
            busy = false
            r.onSuccess { f ->
                FontStore.setCurrent(ctx, f.id)   // 导入完直接切过去，用户不用再点一次
                tip = tr("导入成功：%s，已经全 App 用上了", f.displayName)
            }.onFailure {
                tip = tr("这个文件不是字体 / 读不出来，换一个 .ttf / .otf 试试")
            }
        }
    }

    BackHandler { onBack() }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = "字体", onBack = onBack)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {

            // ---------- 预览 ----------
            Text(
                tr("预览"), fontSize = V2.micro, color = ink.copy(alpha = 0.42f),
                modifier = Modifier.padding(start = V2.gutter, top = 4.dp, bottom = 7.dp)
            )
            V2Card(Modifier.padding(horizontal = V2.gutter)) {
                Text(
                    tr("今天也想和你说说话。The quick brown fox 0123"),
                    fontSize = 18.sp, lineHeight = 29.sp,
                    color = ink, fontFamily = curFamily
                )
                Spacer(Modifier.height(7.dp))
                Text(
                    tr("字是慢慢写下来的，话是慢慢说出来的。"),
                    fontSize = 12.sp, lineHeight = 20.sp,
                    color = ink.copy(alpha = 0.45f), fontFamily = curFamily
                )
                Spacer(Modifier.height(10.dp))
                Text(
                    tr("当前：%s", FontStore.currentName(ctx)),
                    fontSize = V2.micro, color = V2.accent.copy(alpha = 0.85f)
                )
            }

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 字体列表 ----------
            Text(
                tr("我的字体"), fontSize = V2.sub, fontWeight = FontWeight.Medium,
                color = ink.copy(alpha = 0.5f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 6.dp)
            )
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                // 系统默认永远在第一行
                FontLibRow(
                    name = tr("系统默认"),
                    note = tr("系统自带，不用导入"),
                    selected = curId.isBlank(),
                    family = null,
                    onDelete = null
                ) {
                    FontStore.setCurrent(ctx, FontStore.SYSTEM)
                    tip = tr("已恢复系统默认")
                }

                fonts.forEach { f ->
                    FontRowDivider(ink)
                    // 用这款字体自己的字渲染它的名字 —— 列表里唯一能真预览的一行
                    val fam = remember(f.id) {
                        FontStore.fileFor(ctx, f.id)?.let { file ->
                            runCatching { FontFamily(androidx.compose.ui.text.font.Font(file)) }.getOrNull()
                        }
                    }
                    FontLibRow(
                        name = f.displayName,
                        note = if (f.id == curId) tr("正在使用") else tr("点击使用"),
                        selected = f.id == curId,
                        family = fam,
                        onDelete = {
                            FontStore.remove(ctx, f.id)
                            tip = tr("已删除 %s", f.displayName)
                        }
                    ) {
                        FontStore.setCurrent(ctx, f.id)
                        tip = tr("已换成 %s", f.displayName)
                    }
                }

                if (fonts.isEmpty()) {
                    FontRowDivider(ink)
                    Text(
                        tr("还没有导入任何字体。点下面的按钮，从手机里挑一个 .ttf / .otf 文件。"),
                        fontSize = V2.micro, color = ink.copy(alpha = 0.42f),
                        lineHeight = 18.sp,
                        modifier = Modifier.padding(horizontal = V2.gutter, vertical = 12.dp)
                    )
                }
            }

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 导入 ----------
            Box(
                Modifier.fillMaxWidth().padding(horizontal = V2.gutter)
                    .clip(squircle(V2.buttonRadius))
                    .background(if (busy) ink.copy(alpha = 0.06f) else V2.accent)
                    .tapable(enabled = !busy) {
                        pick.launch(
                            arrayOf(
                                "font/ttf", "font/otf", "font/collection",
                                "application/octet-stream", "*/*"
                            )
                        )
                    }
                    .padding(vertical = 13.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    if (busy) tr("正在导入…") else tr("＋ 导入字体文件"),
                    fontSize = V2.body, fontWeight = FontWeight.Medium,
                    color = if (busy) ink.copy(alpha = 0.4f) else Color.White
                )
            }

            if (tip.isNotEmpty()) {
                Spacer(Modifier.height(10.dp))
                Text(
                    tip, fontSize = V2.micro, color = V2.accent,
                    lineHeight = 17.sp,
                    modifier = Modifier.padding(horizontal = V2.gutter)
                )
            }

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 去哪下（保留上一版的下载捷径，别让老用户找不到）----------
            Text(
                tr("去哪下"), fontSize = V2.sub, fontWeight = FontWeight.Medium,
                color = ink.copy(alpha = 0.5f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)
            )
            V2Card(Modifier.padding(horizontal = V2.gutter), pad = 0.dp) {
                RECOMMENDED.forEachIndexed { i, f ->
                    if (i > 0) FontRowDivider(ink)
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(start = V2.gutter, end = V2.gutter, top = 11.dp, bottom = 11.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                f.name, fontSize = V2.body, fontWeight = FontWeight.Medium,
                                maxLines = 1
                            )
                            Spacer(Modifier.height(2.dp))
                            Text(
                                f.note, fontSize = V2.micro,
                                color = ink.copy(alpha = 0.42f), lineHeight = 15.sp
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Text(
                            tr("去下载"), fontSize = 12.5.sp, color = V2.accent,
                            modifier = Modifier.clip(squircle(9.dp))
                                .background(V2.accent.copy(alpha = 0.12f))
                                .tapable {
                                    runCatching {
                                        ctx.startActivity(
                                            android.content.Intent(
                                                android.content.Intent.ACTION_VIEW,
                                                Uri.parse(f.url)
                                            ).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                                        )
                                    }
                                }
                                .padding(horizontal = 11.dp, vertical = 6.dp)
                        )
                    }
                }
            }

            Spacer(Modifier.height(V2.sectionGap))

            // ---------- 说明 ----------
            Text(
                tr("说明"), fontSize = V2.sub, fontWeight = FontWeight.Medium,
                color = ink.copy(alpha = 0.5f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)
            )
            Text(
                tr(
                    "· 只支持 .ttf / .otf / .ttc，单个文件最大 20 MB\n"
                        + "· 字体只存在这台手机上，不上传云端，卸载 App 一起删掉\n"
                        + "· 换完立刻全 App 生效，不用重启\n"
                        + "· 想找免费可商用的字体：霞鹜文楷、思源黑体、得意黑（SIL OFL）"
                ),
                fontSize = 13.sp, lineHeight = 22.sp, color = ink.copy(alpha = 0.7f),
                modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)
            )

            Spacer(Modifier.height(34.dp))
        }
    }
}

/**
 * 列表一行：左边名字（可用该字体渲染）+ 说明，中间打勾（选中态），右边「删除」。
 * 点整行 = 设为当前；「删除」单独接管点击，不会误触发切换。
 */
@Composable
private fun FontLibRow(
    name: String,
    note: String,
    selected: Boolean,
    family: FontFamily?,
    onDelete: (() -> Unit)?,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(start = V2.gutter, end = 8.dp, top = 12.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                name, fontSize = 16.sp, fontWeight = FontWeight.Medium,
                maxLines = 1, fontFamily = family, color = ink
            )
            Spacer(Modifier.height(2.dp))
            Text(note, fontSize = V2.micro, color = ink.copy(alpha = 0.42f))
        }
        if (selected) {
            Icon(
                painterResource(R.drawable.ic_login_check), null,
                tint = V2.accent, modifier = Modifier.size(16.dp)
            )
        }
        if (onDelete != null) {
            Spacer(Modifier.width(10.dp))
            Text(
                tr("删除"), fontSize = 12.5.sp, color = V2.alert,
                modifier = Modifier.clip(squircle(9.dp))
                    .tapable { onDelete() }
                    .padding(horizontal = 10.dp, vertical = 6.dp)
            )
        }
    }
}

/** 0.5dp 分割线（本文件自用，别去抢 Screens 里的 private 版本）。*/
@Composable
private fun FontRowDivider(ink: Color) {
    Box(Modifier.fillMaxWidth().height(0.5.dp).background(ink.copy(alpha = 0.07f)))
}

private data class FontSuggest(val name: String, val note: String, val url: String)

/** 只放**明确可商用**的（SIL OFL / Apache），跟上一版一致，链接没改。*/
private val RECOMMENDED = listOf(
    FontSuggest(
        "霞鹜文楷 LXGW WenKai",
        "最适合日常阅读，楷体带手写感，SIL OFL 可商用",
        "https://github.com/lxgw/LxgwWenKai/releases"
    ),
    FontSuggest(
        "得意黑 Smiley Sans",
        "标题好看，倾斜的现代黑体，SIL OFL 可商用",
        "https://github.com/atelier-anchor/smiley-sans/releases"
    ),
    FontSuggest(
        "思源宋体 Noto Serif SC",
        "正经书卷气，Google 官方，OFL 可商用",
        "https://fonts.google.com/noto/specimen/Noto+Serif+SC"
    ),
    FontSuggest(
        "马善政毛笔楷书",
        "毛笔手写感强，OFL 可商用",
        "https://fonts.google.com/specimen/Ma+Shan+Zheng"
    )
)
