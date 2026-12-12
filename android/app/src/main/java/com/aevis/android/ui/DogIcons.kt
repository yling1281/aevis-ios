package com.aevis.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * 小狗图标组 —— **纯 Canvas 矢量手绘，不用任何图片资源**（2026-12-12）。
 *
 * 用户：「主页服务那一排图标，画一套我们自己的小狗」。
 * 脸型沿用现有品牌 logo 的垂耳狗，每个入口只在狗脸外挂一个元素，
 * 所以整排看过去是同一个角色的十种表情，而不是十个借来的图标。
 *
 * 坐标口径：**逻辑画布 96×96**，下面所有数字都按 96 写死；
 * [DogIconView] 里按 `实际像素 / 96` 一次性整体缩放（`withTransform` 的
 * 缩放会连带把 4.2 的线宽一起缩，所以小尺寸下线条也不会糊）。
 *
 * ⚠️ 和 iOS（`DogIcons.swift`）是**同一套路径**，改坐标必须两端一起改，
 * 不然两个端会长得不一样。
 *
 * 统一规则：
 * · 描边 `#2B3345` / 4.2 / 圆头圆角，默认**不填充**（只有指定的实心件才填色）；
 * · 腮红 `#F6B8C4`；点缀色只有三个：墨紫 `#7C6BD6`、藕粉 `#E7A6C4`、薄荷 `#9FD8CE`；
 * · 皇冠 `#F5C86B`；
 * · 狗脸（耳 / 头 / 闭眼笑 / 鼻 / 「w」嘴 / 腮红）抽成 [dogFace]，十处共用一份，
 *   只靠参数微调高度（会员戴冠要下移），**不许复制十份**。
 */

/** 十个入口对应的小狗图标。名字和后端 `homeUi.services[].key` 的语义一一对齐。*/
enum class DogIcon {
    /** 音乐（耳机挂在狗耳边）*/
    Music,

    /** 表情包（吐舌笑）*/
    Emoji,

    /** 人设广场（三颗四角星）*/
    Plaza,

    /** 商城（叼着购物袋）*/
    Shop,

    /** 会员（戴皇冠）*/
    Member,

    /** 工具（扳手）*/
    Tools,

    /** QQ（气泡里的狗脸）*/
    Qq,

    /** 导入 DeepSeek（下箭头）*/
    ImportDeepSeek,

    /** 邀请（信封）*/
    Invite,

    /** 头像占位（渐变圆底 + 狗脸）*/
    Avatar
}

// ------------------------------------------------------------------ 品牌色

/** 描边墨蓝（浅色主题）。*/
private val DogInk = Color(0xFF2B3345)

/** 描边在深色主题下提亮（和 `Theme.kt` 里 `accentDark` 同一口径，深底才看得见）。*/
private val DogInkDark = Color(0xFFC3CEE4)

/** 狗脸底色：浅色纯白（贴纸感）；深色用卡片色，不然白块在夜里刺眼、线也糊在白色里。*/
private val DogFaceDark = Color(0xFF232A38)

private val DogBlush = Color(0xFFF6B8C4)   // 腮红
private val DogPurple = Color(0xFF7C6BD6)  // 墨紫
private val DogLotus = Color(0xFFE7A6C4)   // 藕粉
private val DogMint = Color(0xFF9FD8CE)    // 薄荷
private val DogCrown = Color(0xFFF5C86B)   // 皇冠金

/** 统一描边：4.2 + 圆头圆角。Transform 已经缩放过，所以这里写的是 96 空间的值。*/
private fun stroke(width: Float = 4.2f) =
    Stroke(width = width, cap = StrokeCap.Round, join = StrokeJoin.Round)

// ------------------------------------------------------------------ 对外入口

/**
 * 画一个小狗图标。
 *
 * @param icon 要画哪一个（见 [DogIcon]）。
 * @param size 边长（正方形），默认 26dp —— 首页宫格原来的 `Icon` 是 22dp，
 *   小狗有耳朵占位，视觉重心更小，所以给到 26dp 才和周围的文字/图标配平。
 * @param tint 非空时**覆盖描边色**（用于「整块单色」的场合，例如禁用态）；
 *   墨紫 / 藕粉 / 薄荷 / 腮红这些点缀色**不受影响** —— 它们是小狗的识别特征，
 *   一起 tint 掉就成了普通剪影。
 */
