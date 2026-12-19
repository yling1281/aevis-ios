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
 * · 描边 4.2 / 圆头圆角，默认**不填充**（只有指定的实心件才填色）；
 * · 腮红 `#F6B8C4`；点缀色只有三个：墨紫 `#7C6BD6`、藕粉 `#E7A6C4`、薄荷 `#9FD8CE`；
 * · 皇冠 `#F5C86B`；
 * · 狗脸（耳 / 头 / 闭眼笑 / 鼻 / 「w」嘴 / 腮红）抽成 [dogFace]，十处共用一份，
 *   只靠参数微调高度（会员戴冠要下移），**不许复制十份**。
 *
 * ——— 深色模式（2026-12-12 返工，用户原话「你看这个吓人不」）———
 *
 * 第一版深色是「白脸 + 黑五官」，在深色卡片上就是一块死白配几个黑窟窿，像白色头套。
 * 现在改成 **亮描边 + 暗脸**：
 * · 脸底 = 白 `alpha 0.10` 叠在卡片上（≈ #35363E，只比卡片亮一点点，透出底色）；
 * · 描边 / 眼 / 鼻 / 嘴统一 `#E9ECF5`（浅雾白，不用纯白，避免发光）；
 * · 腮红压到 `alpha 0.55`，点缀色整体提亮一档（#A99BF0 / #F0B6D0 / #8FE0D2），皇冠 `alpha 0.90`；
 * · Avatar 渐变换深色 `#2A2438 → #3A2C3E`，不拿浅紫粉糊在夜里。
 * 浅色模式**一个像素都没动**：白脸 + `#2B3345` 描边。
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

    /** 宣传活动（礼物盒，脸同样上移）—— 对齐 iOS DogIcons.swift */
    Promo,

    /** 未知入口兜底（圆气泡 + 三个点，没有狗脸）—— 对齐 iOS */
    Chat,

    /** 头像占位（渐变圆底 + 狗脸）*/
    Avatar;

    companion object {
        /**
         * 2026-12-19：key → 狗头（跟 iOS `DogIcon.variant(forKey:)` 同一张映射表）。
         * 云端/本地下发一个没有专门图标的入口时，用它拿一个**稳定**的狗头：
         * 先按精确 key，再按关键词，最后按 key 的稳定哈希从池子里挑。
         */
        fun variant(key: String): DogIcon {
            val k = key.trim().lowercase()
            val exact = mapOf(
                "shop" to Shop, "mall" to Shop, "store" to Shop,
                "member" to Member, "vip" to Member,
                "plaza" to Plaza, "square" to Plaza,
                "qq" to Qq, "group" to Qq, "qqgroup" to Qq,
                "tools" to Tools, "tool" to Tools, "toolbox" to Tools,
                "emojipack" to Emoji, "emoji" to Emoji, "sticker" to Emoji,
                "stickers" to Emoji,
                "invite" to Invite, "referral" to Invite,
                "promo" to Promo, "growth" to Promo, "activity" to Promo,
                "campaign" to Promo,
                "deepseekimport" to ImportDeepSeek, "importds" to ImportDeepSeek,
                "dsimport" to ImportDeepSeek, "import" to ImportDeepSeek,
                "music" to Music, "netease" to Music, "cloudmusic" to Music
            )
            exact[k]?.let { return it }
            val keywords = listOf(
                "music" to Music, "audio" to Music, "voice" to Music, "song" to Music,
                "emoji" to Emoji, "sticker" to Emoji, "face" to Emoji,
                "shop" to Shop, "mall" to Shop, "order" to Shop, "goods" to Shop,
                "vip" to Member, "member" to Member, "crown" to Member,
                "tool" to Tools, "util" to Tools, "skill" to Tools,
                "invite" to Invite, "friend" to Invite, "mail" to Invite,
                "letter" to Invite,
                "promo" to Promo, "growth" to Promo, "gift" to Promo,
                "activity" to Promo,
                "import" to ImportDeepSeek, "deepseek" to ImportDeepSeek,
                "chat" to Chat, "msg" to Chat, "message" to Chat, "im" to Chat,
                "plaza" to Plaza, "persona" to Plaza, "role" to Plaza,
                "square" to Plaza
            )
            for ((needle, icon) in keywords) if (k.contains(needle)) return icon
            val pool = listOf(Chat, Promo, Tools, Invite, Music, Shop, Member, Emoji)
            // Java/Kotlin 的 String.hashCode 是稳定的（iOS 那边才需要用自写稳定哈希）
            return pool[(k.hashCode() and 0x7fffffff) % pool.size]
        }
    }
}

