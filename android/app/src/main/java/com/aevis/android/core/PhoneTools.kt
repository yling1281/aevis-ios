package com.aevis.android.core

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.aevis.android.data.Api
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * 聊天 → 手机动作的桥（2026-12-05，1.1.118；build289 补齐锁手机 / 锁 APP）。
 *
 * ## 数据流
 * ```text
 * 用户「把抖音锁了 / 锁手机」
 *   → Api.chat() 带上 tools（仅当 ChatPrefs.aiControl &&（无障碍已连接 或 设备管理员已授权））
 *   → 模型回 choices[0].message.tool_calls
 *   → PhoneTools.exec(name, args)   ← 本文件
 *   → 结果作为 role:"tool" 消息回传，再请求下一轮（最多 5 轮）
 * ```
 *
 * ## 权限链（全部由用户在「设置 → 锁 APP / 设置」手动授权一次）
 * - 锁 APP：AI 操控开关 + 无障碍服务（拦截打开、退回桌面、弹接管窗）；
 *   锁定后立刻为该 App 单独生成一句台词落盘，接管窗显示该 App 自己的图标和名字。
 * - 锁手机：优先设备管理员 `PhoneLocker.lock(ctx)`（lockNow），无障碍 `GLOBAL_ACTION_LOCK_SCREEN` 兜底。
 *
 * ## 线程
 * `dispatchGesture` 必须在主线程调，而 `Api.chat()` 跑在 IO 线程，
 * 所以每个动作都 post 到主线程 + `CountDownLatch` 等结果（最多 2.5 秒）。
 */
object PhoneTools {

    /** 工具名 → 一句话描述（写进请求体 `tools`，模型靠它决定调哪个）。*/
    private val DESCS = linkedMapOf(
        "tap" to "点击屏幕上的一个坐标（像素）",
        "swipe" to "从一点滑动到另一点，duration 是毫秒",
        "back" to "按返回键（上一页）",
        "home" to "回到桌面",
        "recents" to "打开最近任务",
        "type" to "往当前输入框输入文字（会覆盖原有内容）",
        "lock" to "锁手机整机屏幕（立刻灭屏锁屏）。只有用户明确说「锁手机 / 锁屏 / 把手机锁了 / 把屏幕锁了」时才用这个；用户说「锁微信 / 锁抖音 / 锁住某个 App」是锁 App，绝对不能用这个，必须用 lock_app",
        "lock_app" to "锁住某个 App（不是锁手机）：把该 App 加入拦截名单并为它单独写一句接管台词，之后打开它会被拦回桌面并显示该 App 自己的图标、名称和那句台词。用户说「锁微信 / 锁住 xx / 把 xx 锁了 / 不许再打开 xx」时必须调用本工具（name 传 App 名称如 微信、抖音、QQ，或包名），不要用 lock、不要只口头回复",
        "unlock_app" to "按名称或包名解除某个 App 的锁定，让它恢复可以正常打开",
        "read_screen" to "读取当前屏幕上的文字，用来判断下一步",
        "mihome_cloud_devices" to "列出用户米家账号下的云端设备（名称、在线状态、型号、家庭）。用户问「米家有啥设备 / 家里哪些设备在线」时先调这个。",
        "mihome_cloud_get" to "读取米家设备的一个属性（MIoT 属性 siid/piid）。属性编号因型号而异；不确定编号时先用 mihome_cloud_devices 看型号并向用户确认。",
        "mihome_cloud_set" to "写入米家设备的一个属性（MIoT siid/piid/value），会真实改变设备状态（如开关、亮度、温度）。只在用户明确要求操作设备时调用。",
        "mihome_cloud_action" to "对米家设备执行一个动作（MIoT siid/aiid，input 为参数数组，可空）。只在用户明确要求时调用。",
        "get_health_summary" to "读取用户手机上 Health Connect 的本机健康摘要（只读）：今日步数、距离、活动消耗，最近一次心率、最近静息心率、过去 24 小时睡眠时长、最近一次运动。用户问「我今天走了多少步 / 我睡得怎么样 / 心率多少 / 最近运动」时调用。只返回真实读到的数据；缺失就如实说没读到，不要编造数字，不要做医疗诊断。",
        "get_health_workouts" to "读取用户手机上 Health Connect 近 N 天的运动记录（只读，最多 50 条，N 默认 7、范围 1–90）。用户问「我最近运动记录 / 这周锻炼了几次」时调用。没有记录就如实说没有，不要编造。"
    )

