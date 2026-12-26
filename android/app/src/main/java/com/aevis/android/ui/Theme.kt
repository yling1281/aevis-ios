package com.aevis.android.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.material3.Typography
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * 设计 token —— **逐条对 iOS 的 `DesignSystem/V2.swift`**。
 *
 * 用户 2026-11-13：「安卓照搬 iOS，完全模拟 iOS 的 UI」「东西放大一点点、空一点点、
 * 不要那么密」—— 所以这一版整体把留白和字号都抬了一档，底色换成**米白**。
 */
object V2 {
    // ─────────────────────────────────────────────────────────────────────
    // 2026-11-29 全量向 iOS 靠齐。iOS 在 11-22/11-25 做过两次视觉重做，
    // 权威 token 在 ios-rewrite/AevisApp/Models/Models.swift 的 `AE`
    // 和 Views/GlassComponents.swift 的 `AEGlass`（本文件旧注释引用的
    // `DesignSystem/V2.swift` 并不存在）。逐条对齐这两处，别再写魔法数。
    // ─────────────────────────────────────────────────────────────────────
    // ─────────────────────────────────────────────────────────────────────
    // 2026-12-27：方案 A 换壳（忆伴壳拆解 docs/mempan_shell_SPEC.md §6.4）——
    // 在自有 Compose 工程里换设计 token：暖米白底 #F7F6F3 + 纯白 1dp 描边卡 +
    // 鼠尾草绿主色 #5E7E5E / 深绿 #3E7A48 / 软绿 #EAF0E4 + 深墨蓝文字 #1E2D45。
    // 只换数值与皮，业务逻辑/接口/图标（DogIcons / AevisIcons 自绘）一律不动。
    // ─────────────────────────────────────────────────────────────────────
    /** 底色 #F7F6F3（暖米白纸感底）。*/
    val bgLight = Color(0xFFF7F6F3)
    val bgDark = Color(0xFF141A26)
    val cardLight = Color(0xFFFFFFFF)
    val cardDark = Color(0xFF1C2433)
    val wellLight = Color(0xFFEAF0E4)    // 鼠尾草软绿内凹底（= mpBrandGreenSoft）
    val wellDark = Color(0xFF243329)
    /** 纸面细分割线 #EEECE6（= mpDividerSurface / mpLineSoft）。*/
    val lineLight = Color(0xFFEEECE6)
    val lineDark = Color(0xFF283143)
    val alert = Color(0xFFE5484D)

    /** 主强调色：鼠尾草绿 #5E7E5E（= mpBrandGreen）。*/
    val accent = Color(0xFF5E7E5E)
    val accentDark = Color(0xFF6B8F6B)   // 暗色提亮绿（mpBrandGreen night）
    val accentLift = Color(0xFF6E916E)   // 高光
    /** 深绿 #3E7A48（= mpBrandGreenDeep，白字按钮底 / 描边 / 软绿上的字）。*/
    val accentDeep = Color(0xFF3E7A48)

    /** 历史 token：iOS AE.brandPurple #9B8AF0，仅为兼容旧引用保留；登录页 2026-11-22 已「去柔紫」，改走 V2.accent，勿再用于登录页。*/
    val brandPurple = Color(0xFF9B8AF0)

