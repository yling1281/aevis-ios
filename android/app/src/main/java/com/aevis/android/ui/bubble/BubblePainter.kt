package com.aevis.android.ui.bubble

import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Color as AColor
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
 * 只负责画形状 / 底色 / 玻璃高光 / 描边 / DIY 底图压暗，不负责排版文字与动画。
 *
 * 2026-12-19：对齐线上 `/v1/theme/bubble` 的嵌套协议（bubble.radius / colors.* /
 * glass.* / image.*）。颜色是 `#RRGGBB` 或 `#RRGGBBAA`（**透明度在最后两位**），
 * 不是 Android 原生的 `#AARRGGBB`，所以这里自己做解析。
 *
 * 毛玻璃说明：真正的背景模糊必须由上层 `Modifier.graphicsLayer { renderEffect = ... }`
 * 施加（Android 12+），DrawScope 里画不出来；这里画的是「半透明 + 细描边 + 线性高光」，
 * 用来在低版本上等价替代。
 */
object BubblePainter {

    /** 尾巴所在边（协议没有尾巴几何参数，保留枚举只为接口兼容）。 */
    enum class Tail { NONE, START, END }

    /**
     * `#RRGGBB` / `#RRGGBBAA` → ARGB Int（`android.graphics.Color` 口径）。
     * 8 位时**最后两位是透明度**（协议约定），不是 Android 的 AARRGGBB。
     */
    fun parseColor(hex: String, fallback: Int = AColor.GRAY): Int {
        var s = hex.trim()
        if (s.startsWith("#")) s = s.substring(1)
        return try {
            when (s.length) {
                8 -> AColor.argb(
                    s.substring(6, 8).toInt(16),
                    s.substring(0, 2).toInt(16),
                    s.substring(2, 4).toInt(16),
                    s.substring(4, 6).toInt(16)
                )
                6 -> (0xFF000000.toInt()) or s.toInt(16)
                3 -> {
                    val r = s.substring(0, 1).repeat(2).toInt(16)
                    val g = s.substring(1, 2).repeat(2).toInt(16)
                    val b = s.substring(2, 3).repeat(2).toInt(16)
                    AColor.argb(255, r, g, b)
                }
                else -> fallback
            }
        } catch (e: Exception) {
            fallback
        }
    }

    /** 气泡形状：协议只有 radius，四角同半径（圆角矩形）。 */
    fun path(
        size: Size,
        theme: BubbleSection,
        isMine: Boolean,
        density: Density,
        tail: Tail = if (isMine) Tail.END else Tail.START
    ): Path {
        val r = with(density) { theme.radiusDp.dp.toPx() }.coerceAtLeast(0f)
        val p = Path()
        p.addRoundRect(RectF(0f, 0f, size.width, size.height), r, r, Path.Direction.CW)
        return p
    }

    /**
     * 画一个气泡。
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
        // 必须取 nativeCanvas，否则 Path/Paint 类型对不上。
        val canvas = scope.drawContext.canvas.nativeCanvas

        // 1) 底色 / DIY 底图
        val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        if (base != null) {
            fill.shader = BitmapShader(base, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        } else {
            val c = parseColor(if (isMine) theme.selfBgColor else theme.bgColor)
            fill.color = if (theme.glassEnabled && !isMine) {
                // 玻璃态：透明度来自协议 glass.opacity（0~1）
                val a = (AColor.alpha(c) * theme.glassOpacity).toInt().coerceIn(0, 255)
                AColor.argb(a, AColor.red(c), AColor.green(c), AColor.blue(c))
            } else c
        }
        canvas.drawPath(shape, fill)

        // 2) DIY 底图压暗
        if (base != null && theme.imageTintOpacity > 0f) {
            val tint = Paint(Paint.ANTI_ALIAS_FLAG)
            tint.color = AColor.argb((theme.imageTintOpacity * 255).toInt().coerceIn(0, 255), 0, 0, 0)
            canvas.drawPath(shape, tint)
        }

        // 3) 线性高光（左上亮 → 右下透明），玻璃质感的关键
        if (theme.glassEnabled) {
            val hl = Paint(Paint.ANTI_ALIAS_FLAG)
            hl.shader = LinearGradient(
                0f, 0f, size.width, size.height,
                AColor.argb(70, 255, 255, 255), AColor.argb(0, 255, 255, 255),
                Shader.TileMode.CLAMP
            )
            canvas.drawPath(shape, hl)
        }

        // 4) 细描边（协议没有描边宽度：边框色不透明就画 1dp）
        val border = parseColor(if (isMine) theme.selfBorderColor else theme.borderColor)
        if (AColor.alpha(border) > 0) {
            val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE
                strokeWidth = with(density) { 1.dp.toPx() }
                color = border
            }
            canvas.drawPath(shape, stroke)
        }
    }

    /** 画出气泡内容区的内边距矩形，供上层排版文字用。 */
    fun contentRect(size: Size, theme: BubbleSection, density: Density): RectF {
        val ph = with(density) { theme.paddingHDp.dp.toPx() }
        val pv = with(density) { theme.paddingVDp.dp.toPx() }
        return RectF(ph, pv, size.width - ph, size.height - pv)
    }

    /** 旧接口保留：按底色明暗自动选文字色。 */
    fun parseComposeTextColor(hex: String, fallback: Int = 0xFF1E2D45.toInt()): Int =
        parseColor(hex, fallback)
}
