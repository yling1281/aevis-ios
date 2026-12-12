package com.aevis.android.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.SdkConsent
import org.json.JSONObject

/**
 * 第三方 SDK 清单（2026-12-11）：**逐项可关**。
 *
 * ## 数据从哪来
 * 文案仍然只来自服务端 `aevis_app_doc` 的 `sdk` 文档（[com.aevis.android.data.Api.appDoc]("sdk")）。
 * 为了能渲染成结构化卡片，后端在正文里埋了机器可读的标记：
 *
 * ```
 * <!--sdk:{"key":"wechat","name":"微信 OpenSDK",
 *           "vendor":"深圳市腾讯计算机系统有限公司","purpose":"微信登录、分享",
 *           "data":"设备标识、微信 OpenID","required":true,"url":"https://…"}-->
 * ```
 *
 * ## 兼容降级（必须）
 * 解析不出任何一条标记（后端还没上线这一版、或者干脆只写了纯文本）→ 返回空表，
 * [LegalScreen] 退回原来那套 WebView 纯文本渲染。**绝不能因为解析失败就白屏** ——
 * 合规页打不开是最容易被投诉的那种事故。
 *
 * ## 勾选
 * 状态存 [SdkConsent]（`SharedPreferences("aevis_sdk_consent")`），默认全部启用；
 * 必需项（`required=true`）复选框置灰，点了也不变。
 * 真正的「生效」在各自入口：登录页 / 支付页读同一份状态决定显不显示。
 */
data class SdkEntry(
    val key: String,
    val name: String,
    val vendor: String,
    val purpose: String,
    val data: String,
    val required: Boolean,
    val url: String
)

// ⚠️ 2026-12-12：**这里绝对不能用正则**。
//
// 原来是一行顶层 `val`：
//   private val SDK_MARK = Pattern.compile("<!--\\s*sdk\\s*:\\s*(\\{.*?})\\s*-->", DOTALL)
// 顶层 val 会被编进 `SdkListScreenKt` 的**静态初始化块**。这条正则在这个项目的 ICU 正则
// 实现上直接抛：
//   java.util.regex.PatternSyntaxException: Syntax error in regexp pattern near index 24
// → 类初始化失败（ExceptionInInitializerError）→ 之后**每次**打开「第三方 SDK 清单」
// 都必闪退，且一条崩溃栈都进不了我们自己的 try/catch。
// 实证：福建机 `/opt/aevis/logs/crash.log` 2026-12-12T07:41:22Z，ver=229（1.1.128），
// 设备 V2507A / Android 16（API 36），栈：LegalScreen.kt:92 → SdkListScreenKt.<clinit>。
//
// 改法：纯字符串扫描。不可能抛，也没有贪婪/转义/DOTALL 这堆坑。
private const val SDK_OPEN = "<!--"
private const val SDK_TAG = "sdk"
private const val MARK_END = "-->"

/**
 * 从服务端文档里抠出 SDK 条目。
 *
 * 宽容策略：单条 JSON 坏了就跳过这一条（别的还能用），一条都没有就整体降级。
 */
fun parseSdkEntries(html: String?): List<SdkEntry> {
    if (html.isNullOrBlank()) return emptyList()
    val out = ArrayList<SdkEntry>()
    var i = 0
    while (i < html.length) {
        val open = html.indexOf(SDK_OPEN, i)
        if (open < 0) break
        // `<!--` 后面：允许空白 → 必须是 sdk → 允许空白 → 必须是 `:`
        var p = open + SDK_OPEN.length
        while (p < html.length && html[p].isWhitespace()) p++
        if (!html.startsWith(SDK_TAG, p)) {
            i = open + SDK_OPEN.length
            continue
        }
        p += SDK_TAG.length
        while (p < html.length && html[p].isWhitespace()) p++
        if (p >= html.length || html[p] != ':') {
            i = open + SDK_OPEN.length
            continue
        }
        p++
        val end = html.indexOf(MARK_END, p)
        if (end < 0) break
        val raw = html.substring(p, end).trim()
        i = end + MARK_END.length
        val o = runCatching { JSONObject(raw) }.getOrNull() ?: continue
        val key = o.optString("key").trim()
        val name = o.optString("name").trim()
        // key 是勾选状态的身份证，name 是给人看的 —— 缺一个都不能渲染成卡片
        if (key.isBlank() || name.isBlank()) continue
        out.add(
            SdkEntry(
                key = key,
                name = name,
                vendor = o.optString("vendor").trim(),
                purpose = o.optString("purpose").trim(),
                data = o.optString("data").trim(),
                required = o.optBoolean("required", false),
                url = o.optString("url").trim()
            )
        )
    }
    return out
}

