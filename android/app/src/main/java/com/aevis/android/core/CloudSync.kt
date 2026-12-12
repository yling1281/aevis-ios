package com.aevis.android.core

import androidx.compose.runtime.mutableIntStateOf

/**
 * 回前台 → 让所有页面的数据加载点重跑一次（2026-12-12）。
 * 用户原话：「每次都要从后台杀掉再打开才能看到最新数据」。
 * 只在主线程自增；各页把它当 LaunchedEffect 的 key。
 */
object CloudSync {
    private const val MIN_GAP_MS = 800L

    /** Compose 侧读它。intValue 一变，所有 `LaunchedEffect(CloudSync.epoch.intValue)` 重跑。*/
    val epoch = mutableIntStateOf(0)

    private var lastAt = 0L

    /** 回前台调用。800ms 内重复调用（onStart/onResume 连打）只算一次。*/
    fun foreground(reason: String = "") {
        val now = System.currentTimeMillis()
        if (now - lastAt < MIN_GAP_MS) return
        lastAt = now
        epoch.intValue++
    }

    /** 用户手动下拉刷新 / 点了「重试」时直接 +1，不受节流限制。*/
    fun bump() { epoch.intValue++ }
}
