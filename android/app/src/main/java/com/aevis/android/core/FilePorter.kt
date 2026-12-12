package com.aevis.android.core

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File

/**
 * 统一的「外部文件 → App 私有目录」入口（2026-12-12）。
 *
 * 起因：字体、表情包、聊天记录、DeepSeek 包…每处都自己写一遍
 * `contentResolver.openInputStream(uri)` + `copyTo` + 起名，各写各的：
 * 有的不判大小、有的不查后缀、有的直接写目标路径（选错文件把原来能用的也覆盖了）。
 *
 * 这里只做**一件事**：把用户从系统文件选择器（SAF）选中的 Uri 安全地拷进
 * `filesDir/<subdir>/`，返回落地后的 [File]；失败返回 null（**不留半截文件**）。
 *
 * 后续接入方（都该复用它，别再各写一份）：
 *   · 字体      → [FontStore.importFrom]（subdir = "fonts"）
 *   · 表情包    → subdir = "emoji"
 *   · 聊天记录  → subdir = "import"
 *   · DeepSeek 包 → subdir = "import"
 *
 * 不做的事：不解析内容、不上传云端。解析/校验由调用方按自己的格式做
 * （字体看魔数、表情包看图片头、备份包看 JSON 版本号）。
 */
object FilePorter {

    /** 单文件上限。超过直接拒 —— 20 MB 已经够一个中文字体全集了。*/
    const val MAX_BYTES: Long = 20L * 1024 * 1024

    /**
     * 把 [uri] 拷进 `filesDir/[subdir]/`。
     *
     * @param maxBytes 大小上限，超过返回 null
     * @param allowExt 允许的后缀（小写、不带点）；null = 不限。
     *                 有的文件提供方不给文件名（只有 "document"），这时**不因后缀拒**，
     *                 交给调用方用内容自己校验。
     * @param baseName 指定落地的文件名（不含后缀）；null = 用选择器给的名字
     * @return 落地文件；任何失败（读不了 / 超限 / 后缀不对）都是 null，且目录里不留残渣
     */
    fun copyIn(
        ctx: Context,
        uri: Uri,
        subdir: String,
        maxBytes: Long = MAX_BYTES,
        allowExt: Set<String>? = null,
        baseName: String? = null,
    ): File? {
        val dir = File(ctx.filesDir, subdir).apply { if (!exists()) mkdirs() }
        val original = displayName(ctx, uri)
        val ext = original?.substringAfterLast('.', "")?.lowercase().orEmpty()
        // 后缀过滤只在「确实有后缀」时生效：provider 常给无后缀的名字
        if (allowExt != null && ext.isNotEmpty() && ext !in allowExt) return null

        // 先写临时文件：直接写目标名的话，选中一个坏文件会把原来能用的那份冲掉
        val tmp = File(dir, "incoming.tmp")
        var written = 0L
        val ok = runCatching {
            ctx.contentResolver.openInputStream(uri)?.use { ins ->
                tmp.outputStream().use { outs ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = ins.read(buf)
                        if (n <= 0) break
                        written += n
                        if (written > maxBytes) return@runCatching false
                        outs.write(buf, 0, n)
                    }
                }
            } ?: return@runCatching false
            true
        }.getOrDefault(false)

        if (!ok || written <= 0L) {
            tmp.delete()
            return null
        }

        val safeExt = if (ext.isNotEmpty() && ext.all { it.isLetterOrDigit() } && ext.length <= 5) ext else "ttf"
        val rawBase = baseName ?: original?.substringBeforeLast('.', original).orEmpty()
        val base = sanitize(rawBase).ifBlank { "imported" }
        var dst = File(dir, "$base.${safeExt}")
        if (dst.exists()) dst = File(dir, "$base-${System.currentTimeMillis()}.$safeExt")
        val moved = tmp.renameTo(dst) || runCatching {
            tmp.copyTo(dst, overwrite = true)
            true
        }.getOrDefault(false)
        tmp.delete()
        return if (moved && dst.length() > 0L) dst else null
    }

    /** 选择器里显示的文件名（可能为 null，provider 不实现 OpenableColumns 时）。*/
    fun displayName(ctx: Context, uri: Uri): String? = runCatching {
        ctx.contentResolver.query(uri, null, null, null, null)?.use { c ->
            val i = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (i >= 0 && c.moveToFirst()) c.getString(i) else null
        }
    }.getOrNull()

    /** 文件名净化：去路径分隔符/控制字符，限长 60。绝不让人用 `../` 写到别处去。*/
    fun sanitize(name: String): String = name
        .replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001F]"), "_")
        .trim()
        .take(60)
        .trimEnd('.', ' ')
}
