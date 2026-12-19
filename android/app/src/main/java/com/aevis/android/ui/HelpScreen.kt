package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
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
import androidx.compose.ui.draw.BlurredEdgeTreatment
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr

/**
 * 帮助页（2026-12-19 新增，用户要求「做一个真正的帮助二级界面」）。
 *
 * 之前「帮助」「找回账号」都是浏览器外链 `support.html`；现在 App 内自带：
 * 常见问题 + 联系客服（点击复制 QQ）+ 协议与政策（App 内 LegalScreen）。
 * 入口：登录页右上角「帮助」；登录后：设置 → 软件设置 → 帮助与文档。
 */
@Composable
fun HelpScreen(
    onBack: () -> Unit,
    onOpenRegister: (() -> Unit)? = null,
    onOpenReset: (() -> Unit)? = null
) {
    val ctx = LocalContext.current
    var legal by remember { mutableStateOf<String?>(null) }

    // 2026-12-19：系统返回 —— 协议页先退回帮助，帮助页再退回上一层
    BackHandler {
        if (legal != null) legal = null else onBack()
    }

    if (legal != null) {
        val k = legal!!
        LegalScreen(
            key = k,
            title = when (k) {
                "privacy" -> tr("隐私政策")
                "sdk" -> tr("第三方 SDK 清单")
                else -> tr("用户协议")
            },
            onBack = { legal = null }
        )
        return
    }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(tr("帮助与反馈"), onBack)
        Column(
            Modifier.fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = V2.gutter)
                .padding(bottom = 28.dp)
        ) {
            Spacer(Modifier.height(4.dp))
            Text(
                tr("先看下面这些常见问题，大多数问题能直接解决；解决不了再联系客服。"),
                fontSize = 12.5.sp, color = V2.textSecondary, lineHeight = 19.sp
            )
            Spacer(Modifier.height(14.dp))

            // 2026-12-19：帮助页也给「忘记密码 / 注册账号」入口（带模糊 + 弹跳入场）
            if (onOpenReset != null || onOpenRegister != null) {
                HelpSectionLabel(tr("账号"))
                BounceBlurIn {
                    V2Card(pad = 0.dp) {
                        if (onOpenReset != null) {
                            HelpRow(tr("忘记密码"), tr("手机号 + 短信验证码重置")) { onOpenReset() }
                        }
                        if (onOpenReset != null && onOpenRegister != null) HelpDivider()
                        if (onOpenRegister != null) {
                            HelpRow(tr("注册账号"), tr("手机号 + 短信验证码")) { onOpenRegister() }
                        }
                    }
                }
                Spacer(Modifier.height(18.dp))
            }

            HelpSectionLabel(tr("常见问题"))
            V2Card(pad = 0.dp) {
                HelpFaq(tr("怎么开始聊天？"),
                    tr("主页 → 服务 →「人设广场」挑一个角色下载（或自己创建），点它就能进对话。"))
                HelpDivider()
                HelpFaq(tr("怎么登录 / 注册？"),
                    tr("登录支持手机号/邮箱 + 密码，或 QQ 登录；注册在登录页点「注册」，填写手机号、密码和短信验证码。"))
                HelpDivider()
                HelpFaq(tr("收不到短信验证码？"),
                    tr("先确认手机号有没有写错；60 秒后可点「重新发送」；被频控时稍等一会再试。"))
                HelpDivider()
                HelpFaq(tr("忘记密码 / 换手机怎么办？"),
                    tr("登录页点「忘记密码？」，用注册手机号收短信验证码改密码。换手机想带聊天记录：设置 → 数据管理 → 导出聊天记录，再在新手机导入。"))
                HelpDivider()
                HelpFaq(tr("额度、墨点是什么？"),
                    tr("主页「本周用量」显示本周额度；墨点是单独的计费单位，可在商城充值或查看余额。"))
                HelpDivider()
                HelpFaq(tr("语音通话 / 不定时打电话在哪里？"),
                    tr("聊天页右上角电话按钮可直接发起通话；不定时打电话、声音、AI 工具权限在「角色设置 → 通话与工具」。"))
                HelpDivider()
                HelpFaq(tr("什么是通话记录气泡？"),
                    tr("语音通话结束后会留一条通话记录，点它可以直接重拨。"))
                HelpDivider()
                HelpFaq(tr("声音不对 / 想换音色？"),
                    tr("角色设置 → 通话与工具 → 声音，选择角色用的音色；MiniMax 音色也可在这里配置。"))
            }

            Spacer(Modifier.height(18.dp))
            HelpSectionLabel(tr("联系客服"))
            V2Card(pad = 0.dp) {
                HelpRow(tr("客服 QQ"), tr("3951214172")) {
                    runCatching {
                        val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        cm.setPrimaryClip(ClipData.newPlainText("qq", "3951214172"))
                        Toast.makeText(ctx, "客服 QQ 号已复制", Toast.LENGTH_SHORT).show()
                    }
                }
                HelpDivider()
                HelpRow(tr("官网"), tr("aevis.cn")) { helpOpenUrl(ctx, "https://aevis.cn") }
                HelpDivider()
                HelpRow(tr("服务状态"), tr("aevis.cn/status")) { helpOpenUrl(ctx, "https://aevis.cn/status") }
            }

            Spacer(Modifier.height(18.dp))
            HelpSectionLabel(tr("协议与政策"))
            V2Card(pad = 0.dp) {
                HelpRow(tr("用户协议"), tr("App 内查看")) { legal = "terms" }
                HelpDivider()
                HelpRow(tr("隐私政策"), tr("App 内查看")) { legal = "privacy" }
                HelpDivider()
                HelpRow(tr("第三方 SDK 清单"), tr("用了哪些 SDK、各自能关能开")) { legal = "sdk" }
            }

            Spacer(Modifier.height(18.dp))
            Text(
                tr("还是解决不了？把问题和你用的手机型号发到客服 QQ，我们会尽快回复。"),
                fontSize = 11.5.sp, color = V2.hint, lineHeight = 17.sp
            )
        }
    }
}

