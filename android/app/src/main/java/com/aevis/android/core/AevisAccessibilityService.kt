package com.aevis.android.core

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Path
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.content.Intent

/**
 * Aevis 无障碍服务（2026-12-05，1.1.118）—— AI 操控手机的执行层。
 *
 * ## 为什么要有它
 * 「AI 操控手机」不是靠 root / 注入，而是用系统给的正规通道：
 * 用户在系统设置里**手动**打开 Aevis 的无障碍权限后，我们才能
 * 点击、滑动、返回、输入文字。**服务本身不做任何自动操作**，
 * 只有用户在聊天里让 AI 动手（且开关打开）时才会被调用一次。
 *
 * ## 支持的原子动作（全部走无障碍 API）
 * - [tap] / [swipe]：`dispatchGesture`
 * - [back] / [home] / [recents]：`performGlobalAction`
 * - [type]：焦点节点的 `ACTION_SET_TEXT`
 * - [lock]：`GLOBAL_ACTION_LOCK_SCREEN`（API 28+）
 * - [readScreen]：当前窗口可见文本（截断 2000 字）
 *
 * ## 硬规矩
 * 1. **必须用户手动授权**：这里没有「自动开启」的代码路径，`Settings.ACTION_ACCESSIBILITY_SETTINGS`
 *    只是把人送到系统设置页，勾不勾由用户决定。
 * 2. **动作必须有可见提示**：调用方（聊天页）会显示「正在替你操作」的状态条；
 *    悬浮锁屏则常驻一个悬浮球 —— 不允许静默操控。
 */
class AevisAccessibilityService : AccessibilityService() {

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // 2026-12-19：只处理「锁 App」—— 别的什么都不做（只认窗口切换，不做常驻监听）。
        if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg == packageName) return
        val locked = AppLock.isLocked(applicationContext, pkg) ?: return
        // 先把被锁 App 退回桌面，再弹「接管」悬浮窗（同一时间只弹一次）
        if (System.currentTimeMillis() - AppLockOverlay.lastShownAt < 900L) return
        runCatching { performGlobalAction(GLOBAL_ACTION_HOME) }
        AppLockOverlay.show(this, locked)
        // 2026-12-19：接管台词每次让 AI 现写（用户：「那些都是每次让 AI 写好了的」）
        val who = locked.name.ifBlank { "TA" }
        Thread {
            runCatching {
                val sys = "你是$who，刚刚「接管」了被锁的应用。用户想打开一个被你锁住的 App。" +
                    "用一句带点小得意、半开玩笑的中文让他回去，不超过 30 字，不要解释、不要 markdown。"
                val line = com.aevis.android.data.Api.chat(
                    com.aevis.android.core.ModelPrefs.current(),
                    listOf(com.aevis.android.data.Api.Msg("user", "我又想打开那个被锁的 App 了。")), sys,
                    allowTools = false, ctxLimit = 12
                )
                if (!line.isNullOrBlank()) AppLockOverlay.setMessage(line.trim())
            }
        }.start()
    }

    override fun onInterrupt() {}

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        AppLockOverlay.hide()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        instance = null
        AppLockOverlay.hide()
        super.onDestroy()
    }

    // ---------------- 动作实现 ----------------

    /** 点击 (x, y)。坐标是屏幕像素。*/
    fun tap(x: Float, y: Float, done: (Boolean) -> Unit) {
        val p = Path().apply { moveTo(x, y) }
        val g = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(p, 0L, 60L))
            .build()
        done(dispatchGesture(g, null, null))
    }

    /** 从 (x1,y1) 滑到 (x2,y2)，时长 [durationMs]。*/
    fun swipe(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long, done: (Boolean) -> Unit) {
        val p = Path().apply {
            moveTo(x1, y1)
            lineTo(x2, y2)
        }
        val g = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(p, 0L, durationMs.coerceIn(60L, 3000L)))
            .build()
        done(dispatchGesture(g, null, null))
    }

    fun global(action: Int): Boolean = performGlobalAction(action)

    /**
     * 往当前焦点输入框写字。
     * 先找 `FOCUS_INPUT` 的焦点节点；找不到再退一步找第一个可编辑节点
     * （很多 App 的输入框不主动抢焦点，只认焦点会经常失败）。
     * 两个都找不到 → 返回失败原因，让模型自己决定下一步。
     */
    fun type(text: String): Pair<Boolean, String> {
        val root = rootInActiveWindow ?: return false to "读不到当前窗口"
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        val target = focused?.takeIf { it.isEditable } ?: findEditable(root)
        if (target == null) return false to "当前没有可输入的焦点"
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        val ok = target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
        return if (ok) true to "已输入" else false to "这个输入框不接受写入"
    }

    private fun findEditable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.isEditable && node.isVisibleToUser) return node
        for (i in 0 until node.childCount) {
            val c = runCatching { node.getChild(i) }.getOrNull() ?: continue
            findEditable(c)?.let { return it }
        }
        return null
    }

    /** 当前窗口可见文本（最多 2000 字）。*/
    fun readScreen(): String {
        val sb = StringBuilder()
        val root = rootInActiveWindow
        if (root == null) return ""
        walk(root, sb, 0)
        val s = sb.toString().trim()
        return if (s.length > 2000) s.substring(0, 2000) + "…" else s
    }

    private fun walk(n: AccessibilityNodeInfo?, sb: StringBuilder, depth: Int) {
        if (n == null || depth > 40 || sb.length > 2400) return
        if (n.isVisibleToUser) {
            n.text?.toString()?.trim()?.let { if (it.isNotEmpty()) sb.append(it).append('\n') }
            n.contentDescription?.toString()?.trim()?.let {
                if (it.isNotEmpty()) sb.append(it).append('\n')
            }
        }
        for (i in 0 until n.childCount) {
            walk(runCatching { n.getChild(i) }.getOrNull(), sb, depth + 1)
            if (sb.length > 2400) return
        }
    }

    companion object {
        /** 当前连着的实例（`null` = 用户没开 / 被系统回收）。*/
        @Volatile
        var instance: AevisAccessibilityService? = null

        /** 服务是否真的连着（开关打开且系统没回收）。*/
        fun isConnected(): Boolean = instance != null

        /**
         * 系统设置里这一项是否已勾选（读 `Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES`）。
         * **只用于显示状态**，不用于偷偷开启。
         * 注意：勾了但进程刚被杀时 [isConnected] 仍是 false —— 判断「现在能不能动」用 [isConnected]。
         */
        fun enabledInSettings(ctx: Context): Boolean = runCatching {
            val raw = Settings.Secure.getString(
                ctx.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ).orEmpty()
            raw.contains(ctx.packageName, ignoreCase = true) &&
                    raw.contains("AevisAccessibilityService", ignoreCase = true)
        }.getOrDefault(false)

        /** 把用户送到系统无障碍设置页（**用户自己勾**，我们不代劳）。*/
        fun openSettings(ctx: Context) {
            runCatching {
                ctx.startActivity(
                    Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }
        }
    }
}