    // ---------- mempan 壳补齐的语义 token（原 V2 没有的）----------
    /** 卡片 1dp 描边 #EEEBE4（= mpCardStroke）。*/
    val cardStroke = Color(0xFFEEEBE4)
    val brandSoft = Color(0xFFEAF0E4)          // = mpBrandGreenSoft
    val brandSoftPressed = Color(0xFFDCE6D4)   // = mpBrandGreenSoftPressed
    val brandPressed = Color(0xFF547054)       // = mpBrandGreenPressed
    val buttonPlain = Color(0xFFF2F0EB)        // 次级按钮底
    val buttonPlainPressed = Color(0xFFE7E4DD)
    val buttonDisabled = Color(0xFFE8E6E0)
    val searchSurface = Color(0xFFEEECE6)      // 搜索框底 / pill（mpSearchSurface）
    val rowPressed = Color(0xFFF3F1EB)
    val navPressed = Color(0xFFF3F1EB)
    val hint = Color(0xFF898F9B)
    val textPrimary = Color(0xFF1E2D45)        // 主文字（= mpTextPrimary 深墨蓝）
    val textSecondary = Color(0xFF656B77)      // = mpTextSecondary
    val chevron = Color(0xFFC6CAD0)            // 行尾箭头（= mpChevron）
    val dangerSoft = Color(0xFFFDECEC)
    val dangerStroke = Color(0xFFF5B5B7)
    val warn = Color(0xFFA86500)
    // 聊天
    val chatReceived = Color(0xFFF1F3F6)
    val chatReceivedText = Color(0xFF1E2D45)
    val chatSent = Color(0xFF1E2D45)
    val chatSentText = Color(0xFFFFFFFF)
    val chatInputBar = Color(0xFFFFFFFF)
    val chatInputField = Color(0xFFF1F2F5)
    val chatInputHint = Color(0xFF878C95)
    val chatTimePill = Color(0x951E2D45)
    val chatAsideText = Color(0xFF71767A)
    val chatAsideSentText = Color(0xFF456140)
    // 用量条三档
    val usageTrack = Color(0xFFEDECE8)
    val usageFillLow = Color(0xFF9DC4F8)
    val usageFillMid = Color(0xFFF3C98B)
    val usageFillHigh = Color(0xFFF6B8B0)
    // 半窗 / 分段控件
    val sheetGrip = Color(0xFFD6D9DE)
    val segmentTrack = Color(0xFFEDEBE5)
    val segmentThumb = Color(0xFFFFFFFF)
    // 登录页专属（= mpAuth* / color/authPage）
    val authPage = Color(0xFFF8F7F3)
    val authField = Color(0xFFEFEFEA)
    val authFieldBorder = Color(0xFFD8DADD)
    // 会员徽章
    val badgeSurface = Color(0xFF1E2D45)

    /** 六支气泡预设色，顺序与 iOS 完全一致（气泡是可换色功能，保留）。*/
    val accentPalette = listOf(
        Color(0xFF9B8AF0), // 淡紫
        Color(0xFF6FA8E8), // 淡蓝
        Color(0xFF21A394), // 青
        Color(0xFFE05185), // 玫红
        Color(0xFFEB8C2E), // 橙
        Color(0xFF669E33)  // 绿
    )

    // 圆角分档（mempan §4.2）：卡 16 / 大卡 24 / 气泡 18 / 按钮 16 / 行 16
    val radiusSm = 8.dp
    val radiusMd = 12.dp
    val cardRadius = 16.dp       // = mempan radius_lg
    val heroCardRadius = 24.dp   // = mempan radius_xl（半窗顶 / 大卡）
    val bubbleRadius = 18.dp     // = background_chat_received 圆角
    val buttonRadius = 16.dp     // = background_auth_primary_button
    val rowRadius = 16.dp        // = background_row_top/bottom
    /** 卡片 1dp 描边（mempan 是纸质描边卡，不是无描边阴影卡）。*/
    val strokeLight = Color(0xFFEEEBE4)
    val strokeDark = Color(0xFF252E40)
    val gutter = 16.dp           // = mempan page_margin
    val cardPad = 18.dp
    val rowHeight = 64.dp
    val iconBox = 38.dp
    val iconRadius = 13.dp
    val sectionGap = 14.dp

    // 字号（mempan text_* 表：display 28 / title 17 / sectionTitle 16 / body 15 / sub 13）
    val display = 28.sp          // = mempan text_display_lg
    val title = 17.sp            // = mempan text_title
    val sectionTitle = 16.sp     // = mempan text_button
    val body = 15.sp             // = mempan text_body
    val sub = 13.sp              // = mempan text_secondary
    val tiny = 12.sp             // = mempan text_footnote
    val micro = 11.sp            // = mempan text_caption
}

