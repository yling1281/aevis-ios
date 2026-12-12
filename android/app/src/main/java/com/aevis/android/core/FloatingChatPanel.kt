package com.aevis.android.core

import android.app.Service
import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import com.aevis.android.data.Api

/**
 * 悬浮聊天窗（2026-12-05，1.1.118 追加需求）。
 *
 * ## 是什么
 * 悬浮球**点一下**就展开这个窗：一个约「屏宽 80% × 屏高 40%」的小聊天面板，
 * 上面是最近 10 条消息，下面一个输入框 + 发送。回复直接落进**同一个会话**
 * （`Api.saveConv(pid, …)`），所以回到 App 里接着聊能看到这些消息，不是孤岛。
 *
 * ## 为什么不用 Compose
 * 这是 Service 里的悬浮 View，没有 Activity / LifecycleOwner，套 ComposeView 要自己造
 * Lifecycle 和 ViewTreeOwner，出错面太大。这里全用原生 View，行为可控。
 *
 * ## 复用哪些东西
 * - 接口：`Api.chat()`（`/v1/llm/chat`，已带 `output_style`，token 走现有登录态）
 * - 会话：`Api.loadConv / saveConv`（和聊天页同一份 prefs）
 * - 人设：`LocalPersonaStore.find(pid)`（system prompt 与聊天页同口径）
 *
 * ## 流式
 * 安卓端本来就没有流式通道（`Api.chat` 一直 `stream=false`），这里也不另造一套 ——
 * 发送后先立刻把「你」这条上屏，再显示「正在回复…」，拿到结果整段替换。
 * 用户能明确看到「发出去了 / 在等 / 回上来了」三个阶段，不会像卡死。
 */