    /**
     * 参数表：`name → listOf(参数名, 类型, 是否必填, 说明)`。
     * 只用于拼 JSON Schema，别在这里写业务逻辑。
     */
    private val PARAMS: Map<String, List<Triple<String, String, Boolean>>> = mapOf(
        "tap" to listOf(Triple("x", "integer", true), Triple("y", "integer", true)),
        "swipe" to listOf(
            Triple("x1", "integer", true), Triple("y1", "integer", true),
            Triple("x2", "integer", true), Triple("y2", "integer", true),
            Triple("duration", "integer", false)
        ),
        "type" to listOf(Triple("text", "string", true)),
        "lock_app" to listOf(Triple("name", "string", true)),
        "unlock_app" to listOf(Triple("name", "string", true)),
        "mihome_cloud_devices" to emptyList(),
        "mihome_cloud_get" to listOf(Triple("device", "string", true), Triple("siid", "integer", true), Triple("piid", "integer", true)),
        "mihome_cloud_set" to listOf(Triple("device", "string", true), Triple("siid", "integer", true), Triple("piid", "integer", true), Triple("value", "string", true)),
        "mihome_cloud_action" to listOf(Triple("device", "string", true), Triple("siid", "integer", true), Triple("aiid", "integer", true), Triple("input", "string", false)),
        "get_health_summary" to emptyList(),
        "get_health_workouts" to listOf(Triple("days", "integer", false))
    )

    /**
     * 现在能不能动手：开关开 +（无障碍已连接 **或** 设备管理员已授权）。
     *
     * build289：锁屏走设备管理员 `PhoneLocker.lock`（不需要无障碍），
     * 锁 APP / 解锁 APP 只是写 `AppLock` 锁定名单（也不需要无障碍），
     * 所以只要其中任一授权到位，就把工具表下发给模型。
     */
    fun available(): Boolean =
        ChatPrefs.aiControl && (
            AevisAccessibilityService.isConnected() ||
                runCatching { PhoneLocker.canLock(ChatPrefs.appCtx) }.getOrDefault(false)
            )

    /** 拼 OpenAI 兼容的 `tools` 数组。*/
    fun spec(): JSONArray {
        val arr = JSONArray()
        for ((name, desc) in DESCS) {
            // 2.0.11：米家云端工具只在对米家登录且用户允许 AI 控制时下发；没登录/关了就不带，避免模型对着空气调。
            if (name.startsWith("mihome_cloud_")) {
                val ctx0 = runCatching { ChatPrefs.appCtx }.getOrNull() ?: continue
                if (!XiaomiCloud.isLoggedIn(ctx0) || !XiaomiCloud.aiControlEnabled(ctx0)) continue
            }
            // 2.0.12：健康数据工具只在 Health Connect 可用、用户已授权至少一项只读权限、且没在连接器里关掉 AI 开关时下发。
            if (name.startsWith("get_health_")) {
                val ctx0 = runCatching { ChatPrefs.appCtx }.getOrNull() ?: continue
                if (!HealthCenter.aiToolsReady(ctx0)) continue
            }
            val props = JSONObject()
            val required = JSONArray()
            PARAMS[name]?.forEach { (k, type, req) ->
                props.put(k, JSONObject().put("type", type))
                if (req) required.put(k)
            }
            val fn = JSONObject()
                .put("name", name)
                .put("description", desc)
                .put("parameters", JSONObject()
                    .put("type", "object")
                    .put("properties", props)
                    .put("required", required))
            arr.put(JSONObject().put("type", "function").put("function", fn))
        }
        return arr
    }