@Composable
fun AevisTheme(content: @Composable () -> Unit) {
    // 主题（2026-11-16）：从写死深色改成可切换。
    // ⚠️ 这里**必须**读一次 `ThemePrefs.version`：`mode` 是普通 getter，
    //    改了不会自己触发重组 —— 把它当 `remember` 的 key 读，就同时完成了
    //    "订阅变化"和"拿到新值"两件事（不用再写一个没人用的局部变量）。
    @Suppress("UNUSED_VARIABLE")
    val mode = remember(com.aevis.android.core.ThemePrefs.version) {
        com.aevis.android.core.ThemePrefs.mode
    }
    // 跟随系统时要读系统的值；另外两档固定。读 `isSystemInDarkTheme()` 放在外面，
    // 这样系统在后台切深/浅时，「跟随系统」这一档也会跟着变。
    // 2026-12-12 用户拍板：暗色模式整个掐掉，App 只跑浅色。
    val systemDark = isSystemInDarkTheme()
    val dark = false
    val scheme0 = if (dark) {
        // 深色主色用提亮绿（mempan night mpBrandGreen #6B8F6B）
        darkColorScheme(
            primary = V2.accentDark, onPrimary = Color(0xFF10141C),
            secondary = V2.accentDark, tertiary = V2.accentDark,
            background = V2.bgDark, surface = V2.cardDark,
            onBackground = Color(0xFFE8ECF4), onSurface = Color(0xFFE8ECF4),
            onSurfaceVariant = Color(0xFF8A93A6),
            surfaceVariant = V2.wellDark, outline = V2.lineDark,
            outlineVariant = V2.strokeDark, error = V2.alert
        )
    } else {
        // 浅色：暖米白底 + 纯白卡 + 深墨蓝文字（mempan #F7F6F3 / #FFFFFF / #1E2D45）
        lightColorScheme(
            primary = V2.accent, onPrimary = Color.White,
            primaryContainer = V2.brandSoft, onPrimaryContainer = V2.accentDeep,
            secondary = V2.accent, onSecondary = Color.White,
            secondaryContainer = V2.brandSoft, onSecondaryContainer = V2.accentDeep,
            tertiary = V2.accentDeep, onTertiary = Color.White,
            background = V2.bgLight, surface = V2.cardLight,
            onBackground = V2.textPrimary, onSurface = V2.textPrimary,
            onSurfaceVariant = V2.textSecondary,
            surfaceVariant = V2.wellLight, outline = V2.lineLight,
            outlineVariant = V2.cardStroke, error = V2.alert
        )
    }

    // 主背景（2026-11-16，112；125 改成"每页各画一张"）：
    // 玻璃模式下 `background` 仍然给透明 —— 但**不再靠根容器垫图**，
    // 改成每个页面根部包一层 `PageBackdrop {}`（见 AppBackdrop.kt）。
    // 这样各页自己的 `.background(colorScheme.background)` 变成"透出本页背景"，
    // 切页时背景跟着该页重绘（解码结果走进程级缓存，不会每页解一次）。
    // 前景色跟着实际背景主色走：卡片里的字和直接铺在背景上的字用同一支色。
    val bgVer = com.aevis.android.core.ChatPrefs.bgVersion
    val skin = if (com.aevis.android.core.ChatPrefs.appBgType == "default") null else appSkinFor(dark)
    val scheme = if (skin == null) scheme0 else scheme0.copy(
        background = Color.Transparent,
        onBackground = skin.text,
        onSurface = skin.text
    )
    MaterialTheme(colorScheme = scheme, typography = zeroSpacing()) {
        // 2026-12-12：全局自定义字体挂在这里。
        // 必须放在 MaterialTheme **里面** —— MaterialTheme 自己会 set LocalTextStyle，
        // 放外面（setContent 那层）会被它整个冲掉。
        GlobalFont { content() }
    }
}

/**
 * 用户自己导入的字体 → 全 App 生效（2026-12-12）。
 *
 * 手法：只覆盖 `LocalTextStyle` 的 `fontFamily`。工程里 1000+ 处 `fontSize = X.sp`
 * **都没有**显式传 fontFamily，而 Compose 的 `Text` 会把参数合并到 `LocalTextStyle` 上，
 * 所以这一处覆盖就能让所有文字换字 —— 不用改任何一页，也不动 fontSize/color。
 *
 * 读一次 `FontStore.version` 就订阅了「换字体」，在字体页切完立刻整棵树重组，
 * 不需要用户重启 App。
 */
