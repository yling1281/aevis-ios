package com.aevis.android.ui.bubble

import org.json.JSONObject

/**
 * 后端 `/v1/theme/bubble` 五段协议（2026-12-15 新增，只读）。
 * 纯数据类 + org.json 解析：**不引入任何新依赖**（org.json 是 Android 平台自带）。
 * 字段名与接口 JSON 的 snake_case 一一对应；缺省值 = 后端默认值。
 */
data class BubbleSection(
    val cornerRadiusDp: Float = 18f,
    val cornerRadiusMinDp: Float = 6f,
    val tailWidthDp: Float = 6f,
    val tailHeightDp: Float = 10f,
    val paddingHDp: Float = 12f,
    val paddingVDp: Float = 8f,
    val maxWidthRatio: Float = 0.72f,
    val marginBetweenDp: Float = 8f,
    val fontSizeSp: Float = 15f,
    val lineSpacing: Float = 1.25f,
    val mineColor: String = "#9B8AF0",
    val aiColor: String = "#FFFFFF",
    val textColor: String = "#1E2D45",
    val mineTextColor: String = "#FFFFFF",
    val strokeWidthDp: Float = 1f,
    val strokeColor: String = "#22000000",
    val glassEnabled: Boolean = true,
    val glassBlurDp: Float = 18f,
    val glassAlpha: Float = 0.85f,
    val tintOpacity: Float = 0f,
    val shadowElevationDp: Float = 2f,
    val showAvatar: Boolean = true,
    val avatarSizeDp: Float = 40f
) {
    companion object {
        fun fromJson(o: JSONObject?): BubbleSection {
            val d = BubbleSection()
            if (o == null) return d
            return BubbleSection(
                cornerRadiusDp = o.optDouble("corner_radius_dp", d.cornerRadiusDp.toDouble()).toFloat(),
                cornerRadiusMinDp = o.optDouble("corner_radius_min_dp", d.cornerRadiusMinDp.toDouble()).toFloat(),
                tailWidthDp = o.optDouble("tail_width_dp", d.tailWidthDp.toDouble()).toFloat(),
                tailHeightDp = o.optDouble("tail_height_dp", d.tailHeightDp.toDouble()).toFloat(),
                paddingHDp = o.optDouble("padding_h_dp", d.paddingHDp.toDouble()).toFloat(),
                paddingVDp = o.optDouble("padding_v_dp", d.paddingVDp.toDouble()).toFloat(),
                maxWidthRatio = o.optDouble("max_width_ratio", d.maxWidthRatio.toDouble()).toFloat(),
                marginBetweenDp = o.optDouble("margin_between_dp", d.marginBetweenDp.toDouble()).toFloat(),
                fontSizeSp = o.optDouble("font_size_sp", d.fontSizeSp.toDouble()).toFloat(),
                lineSpacing = o.optDouble("line_spacing", d.lineSpacing.toDouble()).toFloat(),
                mineColor = o.optString("mine_color", d.mineColor),
                aiColor = o.optString("ai_color", d.aiColor),
                textColor = o.optString("text_color", d.textColor),
                mineTextColor = o.optString("mine_text_color", d.mineTextColor),
                strokeWidthDp = o.optDouble("stroke_width_dp", d.strokeWidthDp.toDouble()).toFloat(),
                strokeColor = o.optString("stroke_color", d.strokeColor),
                glassEnabled = o.optBoolean("glass_enabled", d.glassEnabled),
                glassBlurDp = o.optDouble("glass_blur_dp", d.glassBlurDp.toDouble()).toFloat(),
                glassAlpha = o.optDouble("glass_alpha", d.glassAlpha.toDouble()).toFloat(),
                tintOpacity = o.optDouble("tint_opacity", d.tintOpacity.toDouble()).toFloat(),
                shadowElevationDp = o.optDouble("shadow_elevation_dp", d.shadowElevationDp.toDouble()).toFloat(),
                showAvatar = o.optBoolean("show_avatar", d.showAvatar),
                avatarSizeDp = o.optDouble("avatar_size_dp", d.avatarSizeDp.toDouble()).toFloat()
            )
        }
    }
}

data class MotionSection(
    val pressScale: Float = 0.94f,
    val shiftDp: Float = 18f,
    val bounceStrength: Float = 0.45f,
    val appearDurationMs: Int = 220,
    val appearDamping: Float = 0.62f,
    val appearStiffness: Float = 420f
) {
    companion object {
        fun fromJson(o: JSONObject?): MotionSection {
            val d = MotionSection()
            if (o == null) return d
            return MotionSection(
                pressScale = o.optDouble("press_scale", d.pressScale.toDouble()).toFloat(),
                shiftDp = o.optDouble("shift_dp", d.shiftDp.toDouble()).toFloat(),
                bounceStrength = o.optDouble("bounce_strength", d.bounceStrength.toDouble()).toFloat(),
                appearDurationMs = o.optInt("appear_duration_ms", d.appearDurationMs),
                appearDamping = o.optDouble("appear_damping", d.appearDamping.toDouble()).toFloat(),
                appearStiffness = o.optDouble("appear_stiffness", d.appearStiffness.toDouble()).toFloat()
            )
        }
    }
}