@Composable
private fun HelpSectionLabel(text: String) {
    Text(
        text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
        color = V2.textSecondary,
        modifier = Modifier.padding(start = 4.dp, bottom = 8.dp)
    )
}

@Composable
private fun HelpFaq(q: String, a: String) {
    val ink = MaterialTheme.colorScheme.onSurface
    Column(Modifier.fillMaxWidth().padding(horizontal = V2.gutter, vertical = 13.dp)) {
        Text(q, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = ink)
        Spacer(Modifier.height(5.dp))
        Text(a, fontSize = 12.5.sp, color = ink.copy(alpha = 0.6f), lineHeight = 19.sp)
    }
}

@Composable
private fun HelpRow(label: String, value: String, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Row(
        Modifier.fillMaxWidth().tapable { onClick() }
            .padding(horizontal = V2.gutter, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, fontSize = 14.sp, color = ink, modifier = Modifier.weight(1f))
        Text(value, fontSize = 12.5.sp, color = ink.copy(alpha = 0.5f))
        Spacer(Modifier.width(6.dp))
        androidx.compose.material3.Icon(
            androidx.compose.ui.res.painterResource(R.drawable.ic_chevron_right), null,
            tint = V2.chevron, modifier = Modifier.size(14.dp)
        )
    }
}

@Composable
private fun HelpDivider() {
    HorizontalDivider(
        Modifier.padding(horizontal = V2.gutter, vertical = 0.dp),
        thickness = 0.5.dp,
        color = Color.Black.copy(alpha = 0.06f)
    )
}

private fun helpOpenUrl(ctx: Context, url: String) {
    runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
}


/**
 * 模糊 + 弹跳的入场动效（2026-12-19）：
 * 从轻微缩小(0.90)、透明、10dp 模糊 → 啪地弹到原尺寸（spring 带一点点回弹）。
 * 用于帮助页的「忘记密码 / 注册账号」选项。
 */
@Composable
internal fun BounceBlurIn(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    var entered by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { entered = true }
    val scale by animateFloatAsState(
        targetValue = if (entered) 1f else 0.90f,
        animationSpec = spring(dampingRatio = 0.55f, stiffness = 420f),
        label = "bounceScale"
    )
    val alpha by animateFloatAsState(
        targetValue = if (entered) 1f else 0f,
        animationSpec = tween(200), label = "bounceAlpha"
    )
    val blur by animateDpAsState(
        targetValue = if (entered) 0.dp else 10.dp,
        animationSpec = tween(220), label = "bounceBlur"
    )
    Box(
        modifier.graphicsLayer {
            scaleX = scale
            scaleY = scale
            this.alpha = alpha
        }.blur(blur, BlurredEdgeTreatment.Unbounded)
    ) { content() }
}
