package com.aevis.android.ui.bubble

import org.json.JSONObject

/**
 * 后端 `/v1/theme/bubble` 五段协议（2026-12-15 新增；iOS / Android 共用一份）。
 *
 * 2026-12-19：之前这份数据类的字段名（corner_radius_dp 等）跟线上接口
 * **对不上** —— 线上返回的是嵌套结构 `bubble.radius` / `bubble.colors.bg` /
 * `dock.glass.blur` …，导致解析出来的永远是本地默认值。现在按线上真实
 * JSON 逐字段对齐（字段名、嵌套、默认值都取自后端 `BUBBLE_DEFAULT`）。
 *
 * 纯数据类 + org.json 解析：**不引入任何新依赖**（org.json 是 Android 平台自带）。
 */
data class BubbleSection(
    val radiusDp: Float = 18f,
    val paddingVDp: Float = 10f,
    val paddingHDp: Float = 14f,
    val maxWidthRatio: Float = 0.76f,
    val align: String = "trailing",
    val lineHeight: Float = 1.45f,
    val bgColor: String = "#F2F3F7",
    val borderColor: String = "#00000000",
    val textColor: String = "#1E2D45",
    val tailColor: String = "#F2F3F7",
    val selfBgColor: String = "#0EC8A9",
    val selfTextColor: String = "#FFFFFF",
    val selfBorderColor: String = "#00000000",
    val glassEnabled: Boolean = false,
    val glassBlurDp: Float = 18f,
    val glassOpacity: Float = 0.72f,
    val imageEnabled: Boolean = false,
    val imageUrl: String = "",
    val imageScaleMode: String = "fill",
    val imageTintOpacity: Float = 0f
) {
    companion object {
        fun fromJson(o: JSONObject?): BubbleSection {
            val d = BubbleSection()
            if (o == null) return d
            val colors = o.optJSONObject("colors")
            val glass = o.optJSONObject("glass")
            val image = o.optJSONObject("image")
            return BubbleSection(
                radiusDp = o.optDouble("radius", d.radiusDp.toDouble()).toFloat(),
                paddingVDp = o.optDouble("paddingV", d.paddingVDp.toDouble()).toFloat(),
                paddingHDp = o.optDouble("paddingH", d.paddingHDp.toDouble()).toFloat(),
                maxWidthRatio = o.optDouble("maxWidthRatio", d.maxWidthRatio.toDouble()).toFloat(),
                align = o.optString("align", d.align),
                lineHeight = o.optDouble("lineHeight", d.lineHeight.toDouble()).toFloat(),
                bgColor = colors?.optString("bg", d.bgColor) ?: d.bgColor,
                borderColor = colors?.optString("border", d.borderColor) ?: d.borderColor,
                textColor = colors?.optString("text", d.textColor) ?: d.textColor,
                tailColor = colors?.optString("tail", d.tailColor) ?: d.tailColor,
                selfBgColor = colors?.optString("selfBg", d.selfBgColor) ?: d.selfBgColor,
                selfTextColor = colors?.optString("selfText", d.selfTextColor) ?: d.selfTextColor,
                selfBorderColor = colors?.optString("selfBorder", d.selfBorderColor) ?: d.selfBorderColor,
                glassEnabled = glass?.optBoolean("enabled", d.glassEnabled) ?: d.glassEnabled,
                glassBlurDp = glass?.optDouble("blur", d.glassBlurDp.toDouble())?.toFloat() ?: d.glassBlurDp,
                glassOpacity = glass?.optDouble("opacity", d.glassOpacity.toDouble())?.toFloat() ?: d.glassOpacity,
                imageEnabled = image?.optBoolean("enabled", d.imageEnabled) ?: d.imageEnabled,
                imageUrl = image?.optString("url", d.imageUrl) ?: d.imageUrl,
                imageScaleMode = image?.optString("scaleMode", d.imageScaleMode) ?: d.imageScaleMode,
                imageTintOpacity = image?.optDouble("tintOpacity", d.imageTintOpacity.toDouble())?.toFloat() ?: d.imageTintOpacity
            )
        }
    }
}

