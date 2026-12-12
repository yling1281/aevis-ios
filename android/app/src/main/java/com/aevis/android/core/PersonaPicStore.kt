package com.aevis.android.core

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import org.json.JSONArray
import java.io.File

/**
 * 人设「形象图」的本地图库（2026-12-12）。
 *
 * 用户截图里的「形象图」三格：给这个角色存几张**参考图**（画风 / 服装 / 场景），
 * 只存这台设备，不上传、不进广场、不发请求 —— 跟本地人设一个口径。
 *
 * 落盘结构：
 *   · 图片文件 `files/persona_pics/<pid>-<n>.jpg`（压到长边 1024，够看又不占空间）；
 *   · 索引 `SharedPreferences("aevis_persona_pics")` 里 `pid -> JSONArray[绝对路径]`。
 *
 * 为什么要单独一份、不塞进 `LocalPersonaStore.Item`：Item 会被备份 / 恢复 / 跨设备
 * 导入（`FullBackup` / `ChatArchive`）整条搬运，而**别的机器上的绝对路径落地必然失效**，
 * 塞进去只会带来一堆死链。独立一份，读的时候顺手过滤不存在的文件即可。
 */
object PersonaPicStore {

    private const val P = "aevis_persona_pics"
    /** 每个角色最多几张（截图里三格，多给几格但不许无限）。*/
    const val MAX = 9

    private fun dir(ctx: Context): File = runCatching {
        val d = File(ctx.applicationContext.filesDir, "persona_pics")
        if (!d.exists()) d.mkdirs()
        d
    }.getOrElse { File(System.getProperty("java.io.tmpdir") ?: "/tmp") }

    private fun prefs(ctx: Context) =
        ctx.applicationContext.getSharedPreferences(P, Context.MODE_PRIVATE)

    /** 读这个角色已有的形象图（**只返回文件还真实存在的**，路径写坏了的自动忽略）。*/
    fun list(ctx: Context, pid: String): List<String> {
        if (pid.isBlank()) return emptyList()
        val raw = runCatching { prefs(ctx).getString(pid, "") }.getOrNull().orEmpty()
        if (raw.isBlank()) return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).mapNotNull { i ->
                val p = arr.optString(i).orEmpty()
                if (p.isNotBlank() && File(p).exists()) p else null
            }
        }.getOrDefault(emptyList())
    }

    private fun writeIndex(ctx: Context, pid: String, paths: List<String>) {
        runCatching {
            prefs(ctx).edit().putString(pid, JSONArray(paths).toString()).apply()
        }
    }

    /**
     * 从相册导入一张形象图，返回落地后的绝对路径（失败 / 超上限返回 null）。
     * 压缩策略跟头像一致：先写 tmp 再改名，写一半失败不会留下半张图。
     */
    fun add(ctx: Context, pid: String, uri: Uri): String? {
        if (pid.isBlank()) return null
        val now = list(ctx, pid)
        if (now.size >= MAX) return null
        return runCatching {
            val src = ctx.contentResolver.openInputStream(uri)?.use { ins ->
                com.aevis.android.data.decodeSampled(ins, 1024, 1024)
            } ?: return null

            // 长边 1024 等比缩放（形象图要看细节，别像头像那样硬裁方）
            val scale = 1024f / maxOf(src.width, src.height).toFloat()
            val out: Bitmap = if (scale < 1f) {
                Bitmap.createScaledBitmap(
                    src,
                    (src.width * scale).toInt().coerceAtLeast(1),
                    (src.height * scale).toInt().coerceAtLeast(1),
                    true
                )
            } else src

            val d = dir(ctx)
            var n = 0
            var dst = File(d, "$pid-0.jpg")
            while (dst.exists() && n < 99) {
                n++
                dst = File(d, "$pid-$n.jpg")
            }
            val tmp = File(d, "$pid-$n.tmp")
            tmp.outputStream().use { os -> out.compress(Bitmap.CompressFormat.JPEG, 88, os) }
            if (dst.exists()) dst.delete()
            if (!tmp.renameTo(dst)) {
                tmp.copyTo(dst, overwrite = true)
                tmp.delete()
            }
            writeIndex(ctx, pid, now + dst.absolutePath)
            dst.absolutePath
        }.getOrNull()
    }

    /** 删一张（只删这一张，别把同角色其它图一起清掉）。*/
    fun remove(ctx: Context, pid: String, path: String) {
        if (pid.isBlank() || path.isBlank()) return
        writeIndex(ctx, pid, list(ctx, pid).filterNot { it == path })
        runCatching { File(path).delete() }
    }

    /** 删角色时清干净（`LocalPersonaStore.remove` 之后调用）。*/
    fun clear(ctx: Context, pid: String) {
        if (pid.isBlank()) return
        list(ctx, pid).forEach { p -> runCatching { File(p).delete() } }
        runCatching { prefs(ctx).edit().remove(pid).apply() }
    }
}
