package com.aevis.android.ui.bubble

import android.graphics.Bitmap
import android.graphics.Color as AColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.Canvas

/**
 * 气泡自绘预览页（2026-12-15）。
 *
 * 目的：在没有接入真实聊天页之前，用真机确认 [BubblePainter] 的渲染效果
 * —— 圆角、尾巴方向、玻璃高光、描边、DIY 底图裁切、压暗。
 *
 * 约束：本文件只新增，不改任何现有界面；参数全部来自 [BubbleTheme]，
 * 后续接后端 /v1/theme/bubble 时只替换 theme 来源即可。
 */
@Composable
fun BubbleDemoScreen(
    theme: BubbleTheme = BubbleTheme.Default,
) {
    val density = LocalDensity.current
    val b = theme.bubble
    val maxW = b.maxWidthRatio

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFFF3F4F8))
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Text(
            text = "气泡自绘预览 · 参数来自协议",
            fontSize = 16.sp,
            fontWeight = FontWeight.SemiBold,
            color = Color(0xFF1E2D45)
        )
        Text(
            text = "圆角 ${b.cornerRadiusDp.toInt()}dp · 尾巴 ${b.tailWidthDp.toInt()}dp · " +
                "玻璃 ${if (b.glassEnabled) "开" else "关"} · 描边 ${b.strokeWidthDp}dp",
            fontSize = 12.sp,
            color = Color(0xFF7A8494)
        )

        SpacerH(6)

        // 1) 对方（AI）短句，尾巴在左
        DemoRow(isMine = false, text = "我在，怎么了？", theme = theme)

        // 2) 我方短句，尾巴在右
        DemoRow(isMine = true, text = "看看这个气泡的效果", theme = theme)

        // 3) 长文本换行
        DemoRow(
            isMine = false,
            text = "这条故意写长一点，用来确认多行换行之后的圆角、内边距和尾巴位置有没有跟着一起动，顺便看行高是否舒服。",
            theme = theme
        )

        // 4) 我方长文本
        DemoRow(
            isMine = true,
            text = "我方气泡也测一条长的，确认在最大宽度限制下换行正常、尾巴不压到文字。",
            theme = theme
        )

        // 5) 玻璃关闭对照
        DemoRow(
            isMine = false,
            text = "这一条把玻璃关掉做对照（原名：实心气泡）",
            theme = theme.copy(bubble = b.copy(glassEnabled = false))
        )

        // 6) DIY 底图（用代码生成的渐变位图占位，确认裁切与压暗）
        DemoRow(
            isMine = false,
            text = "这一条用 DIY 底图，确认按气泡形状裁切后的压暗效果",
            theme = theme.copy(bubble = b.copy(tintOpacity = 0.25f)),
            base = demoBaseBitmap()
        )

        SpacerH(10)
        Text(
            text = "以上 6 条：对方/我方 × 短句/长句，另加玻璃关闭与 DIY 底图对照。",
            fontSize = 12.sp,
            color = Color(0xFF7A8494)
        )
    }
}

@Composable
private fun SpacerH(dp: Int) {
    Box(Modifier.size(dp.dp))
}

@Composable
private fun DemoRow(
    isMine: Boolean,
    text: String,
    theme: BubbleTheme,
    base: Bitmap? = null,
) {
    val density = LocalDensity.current
    val b = theme.bubble
    val boxWidth = with(density) { 320.dp }

    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = if (isMine) Arrangement.End else Arrangement.Start
    ) {
        Box(
            modifier = Modifier.widthIn(max = boxWidth * b.maxWidthRatio + 60.dp)
                .padding(vertical = 2.dp)
        ) {
            // 背景：自绘气泡
            Canvas(modifier = Modifier.matchParentSize()) {
                BubblePainter.draw(
                    scope = this,
                    size = size,
                    theme = b,
                    isMine = isMine,
                    density = density,
                    base = base,
                    tail = if (isMine) BubblePainter.Tail.END else BubblePainter.Tail.START
                )
            }
            // 前景：文字，内边距与画笔的内部矩形一致
            Text(
                text = text,
                fontSize = b.fontSizeSp.sp,
                lineHeight = (b.fontSizeSp * b.lineSpacing).sp,
                color = Color(
                    if (isMine) AColor.parseColor(b.mineTextColor)
                    else AColor.parseColor(b.textColor)
                ),
                modifier = Modifier.padding(
                    start = (b.paddingHDp + if (isMine) 0f else b.tailWidthDp).dp,
                    end = (b.paddingHDp + if (isMine) b.tailWidthDp else 0f).dp,
                    top = b.paddingVDp.dp,
                    bottom = b.paddingVDp.dp
                )
            )
        }
    }
}

/** 生成一张渐变位图，仅用于演示 DIY 底图的裁切与压暗，不参与真实业务。 */
private fun demoBaseBitmap(): Bitmap {
    val w = 64
    val h = 64
    val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    val c = android.graphics.Canvas(bmp)
    val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
    paint.shader = android.graphics.LinearGradient(
        0f, 0f, w.toFloat(), h.toFloat(),
        AColor.parseColor("#FFD9E4FF"),
        AColor.parseColor("#FFE7D6F5"),
        android.graphics.Shader.TileMode.CLAMP
    )
    c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), paint)
    return bmp
}

/**
 * 直达预览页的入口 Activity（2026-12-15 新增）。
 * 只用于真机查看气泡渲染效果，不接入现有任何界面，也不改变 App 启动流程。
 */
class BubbleDemoActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { BubbleDemoScreen() }
    }
}