data class DockSection(
    val heightDp: Float = 64f,
    val cornerRadiusDp: Float = 28f,
    val blurDp: Float = 24f,
    val alpha: Float = 0.72f,
    val pressScale: Float = 0.92f,
    val selectedScale: Float = 1.06f,
    val bounceStrength: Float = 0.45f,
    val iconSizeDp: Float = 24f,
    val strokeWidthDp: Float = 1f,
    val strokeColor: String = "#33FFFFFF"
) {
    companion object {
        fun fromJson(o: JSONObject?): DockSection {
            val d = DockSection()
            if (o == null) return d
            return DockSection(
                heightDp = o.optDouble("height_dp", d.heightDp.toDouble()).toFloat(),
                cornerRadiusDp = o.optDouble("corner_radius_dp", d.cornerRadiusDp.toDouble()).toFloat(),
                blurDp = o.optDouble("blur_dp", d.blurDp.toDouble()).toFloat(),
                alpha = o.optDouble("alpha", d.alpha.toDouble()).toFloat(),
                pressScale = o.optDouble("press_scale", d.pressScale.toDouble()).toFloat(),
                selectedScale = o.optDouble("selected_scale", d.selectedScale.toDouble()).toFloat(),
                bounceStrength = o.optDouble("bounce_strength", d.bounceStrength.toDouble()).toFloat(),
                iconSizeDp = o.optDouble("icon_size_dp", d.iconSizeDp.toDouble()).toFloat(),
                strokeWidthDp = o.optDouble("stroke_width_dp", d.strokeWidthDp.toDouble()).toFloat(),
                strokeColor = o.optString("stroke_color", d.strokeColor)
            )
        }
    }
}

data class BackSection(
    val pillHeightDp: Float = 36f,
    val pillCornerRadiusDp: Float = 18f,
    val blurDp: Float = 18f,
    val alpha: Float = 0.7f,
    val showTitle: Boolean = true,
    val titleMaxChars: Int = 8,
    val tapScale: Float = 0.94f
) {
    companion object {
        fun fromJson(o: JSONObject?): BackSection {
            val d = BackSection()
            if (o == null) return d
            return BackSection(
                pillHeightDp = o.optDouble("pill_height_dp", d.pillHeightDp.toDouble()).toFloat(),
                pillCornerRadiusDp = o.optDouble("pill_corner_radius_dp", d.pillCornerRadiusDp.toDouble()).toFloat(),
                blurDp = o.optDouble("blur_dp", d.blurDp.toDouble()).toFloat(),
                alpha = o.optDouble("alpha", d.alpha.toDouble()).toFloat(),
                showTitle = o.optBoolean("show_title", d.showTitle),
                titleMaxChars = o.optInt("title_max_chars", d.titleMaxChars),
                tapScale = o.optDouble("tap_scale", d.tapScale.toDouble()).toFloat()
            )
        }
    }
}

data class TransitionSection(
    val enterDurationMs: Int = 280,
    val exitDurationMs: Int = 240,
    val damping: Float = 0.78f,
    val stiffness: Float = 380f,
    val slideUpDistanceDp: Float = 24f,
    val useSpring: Boolean = true
) {
    companion object {
        fun fromJson(o: JSONObject?): TransitionSection {
            val d = TransitionSection()
            if (o == null) return d
            return TransitionSection(
                enterDurationMs = o.optInt("enter_duration_ms", d.enterDurationMs),
                exitDurationMs = o.optInt("exit_duration_ms", d.exitDurationMs),
                damping = o.optDouble("damping", d.damping.toDouble()).toFloat(),
                stiffness = o.optDouble("stiffness", d.stiffness.toDouble()).toFloat(),
                slideUpDistanceDp = o.optDouble("slide_up_distance_dp", d.slideUpDistanceDp.toDouble()).toFloat(),
                useSpring = o.optBoolean("use_spring", d.useSpring)
            )
        }
    }
}

data class BubbleTheme(
    val bubble: BubbleSection = BubbleSection(),
    val motion: MotionSection = MotionSection(),
    val dock: DockSection = DockSection(),
    val back: BackSection = BackSection(),
    val transition: TransitionSection = TransitionSection()
) {
    companion object {
        /** 断网 / 接口未上线 / 解析失败时的本地兜底。 */
        val Default = BubbleTheme()

        fun fromJson(text: String?): BubbleTheme? {
            if (text.isNullOrBlank()) return null
            return try {
                val o = JSONObject(text)
                val root = o.optJSONObject("data") ?: o
                BubbleTheme(
                    bubble = BubbleSection.fromJson(root.optJSONObject("bubble")),
                    motion = MotionSection.fromJson(root.optJSONObject("motion")),
                    dock = DockSection.fromJson(root.optJSONObject("dock")),
                    back = BackSection.fromJson(root.optJSONObject("back")),
                    transition = TransitionSection.fromJson(root.optJSONObject("transition"))
                )
            } catch (e: Exception) {
                null
            }
        }
    }
}
