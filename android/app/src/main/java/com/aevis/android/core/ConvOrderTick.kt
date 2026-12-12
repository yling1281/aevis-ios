package com.aevis.android.core

import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue

/**
 * 会话顺序信号：每次落盘会话记录 ++（2026-12-12）。
 *
 * 聊天列表是按「最后聊天时间」倒序混排的（`Api.convAt`），但这个顺序被 Compose 的
 * `remember(persons, groups, q, sortTick)` 冻住了 —— 聊完天回来，这几个人 key 都没变，
 * 缓存命中就不再重算，用户看到的就是「固定的排序」。
 *
 * 所以让 [com.aevis.android.data.Api.saveConv] 每次写完 `conv_at_*` 就 [bump] 一次，
 * 列表把它当 remember key，顺序和「最后一句」预览才能跟着走。
 *
 * ⚠️ 不复用 `Api.convExternalTick`：那个是悬浮窗专用的，会让正在打开的聊天页整体重载，
 *    打断逐字输出动画。这里只是个只读信号，谁订阅谁重算，不影响聊天页。
 */
object ConvOrderTick {
    var value by mutableIntStateOf(0)
        private set

    private val main by lazy { Handler(Looper.getMainLooper()) }

    /**
     * 自增一次。
     *
     * `saveConv` 大多数时候在 UI 线程调，但也可能在后台线程（云恢复/浮窗写盘）。
     * Compose 的 state 写本身是线程安全的，不过为了不踩「非主线程写 UI 状态」的坑，
     * 非主线程一律 post 回主线程再写。
     */
    fun bump() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            value++
        } else {
            runCatching { main.post { value++ } }
        }
    }
}
