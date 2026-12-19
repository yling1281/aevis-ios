package com.aevis.android.core

import android.content.Context
import android.graphics.Typeface
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import java.io.File

/**
 * 自定义字体库（2026-12-12 重做：单字体 → 多字体）。
 *
 * 用户原话：「我希望 APP 就是自定义字体也可以用，到时候自己挂好一下……
 * 就是 APP 的那个字体的那个就是导入的那些」。所以：
 *   ① 用户可以自己导入 .ttf/.otf/.ttc，**存多个**，随时切换；
 *   ② 切换后**全 App 生效**，不用重启（见 MainActivity 根节点的 `LocalTextStyle`）；
 *   ③ 文件只存本机 `files/fonts/`，不上传云端（用户要的就是本地自定义）。
 *
 * 旧版（2026-11-15）只存一个 `fonts/custom.ttf`、且只有日记页用。
 * 这里做了**原地兼容**：扫目录时老的 `custom.ttf` 会被当成 id=custom 的一项，
 * 显示名沿用老 prefs 里存的那个 label —— 老用户升级不会突然变回系统字体。
 *
 * 换字体为什么零侵入：全工程 `fontSize = X.sp` 都**没**显式传 fontFamily，
 * Compose 的 `Text` 会把参数合并到 `LocalTextStyle` 上，所以只要在根节点覆盖
 * `LocalTextStyle.fontFamily`，1036 处字号一处都不用动。
 */
object FontStore {

    private const val DIR = "fonts"
    private const val PREF = "aevis_font"
    private const val KEY_ID = "aevis_font_id"
    /** 旧版（单字体）存显示名的键，只用来给 `custom.ttf` 兜个名字。*/
    private const val KEY_LEGACY_LABEL = "label"
    private const val LEGACY_FILE = "custom.ttf"

    /** 允许的字体后缀（小写、不带点）。*/
    val EXTS = setOf("ttf", "otf", "ttc")

    /** 系统默认字体：`currentId` 返回它表示"没选自定义"。*/
    const val SYSTEM = ""

    private var ctxRef: Context? = null

    /**
     * 字体变了就 +1。根节点读一次它 = 订阅「换字体」，整棵树立刻换字
     * （跟 `ThemePrefs.version` 同一套写法，见 Theme.kt 的注释）。
     */
    var version by mutableIntStateOf(0)
        private set

    fun init(ctx: Context) {
        ctxRef = ctx.applicationContext
    }

    private fun appCtx(ctx: Context?): Context = ctx ?: ctxRef ?: error("FontStore.init 没调")

    private fun dir(ctx: Context): File =
        File(appCtx(ctx).filesDir, DIR).apply { if (!exists()) mkdirs() }

    /**
     * 一款已导入的字体。
     *
     * ⚠️ 故意**不**带 `file(ctx)` 之类的方法：嵌套类访问 object 的 private 成员太绕，
     * 取文件统一走 [fileFor] / [installed]，调起来一眼看得懂。
     */
    data class AppFont(
        val id: String,          // = 文件名（不含后缀），也是 prefs 里存的值
        val displayName: String, // 列表里显示的名字
        val fileName: String,    // 落地文件名
        val family: String,      // 家族名；系统拿不到就用显示名兜
    )

    // ───────────────────────────── 读 ─────────────────────────────

    /** 扫 `files/fonts/`。按名字排序，保证列表顺序稳定。*/
    fun installed(ctx: Context): List<AppFont> {
        val d = dir(ctx)
        val legacyLabel = appCtx(ctx).getSharedPreferences(PREF, Context.MODE_PRIVATE)
            .getString(KEY_LEGACY_LABEL, "")?.takeIf { it.isNotBlank() }
        return (d.listFiles() ?: emptyArray())
            .filter { it.isFile && it.length() > 1024 && it.extension.lowercase() in EXTS }
            .sortedBy { it.name.lowercase() }
            .mapNotNull { f ->
                val id = f.name.substringBeforeLast('.')
                // 家族名：安卓公开 API 拿不到字体内部名字（见 familyOf 注释），
                // 只能退回文件名 —— 不编造。
                val family = id
                val label = when {
                    f.name == LEGACY_FILE && legacyLabel != null -> legacyLabel
                    else -> id
                }
                AppFont(id = id, displayName = label, fileName = f.name, family = family)
            }
    }

    /** 当前字体 id；[SYSTEM]（空串）= 系统默认。*/
    fun currentId(ctx: Context): String {
        val c = appCtx(ctx)
        val raw = c.getSharedPreferences(PREF, Context.MODE_PRIVATE).getString(KEY_ID, "") ?: ""
        if (raw.isNotBlank()) {
            return if (fileFor(ctx, raw)?.exists() == true) raw else SYSTEM
        }
        // 兼容老版本：只有 custom.ttf 且有老 label → 视为选中它
        val legacy = File(dir(ctx), LEGACY_FILE)
        val oldLabel = c.getSharedPreferences(PREF, Context.MODE_PRIVATE)
            .getString(KEY_LEGACY_LABEL, "") ?: ""
        return if (legacy.exists() && oldLabel.isNotBlank()) "custom" else SYSTEM
    }

    fun setCurrent(ctx: Context, id: String) {
        val c = appCtx(ctx)
        val clean = if (id.isBlank()) SYSTEM else id
        if (clean.isNotBlank() && fileFor(ctx, clean)?.exists() != true) return
        if (clean == currentId(ctx)) return
        c.getSharedPreferences(PREF, Context.MODE_PRIVATE)
            .edit().putString(KEY_ID, clean).apply()
        version++
        // 预热一次：有些机型首次 createFromFile 要几十毫秒，别等第一帧再卡
        runCatching { typeface(ctx) }
    }

