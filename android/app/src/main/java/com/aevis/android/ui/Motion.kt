package com.aevis.android.ui

import android.graphics.RenderEffect
import android.graphics.Shader
import android.os.Build
import android.provider.Settings
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest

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

// ═══════════════════════════════════════════════════════════════════════════
// iOS 弹簧 / 按压反馈（2026-12-27，聊天页动效对齐苹果 ChatView.swift）
//
// iOS 写的是 `.spring(response: d, dampingFraction: ζ)`，Compose 写的是
// `spring(dampingRatio: ζ, stiffness: k)`。两者是同一个二阶系统：
//   ω = 2π / response，k = ω²，dampingRatio = dampingFraction
// 所以 `iosSpring(0.72f, 0.42f)` 就是 iOS `.spring(response: 0.42, dampingFraction: 0.72)`。
//
// 聊天页用到的 iOS 原值（全部出自 ios-rewrite/AevisApp/Views/ChatView.swift）：
//   · 气泡入场 BubblePopIn.popAnimation       .spring(response: 0.42, dampingFraction: 0.72)
//   · 气泡按压 BubblePressFeedback            scale 0.97 + .spring(response: 0.2,  dampingFraction: 0.8)
//   · 发送/麦克风/加号 PressScaleButtonStyle   scale 0.92 + .spring(response: 0.22, dampingFraction: 0.7)
//   · 顶栏圆钮 AEPressScaleStyle              scale 0.96 + easeOut 0.12（这里用短弹簧近似）
//   · 按住说话 voiceHolding                   scale 0.98 + .spring(response: 0.25, dampingFraction: 0.72)
//   · 输入栏回弹 inputBounce                  scale 0.98 → 1 + .spring(response: 0.18, dampingFraction: 0.75)
//
// 和 `tapable`（Screens.kt，全 App 通用，按下 0.94 + 低阻尼果冻）刻意分开：
// 聊天页要的是 iOS 那种「缩一点点、马上稳住」的手感，不是果冻弹跳。
// ═══════════════════════════════════════════════════════════════════════════

/** iOS `.spring(response:dampingFraction:)` → Compose `spring`（质量归一）。*/
fun <T> iosSpring(damping: Float, response: Float): SpringSpec<T> {
    val w = (2f * Math.PI.toFloat()) / response.coerceAtLeast(0.05f)
    return spring(dampingRatio = damping.coerceIn(0.05f, 1f), stiffness = w * w)
}

/**
 * 按压值 → 缩放动画。`press` 不在组合期读，走 `snapshotFlow` + `Animatable`，
 * 所以按下去的那一下**不触发重组**；缩放值只在 `graphicsLayer` 的绘制阶段读。
 * `motionEnabled()` 关掉时直接钉在 1f（无障碍 / 关闭动画）。
 */
@Composable
private fun rememberPressAnim(
    press: State<Boolean>,
    scale: Float,
    response: Float,
    damping: Float
): Animatable<Float, AnimationVector1D> {
    val on = motionEnabled()
    val anim = remember { Animatable(1f) }
    LaunchedEffect(on, scale, response, damping) {
        if (!on) {
            anim.snapTo(1f)
            return@LaunchedEffect
        }
        snapshotFlow { press.value }.collectLatest { down ->
            anim.animateTo(if (down) scale else 1f, iosSpring(damping = damping, response = response))
        }
    }
    return anim
}

/**
 * iOS 按压反馈 + 无水波纹点击（聊天页专用版 `tapable`）。
 *
 * 按下缩到 [scale]（默认 0.97），松手按 [damping]/[response] 的弹簧回 1；
 * `motionEnabled()` 关闭时不做缩放。**放在 `clip/background` 之前**，整块（底 + 图标）一起缩。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun Modifier.pressScale(
    enabled: Boolean = true,
    scale: Float = 0.97f,
    response: Float = 0.2f,
    damping: Float = 0.8f,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit
): Modifier {
    val src = remember { MutableInteractionSource() }
    val press = remember { mutableStateOf(false) }
    LaunchedEffect(src) {
        src.interactions.collect { i ->
            when (i) {
                is PressInteraction.Press -> press.value = true
                is PressInteraction.Release -> press.value = false
                is PressInteraction.Cancel -> press.value = false
            }
        }
    }
    val anim = rememberPressAnim(press, scale, response, damping)
    val tail = if (onLongClick == null) {
        Modifier.clickable(
            interactionSource = src, indication = null, enabled = enabled, onClick = onClick
        )
    } else {
        Modifier.combinedClickable(
            interactionSource = src, indication = null, enabled = enabled,
            onClick = onClick, onLongClick = onLongClick
        )
    }
    return this.graphicsLayer { scaleX = anim.value; scaleY = anim.value }.then(tail)
}

/**
 * 只「旁听」按压、不消费事件的缩放反馈 —— 对齐 iOS `BubblePressFeedback`
 *（`simultaneousGesture(LongPressGesture)`：滚动列表照样能起手，气泡不会抢手势）。
 *
 * 走 Initial pass 只看不吞；手指一滑超过 touchSlop 立刻松回去，滚列表时不会一直缩着。
 * 给「自己已经有手势/点击」的容器用（气泡 → 外层 `pressScale` 不在时）。
 */
@Composable
fun Modifier.pressFeedback(
    scale: Float = 0.97f,
    response: Float = 0.2f,
    damping: Float = 0.8f
): Modifier {
    val on = motionEnabled()
    val press = remember { mutableStateOf(false) }
    val anim = rememberPressAnim(press, scale, response, damping)
    val observe = if (!on) this else this.pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            press.value = true
            try {
                while (true) {
                    val ev = awaitPointerEvent(PointerEventPass.Initial)
                    val ch = ev.changes.firstOrNull { it.id == down.id } ?: break
                    if (!ch.pressed) break
                    if ((ch.position - down.position).getDistance() > viewConfiguration.touchSlop) break
                }
            } finally {
                press.value = false
            }
        }
    }
    return observe.graphicsLayer { scaleX = anim.value; scaleY = anim.value }
}

/**
 * 错峰入场（iOS `StaggerIn` 同款，2026-12-27 收银台用）：
 * 第 [index] 级先等 `index × stepMillis`，再从下方 [distanceDp] + 透明，
 * 用 `spring(response 0.5, dampingFraction 0.86)` 升到位（几乎不弹）。
 *
 * 和 `Screens.kt` 的 `EnterOnce` 同一套参数，但不吃条目 key —— 给「进页只演一次」的整块卡片 /
 * 主按钮用。只写 `graphicsLayer`（绘制阶段读值，不触发重组）；系统关动画 / 无障碍时直接落终态。
 */
@Composable
fun Modifier.staggerEnter(
    index: Int,
    distanceDp: Int = AEMotion.RISE_DISTANCE_DP,
    stepMillis: Int = AEMotion.STAGGER_STEP_MS,
    response: Float = 0.5f,
    damping: Float = 0.86f,
): Modifier {
    val on = motionEnabled()
    val p = remember { Animatable(if (on) 0f else 1f) }
    LaunchedEffect(on, index) {
        if (!on) {
            p.snapTo(1f)
            return@LaunchedEffect
        }
        p.snapTo(0f)
        if (index > 0) delay(index.coerceAtMost(8) * stepMillis.toLong())
        p.animateTo(1f, iosSpring(damping = damping, response = response))
    }
    return this.graphicsLayer {
        val v = p.value
        alpha = v.coerceIn(0f, 1f)
        translationY = (1f - v) * distanceDp.dp.toPx()
    }
}
