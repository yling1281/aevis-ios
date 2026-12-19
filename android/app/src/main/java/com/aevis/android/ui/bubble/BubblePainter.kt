package com.aevis.android.ui.bubble

import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp

/**
 * 气泡自绘（与忆伴 BubbleCatPainter 同思路，但参数全部来自 [BubbleSection]）。
 * 只负责画形状/底色/玻璃/DIY 底图，不负责排版文字与动画。
 *
 * 毛玻璃说明：真正的背景模糊必须由上层 `Modifier.graphicsLayer { renderEffect = ... }`
 * 施加（Android 12+），DrawScope 里画不出来；这里画的是「半透明 + 细描边 + 线性高光」，
 * 用来在低版本上等价替代。
 */
object BubblePainter {

    /** 尾巴所在边：决定把哪个角收成尖角。 */
    enum class Tail { NONE, START, END }

    fun path(
        size: Size,
        theme: BubbleSection,
        isMine: Boolean,
        density: Density,
        tail: Tail = if (isMine) Tail.END else Tail.START
    ): Path {
        val r = with(density) { theme.cornerRadiusDp.dp.toPx() }
        val rMin = with(density) { theme.cornerRadiusMinDp.dp.toPx() }
        val tw = with(density) { theme.tailWidthDp.dp.toPx() }
        val th = with(density) { theme.tailHeightDp.dp.toPx() }
        val w = size.width
        val h = size.height
        val bodyW = if (tail == Tail.NONE) w else w - tw

        val p = Path()
        // 四角独立圆角：靠尾巴那一侧的上下角收成 rMin
        val tl = if (tail == Tail.START) rMin else r
        val bl = if (tail == Tail.START) rMin else r
        val tr = if (tail == Tail.END) rMin else r
        val br = if (tail == Tail.END) rMin else r

        p.moveTo(tl, 0f)
        p.lineTo(bodyW - tr, 0f)
        p.quadTo(bodyW, 0f, bodyW, tr)
        if (tail == Tail.END) {
            val cy = h * 0.42f
            p.lineTo(bodyW, cy - th / 2f)
            p.lineTo(w, cy)
            p.lineTo(bodyW, cy + th / 2f)
        }
        p.lineTo(bodyW, h - br)
        p.quadTo(bodyW, h, bodyW - br, h)
        p.lineTo(bl, h)
        p.quadTo(0f, h, 0f, h - bl)
        if (tail == Tail.START) {
            val cy = h * 0.42f
            p.lineTo(0f, cy + th / 2f)
            p.lineTo(-tw + tw, cy) // 尾巴尖在左侧外沿
            p.lineTo(0f, cy - th / 2f)
        }
        p.lineTo(0f, tl)
        p.quadTo(0f, 0f, tl, 0f)
        p.close()
        return p
    }

    /**
     * 画一个气泡。
     * @param size 气泡外框（含尾巴与内边距）
     * @param base 可选 DIY 底图（用户自选材质图），会按气泡形状裁切
     */
    fun draw(
        scope: DrawScope,
        size: Size,
        theme: BubbleSection,
        isMine: Boolean,
        density: Density,
        base: Bitmap? = null,
        tail: Tail = if (isMine) Tail.END else Tail.START
    ) {
        val shape = path(size, theme, isMine, density, tail)
        // DrawScope 的 canvas 是 Compose 包装类型，自绘 Path/Paint 用的是 Android 原生类，
        // 必须取 nativeCanvas，否则 Path/Paint 类型对不上（build 234 后编译失败的原因）。
        val canvas = scope.drawContext.canvas.nativeCanvas

        // 1) 底色 / DIY 底图
        val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        if (base != null) {
            fill.shader = BitmapShader(base, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        } else {
            val c = parseColor(if (isMine) theme.mineColor else theme.aiColor)
            fill.color = if (theme.glassEnabled && !isMine) {
                // 玻璃态：AI 一侧用底色的高透明度版本，再由上层 graphicsLayer 叠模糊
                Color.argb((theme.glassAlpha * 255).toInt(), Color.red(c), Color.green(c), Color.blue(c))
            } else c
        }
        canvas.drawPath(shape, fill)

        // 2) DIY 底图压暗
        if (base != null && theme.tintOpacity > 0f) {
            val tint = Paint(Paint.ANTI_ALIAS_FLAG)
            tint.color = Color.argb((theme.tintOpacity * 255).toInt(), 0, 0, 0)
            canvas.drawPath(shape, tint)
        }

        // 3) 线性高光（左上亮 → 右下透明），玻璃质感的关键
        if (theme.glassEnabled) {
            val hl = Paint(Paint.ANTI_ALIAS_FLAG)
            hl.shader = LinearGradient(
                0f, 0f, size.width, size.height,
                Color.argb(70, 255, 255, 255), Color.argb(0, 255, 255, 255),
                Shader.TileMode.CLAMP
            )
            canvas.drawPath(shape, hl)
        }

        // 4) 细描边
        if (theme.strokeWidthDp > 0f) {
            val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE
                strokeWidth = with(density) { theme.strokeWidthDp.dp.toPx() }
                color = parseColor(theme.strokeColor)
            }
            canvas.drawPath(shape, stroke)
        }
    }

    /** 画出气泡内容区的内边距矩形，供上层排版文字用。 */
    fun contentRect(size: Size, theme: BubbleSection, density: Density): RectF {
        val ph = with(density) { theme.paddingHDp.dp.toPx() }
        val pv = with(density) { theme.paddingVDp.dp.toPx() }
        val tw = with(density) { theme.tailWidthDp.dp.toPx() }
        return RectF(ph, pv, size.width - tw - ph, size.height - pv)
    }

    private fun parseColor(hex: String): Int = try {
        Color.parseColor(if (hex.startsWith("#")) hex else "#$hex")
    } catch (e: IllegalArgumentException) {
        Color.GRAY
    }
}