    /** 当前字体文件；没选/文件丢了返回目录下的占位 File（**可能不存在**）。*/
    fun currentFile(ctx: Context): File {
        val id = currentId(ctx)
        // 占位文件必须**不存在**（不能是目录本身，否则调用方按 exists()/length() 判断会误中）
        if (id.isBlank()) return File(dir(ctx), "no-font-selected")
        return fileFor(ctx, id) ?: File(dir(ctx), "no-font-selected")
    }

    /** 无参版：老调用（DiaryScreen）还在用，内部走 `init` 记下的 Context。*/
    fun currentFile(): File = currentFile(appCtx(null))

    /** 当前字体显示名：没选就是「系统默认」。*/
    fun currentName(ctx: Context): String {
        val id = currentId(ctx)
        if (id.isBlank()) return "系统默认"
        return installed(ctx).firstOrNull { it.id == id }?.displayName ?: "系统默认"
    }

    fun currentName(): String = currentName(appCtx(null))

    fun fileFor(ctx: Context, id: String): File? {
        val d = dir(ctx)
        return EXTS.map { File(d, "$id.$it") }.firstOrNull { it.exists() }
    }

    // ───────────────────────────── 导入 / 删除 ─────────────────────────────

    /**
     * 从 SAF 的 Uri 导入一个字体文件。成功会返回落地的 [AppFont]（**不自动设为当前**，
     * 由界面决定 —— 但 FontSettingsScreen 导入完就直接切过去了）。
     *
     * 校验三道：后缀（ttf/otf/ttc）、大小（≤ [FilePorter.MAX_BYTES]）、**文件头魔数**。
     * 一个坏字体能让整个界面渲染失败且极难排查，所以宁可在门口拒掉。
     */
    fun importFrom(ctx: Context, uri: Uri): Result<AppFont> = runCatching {
        val c = appCtx(ctx)
        val name = FilePorter.displayName(c, uri)
        val ext = name?.substringAfterLast('.', "")?.lowercase().orEmpty()
        if (ext.isNotEmpty() && ext !in EXTS) throw IllegalArgumentException("not_a_font")

        val base = FilePorter.sanitize(name?.substringBeforeLast('.', name).orEmpty())
            .ifBlank { "font" }
        val dst = FilePorter.copyIn(
            ctx = c, uri = uri, subdir = DIR,
            maxBytes = FilePorter.MAX_BYTES,
            allowExt = EXTS,
            baseName = base,
        ) ?: throw IllegalStateException("copy_failed")

        val id = dst.name.substringBeforeLast('.')
        if (!looksLikeFont(dst) || familyOf(dst) == null) {
            dst.delete()   // 回滚：半截/坏文件绝不留
            throw IllegalArgumentException("not_a_font")
        }
        version++
        AppFont(id = id, displayName = id, fileName = dst.name, family = familyOf(dst) ?: id)
    }

    fun remove(ctx: Context, id: String) {
        if (id.isBlank()) return
        val wasCurrent = currentId(ctx) == id
        fileFor(ctx, id)?.delete()
        if (wasCurrent) {
            appCtx(ctx).getSharedPreferences(PREF, Context.MODE_PRIVATE)
                .edit().putString(KEY_ID, SYSTEM).apply()
        }
        version++
    }

    // ───────────────────────────── 给渲染用 ─────────────────────────────

    /** 当前 Typeface；没选或加载失败返回 null（调用方退回系统字体，别崩）。*/
    fun typeface(ctx: Context): Typeface? {
        val f = currentFile(ctx)
        if (!f.exists() || f.length() < 1024) return null
        return runCatching { Typeface.createFromFile(f) }.getOrNull()
    }

    /** 当前字体包成 Compose 的 FontFamily；同上，拿不到就 null。*/
    fun fontFamily(ctx: Context): FontFamily? {
        val f = currentFile(ctx)
        // 2026-12-19 修启动闪退：没选自定义字体时 `currentFile` 返回的是
        // `files/fonts` **目录本身**，目录 length 往往 >1024 → 之前会把它当字体交给
        // Compose，渲染第一帧就抛 "Could not load font"（12-14 的 234 版崩溃栈）。
        // 必须确认是普通文件才解码。
        if (!f.isFile || f.length() < 1024) return null
        return runCatching { FontFamily(Font(f)) }.getOrNull()
    }

    /**
     * 解析字体文件（顺便校验）+ 返回一个"家族名"。
     *
     * ⚠️ 跟任务书里的设想有一点出入，如实说明：安卓**公开 API 拿不到字体内部名字**。
     *   `Typeface.createFromFile` 只给 Typeface（没有 getName）；
     *   `android.graphics.fonts.Font`（API 26+）只暴露 `getStyle()` / `getTtcIndex()` /
     *   `getFile()`，**没有** postScriptName / familyName 的 getter。
     *   所以这里用 `Font.Builder(file).build()` **真正解析一遍**（解析失败 = 不是合法字体，
     *   这是最强的校验），名字退回文件主名 —— 不编造、不崩。
     */
    private fun familyOf(f: File): String? = runCatching {
        android.graphics.fonts.Font.Builder(f).build()
        f.nameWithoutExtension
    }.getOrNull()

    /** 字体文件头：ttf 0x00010000 或 "true"/"ttcf"，otf 是 "OTTO"。*/
    private fun looksLikeFont(f: File): Boolean {
        if (f.length() < 1024) return false
        val head = ByteArray(4)
        runCatching { f.inputStream().use { it.read(head) } }.getOrElse { return false }
        if (head[0].toInt() == 0 && head[1].toInt() == 0 &&
            head[2].toInt() == 1 && head[3].toInt() == 0
        ) return true
        val s = String(head, Charsets.US_ASCII)
        return s == "OTTO" || s == "true" || s == "ttcf"
    }
}