    /**
     * 执行一个工具调用。**阻塞**（最多 2.5 秒），返回给模型看的结果文本。
     * 失败也返回文本（不抛）—— 模型需要知道为什么失败才能换个做法。
     */
    fun exec(name: String, args: JSONObject): String {
        val svc = AevisAccessibilityService.instance
        val ctx: Context? = runCatching { ChatPrefs.appCtx }.getOrNull()
            ?: svc?.applicationContext
            ?: runCatching { Api.appCtx }.getOrNull()

        // ── 这三类不需要无障碍服务实例 ──────────────────────────────────
        // lock：设备管理员 PhoneLocker.lock(ctx)（lockNow），无障碍只做兜底；
        // lock_app / unlock_app：只读写 AppLock 锁定名单，随后由 AppLockOverlay 接管。
        when (name) {
            "lock" -> {
                val c = ctx ?: return "失败：拿不到应用上下文，无法锁屏"
                // 防呆（build290）：模型把「锁微信」误挑成 lock 且带了 App 名 → 按锁 App 处理，绝不锁整机屏
                val misnamed = args.optString("name").trim().ifBlank { args.optString("app").trim() }
                if (misnamed.isNotEmpty()) {
                    return lockApp(c, svc, misnamed)
                }
                // 关键（build290）：不在这里立刻 lockNow()。否则屏幕一黑，本轮还没发出去的
                // 第二次模型请求就在后台被网络限制/冻结，聊天页永远停在「正在输入…」。
                // 改成「挂起」：等这句话的回复真正显示出来，再由聊天页调 runPendingLock 锁屏。
                if (!PhoneLocker.canLock(c)) {
                    return "失败：需要授权设备管理员或无障碍才能锁手机。去 设置 → 锁 APP 开一次"
                }
                pendingLock.set(true)
                return "已安排好锁屏：回复发出去之后立刻锁屏。简短回用户一句话即可，不要再重复调用 lock"
            }

            "lock_app" -> {
                val want = args.optString("name").trim()
                if (want.isEmpty()) return "失败：lock_app 需要 name（App 名称或包名）"
                val c = ctx ?: return "失败：拿不到应用上下文，无法锁 APP"
                return lockApp(c, svc, want)
            }

            "unlock_app" -> {
                val want = args.optString("name").trim()
                if (want.isEmpty()) return "失败：unlock_app 需要 name（App 名称或包名）"
                val c = ctx ?: return "失败：拿不到应用上下文，无法解锁 APP"
                val pkg = findLauncherApp(c, want)?.first
                    ?: AppLock.all(c).firstOrNull {
                        it.pkg.equals(want, true) || it.name.contains(want, true)
                    }?.pkg
                val existing = pkg?.let { AppLock.isLocked(c, it) }
                return if (existing == null) "「$want」本来就没在锁定名单里"
                else {
                    AppLock.unlock(c, existing.pkg)
                    "已解除「${existing.name.ifBlank { existing.pkg }}」的锁定，现在可以正常打开了"
                }
            }
        }

        // ── 米家云端工具：不需要无障碍，联网同步执行 ────────────────────────
        if (name.startsWith("mihome_cloud_")) {
            val c = ctx ?: return "失败：拿不到应用上下文，无法访问米家云端"
            if (!XiaomiCloud.aiControlEnabled(c)) return "失败：用户已在连接器中心关闭了「允许 AI 控制米家设备」，请让用户到 设置 → 连接器中心 → 米家账号（云端） 里打开。"
            return when (name) {
                "mihome_cloud_devices" -> XiaomiCloud.toolDevices(c)
                "mihome_cloud_get" -> XiaomiCloud.toolGet(c, args.optString("device"), args.optInt("siid", -1), args.optInt("piid", -1))
                "mihome_cloud_set" -> XiaomiCloud.toolSet(c, args.optString("device"), args.optInt("siid", -1), args.optInt("piid", -1), args.opt("value"))
                "mihome_cloud_action" -> {
                    val raw = args.opt("input")
                    val arr = when (raw) {
                        is org.json.JSONArray -> (0 until raw.length()).map { raw.opt(it) as Any }
                        is String -> runCatching { org.json.JSONArray(raw) }.getOrNull()?.let { a -> (0 until a.length()).map { a.opt(it) as Any } } ?: emptyList()
                        else -> emptyList()
                    }
                    XiaomiCloud.toolAction(c, args.optString("device"), args.optInt("siid", -1), args.optInt("aiid", -1), arr)
                }
                else -> "失败：未知的米家工具"
            }
        }

        // ── 健康数据工具（2.0.12）：不依赖无障碍，只读本机 Health Connect ────────
        if (name.startsWith("get_health_")) {
            val c = ctx ?: return "失败：拿不到应用上下文，无法读取健康数据"
            if (!HealthCenter.aiControlEnabled(c)) return "失败：用户已在连接器中心关闭了「允许 AI 读取健康数据」，请让用户到 设置 → 连接器中心 → 健康数据 里打开。"
            return when (name) {
                "get_health_summary" -> HealthCenter.toolSummary(c)
                "get_health_workouts" -> HealthCenter.toolWorkouts(c, args.optInt("days", 7))
                else -> "失败：未知的健康数据工具"
            }
        }

        // ── 以下屏幕触控类工具才要求无障碍服务连着 ───────────────────────
        val service = svc ?: return "失败：无障碍服务没连上（用户没授权或已被系统回收）"
        return when (name) {
            "tap" -> {
                val x = args.optDouble("x", Double.NaN)
                val y = args.optDouble("y", Double.NaN)
                if (x.isNaN() || y.isNaN()) "失败：tap 需要 x / y"
                else if (onMain { cb -> service.tap(x.toFloat(), y.toFloat()) { cb(it) } })
                    "已点击 (${x.toInt()}, ${y.toInt()})"
                else "失败：点击没被系统接受"
            }

            "swipe" -> {
                val x1 = args.optDouble("x1", Double.NaN)
                val y1 = args.optDouble("y1", Double.NaN)
                val x2 = args.optDouble("x2", Double.NaN)
                val y2 = args.optDouble("y2", Double.NaN)
                if (x1.isNaN() || y1.isNaN() || x2.isNaN() || y2.isNaN())
                    "失败：swipe 需要 x1 / y1 / x2 / y2"
                else if (onMain { cb ->
                        service.swipe(
                            x1.toFloat(), y1.toFloat(), x2.toFloat(), y2.toFloat(),
                            args.optLong("duration", 300L)
                        ) { cb(it) }
                    }
                ) "已滑动"
                else "失败：滑动没被系统接受"
            }

            "back" -> if (onMainSync {
                service.global(AccessibilityService.GLOBAL_ACTION_BACK)
            }) "已返回" else "失败：返回键没生效"

            "home" -> if (onMainSync {
                service.global(AccessibilityService.GLOBAL_ACTION_HOME)
            }) "已回到桌面" else "失败：回桌面没生效"

            "recents" -> if (onMainSync {
                service.global(AccessibilityService.GLOBAL_ACTION_RECENTS)
            }) "已打开最近任务" else "失败：最近任务没生效"

            "type" -> {
                val text = args.optString("text")
                if (text.isEmpty()) "失败：type 需要 text"
                else {
                    var res: Pair<Boolean, String> = false to "超时"
                    onMainSync { res = service.type(text); true }
                    res.second
                }
            }

            "read_screen" -> {
                var text = ""
                onMainSync { text = service.readScreen(); true }
                if (text.isBlank()) "（当前屏幕没有可读文字）" else text
            }

            else -> "失败：没有这个工具（$name）"
        }
    }