/** 弹簧参数（damping / stiffness / durationMs）。*/
data class SpringSection(
    val damping: Float = 0.60f,
    val stiffness: Float = 180f,
    val durationMs: Int = 0
) {
    companion object {
        fun fromJson(o: JSONObject?, d: SpringSection = SpringSection()): SpringSection {
            if (o == null) return d
            return SpringSection(
                damping = o.optDouble("damping", d.damping.toDouble()).toFloat(),
                stiffness = o.optDouble("stiffness", d.stiffness.toDouble()).toFloat(),
                durationMs = o.optInt("durationMs", d.durationMs)
            )
        }
    }
}

data class MotionSection(
    val dockSpring: SpringSection = SpringSection(0.60f, 180f),
    val sheetSpring: SpringSection = SpringSection(0.78f, 210f, 320)
) {
    companion object {
        fun fromJson(o: JSONObject?): MotionSection {
            val d = MotionSection()
            if (o == null) return d
            return MotionSection(
                dockSpring = SpringSection.fromJson(o.optJSONObject("dockSpring"), d.dockSpring),
                sheetSpring = SpringSection.fromJson(o.optJSONObject("sheetSpring"), d.sheetSpring)
            )
        }
    }
}

data class DockSection(
    val cornerDp: Float = 26f,
    val heightDp: Float = 64f,
    val safeBottomDp: Float = 8f,
    val glassBlurDp: Float = 22f,
    val glassOpacity: Float = 0.68f,
    val glassStrokeColor: String = "#FFFFFF33",
    val glassHighlightColor: String = "#FFFFFF5C",
    val pressScale: Float = 0.94f,
    val pressDamping: Float = 0.62f,
    val pressStiffness: Float = 320f,
    val selectedScale: Float = 1.08f,
    val selectedDamping: Float = 0.55f,
    val selectedStiffness: Float = 260f
) {
    companion object {
        fun fromJson(o: JSONObject?): DockSection {
            val d = DockSection()
            if (o == null) return d
            val glass = o.optJSONObject("glass")
            val press = o.optJSONObject("press")
            val selected = o.optJSONObject("selected")
            return DockSection(
                cornerDp = o.optDouble("corner", d.cornerDp.toDouble()).toFloat(),
                heightDp = o.optDouble("height", d.heightDp.toDouble()).toFloat(),
                safeBottomDp = o.optDouble("safeBottom", d.safeBottomDp.toDouble()).toFloat(),
                glassBlurDp = glass?.optDouble("blur", d.glassBlurDp.toDouble())?.toFloat() ?: d.glassBlurDp,
                glassOpacity = glass?.optDouble("opacity", d.glassOpacity.toDouble())?.toFloat() ?: d.glassOpacity,
                glassStrokeColor = glass?.optString("stroke", d.glassStrokeColor) ?: d.glassStrokeColor,
                glassHighlightColor = glass?.optString("highlight", d.glassHighlightColor) ?: d.glassHighlightColor,
                pressScale = press?.optDouble("scale", d.pressScale.toDouble())?.toFloat() ?: d.pressScale,
                pressDamping = press?.optDouble("damping", d.pressDamping.toDouble())?.toFloat() ?: d.pressDamping,
                pressStiffness = press?.optDouble("stiffness", d.pressStiffness.toDouble())?.toFloat() ?: d.pressStiffness,
                selectedScale = selected?.optDouble("scale", d.selectedScale.toDouble())?.toFloat() ?: d.selectedScale,
                selectedDamping = selected?.optDouble("damping", d.selectedDamping.toDouble())?.toFloat() ?: d.selectedDamping,
                selectedStiffness = selected?.optDouble("stiffness", d.selectedStiffness.toDouble())?.toFloat() ?: d.selectedStiffness
            )
        }
    }
}