@Composable
fun DogIconView(
    icon: DogIcon,
    modifier: Modifier = Modifier,
    size: Dp = 26.dp,
    tint: Color? = null
) {
    val dark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    val ink = tint ?: if (dark) DogInkDark else DogInk
    val face = if (dark) DogFaceDark else Color.White
    Canvas(modifier.size(size)) {
        val s = minOf(this.size.width, this.size.height) / 96f
        // 整体等比缩放：96 空间的坐标、4.2 的线宽一起缩
        withTransform({ scale(s, s, Offset.Zero) }) {
            drawDog(icon, ink, face)
        }
    }
}

// ------------------------------------------------------------------ 分发

private fun DrawScope.drawDog(icon: DogIcon, ink: Color, face: Color) {
    when (icon) {
        // 1 音乐：狗脸 + 耳机（弧 + 两个实心耳罩）
        DogIcon.Music -> {
            dogFace(ink, face)
            val band = Path().apply {
                moveTo(30f, 32f)
                quadraticTo(48f, 21f, 66f, 32f)
            }
            drawPath(band, DogPurple, style = stroke())
            drawCircle(DogPurple, 5.4f, Offset(30f, 32f))
            drawCircle(DogPurple, 5.4f, Offset(66f, 32f))
        }

        // 2 表情包：吐舌笑 + 左上角四角星（实心）
        DogIcon.Emoji -> {
            dogFace(
                ink, face,
                eyeY = 46f, noseY = 53f, mouthY = 57f, blushY = 54f, tongue = true
            )
            drawPath(star(14f, 29f, 9f), DogPurple, style = Fill)
        }

        // 3 人设广场：三颗四角星（左上墨紫 / 右上藕粉 / 右下薄荷）
        DogIcon.Plaza -> {
            dogFace(ink, face)
            drawPath(star(16f, 30f, 8f), DogPurple, style = Fill)
            drawPath(star(80f, 30.2f, 6.2f), DogLotus, style = Fill)
            drawPath(star(78f, 71f, 5f), DogMint, style = Fill)
        }

        // 4 商城：叼着购物袋（白底 + 墨紫提手）
        DogIcon.Shop -> {
            dogFace(
                ink, face,
                eyeY = 46f, noseY = 53f, mouthY = 57f, blushY = 54f
            )
            val bag = Path().apply {
                moveTo(60f, 62f)
                lineTo(86f, 62f)
                lineTo(83f, 84f)
                lineTo(63f, 84f)
                close()
            }
            drawPath(bag, face, style = Fill)
            drawPath(bag, ink, style = stroke())
            val handle = Path().apply {
                moveTo(67f, 62f)
                lineTo(67f, 58f)
                // 半径 6 的半圆：180° 起画 180°，顺时针正好从左侧翻过头顶到右侧
                arcTo(Rect(67f, 52f, 79f, 64f), 180f, 180f, false)
                lineTo(79f, 62f)
            }
            drawPath(handle, DogPurple, style = stroke())
        }

        // 5 会员：戴皇冠（狗脸下移 2，头矮 2，耳朵根跟着下移，冠才压得住）
        DogIcon.Member -> {
            dogFace(
                ink, face,
                earY = 37f, earLeg = 4f, headY = 31f, headH = 36f,
                eyeY = 48f, noseY = 55f, mouthY = 59f,
                blushY = 56f, blushRx = 4.2f, blushRy = 2.8f
            )
            val crown = Path().apply {
                moveTo(32f, 26f)
                lineTo(38f, 34f)
                lineTo(48f, 23f)
                lineTo(58f, 34f)
                lineTo(64f, 26f)
                lineTo(62f, 38f)
                lineTo(34f, 38f)
                close()
            }
            drawPath(crown, DogCrown, style = Fill)
            drawPath(crown, ink, style = stroke())
        }

        // 6 工具：薄荷扳手（头部是 9 半径的大弧 + 缺口，柄是一根粗线）
        DogIcon.Tools -> {
            dogFace(
                ink, face,
                earY = 34f, headY = 28f,
                eyeY = 45f, noseY = 52f, mouthY = 56f,
                blushY = 53f, blushRx = 4.2f, blushRy = 2.8f
            )
            // 圆心 (74.12,66.12) r=9：(66,70) → (78,58) 走 219° 的大弧（缺口留在右下）
            val head = Path().apply {
                moveTo(66f, 70f)
                arcTo(Rect(65.12f, 57.12f, 83.12f, 75.12f), 154.47f, -218.94f, false)
                lineTo(71f, 65f)
                lineTo(66f, 70f)
                close()
            }
            drawPath(head, DogMint, style = Fill)
            drawPath(head, ink, style = stroke())
            val grip = Path().apply {
                moveTo(60f, 76f)
                lineTo(66f, 70f)
            }
            drawPath(grip, ink, style = stroke(5f))
        }

        // 7 QQ：气泡底（白底墨边）+ 把公共狗脸按 0.72 居中缩进气泡里
        DogIcon.Qq -> {
            val bubble = Path().apply {
                moveTo(18f, 26f)
                lineTo(78f, 26f)
                arcTo(Rect(70f, 26f, 86f, 42f), 270f, 90f, false)   // 右上圆角
                lineTo(86f, 62f)
                arcTo(Rect(70f, 54f, 86f, 70f), 0f, 90f, false)      // 右下圆角
                lineTo(44f, 70f)
                lineTo(30f, 82f)                                     // 小尾巴
                lineTo(30f, 70f)
                lineTo(18f, 70f)
                arcTo(Rect(10f, 54f, 26f, 70f), 90f, 90f, false)     // 左下圆角
                lineTo(10f, 34f)
                arcTo(Rect(10f, 26f, 26f, 42f), 180f, 90f, false)    // 左上圆角
                close()
            }
            drawPath(bubble, face, style = Fill)
            drawPath(bubble, ink, style = stroke())
            withTransform({ scale(0.72f, 0.72f, Offset(48f, 48f)) }) {
                dogFace(ink, face)
            }
        }

        // 8 导入 DeepSeek：狗脸 + 墨紫下箭头
        DogIcon.ImportDeepSeek -> {
            dogFace(
                ink, face,
                earY = 34f, headY = 28f,
                eyeY = 45f, noseY = 52f, mouthY = 56f,
                blushY = 53f, blushRx = 4.2f, blushRy = 2.8f
            )
            val stemArrow = Path().apply {
                moveTo(48f, 68f)
                lineTo(48f, 84f)
            }
            drawPath(stemArrow, DogPurple, style = stroke())
            val tip = Path().apply {
                moveTo(41f, 78f)
                lineTo(48f, 85f)
                lineTo(55f, 78f)
            }
            drawPath(tip, DogPurple, style = stroke())
        }

        // 9 邀请：狗脸 + 白底信封（墨紫信封口）
        DogIcon.Invite -> {
            dogFace(
                ink, face,
                earY = 34f, headY = 28f,
                eyeY = 45f, noseY = 52f, mouthY = 56f,
                blushY = 53f, blushRx = 4.2f, blushRy = 2.8f
            )
            drawRoundRect(
                color = face,
                topLeft = Offset(24f, 62f),
                size = Size(48f, 26f),
                cornerRadius = CornerRadius(6f, 6f),
                style = Fill
            )
            drawRoundRect(
                color = ink,
                topLeft = Offset(24f, 62f),
                size = Size(48f, 26f),
                cornerRadius = CornerRadius(6f, 6f),
                style = stroke()
            )
            val flap = Path().apply {
                moveTo(24f, 66f)
                lineTo(48f, 81f)
                lineTo(72f, 66f)
            }
            drawPath(flap, DogPurple, style = stroke())
        }

        // 10 头像占位：渐变圆底 + 狗脸缩 0.86
        DogIcon.Avatar -> {
            drawCircle(
                brush = Brush.linearGradient(
                    colorStops = arrayOf(
                        0f to Color(0xFFEFE6FF),
                        0.55f to Color(0xFFFBE8F1),
                        1f to Color(0xFFFFF2E6)
                    ),
                    start = Offset(6f, 6f),   // 左上
                    end = Offset(90f, 90f)    // 右下
                ),
                radius = 42f,
                center = Offset(48f, 48f)
            )
            drawCircle(ink, 42f, Offset(48f, 48f), style = stroke())
            withTransform({ scale(0.86f, 0.86f, Offset(48f, 48f)) }) {
                dogFace(ink, face)
            }
        }
    }
}