    /**
     * 锁 App（不是锁手机）：写入锁定名单 + 后台为该 App 单独写一句接管台词。
     * 不依赖无障碍服务实例；没开无障碍时如实提示「拦不住」。
     */
    private fun lockApp(c: Context, svc: AevisAccessibilityService?, want: String): String {
        val hit = findLauncherApp(c, want)
            ?: return "失败：没找到叫「$want」的 App（可以换成它在桌面上显示的名字再试）"
        val (pkg, label) = hit
        // name 存被锁 App 自己的名字（不是角色名）；图标由 Overlay 实时从 PackageManager 取
        val locked = AppLock.Locked(pkg = pkg, name = label)
        AppLock.lock(c, locked)
        // 立刻后台为这个 App 单独写一句接管台词并落盘
        Thread {
            runCatching { AppLock.ensureLine(c, locked, force = true) }
        }.apply { isDaemon = true }.start()
        return "已把「$label」加入锁定名单，打开时会被接管（不是锁手机屏）；" +
            if (svc == null) "若还没开无障碍授权，去 设置 → 锁 APP 开一次，才能真正拦住打开。"
            else "正在为它单独写接管台词。"
    }

    /**
     * build290：挂起的锁屏请求。
     * `lock` 工具不再当场 `lockNow()`（否则屏幕一黑，回复请求就被后台掐了，一直「正在输入…」），
     * 而是在回复真正显示后由聊天页调 [runPendingLock] 执行。
     */
    private val pendingLock = java.util.concurrent.atomic.AtomicBoolean(false)