// ------------------------------------------------------------------ 调色板

/**
 * 一套图标的颜色。浅色 / 深色各一份 —— **所有绘制函数只认这个对象**，
 * 所以「深色怎么变」只写在 [DogPalette.Light] / [DogPalette.Dark] 两处，
 * 十个图标的路径一行都不用分叉。
 */
private class DogPalette(
    /** 描边，同时也是眼睛 / 鼻子 / 嘴的颜色（五官跟描边同色才不突兀）*/
    val ink: Color,
    /** 狗脸底色（头、气泡、袋子、信封这些"白底"件都用它）*/
    val face: Color,
    val blush: Color,
    val purple: Color,
    val lotus: Color,
    val mint: Color,
    val crown: Color,
    /** Avatar 圆底渐变的色标（位置 → 颜色），左上 → 右下 */
    val avatarStops: Array<Pair<Float, Color>>
) {
    companion object {
        /** 浅色：白脸 + 墨蓝描边（品牌原始口径，勿动）。*/
        val Light = DogPalette(
            ink = Color(0xFF2B3345),
            face = Color.White,
            blush = Color(0xFFF6B8C4),
            purple = Color(0xFF7C6BD6),
            lotus = Color(0xFFE7A6C4),
            mint = Color(0xFF9FD8CE),
            crown = Color(0xFFF5C86B),
            avatarStops = arrayOf(
                0f to Color(0xFFEFE6FF),
                0.55f to Color(0xFFFBE8F1),
                1f to Color(0xFFFFF2E6)
            )
        )

        /**
         * 深色：**亮描边 + 暗脸**。
         * 脸底刻意用半透明白（alpha 0.10）而不是写死一个灰 —— 叠在卡片 #1E2028 上
         * 出来 ≈ #35363E，和卡片对比约 1.35:1：看得出块面，又不抢描边。
         * 写死色值的话，以后卡片色一改脸就跟着不对了。
         */
        val Dark = DogPalette(
            ink = Color(0xFFE9ECF5),
            face = Color.White.copy(alpha = 0.10f),
            blush = Color(0xFFF6B8C4).copy(alpha = 0.55f),
            purple = Color(0xFFA99BF0),
            lotus = Color(0xFFF0B6D0),
            mint = Color(0xFF8FE0D2),
            crown = Color(0xFFF5C86B).copy(alpha = 0.90f),
            avatarStops = arrayOf(
                0f to Color(0xFF2A2438),
                1f to Color(0xFF3A2C3E)
            )
        )
    }
}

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
 * @param tint 非空时**覆盖描边色**（只覆盖描边，脸底色/腮红/点缀色不变），
 *   用于「整块单色」的场合，例如禁用态。一般别传。
 */
@Composable
fun DogIconView(
    icon: DogIcon,
    modifier: Modifier = Modifier,
    size: Dp = 26.dp,
    tint: Color? = null
) {
    val dark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    val base = if (dark) DogPalette.Dark else DogPalette.Light
    // tint 只改描边（连带五官），其余颜色仍按主题走
    val palette = if (tint == null) base else DogPalette(
        ink = tint,
        face = base.face,
        blush = base.blush,
        purple = base.purple,
        lotus = base.lotus,
        mint = base.mint,
        crown = base.crown,
        avatarStops = base.avatarStops
    )
    Canvas(modifier.size(size)) {
        val s = minOf(this.size.width, this.size.height) / 96f
        // 整体等比缩放：96 空间的坐标、4.2 的线宽一起缩
        withTransform({ scale(s, s, Offset.Zero) }) {
            drawDog(icon, palette)
        }
    }
}

// ------------------------------------------------------------------ 分发