// ------------------------------------------------------------------ 公共狗脸

/**
 * 垂耳狗脸 —— **十个图标共用这一份**，别复制。
 *
 * 默认参数就是品牌基型（96 画布正中）：耳朵根 y=35、头上沿 y=29、头高 38、
 * 闭眼笑 y=47、鼻 y=54、嘴从 y=58 起、腮红 y=55。
 * 会员 / 工具 / 导入 / 邀请那几张要挪位置（戴冠 / 给下方元素让位），
 * 全靠这里传参微调，脸本身一笔都不重画。
 */
private fun DrawScope.dogFace(
    ink: Color,
    face: Color,
    /** 耳朵根 y（垂耳从耳根往下垂 20，再接一段直线和上翘的耳尖）*/
    earY: Float = 35f,
    /** 耳垂底部那段直线长度（会员头矮，取 4，不然耳朵戳出头底）*/
    earLeg: Float = 5f,
    headY: Float = 29f,
    headH: Float = 38f,
    eyeY: Float = 47f,
    noseY: Float = 54f,
    /** 「w」嘴的起点 y；鼻下到这里的竖杠固定 2.6 长 */
    mouthY: Float = 58f,
    blushY: Float = 55f,
    blushRx: Float = 4.4f,
    blushRy: Float = 2.9f,
    /** 表情包：用一条粉色舌头替掉「w」嘴 */
    tongue: Boolean = false
) {
    val s = stroke()

    // 1) 两只垂耳（先画，压在头底下）
    val leftEar = Path().apply {
        moveTo(30f, earY)
        cubicTo(22f, earY + 2f, 16f, earY + 10f, 16f, earY + 20f)
        lineTo(16f, earY + 20f + earLeg)
        cubicTo(
            16f, earY + 25f + earLeg,
            20f, earY + 28f + earLeg,
            24f, earY + 27f + earLeg
        )
    }
    drawPath(leftEar, ink, style = s)

    val rightEar = Path().apply {
        moveTo(66f, earY)
        cubicTo(74f, earY + 2f, 80f, earY + 10f, 80f, earY + 20f)
        lineTo(80f, earY + 20f + earLeg)
        cubicTo(
            80f, earY + 25f + earLeg,
            76f, earY + 28f + earLeg,
            72f, earY + 27f + earLeg
        )
    }
    drawPath(rightEar, ink, style = s)

    // 2) 头：白底圆角矩形（x=26 w=44，rx=14）
    drawRoundRect(
        color = face,
        topLeft = Offset(26f, headY),
        size = Size(44f, headH),
        cornerRadius = CornerRadius(14f, 14f),
        style = Fill
    )
    drawRoundRect(
        color = ink,
        topLeft = Offset(26f, headY),
        size = Size(44f, headH),
        cornerRadius = CornerRadius(14f, 14f),
        style = s
    )

    // 3) 闭眼笑：两道上弧
    val leftEye = Path().apply {
        moveTo(37f, eyeY)
        quadraticTo(40.6f, eyeY - 5f, 44.2f, eyeY)
    }
    drawPath(leftEye, ink, style = s)
    val rightEye = Path().apply {
        moveTo(52f, eyeY)
        quadraticTo(55.6f, eyeY - 5f, 59.2f, eyeY)
    }
    drawPath(rightEye, ink, style = s)

    // 4) 鼻：实心小椭圆
    drawOval(
        color = ink,
        topLeft = Offset(45f, noseY - 3.6f),
        size = Size(6f, 7.2f)
    )

    // 5) 嘴：竖杠 + 左右各一道「w」的下撇
    val mouthTop = mouthY
    val mouthBottom = mouthY + 2.6f
    if (tongue) {
        // 吐舌：糖果粉舌头（实心 + 描边），形状是一个向下鼓的弧
        val tonguePath = Path().apply {
            moveTo(42f, mouthBottom)
            quadraticTo(48f, mouthBottom + 7f, 54f, mouthBottom)
        }
        drawPath(tonguePath, DogBlush, style = Fill)
        drawPath(tonguePath, ink, style = s)
    }
    val mouth = Path().apply {
        moveTo(48f, mouthTop)
        lineTo(48f, mouthBottom)
        if (!tongue) {
            moveTo(48f, mouthBottom)
            quadraticTo(44f, mouthBottom + 3.4f, 41.6f, mouthBottom + 3f)
            moveTo(48f, mouthBottom)
            quadraticTo(52f, mouthBottom + 3.4f, 54.4f, mouthBottom + 3f)
        }
    }
    drawPath(mouth, ink, style = s)

    // 6) 腮红：左右各一颗实心粉椭圆
    drawOval(
        color = DogBlush,
        topLeft = Offset(31f - blushRx, blushY - blushRy),
        size = Size(blushRx * 2f, blushRy * 2f)
    )
    drawOval(
        color = DogBlush,
        topLeft = Offset(65f - blushRx, blushY - blushRy),
        size = Size(blushRx * 2f, blushRy * 2f)
    )
}

// ------------------------------------------------------------------ 小零件

/**
 * 四角星：上下左右四个尖，腰部收进 1/3 —— 路径和 iOS 的 `star` 完全一致。
 * (cx, cy) 是星心，r 是尖到星心的距离。
 */
private fun star(cx: Float, cy: Float, r: Float): Path {
    val w = r / 3f
    return Path().apply {
        moveTo(cx, cy - r)
        lineTo(cx + w, cy - w)
        lineTo(cx + r, cy)
        lineTo(cx + w, cy + w)
        lineTo(cx, cy + r)
        lineTo(cx - w, cy + w)
        lineTo(cx - r, cy)
        lineTo(cx - w, cy - w)
        close()
    }
}
