package com.aevis.android.ui

import android.annotation.SuppressLint
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * 隐私政策 / 用户协议 / 第三方 SDK 清单（2026-12-03，2026-12-04 修渲染）。
 *
 * ## 为什么单独一页
 * 用户原话：「隐私政策上面一堆乱码」。根因是**把 HTML 当纯文本塞进 `Text`** ——
 * `<h1>`、`&nbsp;` 全变成可见字符，中文还会因编码不对变问号。
 *
 * ## 渲染要点（三件都必须做，少一件就还是花）
 * 1. **必须 `loadDataWithBaseURL`**：`loadData()` 只做 URL 编码、不做 base64，
 *    中文在某些 ROM 上必花。这里固定
 *    `loadDataWithBaseURL(null, html, "text/html", "utf-8", null)`。
 * 2. **自己套一层完整 HTML**：服务端 `/v1/app/legal/<kind>` 返回的是**片段**
 *    （`<h1 style=…>` 直接开始，没有 `<html>`、没有 `<meta charset>`）。
 *    没有 `meta charset=utf-8` 时 WebView 会按 ISO-8859-1 猜 → 花屏。
 * 3. **暗色适配**：片段里是内联 `color:#111`，暗色主题下等于黑字黑底。
 *    这里按 `isSystemInDarkTheme()` 给 body 一个明确前景色（片段内联色仍可能覆盖，
 *    但至少标题/正文段落这些没写死颜色的部分是亮的）。
 *
 * ## 内容来源
 * 文案在服务端（`aevis_app_doc.privacy` 等），客户端**一个字都不写死**：
 * 拉 `Api.appDoc(key)`（唯一真实路径 `/v1/app/legal/<kind>`）→ 套壳渲染；
 * 拉不到 → 回落 `https://aevis.cn/legal/<key>`；都失败 → 加载态/重试，绝不白屏。
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun LegalScreen(
    key: String,
    title: String,
    onBack: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    var html by remember(key) { mutableStateOf<String?>(null) }
    var loading by remember(key) { mutableStateOf(true) }
    var reload by remember(key) { mutableIntStateOf(0) }
    // 2026-12-12 暗色模式整个掐掉：固定浅色（原为 isSystemInDarkTheme()）
    val dark = false

    val fallbackUrl = "https://aevis.cn/legal/$key"

    LaunchedEffect(key, reload) {
        loading = true
        html = withContext(Dispatchers.IO) { runCatching { Api.appDoc(key) }.getOrNull() }
        loading = false
    }

    // 给服务端片段套完整文档（charset 必须在 head 里，否则 WebView 按 latin-1 猜）
    val doc = remember(html, dark) {
        html?.takeIf { it.isNotBlank() }?.let { h ->
            val fg = if (dark) "#EDEDED" else "#111111"
            buildString {
                append("<!doctype html><html><head>")
                append("<meta charset=\"utf-8\">")
                append("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">")
                append("<style>")
                append("body{margin:16px 18px 28px;background:transparent;color:$fg;")
                append("font:15px/1.75 -apple-system,\"PingFang SC\",\"Microsoft YaHei\",sans-serif;")
                append("word-break:break-word}")
                append("h1,h2,h3{line-height:1.45}")
                append("img{max-width:100%;height:auto}")
                append("a{color:#7A5AF8}")
                append("</style></head><body>")
                append(h)
                append("</body></html>")
            }
        }
    }

    // SDK 清单（2026-12-11）：解析得出结构化条目就渲染成「逐项可勾选」的卡片；
    // 解析不出来（后端还没上线这一版）→ 退回下面的纯文本 WebView。
    // ⚠️ 隐私政策 / 用户协议**永远**走 WebView 纯文本，这里只对 `sdk` 生效。
    val sdkEntries = remember(key, html) {
        if (key == "sdk") parseSdkEntries(html) else emptyList()
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = title, onBack = onBack)
        Box(Modifier.fillMaxSize()) {
            when {
                loading -> Box(
                    Modifier.fillMaxWidth().padding(vertical = 60.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(tr("正在加载…"), fontSize = V2.tiny, color = ink.copy(alpha = 0.45f))
                }
                sdkEntries.isNotEmpty() -> SdkListBody(sdkEntries)
                doc != null -> AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { c ->
                        WebView(c).apply {
                            setBackgroundColor(android.graphics.Color.TRANSPARENT)
                            webViewClient = WebViewClient()
                            settings.javaScriptEnabled = false   // 纯文档
                            settings.loadsImagesAutomatically = true
                            loadDataWithBaseURL(null, doc, "text/html", "utf-8", null)
                        }
                    },
                    update = { wv ->
                        // 重试拿到新内容 → 重载（UTF-8 重新走一遍）
                        wv.loadDataWithBaseURL(null, doc, "text/html", "utf-8", null)
                    }
                )
                // 服务端文档拿不到：退回线上页面（同一个 WebView，URL 自带 charset）
                else -> AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { c ->
                        WebView(c).apply {
                            setBackgroundColor(android.graphics.Color.TRANSPARENT)
                            webViewClient = WebViewClient()
                            settings.javaScriptEnabled = false
                            runCatching { loadUrl(fallbackUrl) }
                        }
                    }
                )
            }
        }
    }
}
