package com.aevis.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * Aevis 品牌狗头线稿（2026-12-12，安卓端首次落地）。
 *
 * 用户：「上面那个头像我们还要自己去画一下，就是画那种可爱一点的，按照我们的这个 logo 去画」。
 * 造型与官网 `unified_site/assets/icon-new.svg` 同源，坐标直接沿用 iOS
 * `AevisMascotMark.swift` 的 `viewBox="0 0 1024 1024"` 控制点（垂耳 / 圆角脸 / 笑眼 / ω 嘴 /
 * 鼻子 / 腮红一一对应），**纯 Compose 绘制**：
 *   · 不下载图片、不引第三方图标库、不占 drawable 资源；
 *   · 任何尺寸都清晰（只按 `size/700` 等比换算，没有写死像素）；
 *   · [tint] 非空 = 单色线稿（小尺寸、深色底上更干净），空 = 品牌配色。
 */
private val MascotInk = Color(0xFF1F2D3F)      // 深墨线（官网描边色）
private val MascotFace = Color(0xFFFFF8EC)     // 白脸（奶油调）
private val MascotEar = Color(0xFFF1EAFF)      // 淡紫垂耳
private val MascotBlush = Color(0xFFFF9BB0)    // 官网粉腮红

/** 头像位 / 大图用的奶油底（用户圈的那圈底）。*/
val MascotCreamBg = Color(0xFFFFF6E0)

/**
 * 画一只狗头。
 *
 * @param size **宽度**；高度自动 = 宽度 × 580/700（画框按狗头紧边界裁过，不留方形空白）。
 * @param tint 非空 = 整体单色线稿（脸/耳透明），适合 18~24dp 的小图标。
 */
@Composable
fun AevisMascotMark(size: Dp, modifier: Modifier = Modifier, tint: Color? = null) {
    Canvas(modifier.size(width = size, height = size * (580f / 700f))) {
        drawAevisMascot(
            ink = tint ?: MascotInk,
            face = if (tint != null) Color.Transparent else MascotFace,
            ear = if (tint != null) Color.Transparent else MascotEar,
            blush = if (tint != null) tint.copy(alpha = 0.32f) else MascotBlush.copy(alpha = 0.5f)
        )
    }
}

/** 头像占位：奶油底圆 + 居中线稿（[diameter] 是圆形直径，内部留 18% 内边距防止垂耳被裁）。*/
@Composable
fun MascotAvatar(diameter: Dp, modifier: Modifier = Modifier) {
    androidx.compose.foundation.layout.Box(
        modifier.size(diameter),
        contentAlignment = androidx.compose.ui.Alignment.Center
    ) {
        AevisMascotMark(size = diameter * 0.72f)
    }
}

/**
 * 绘制本体。坐标系 = 官网 1024，画框左上角 (162, 212)、700×580。
 * 顺序即图层顺序：耳 → 脸 → 眼 → 嘴 → 鼻 → 腮红。
 */
private fun DrawScope.drawAevisMascot(ink: Color, face: Color, ear: Color, blush: Color) {
    val k = size.width / 700f
    val stroke = Stroke(width = 42f * k, cap = StrokeCap.Round, join = StrokeJoin.Round)
    fun px(v: Float) = (v - 162f) * k
    fun py(v: Float) = (v - 212f) * k
    fun p(x: Float, y: Float) = Offset(px(x), py(y))

    // ---------- 两只垂耳（先画，内侧被脸压住）----------
    listOf(true, false).forEach { left ->
        val path = Path()
        if (left) {
            path.moveTo(px(370f), py(292f))
            path.cubicTo(px(272f), py(306f), px(212f), py(424f), px(210f), py(566f))
            path.cubicTo(px(208f), py(668f), px(246f), py(744f), px(298f), py(742f))
            path.cubicTo(px(342f), py(740f), px(356f), py(710f), px(356f), py(672f))
            path.cubicTo(px(356f), py(600f), px(344f), py(520f), px(344f), py(470f))
        } else {
            path.moveTo(px(654f), py(292f))
            path.cubicTo(px(752f), py(306f), px(812f), py(424f), px(814f), py(566f))
            path.cubicTo(px(816f), py(668f), px(778f), py(744f), px(726f), py(742f))
            path.cubicTo(px(682f), py(740f), px(668f), py(710f), px(668f), py(672f))
            path.cubicTo(px(668f), py(600f), px(680f), py(520f), px(680f), py(470f))
        }
        path.close()
        if (ear != Color.Transparent) drawPath(path, ear, style = Fill)
        drawPath(path, ink, style = stroke)
    }

    // ---------- 圆角脸（x316 y264 w392 h404 rx134）----------
    val faceTopLeft = p(316f, 264f)
    val faceSize = Size(392f * k, 404f * k)
    val faceRadius = CornerRadius(134f * k, 134f * k)
    if (face != Color.Transparent) {
        drawRoundRect(face, faceTopLeft, faceSize, faceRadius, style = Fill)
    }
    drawRoundRect(ink, faceTopLeft, faceSize, faceRadius, style = stroke)

    // ---------- 笑眼（∩ 形上弯弧）----------
    val eyes = Path()
    listOf(430f, 594f).forEach { cx ->
        eyes.moveTo(px(cx - 32f), py(456f))
        eyes.quadraticTo(px(cx), py(420f), px(cx + 32f), py(456f))
    }
    drawPath(eyes, ink, style = stroke)

    // ---------- ω 形嘴（一竖 + 两条对称曲线）----------
    val stem = Path().apply { moveTo(px(512f), py(562f)); lineTo(px(512f), py(582f)) }
    val mouthL = Path().apply {
        moveTo(px(512f), py(582f))
        cubicTo(px(512f), py(612f), px(478f), py(626f), px(460f), py(604f))
    }
    val mouthR = Path().apply {
        moveTo(px(512f), py(582f))
        cubicTo(px(512f), py(612f), px(546f), py(626f), px(564f), py(604f))
    }
    listOf(stem, mouthL, mouthR).forEach { drawPath(it, ink, style = stroke) }

    // ---------- 墨色鼻子 ----------
    val nose = Path().apply {
        moveTo(px(512f), py(518f))
        quadraticTo(px(538f), py(518f), px(538f), py(537f))
        quadraticTo(px(538f), py(555f), px(512f), py(555f))
        quadraticTo(px(486f), py(555f), px(486f), py(537f))
        quadraticTo(px(486f), py(518f), px(512f), py(518f))
        close()
    }
    drawPath(nose, ink, style = Fill)

    // ---------- 腮红（cx374 / cx650，cy536，rx38 ry23）----------
    listOf(374f, 650f).forEach { cx ->
        drawOval(
            color = blush,
            topLeft = Offset(px(cx - 38f), py(536f - 23f)),
            size = Size(76f * k, 46f * k)
        )
    }
}

