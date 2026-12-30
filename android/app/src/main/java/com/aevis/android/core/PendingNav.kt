package com.aevis.android.core

import androidx.compose.runtime.mutableStateOf

/**
 * 从系统通知点进来、待打开的角色会话（2026-12-31，build 294）。
 *
 * 以前 `ProactiveService` 发的通知带了 `open_pid`，但整个工程没有任何地方消费它，
 * 点通知只是把 App 拉到前台，并不会进那个会话。现在统一走这里：
 *   MainActivity.handleIntent（冷启动 / onNewIntent）读 extra → openChat(pid)
 *   → Compose `Shell` 观察到变化后 `goNow("chat:" + pid)` 并消费掉。
 *
 * 只存进程内的一个待办；Compose 状态在主线程读写，不需要锁。
 */
object PendingNav {
    val openChatPid = mutableStateOf<String?>(null)

    fun openChat(pid: String) {
        if (pid.isNotBlank()) openChatPid.value = pid
    }

    /** 取走待打开的角色 id，并清空（只消费一次）。*/
    fun consume(): String? {
        val v = openChatPid.value
        openChatPid.value = null
        return v
    }
}