    /** 回复发完后真正执行锁屏。返回是否执行了。*/
    fun runPendingLock(ctx: Context?): Boolean {
        if (!pendingLock.compareAndSet(true, false)) return false
        val c = ctx ?: runCatching { ChatPrefs.appCtx }.getOrNull() ?: return false
        return runCatching {
            PhoneLocker.lock(c) ||
                (AevisAccessibilityService.instance?.let { PhoneLocker.lockWithService(it) } == true)
        }.getOrDefault(false)
    }

    /** 放弃挂起的锁屏（例如发送失败且用户已取消）。*/
    fun clearPendingLock() {
        pendingLock.set(false)
    }

    /** 按包名精确匹配或按名称模糊匹配已安装的桌面 App，返回 (pkg, label)。*/
    private fun findLauncherApp(ctx: Context, want: String): Pair<String, String>? {
        val pm = ctx.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = runCatching { pm.queryIntentActivities(intent, 0) }.getOrDefault(emptyList())
        return apps.firstOrNull { ri ->
            val pkg = ri.activityInfo.packageName
            pkg.equals(want, true) || ri.loadLabel(pm).toString().contains(want, true)
        }?.let { ri ->
            ri.activityInfo.packageName to ri.loadLabel(pm).toString()
        }
    }

    /** 把一段「函数调用」塞进对话，作为 `role:"tool"` 的消息。*/
    fun toolMessage(callId: String, content: String): JSONObject = JSONObject()
        .put("role", "tool")
        .put("tool_call_id", callId)
        .put("content", content)

    // ---------------- 线程工具 ----------------

    private val main = Handler(Looper.getMainLooper())

    /** 主线程执行一个带回调的动作，等回调（最多 2.5 秒）。*/
    private fun onMain(block: ((Boolean) -> Unit) -> Unit): Boolean {
        val latch = CountDownLatch(1)
        var ok = false
        main.post { runCatching { block { r -> ok = r; latch.countDown() } } }
        latch.await(2500, TimeUnit.MILLISECONDS)
        return ok
    }

    /** 主线程同步执行，等结果（最多 2.5 秒）。*/
    private fun onMainSync(block: () -> Boolean): Boolean {
        val latch = CountDownLatch(1)
        var ok = false
        main.post {
            ok = runCatching { block() }.getOrDefault(false)
            latch.countDown()
        }
        latch.await(2500, TimeUnit.MILLISECONDS)
        return ok
    }
}