data class BackSection(
    val style: String = "capsule",
    val heightDp: Float = 36f,
    val cornerDp: Float = 18f,
    val paddingHDp: Float = 12f,
    val iconSizeDp: Float = 16f,
    val titleMaxWidthDp: Float = 180f,
    val glassBlurDp: Float = 16f,
    val glassOpacity: Float = 0.62f,
    val glassStrokeColor: String = "#FFFFFF2E",
    val gestureEnabled: Boolean = true,
    val edgeWidthDp: Float = 24f
) {
    companion object {
        fun fromJson(o: JSONObject?): BackSection {
            val d = BackSection()
            if (o == null) return d
            val glass = o.optJSONObject("glass")
            val gesture = o.optJSONObject("gesture")
            return BackSection(
                style = o.optString("style", d.style),
                heightDp = o.optDouble("height", d.heightDp.toDouble()).toFloat(),
                cornerDp = o.optDouble("corner", d.cornerDp.toDouble()).toFloat(),
                paddingHDp = o.optDouble("paddingH", d.paddingHDp.toDouble()).toFloat(),
                iconSizeDp = o.optDouble("iconSize", d.iconSizeDp.toDouble()).toFloat(),
                titleMaxWidthDp = o.optDouble("titleMaxWidth", d.titleMaxWidthDp.toDouble()).toFloat(),
                glassBlurDp = glass?.optDouble("blur", d.glassBlurDp.toDouble())?.toFloat() ?: d.glassBlurDp,
                glassOpacity = glass?.optDouble("opacity", d.glassOpacity.toDouble())?.toFloat() ?: d.glassOpacity,
                glassStrokeColor = glass?.optString("stroke", d.glassStrokeColor) ?: d.glassStrokeColor,
                gestureEnabled = gesture?.optBoolean("enabled", d.gestureEnabled) ?: d.gestureEnabled,
                edgeWidthDp = gesture?.optDouble("edgeWidth", d.edgeWidthDp.toDouble())?.toFloat() ?: d.edgeWidthDp
            )
        }
    }
}

data class TransitionItem(
    val type: String = "slideUp",
    val durationMs: Int = 300,
    val damping: Float = 0.86f,
    val stiffness: Float = 220f
) {
    companion object {
        fun fromJson(o: JSONObject?, d: TransitionItem = TransitionItem()): TransitionItem {
            if (o == null) return d
            return TransitionItem(
                type = o.optString("type", d.type),
                durationMs = o.optInt("durationMs", d.durationMs),
                damping = o.optDouble("damping", d.damping.toDouble()).toFloat(),
                stiffness = o.optDouble("stiffness", d.stiffness.toDouble()).toFloat()
            )
        }
    }
}

data class FadeSection(
    val durationMs: Int = 180,
    val from: Float = 0f,
    val to: Float = 1f
) {
    companion object {
        fun fromJson(o: JSONObject?, d: FadeSection = FadeSection()): FadeSection {
            if (o == null) return d
            return FadeSection(
                durationMs = o.optInt("durationMs", d.durationMs),
                from = o.optDouble("from", d.from.toDouble()).toFloat(),
                to = o.optDouble("to", d.to.toDouble()).toFloat()
            )
        }
    }
}

data class TransitionSection(
    val push: TransitionItem = TransitionItem("slideUp", 300, 0.86f, 220f),
    val pop: TransitionItem = TransitionItem("slideDown", 240, 0.90f, 240f),
    val sheet: TransitionItem = TransitionItem("slideUp", 320, 0.78f, 210f),
    val fadeContent: FadeSection = FadeSection(180, 0f, 1f)
) {
    companion object {
        fun fromJson(o: JSONObject?): TransitionSection {
            val d = TransitionSection()
            if (o == null) return d
            return TransitionSection(
                push = TransitionItem.fromJson(o.optJSONObject("push"), d.push),
                pop = TransitionItem.fromJson(o.optJSONObject("pop"), d.pop),
                sheet = TransitionItem.fromJson(o.optJSONObject("sheet"), d.sheet),
                fadeContent = FadeSection.fromJson(o.optJSONObject("fadeContent"), d.fadeContent)
            )
        }
    }
}

data class BubbleTheme(
    val version: Int = 1,
    val source: String = "default",
    val bubble: BubbleSection = BubbleSection(),
    val motion: MotionSection = MotionSection(),
    val dock: DockSection = DockSection(),
    val back: BackSection = BackSection(),
    val transition: TransitionSection = TransitionSection()
) {
    companion object {
        /** 断网 / 接口未上线 / 解析失败时的本地兜底（与后端 BUBBLE_DEFAULT 一致）。 */
        val Default = BubbleTheme()

        fun fromJson(text: String?): BubbleTheme? {
            if (text.isNullOrBlank()) return null
            return try {
                val o = JSONObject(text)
                val root = o.optJSONObject("data") ?: o
                BubbleTheme(
                    version = root.optInt("version", 1),
                    source = root.optString("source", "default"),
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
