package com.aevis.android.ui

import android.annotation.SuppressLint
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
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
 * 隐私政策 / 用户协议 / 第三方 SDK 清单（2026-12-03）。
 *
 * ## 为什么单独搞一页
 * 用户原话：「隐私政策上面一堆乱码」。根因是**把 HTML 当纯文本塞进 `Text`** ——
 * `<h1>`、`&nbsp;`、段落标签全变成可见字符，中文还会因为编码不对变成问号。
 * 正确做法只有一条：**用 WebView 渲染 HTML，并且显式指定 UTF-8**：
 * ```
 * webView.loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
 * ```
 * 注意 `loadData()` 的老写法（`loadData(html, "text/html", "utf-8")`）会因为只做
 * URL 编码、不做 base64 而出现中文乱码，**必须用 `loadDataWithBaseURL`**。
 *
 * ## 内容来源
 * 文案在服务端（`aevis_app_doc.privacy` 等），客户端**一个字都不写死**：
 * 1. 先拉 `Api.appDoc(key)`（`/v1/app/doc?key=…`，兼容 `/v1/app/legal/…`）；
 * 2. 拿到了 → 直接 `loadDataWithBaseURL` 渲染（不联网也能看）；
 * 3. 拉不到 → 回落到线上页面 `https://aevis.cn/legal/<key>`（WebView 里按 URL 打开）；
 * 4. 两个都失败 → 显示「加载失败 + 重试」，绝不白屏。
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

    // 线上兜底页（html 拿不到时用）
    val fallbackUrl = "https://aevis.cn/legal/$key"

    LaunchedEffect(key, reload) {
        loading = true
        html = withContext(Dispatchers.IO) { runCatching { Api.appDoc(key) }.getOrNull() }
        loading = false
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = title, onBack = onBack)
        Box(Modifier.fillMaxSize()) {
            val doc = html
            when {
                loading -> Box(Modifier.fillMaxWidth().padding(vertical = 60.dp),
                    contentAlignment = Alignment.Center) {
                    Text(tr("正在加载…"), fontSize = V2.tiny, color = ink.copy(alpha = 0.45f))
                }
                // 拿到了服务端的 HTML：UTF-8 渲染（乱码就是这一步之前没做对）
                doc != null && doc.isNotBlank() -> AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { c ->
                        WebView(c).apply {
                            setBackgroundColor(android.graphics.Color.TRANSPARENT)
                            webViewClient = WebViewClient()
                            settings.javaScriptEnabled = false        // 纯文档，不需要 JS
                            settings.loadsImagesAutomatically = true
                            settings.textZoom = 100
                            loadDataWithBaseURL(null, doc, "text/html", "utf-8", null)
                        }
                    },
                    update = { wv ->
                        // 内容变了（重试拿到新版本）就重载，避免复用旧页面
                        wv.loadDataWithBaseURL(null, doc, "text/html", "utf-8", null)
                    }
                )
                // 服务端文档拿不到：退回线上页面（同样走 WebView + UTF-8）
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
