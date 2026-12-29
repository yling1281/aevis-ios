package com.aevis.android.core

import android.content.Context
import android.media.MediaPlayer
import com.aevis.android.data.Api

/**
 * 音乐播放核心（进程级单例，2026-12-30）：
 *
 * 播放器不再绑在 MusicHome 的 Compose 生命周期上 —— 否则一离开音乐 tab / 切到其它 App，
 * `DisposableEffect` 就 release 掉 MediaPlayer，悬浮窗与后台播放都会变成假的。
 *
 * 这里只负责真实播放与状态同步；所有登录态、音源都仍走官方接口，不绕过任何版权或访问控制。
 */
object MusicEngine {
    val player: MediaPlayer = MediaPlayer()

    @Volatile var playing: Boolean = false
    var track: Api.Track? = null
    var lines: List<Pair<Int, String>> = emptyList()
    var lineIdx: Int = 0
    var posMs: Int = 0
    var queue: List<Api.Track> = emptyList()
    var queueIdx: Int = -1

    /** 悬浮窗 / 通知的播放暂停按钮：真正操作 MediaPlayer，再同步给悬浮窗与普通通知。 */
    fun toggle(ctx: Context, onState: (() -> Unit)? = null) {
        runCatching {
            val isPlaying = runCatching { player.isPlaying }.getOrDefault(false)
            if (isPlaying) {
                player.pause()
                playing = false
            } else {
                player.start()
                playing = true
            }
        }
        syncOverlay(ctx)
        onState?.invoke()
    }

    /** 播放状态同步到音乐悬浮窗 + 普通通知（不用通话专属的 LiveUpdate 胶囊）。 */
    fun syncOverlay(ctx: Context) {
        if (!MusicOverlayService.enabled) return
        val t = track
        if (t == null) {
            MusicOverlayService.stop(ctx)
        } else {
            MusicOverlayService.update(ctx, t.name, t.artist, playing)
        }
    }
}
