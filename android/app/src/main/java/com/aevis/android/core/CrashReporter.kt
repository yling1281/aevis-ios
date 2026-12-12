package com.aevis.android.core

import android.content.Context

/**
 * 崩溃自动上报 + QQ 登录"点火日志"（2026-11-16，101）。
 *
 * 背景：QQ 登录一点就闪退，但拿不到栈（无线调试掉线、服务端也没有 qqlogin 请求 ——
 * 说明崩在 SDK 拉起阶段，根本没走到网络）。先把"以后能看见崩溃"这件事解决。
 *
 * 设计要点（按 team-lead 要求）：
 * 1. 崩溃时**先落盘再交给原 handler** —— 不吞异常，系统崩溃流程照常走；
 * 2. 只存最近 5 条，用 `\n---\n` 分隔；
 * 3. 下次启动 `flush()` 把积压的发到 `POST /v1/crash`（不需要登录），成功才清空；
 * 4. QQ 登录各步骤记 `qq_step`，随下一次 flush 一起上报（`tag=qq_step`）。
 */
object CrashReporter {

    private const val PREF = "aevis_crash"
    private const val KEY_PENDING = "crash_pending"
    private const val KEY_QQ = "qq_step"
    private const val SEP = "\n---\n"
    private const val MAX = 5

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREF, Context.MODE_PRIVATE)

    private var app: Context? = null

    /** 装机：接管未捕获异常 → 先落盘，再交给原来的 handler。*/
    fun install(context: Context) {
        app = context.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
            // ⚠️ 不吞异常：这里只负责"崩之前把栈写下来"
            runCatching { save(context, "crash", dump(throwable)) }
            // 交回系统原来的 handler（保持原有崩溃流程/系统弹窗）
            previous?.uncaughtException(thread, throwable)
        }
    }

    /** 把 Throwable 变成带设备信息的字符串。*/
    fun dump(t: Throwable): String {
        val sw = java.io.StringWriter()
        t.printStackTrace(java.io.PrintWriter(sw))
        return sw.toString()
    }

    /** 当前设备串（服务端会一起记录）。*/
    fun deviceInfo(): String =
        "${android.os.Build.MODEL} / Android ${android.os.Build.VERSION.RELEASE}（API ${android.os.Build.VERSION.SDK_INT}）"

    /** 记一条 QQ 登录步骤（覆盖式，只留最后一次序列）。*/
    fun step(name: String) {
        val c = app ?: return
        runCatching {
            val old = prefs(c).getString(KEY_QQ, "").orEmpty()
            val line = "${System.currentTimeMillis() % 100000} $name"
            val next = if (old.isBlank()) line else (old + " → " + line).take(600)
            prefs(c).edit().putString(KEY_QQ, next).apply()
        }
    }

    /** 写一条待上报（最多保留 5 条）。*/
    private fun save(context: Context, tag: String, stack: String) {
        val p = prefs(context)
        val old = p.getString(KEY_PENDING, "").orEmpty()
        val entry = "[$tag]\n$stack"
        val list = ArrayList<String>()
        if (old.isNotBlank()) list.addAll(old.split(SEP))
        list.add(entry)
        while (list.size > MAX) list.removeAt(0)
        // 2026-11-29：崩溃时系统 handler 会立刻杀进程，apply() 是异步落盘，
        // 经常来不及写入 → 服务端永远收不到栈。这里必须同步 commit()。
        p.edit().putString(KEY_PENDING, list.joinToString(SEP)).commit()
        // 2026-12-12：**同时**追加一行到 `files/crash/pending.log`。
        // 原因：crash loop 时进程刚写完就被杀，POST 还没回来 → SharedPreferences 里的
        // 积压下次启动也发不出去；这份纯文本是崩溃循环里唯一能留下的证据，
        // 也给「设置 → 诊断」导出用（见 pendingFile()）。
        runCatching { appendPendingLog(context, tag, stack) }
    }

    /** `files/crash/pending.log` 的绝对路径（未 install 时返回 null，不抛）。*/
    fun pendingFile(): java.io.File? {
        val c = app ?: return null
        return pendingFile(c)
    }

    private fun pendingFile(context: Context): java.io.File {
        val d = java.io.File(context.filesDir, "crash")
        if (!d.exists()) d.mkdirs()
        return java.io.File(d, "pending.log")
    }

    /** 一行一条（JSON 把栈里的换行转义掉，保证真是一行），带时间戳 + tag。*/
    private fun appendPendingLog(context: Context, tag: String, stack: String) {
        val f = pendingFile(context)
        // 别让文件无限长：超过 2MB 就滚成 pending.old.log（只留一份）
        if (f.length() > 2L * 1024 * 1024) {
            runCatching { f.renameTo(java.io.File(f.parentFile, "pending.old.log")) }
        }
        val line = org.json.JSONObject()
            .put("at", System.currentTimeMillis())
            .put("tag", tag)
            .put("stack", stack.take(20000))
            .toString()
        java.io.FileOutputStream(f, true).use { os ->
            os.write((line + "\n").toByteArray())
            os.flush()
            // 崩溃瞬间必须落到磁盘，不然还是丢
            runCatching { os.fd.sync() }
        }
    }

    /**
     * 下次启动时调：把积压的崩溃 + QQ 步骤发到服务端，成功才清空。
     * ⚠️ 必须放后台线程（`MainActivity` 里用 Thread 包了）。
     */
    fun flush(context: Context) {
        val p = prefs(context)
        val pending = p.getString(KEY_PENDING, "").orEmpty()
        val qq = p.getString(KEY_QQ, "").orEmpty()

        var pendingOk = true
        if (pending.isNotBlank()) {
            pending.split(SEP).forEach { entry ->
                val tag = entry.substringAfter("[", "crash").substringBefore("]").ifBlank { "crash" }
                val body = entry.substringAfter("]\n", entry)
                val ok = runCatching {
                    com.aevis.android.data.Api.postCrash(tag, body, deviceInfo())
                }.getOrDefault(false)
                if (!ok) pendingOk = false
            }
        }
        if (pending.isNotBlank() && pendingOk) {
            p.edit().putString(KEY_PENDING, "").apply()
        }

        // QQ 步骤：发完就清（它是"上一次尝试"的过程记录，不需要长期保留）
        if (qq.isNotBlank()) {
            val ok = runCatching {
                com.aevis.android.data.Api.postCrash("qq_step", qq, deviceInfo())
            }.getOrDefault(false)
            if (ok) p.edit().putString(KEY_QQ, "").apply()
        }
    }

    private val quickDone = java.util.concurrent.atomic.AtomicBoolean(false)

    /**
     * 2026-12-12：`onStart` 调一次（每进程只跑第一次，AtomicBoolean 兜住）。
     *
     * 和 `flush()` 的区别：`onCreate` 里那次 flush 在冷启动最脆的时刻，
     * 用户这次只是「打开 → 没崩 → 正常用 → 退回」时，上一次的积压需要多一个出口。
     * ⚠️ 同样必须放后台线程（`MainActivity.onStart` 里用 Thread 包了）。
     */
    fun flushQuick(context: Context) {
        if (!quickDone.compareAndSet(false, true)) return
        runCatching { flush(context) }
    }
}