internal class FloatingChatPanel(
    private val svc: Service,
    private val wm: WindowManager,
    private val onClose: () -> Unit
) {

    private val main = Handler(Looper.getMainLooper())

    private var root: View? = null
    private var lp: WindowManager.LayoutParams? = null
    private var listBox: LinearLayout? = null
    private var scroller: ScrollView? = null
    private var input: EditText? = null
    private var sendBtn: TextView? = null

    /** 面板宽度（px），气泡最大宽度按它算。*/
    private var panelW = 0

    @Volatile
    private var sending = false

    val isShowing: Boolean get() = root != null

    // ---------------- 显示 / 隐藏 ----------------

    fun show() {
        if (root != null) return
        val dm = svc.resources.displayMetrics
        panelW = (dm.widthPixels * 0.8f).toInt()
        val h = (dm.heightPixels * 0.4f).toInt()

        val card = LinearLayout(svc).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                cornerRadius = dp(18).toFloat()
                setColor(0xFAFFFFFF.toInt())
                setStroke(dp(1), 0x14000000)
            }
            // 面板整体也能拖（只有标题栏会真正拖动，见 attachDrag）
            clipToPadding = false
        }

        // ---- 标题栏 ----
        val title = TextView(svc).apply {
            text = "聊天"
            textSize = 14f
            setTextColor(0xFF222327.toInt())
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val close = TextView(svc).apply {
            text = "×"
            textSize = 20f
            gravity = Gravity.CENTER
            setTextColor(0xFF6B6B75.toInt())
            setPadding(dp(10), 0, dp(4), dp(2))
            setOnClickListener { hide() }
        }
        val header = LinearLayout(svc).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), dp(10), dp(8), dp(8))
            addView(title, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(close, LinearLayout.LayoutParams(dp(34), dp(30)))
        }

        // ---- 消息区 ----
        val list = LinearLayout(svc).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(10), dp(4), dp(10), dp(6))
        }
        val scroll = ScrollView(svc).apply {
            isFillViewport = true
            addView(list, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT
            ))
        }

        // ---- 输入区 ----
        val edit = EditText(svc).apply {
            hint = "说点什么…"
            textSize = 14f
            maxLines = 3
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            imeOptions = EditorInfo.IME_ACTION_SEND
            setTextColor(0xFF222327.toInt())
            setHintTextColor(0xFF9A9AA4.toInt())
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xFFF1F0F7.toInt())
            }
            setPadding(dp(12), dp(8), dp(12), dp(8))
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEND) {
                    send(); true
                } else false
            }
        }
        val send = TextView(svc).apply {
            text = "发送"
            textSize = 13.5f
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xFF7C6BD6.toInt())
            }
            setPadding(dp(14), dp(9), dp(14), dp(9))
            setOnClickListener { send() }
        }
        val inputRow = LinearLayout(svc).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(4), dp(10), dp(10))
            addView(edit, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(send, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { leftMargin = dp(8) })
        }

        card.addView(header, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ))
        card.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f
        ))
        card.addView(inputRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ))

        val params = WindowManager.LayoutParams(
            panelW, h,
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O)
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE,
            // 可获焦（否则输入框弹不出键盘）；但点面板外面的事件照常落到下面 App
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                    WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = (dm.widthPixels - panelW) / 2
            y = (dm.heightPixels * 0.22f).toInt()
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_PAN
        }

        attachDrag(header, card, params)
        // 点面板外面就收起（和 iOS 的浮窗手感一致）
        card.setOnTouchListener { _, e ->
            if (e.action == MotionEvent.ACTION_OUTSIDE) {
                hide(); true
            } else false
        }

        runCatching { wm.addView(card, params) }.onFailure {
            toast("悬浮窗加不上，检查悬浮窗权限")
            return
        }

        root = card
        lp = params
        listBox = list
        scroller = scroll
        input = edit
        sendBtn = send

        render()
    }

    fun hide() {
        root?.let { runCatching { wm.removeView(it) } }
        root = null
        lp = null
        listBox = null
        scroller = null
        input = null
        sendBtn = null
        onClose()
    }

    /** 外部把整个面板拆掉（服务要停时）。*/
    fun destroy() {
        runCatching { root?.let { wm.removeView(it) } }
        root = null
    }

    // ---------------- 拖动 ----------------

    private fun attachDrag(handle: View, card: View, params: WindowManager.LayoutParams) {
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        handle.setOnTouchListener { _, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY
                    startX = params.x; startY = params.y
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    params.x = startX + (e.rawX - downX).toInt()
                    params.y = startY + (e.rawY - downY).toInt()
                    runCatching { wm.updateViewLayout(card, params) }
                    true
                }
                else -> false
            }
        }
    }

    // ---------------- 渲染 ----------------

    /** 重画消息区：只显示最近 10 条 + 发送中的状态行。*/
    private fun render() {
        val box = listBox ?: return
        box.removeAllViews()
        val pid = OverlayChat.currentPid()
        if (pid.isBlank()) {
            box.addView(hintRow("还没有会话。先在 Aevis 里挑一个角色聊两句，这里就能接着聊。"))
            return
        }
        val conv = runCatching { Api.loadConv(pid) }.getOrDefault(emptyList())
        if (conv.isEmpty()) {
            box.addView(hintRow("这个会话还是空的，说第一句吧。"))
        }
        conv.takeLast(10).forEach { m ->
            val mine = m.role == "user"
            val text = if (m.img.isNotEmpty()) "[表情]" else m.content
            if (text.isBlank()) return@forEach
            box.addView(bubble(text, mine))
        }
        if (sending) box.addView(hintRow("正在回复…"))
        // 贴底
        main.post { scroller?.fullScroll(View.FOCUS_DOWN) }
    }

    private fun bubble(text: String, mine: Boolean): View {
        val tv = TextView(svc).apply {
            this.text = text
            textSize = 13.5f
            setTextColor(if (mine) Color.WHITE else 0xFF222327.toInt())
            setPadding(dp(11), dp(8), dp(11), dp(8))
            background = GradientDrawable().apply {
                cornerRadius = dp(13).toFloat()
                setColor(if (mine) 0xFF7C6BD6.toInt() else 0xFFF1F0F7.toInt())
            }
        }
        return FrameLayout(svc).apply {
            // ⚠️ 父容器是 LinearLayout，这里必须用 LinearLayout.LayoutParams：
            // 用 FrameLayout 的会被 generateLayoutParams 复制掉 gravity，气泡就全变左对齐了。
            val wrap = LinearLayout.LayoutParams(
                (panelW * 0.78f).toInt(),
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                gravity = if (mine) Gravity.END else Gravity.START
                topMargin = dp(5)
                bottomMargin = dp(5)
            }
            addView(tv, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT
            ).apply { gravity = if (mine) Gravity.END else Gravity.START })
            layoutParams = wrap
        }
    }

    private fun hintRow(text: String): View = TextView(svc).apply {
        this.text = text
        textSize = 12f
        setTextColor(0xFF8A8A94.toInt())
        setPadding(dp(6), dp(8), dp(6), dp(8))
    }

    // ---------------- 发送 ----------------

    private fun send() {
        if (sending) return
        val text = input?.text?.toString()?.trim().orEmpty()
        if (text.isEmpty()) return
        val pid = OverlayChat.currentPid()
        if (pid.isBlank()) {
            toast("先去 Aevis 里挑个角色聊两句")
            return
        }
        input?.setText("")
        sending = true
        sendBtn?.alpha = 0.5f

        // 先上屏 + 落盘（用户马上能看到自己那句）
        val conv = runCatching { Api.loadConv(pid) }.getOrDefault(emptyList()).toMutableList()
        conv.add(Api.Msg("user", text))
        runCatching { Api.saveConvFromOverlay(pid, conv) }
        render()

        Thread {
            val sys = buildSystem(pid)
            val reply = runCatching {
                // allowTools 默认 false：悬浮窗不做无障碍操控，避免用户在别的 App 里被「代点」
                Api.chat(MODEL, conv.takeLast(20), sys)
            }.getOrNull()
            main.post {
                sending = false
                sendBtn?.alpha = 1f
                if (reply.isNullOrBlank()) {
                    toast(Api.lastChatError.ifBlank { "没发出去，稍后再试" })
                } else {
                    val clean = stripStatus(reply)
                    val next = runCatching { Api.loadConv(pid) }
                        .getOrDefault(emptyList()).toMutableList()
                    next.add(Api.Msg("assistant", clean))
                    runCatching { Api.saveConvFromOverlay(pid, next) }
                }
                render()
            }
        }.start()
    }

    /**
     * system prompt：和聊天页同口径（名字 + 人设 + 模式 + 状态标记），
     * 但**不塞**环境三件套和上下文窗口设置 —— 悬浮窗是短对话，越简单越稳。
     */
    private fun buildSystem(pid: String): String = buildString {
        val p = runCatching { LocalPersonaStore.find(pid) }.getOrNull()
        val name = p?.name.orEmpty()
        if (name.isNotBlank()) appendLine("你叫$name。")
        val pText = p?.persona.orEmpty()
        // 2026-12-12：人设正文**无上限**（跟聊天页同一口径），这里也不截断
        if (pText.isNotBlank()) appendLine("你的人设：" + pText)
        if (ChatPrefs.chatMode == 1) {
            appendLine("【内心 OS 模式】这一轮只写一段内心独白，200-600 字；可以用括号写动作神态；不分条、不加小标题。")
        } else {
            appendLine("【微信聊天模式】每条不超过 15 字；一次发 3-5 条；每条之间用换行分开；不要用括号写动作。")
        }
        appendLine("【状态标记】回复最后单独一行输出 [[状态]]两到六个字，用户看不到。")
    }

    private fun stripStatus(reply: String): String =
        reply.replace(Regex("\\[\\[状态\\]\\].*"), "").trim()

    // ---------------- 小工具 ----------------

    private fun dp(v: Int): Int = (v * svc.resources.displayMetrics.density).toInt()

    private fun toast(s: String) {
        runCatching { Toast.makeText(svc, s, Toast.LENGTH_SHORT).show() }
    }

    companion object {
        /** 和聊天页写死的同一个模型（那边也是 `deepseek-flash`）。*/
        private const val MODEL = "deepseek-flash"
    }
}

/**
 * 悬浮窗要「和 App 里是同一个会话」—— 这里记着**最近打开过的聊天 pid**，
 * 聊天页进入时写一次；没有记录就退回「最近有消息的那个会话」。
 */
object OverlayChat {

    @Volatile
    var lastPid: String = ""

    /** 当前该往哪个会话写。空串 = 一个会话都没有（悬浮窗会提示先去聊两句）。*/
    fun currentPid(): String {
        if (lastPid.isNotBlank() && runCatching { Api.loadConv(lastPid).isNotEmpty() }
                .getOrDefault(false)
        ) return lastPid
        return runCatching {
            Api.allConvPids().maxByOrNull { Api.convAt(it) }.orEmpty()
        }.getOrDefault("")
    }
}