/** 清单正文：顶部说明 + 每项一张卡 + 勾选框。*/
@Composable
fun SdkListBody(entries: List<SdkEntry>, modifier: Modifier = Modifier) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    // 读一次存一份到 state：勾完立刻变，不用退出重进
    var state by remember { mutableStateOf(SdkConsent.all(ctx)) }

    Column(
        modifier.fillMaxSize().verticalScroll(rememberScrollState())
    ) {
        Text(
            tr("以下 SDK 仅在对应功能被使用时初始化；标记为「必需」的是账号与支付所必需，无法关闭。"),
            fontSize = V2.tiny, lineHeight = 18.sp,
            color = ink.copy(alpha = 0.55f),
            modifier = Modifier.padding(horizontal = V2.gutter, vertical = 10.dp)
        )
        entries.forEach { e ->
            val on = if (e.required) true else (state[e.key] ?: true)
            SdkCard(
                e = e, checked = on,
                onToggle = { want ->
                    if (!e.required) {
                        SdkConsent.set(ctx, e.key, want)
                        state = SdkConsent.all(ctx)
                    }
                }
            )
            Spacer(Modifier.height(10.dp))
        }
        Spacer(Modifier.height(24.dp))
    }
}

@Composable
private fun SdkCard(e: SdkEntry, checked: Boolean, onToggle: (Boolean) -> Unit) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    // 关掉的卡片整体压暗：一眼能看出「这一项现在不生效」
    val dim = if (checked) 1f else 0.45f

    V2Card(Modifier.padding(horizontal = V2.gutter)) {
        Row(verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        e.name, fontSize = V2.body, fontWeight = FontWeight.SemiBold,
                        color = ink.copy(alpha = dim)
                    )
                    if (e.required) {
                        Spacer(Modifier.width(6.dp))
                        Text(
                            tr("必需"), fontSize = 10.sp,
                            color = ink.copy(alpha = 0.5f * dim),
                            modifier = Modifier
                                .clip(squircle(6.dp))
                                .background(ink.copy(alpha = 0.08f))
                                .padding(horizontal = 5.dp, vertical = 1.dp)
                        )
                    }
                }
                if (e.vendor.isNotBlank()) {
                    Spacer(Modifier.height(3.dp))
                    Text(
                        e.vendor, fontSize = V2.micro,
                        color = ink.copy(alpha = 0.42f * dim)
                    )
                }
                if (e.purpose.isNotBlank()) {
                    Spacer(Modifier.height(7.dp))
                    SdkLine(tr("用途"), e.purpose, dim)
                }
                if (e.data.isNotBlank()) {
                    Spacer(Modifier.height(4.dp))
                    SdkLine(tr("收集的信息"), e.data, dim)
                }
                if (e.url.isNotBlank()) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        tr("隐私政策"),
                        fontSize = V2.micro,
                        color = V2.accent.copy(alpha = dim),
                        modifier = Modifier.tapable {
                            runCatching {
                                ctx.startActivity(
                                    Intent(Intent.ACTION_VIEW, Uri.parse(e.url))
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                            }
                        }
                    )
                }
            }
            Spacer(Modifier.width(8.dp))
            Checkbox(
                checked = checked,
                onCheckedChange = { onToggle(it) },
                // 必需项：置灰且不可取消
                enabled = !e.required,
                colors = CheckboxDefaults.colors(
                    checkedColor = V2.accent,
                    disabledCheckedColor = V2.accent.copy(alpha = 0.35f)
                )
            )
        }
    }
}

@Composable
private fun SdkLine(label: String, value: String, dim: Float) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row {
        Text(
            "$label · ", fontSize = V2.micro,
            color = ink.copy(alpha = 0.38f * dim)
        )
        Text(
            value, fontSize = V2.micro, lineHeight = 16.sp,
            color = ink.copy(alpha = 0.6f * dim),
            modifier = Modifier.weight(1f)
        )
    }
}