private fun DrawScope.drawDog(icon: DogIcon, p: DogPalette) {
    val ink = p.ink
    val face = p.face
    when (icon) {
        // 1 音乐：狗脸 + 耳机（弧 + 两个实心耳罩）
        DogIcon.Music -> {
            dogFace(p)
            val band = Path().apply {
                moveTo(30f, 32f)
                quadraticTo(48f, 21f, 66f, 32f)
            }
            drawPath(band, p.purple, style = stroke())
            drawCircle(p.purple, 5.4f, Offset(30f, 32f))
            drawCircle(p.purple, 5.4f, Offset(66f, 32f))
        }

        // 2 表情包：吐舌笑 + 左上角四角星（实心）
        DogIcon.Emoji -> {
            dogFace(
                p,
                eyeY = 46f, noseY = 53f, mouthY = 57f, blushY = 54f, tongue = true
            )
            drawPath(star(14f, 29f, 9f), p.purple, style = Fill)
        }

        // 3 人设广场：三颗四角星（左上墨紫 / 右上藕粉 / 右下薄荷）
        DogIcon.Plaza -> {
            dogFace(p)
            drawPath(star(16f, 30f, 8f), p.purple, style = Fill)
            drawPath(star(80f, 30.2f, 6.2f), p.lotus, style = Fill)
            drawPath(star(78f, 71f, 5f), p.mint, style = Fill)
        }

        // 4 商城：叼着购物袋（白底 + 墨紫提手）
        DogIcon.Shop -> {
            dogFace(
                p,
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
            drawPath(handle, p.purple, style = stroke())
        }

        // 5 会员：戴皇冠（狗脸下移 2，头矮 2，耳朵根跟着下移，冠才压得住）
        DogIcon.Member -> {
            dogFace(
                p,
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
            drawPath(crown, p.crown, style = Fill)
            drawPath(crown, ink, style = stroke())
        }

        // 6 工具：薄荷扳手
        //
        // 2026-12-12 返工（和 iOS 同一套坐标）：r 从 9 → **6.5**，整体挪到 **(64,68)**。
        // r=9 时弦长 16.97 和直径 18 太接近，主弧逼近 340°，26dp 下只剩「一个薄荷圆点
        // + 一根短柄」，读不出扳手；缩到 6.5 并往左下挪，才让缺口（卡口）看得见，也避开右耳。
        DogIcon.Tools -> {
            dogFace(
                p,
                earY = 34f, headY = 28f,
                eyeY = 45f, noseY = 52f, mouthY = 56f,
                blushY = 53f, blushRx = 4.2f, blushRy = 2.8f
            )
            // 头：圆心 (64,68) r=6.5；从 154.47° 逆时针走 218.94° 到 (66.80,62.14)，
            // 再用一条直线收回 (58.14,70.80)，缺口刚好留在右下（卡口朝向柄）
            val head = Path().apply {
                moveTo(58.14f, 70.80f)
                arcTo(Rect(57.5f, 61.5f, 70.5f, 74.5f), 154.47f, -218.94f, false)
                lineTo(61.47f, 67.47f)
                lineTo(58.14f, 70.80f)
                close()
            }
            drawPath(head, p.mint, style = Fill)
            drawPath(head, ink, style = stroke())
            val grip = Path().apply {
                moveTo(52.5f, 76.5f)
                lineTo(58.14f, 70.8f)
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
                dogFace(p)
            }
        }

        // 8 导入 DeepSeek：狗脸 + 墨紫下箭头
        DogIcon.ImportDeepSeek -> {
            dogFace(
                p,
                earY = 34f, headY = 28f,
                eyeY = 45f, noseY = 52f, mouthY = 56f,
                blushY = 53f, blushRx = 4.2f, blushRy = 2.8f
            )
            val stemArrow = Path().apply {
                moveTo(48f, 68f)
                lineTo(48f, 84f)
            }
            drawPath(stemArrow, p.purple, style = stroke())
            val tip = Path().apply {
                moveTo(41f, 78f)
                lineTo(48f, 85f)
                lineTo(55f, 78f)
            }
            drawPath(tip, p.purple, style = stroke())
        }

        // 9 邀请：狗脸 + 白底信封（墨紫信封口）
        //
        // 2026-12-12：信封顶边 y 62 → **64**，封口三角同步下移 2。
        // 原来嘴的最低点 61.6 + 4.2 描边刚好压到信封顶边，26dp 下像下巴被啃掉一块。
        DogIcon.Invite -> {
            dogFace(
                p,
                earY = 34f, headY = 28f,
                eyeY = 45f, noseY = 52f, mouthY = 56f,
                blushY = 53f, blushRx = 4.2f, blushRy = 2.8f
            )
            drawRoundRect(
                color = face,
                topLeft = Offset(24f, 64f),
                size = Size(48f, 26f),
                cornerRadius = CornerRadius(6f, 6f),
                style = Fill
            )
            drawRoundRect(
                color = ink,
                topLeft = Offset(24f, 64f),
                size = Size(48f, 26f),
                cornerRadius = CornerRadius(6f, 6f),
                style = stroke()
            )
            val flap = Path().apply {
                moveTo(24f, 68f)
                lineTo(48f, 83f)
                lineTo(72f, 68f)
            }
            drawPath(flap, p.purple, style = stroke())
        }

        // 10 头像占位：渐变圆底 + 狗脸缩 0.86（深色下换深色渐变，见 DogPalette.Dark）
        DogIcon.Avatar -> {
            drawCircle(
                brush = Brush.linearGradient(
                    colorStops = p.avatarStops,
                    start = Offset(6f, 6f),   // 左上
                    end = Offset(90f, 90f)    // 右下
                ),
                radius = 42f,
                center = Offset(48f, 48f)
            )
            drawCircle(ink, 42f, Offset(48f, 48f), style = stroke())
            withTransform({ scale(0.86f, 0.86f, Offset(48f, 48f)) }) {
                dogFace(p)
            }
        }

        // 11 宣传活动：礼物盒（盒身 64×30 + 紫缎带 + 藕粉蝴蝶结），脸缩 0.78、上移 —— 对齐 iOS promo
        DogIcon.Promo -> {
            withTransform({
                scale(0.78f, 0.78f, Offset(48f, 48f))
                translate(0f, -7.7f)
            }) { dogFace(p) }
            drawRoundRect(
                color = face, topLeft = Offset(16f, 58f), size = Size(64f, 30f),
                cornerRadius = CornerRadius(5f, 5f), style = Fill
            )
            drawRoundRect(
                color = ink, topLeft = Offset(16f, 58f), size = Size(64f, 30f),
                cornerRadius = CornerRadius(5f, 5f), style = stroke()
            )
            drawLine(p.purple, Offset(48f, 58f), Offset(48f, 88f), strokeWidth = 4.2f)
            drawOval(p.blush, topLeft = Offset(38f, 62f), size = Size(10f, 8f))
            drawOval(p.blush, topLeft = Offset(48f, 62f), size = Size(10f, 8f))
        }

        // 12 未知入口兜底：圆气泡 + 三个点（没有狗脸，圆轮廓）—— 对齐 iOS chat
        DogIcon.Chat -> {
            drawOval(face, topLeft = Offset(10f, 12f), size = Size(76f, 62f))
            drawOval(ink, topLeft = Offset(10f, 12f), size = Size(76f, 62f), style = stroke())
            for (i in 0 until 3) {
                drawOval(
                    p.purple,
                    topLeft = Offset(30f + i * 13f, 38f), size = Size(9f, 9f)
                )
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
 *
 * 颜色**全部来自 [DogPalette]**：深色下「亮描边 + 半透明暗脸 + 降饱和腮红」，
 * 这里不出现任何写死的黑或白。
 */
private fun DrawScope.dogFace(
    p: DogPalette,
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
    val ink = p.ink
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

    // 2) 头：圆角矩形（x=26 w=44，rx=14）。深色下这里是**半透明**的一层，不是死白。
    drawRoundRect(
        color = p.face,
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

    // 3) 闭眼笑：两道上弧（跟描边同色 —— 深色下也是亮的，不再是黑窟窿）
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

    // 4) 鼻：实心小椭圆，同描边色
    drawOval(
        color = ink,
        topLeft = Offset(45f, noseY - 3.6f),
        size = Size(6f, 7.2f)
    )

    // 5) 嘴：竖杠 + 左右各一道「w」的下撇
    val mouthTop = mouthY
    val mouthBottom = mouthY + 2.6f
    if (tongue) {
        // 吐舌：舌头（实心 + 描边），形状是一个向下鼓的弧
        val tonguePath = Path().apply {
            moveTo(42f, mouthBottom)
            quadraticTo(48f, mouthBottom + 7f, 54f, mouthBottom)
        }
        drawPath(tonguePath, p.blush, style = Fill)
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

    // 6) 腮红：左右各一颗实心粉椭圆（深色下 alpha 0.55，不发光）
    drawOval(
        color = p.blush,
        topLeft = Offset(31f - blushRx, blushY - blushRy),
        size = Size(blushRx * 2f, blushRy * 2f)
    )
    drawOval(
        color = p.blush,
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