@Composable
fun GlobalFont(content: @Composable () -> Unit) {
    val ver = com.aevis.android.core.FontStore.version
    val ctx = LocalContext.current
    // value 变了才重新读文件建 FontFamily（建一次要读盘，别每帧都读）
    val family = remember(ver) { com.aevis.android.core.FontStore.fontFamily(ctx) }
    val base = LocalTextStyle.current
    CompositionLocalProvider(
        LocalTextStyle provides if (family != null) base.copy(fontFamily = family) else base,
        content = content
    )
}

/**
 * Material 默认给每段文字加了 0.25~0.5sp 的**字距**，那是安卓很典型的观感。
 * iOS 的 SF Pro 几乎没有字距 —— 全部压成 0，两边的字看起来才是同一套。
 */
@Composable
private fun zeroSpacing(): Typography {
    val t = Typography()
    return t.copy(
        displayLarge = t.displayLarge.copy(letterSpacing = 0.sp),
        displayMedium = t.displayMedium.copy(letterSpacing = 0.sp),
        displaySmall = t.displaySmall.copy(letterSpacing = 0.sp),
        headlineLarge = t.headlineLarge.copy(letterSpacing = 0.sp),
        headlineMedium = t.headlineMedium.copy(letterSpacing = 0.sp),
        headlineSmall = t.headlineSmall.copy(letterSpacing = 0.sp),
        titleLarge = t.titleLarge.copy(letterSpacing = 0.sp),
        titleMedium = t.titleMedium.copy(letterSpacing = 0.sp),
        titleSmall = t.titleSmall.copy(letterSpacing = 0.sp),
        bodyLarge = t.bodyLarge.copy(letterSpacing = 0.sp),
        bodyMedium = t.bodyMedium.copy(letterSpacing = 0.sp),
        bodySmall = t.bodySmall.copy(letterSpacing = 0.sp),
        labelLarge = t.labelLarge.copy(letterSpacing = 0.sp),
        labelMedium = t.labelMedium.copy(letterSpacing = 0.sp),
        labelSmall = t.labelSmall.copy(letterSpacing = 0.sp)
    )
}

/** 标题字重统一走这里，别各处手写 FontWeight。*/
val TitleStyle = TextStyle(fontSize = V2.title, fontWeight = FontWeight.SemiBold)
val DisplayStyle = TextStyle(fontSize = V2.display, fontWeight = FontWeight.Bold)

/**
 * iOS 的 `.continuous` 圆角（superellipse / squircle）。
 *
 * 用户 2026-11-14：「该圆润的地方没圆润起来……就是纯安卓，不对，
 * 纯苹果那种味道」—— 原因就在这儿：`RoundedCornerShape` 是**正圆弧**，
 * 同样半径下四角看着更"方"；iOS 的连续圆角把过渡拉长，所以显润。
 *
 * 这里用三次贝塞尔近似：控制点系数取 0.62（正圆是 0.5523），
 * 圆角到直边的过渡更长，视觉上就是 iOS 那个手感。
 */
class SquircleShape(private val radius: Dp) : Shape {
    override fun createOutline(
        size: Size,
        layoutDirection: LayoutDirection,
        density: Density
    ): Outline {
        val w = size.width
        val h = size.height
        val r = with(density) { radius.toPx() }.coerceIn(0f, minOf(w, h) / 2f)
        if (r <= 0f) {
            return Outline.Rectangle(androidx.compose.ui.geometry.Rect(0f, 0f, w, h))
        }
        val c = r * 0.62f
        val path = Path().apply {
            moveTo(r, 0f)
            lineTo(w - r, 0f)
            cubicTo(w - r + c, 0f, w, r - c, w, r)
            lineTo(w, h - r)
            cubicTo(w, h - r + c, w - r + c, h, w - r, h)
            lineTo(r, h)
            cubicTo(r - c, h, 0f, h - r + c, 0f, h - r)
            lineTo(0f, r)
            cubicTo(0f, r - c, r - c, 0f, r, 0f)
            close()
        }
        return Outline.Generic(path)
    }
}

/** 随手用：`clip(squircle(26.dp))`。*/
fun squircle(radius: Dp): Shape = SquircleShape(radius)

