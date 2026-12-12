package com.aevis.android.ui

import android.graphics.RenderEffect
import android.graphics.Shader
import android.os.Build
import android.provider.Settings
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.tween
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * 统一「模糊渐清」动效层（2026-12-12）。
 *
 * 用户原话：「模糊，就是渐渐模糊的一些模糊运动动效啊，然后的话一些就是切换的那些动效，
 * 我们都感觉好怪怪的样子。」
 *
 * 所以这里补的不是更多弹跳，而是 **blur → 清晰** 这一层：
 * - 页面 / 卡片进来时从「糊」变「清」（radius 16dp → 0）+ 轻微放大（0.97 → 1）+ 上浮（10dp → 0）
 * - 页面叠放时，下面那层在转场过程中**临时**糊一下（`depthBlur`），到位立刻撤掉
 *   （⚠️ 常驻整页 blur 是逐帧重采样，滚动必掉帧 —— AppBackdrop.kt:47 记过这个坑，
 *     所以 `depthBlur` 的 progress 到 1 时必须回到 null，绝不能留着）
 * - 时长/曲线接 [AEMotion] 的口径：easeOut 240ms，绝不弹跳
 *
 * `Modifier.blur` 在 Android 12（API 31）以下不生效但也不崩，自动退化成纯淡入 —— 这是
 * 刻意的：低端机模糊本来就跑不动。
 */
object Motion {
    /** 快速反馈（按压、开关、指示器）*/
    const val FAST = 160

    /** 常规进出（卡片、列表项、tab 内容）*/
    const val BASE = 240

    /** 整页转场（二级页）*/
    const val PAGE = 300

    /** 强减速：起步快、收尾稳 —— 视觉上就是「刷一下对焦」。*/
    val easeOut: Easing = CubicBezierEasing(0.16f, 1f, 0.3f, 1f)

    /** 加速离开（退场别拖）*/
    val easeIn: Easing = CubicBezierEasing(0.4f, 0f, 1f, 1f)

    /** 进入时的起始模糊半径（dp）。再大就假了。*/
    const val ENTER_BLUR_DP = 16f

    /** 页面叠放时，底层临时模糊的最大半径（dp）。*/
    const val DEPTH_BLUR_DP = 10f

    /** 进入时的起始缩放。1 - 0.03 刚好有纵深但不缩成卡片。*/
    const val ENTER_SCALE = 0.97f

    /** 进入时的起始下移（dp）。*/
    const val ENTER_OFFSET_DP = 10f
}

/**
 * 系统「动画时长缩放」被关掉（开发者选项 / 省电 / 无障碍）时返回 false，
 * 所有动效直接跳到终态 —— 这是无障碍的最低要求，别让关动画的人还在等 240ms。
 */
@Composable
fun motionEnabled(): Boolean {
    val ctx = LocalContext.current
    return remember(ctx) {
        runCatching {
            Settings.Global.getFloat(
                ctx.contentResolver,
                Settings.Global.ANIMATOR_DURATION_SCALE,
                1f
            ) > 0f
        }.getOrDefault(true)
    }
}

/** 半径小到看不出来就别挂 blur（避免为了 0.2dp 白建一个 RenderEffect）。*/
fun Modifier.blurIf(radius: Dp): Modifier =
    if (radius.value > 0.35f) this.blur(radius) else this

/**
 * 进场：糊 → 清 + 微放大 + 上浮。
 *
 * 挂在**一个页面的根**上（或一张卡片上），只跑一次。
 * 不读外部 state，所以不会把父级拖进每帧重组。
 */
@Composable
fun Modifier.motionAppear(
    fromBlur: Dp = Motion.ENTER_BLUR_DP.dp,
    fromScale: Float = Motion.ENTER_SCALE,
    fromOffsetYDp: Float = Motion.ENTER_OFFSET_DP,
    durationMillis: Int = Motion.BASE,
): Modifier {
    val enabled = motionEnabled()
    val p = remember { Animatable(if (enabled) 0f else 1f) }
    LaunchedEffect(enabled) {
        if (enabled && p.value < 1f) {
            p.animateTo(1f, tween(durationMillis = durationMillis, easing = Motion.easeOut))
        } else if (!enabled) {
            p.snapTo(1f)
        }
    }
    val v = p.value
    return this
        .blurIf(fromBlur * (1f - v))
        .graphicsLayer {
            alpha = 0.20f + 0.80f * v
            val s = fromScale + (1f - fromScale) * v
            scaleX = s
            scaleY = s
            translationY = fromOffsetYDp.dp.toPx() * (1f - v)
        }
}

/**
 * 页面叠放时给**底层**用的临时模糊。
 *
 * `progress()` 在 graphicsLayer 的 draw 阶段读（deferred read），**不触发重组** ——
 * 这是它能用在整页上的唯一原因。progress 到 1（完全盖住）或 0（完全没开）时
 * `renderEffect` 直接置 null，回到零成本。
 *
 * API 31 以下没有 RenderEffect，直接什么都不做。
 */
@Composable
fun Modifier.depthBlur(
    progress: () -> Float,
    maxDp: Dp = Motion.DEPTH_BLUR_DP.dp,
    /** 只在 (lo, hi) 区间内真的上模糊 —— 默认留出 2% 的余量吸收 spring 尾巴。*/
    lo: Float = 0.02f,
    hi: Float = 0.98f,
): Modifier {
    if (Build.VERSION.SDK_INT < 31) return this
    val maxPx = with(LocalDensity.current) { maxDp.toPx() }
    return this.graphicsLayer {
        val p = progress()
        renderEffect = if (p > lo && p < hi) {
            val r = maxPx * p
            // ⚠️ `GraphicsLayerScope.renderEffect` 要的是 Compose 的 RenderEffect，
            // `android.graphics.RenderEffect` 必须先 `asComposeRenderEffect()` 包一层，
            // 直接赋值编译不过（2026-12-12 修）。
            RenderEffect.createBlurEffect(r, r, Shader.TileMode.CLAMP).asComposeRenderEffect()
        } else {
            null
        }
    }
}

/**
 * 淡出：给「马上要被替换掉」的内容用（不涉及 blur，避免退场时反复重采样）。
 * 用法：`if (visible) content() else Box(Modifier.motionFadeOut())`
 */
@Composable
fun Modifier.motionFadeOut(durationMillis: Int = Motion.FAST): Modifier {
    val enabled = motionEnabled()
    val p = remember { Animatable(if (enabled) 1f else 0f) }
    LaunchedEffect(Unit) {
        if (enabled) p.animateTo(0f, tween(durationMillis = durationMillis, easing = Motion.easeIn))
    }
    return this.graphicsLayer { alpha = p.value }
}