/**
 * 背景色 → 可读的前景色（2026-11-16，112）。
 *
 * 用**线性化**之后的相对亮度：`0.2126R + 0.7152G + 0.0722B`。
 * ⚠️ 直接用 sRGB 分量加权会低估深色（0.5 灰的实际观感比数值亮），
 *    所以先做 gamma 还原（`c<=0.03928 ? c/12.92 : ((c+0.055)/1.055)^2.4`）再加权，
 *    这也是 WCAG 里那套算法。
 *
 * 深底（>0.5）返回 #F5F6F8，浅底返回 #1B1D22。
 */
fun onColorFor(bg: Color): Color {
    fun lin(c: Float): Float =
        if (c <= 0.03928f) c / 12.92f
        else Math.pow(((c + 0.055f) / 1.055f).toDouble(), 2.4).toFloat()

    // Compose 的 `Color.r/g/b` 就是 sRGB 编码的 0–1 分量，先 gamma 还原再加权
    val r = lin(bg.red.coerceIn(0f, 1f))
    val g = lin(bg.green.coerceIn(0f, 1f))
    val b = lin(bg.blue.coerceIn(0f, 1f))
    val l = 0.2126f * r + 0.7152f * g + 0.0722f * b
    return if (l > 0.5f) Color(0xFF1B1D22) else Color(0xFFF5F6F8)
}

/** `onColorFor` 返回的那两个前景色，单独拎出来方便比较。*/
val OnLightBg = Color(0xFF1B1D22)
val OnDarkBg = Color(0xFFF5F6F8)

// ------------------------------------------------------------------ 磨砂玻璃（2026-11-24，对标 iOS `.glassSheetBackground()`）
//
// 用户：「所有半屏/底部弹窗背后要磨砂玻璃，别是透明的，明色偏白、暗色偏暗」。
// 统一走语义色：从**当前主题**取明暗，不跟着背景亮度翻转（跟 AppSkin 同一口径）。
// 半透明（alpha < 1）是为了透出底下那一层已模糊的 PageBackdrop —— 这样才是"磨砂"，
// 而不是一块死白 / 死黑。alpha 给得高（0.9+）保证弹窗上的字始终有足够对比。

/** 半窗 / 底部弹窗的容器色：明色偏白、暗色偏暗。*/
@Composable
fun frostedSheetColor(): Color {
    // 2026-12-12 暗色掐掉：固定走浅色分支。
    // 原判定保留：val dark = isSystemInDarkTheme() || MaterialTheme.colorScheme.surface.luminance() < 0.5f
    val dark = false
    return if (dark) Color(0xFF1E1D24).copy(alpha = 0.94f)
    else Color(0xFFFFFFFF).copy(alpha = 0.93f)
}

/** 弹窗背后的遮罩：磨砂感（半透明），同样跟主题明暗。*/
@Composable
fun frostedScrimColor(): Color {
    val dark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    return if (dark) Color(0xFF000000).copy(alpha = 0.42f)
    else Color(0xFF1B1A24).copy(alpha = 0.28f)
}

/** 商城"墨点"卡片的语义色（2026-11-24，夜间修复）。
 *  以前写死浅色 highlight，夜间一片糊；现在按主题给一支够亮的紫 + 相应的弱底。*/
@Composable
fun pointAccentColor(): Color {
    val dark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    return if (dark) Color(0xFFB9A9FF) else V2.accent
}

@Composable
fun pointTintColor(): Color = pointAccentColor().copy(alpha = 0.14f)

/**
 * 墨点标识（2026-12-11）。
 *
 * 用户：「小鱼干改成墨点，自己画一个可爱的小标识」—— 所以余额 / 套餐 / 到账文案旁边
 * 统一挂这颗小墨点，不再用宝石 / 鱼这类借来的图标。
 *
 * 图在 `res/drawable/ic_inkdot.xml`（当前是占位水滴，正式图直接替换同名文件即可，
 * 代码一行都不用改，也不做 tint —— 图本身带颜色，tint 会把设计稿涂掉）。
 */
@Composable
fun InkDot(size: Dp = 18.dp) {
    Image(
        painter = painterResource(com.aevis.android.R.drawable.ic_inkdot),
        contentDescription = null,
        modifier = Modifier.size(size)
    )
}
