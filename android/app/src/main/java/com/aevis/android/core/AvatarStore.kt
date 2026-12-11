package com.aevis.android.core

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import java.io.File

/**
 * 人设头像的本地覆盖（2026-11-15）。
 *
 * 用户：「好像并不能修改对方的这个头像之类的，这个是可以自定义修改的」。
 *
 * 服务端没有「改人设头像」的接口（`persona_public` 只在创建时写 avatar_url），
 * 所以先做本地覆盖：用户换了头像 → 存到 `files/avatars/<pid>.jpg` → 界面优先读它。
 * 换设备会丢，但至少功能是通的。等服务端加了接口再补上传。
 *
 * 注意：**不覆盖服务端原图**，原图继续走 SecureCache，这里只是盖在上面一层。
 */
object AvatarStore {

    private var ctxRef: Context? = null

    fun init(ctx: Context) {
        ctxRef = ctx.applicationContext
    }

    /**
     * 1.1.107：这里原来是 `File(ctxRef!!.filesDir, "avatars")`，而 MainActivity 漏了
     * `AvatarStore.init(this)`。聊天页每条「我方」消息渲染头像都会走到
     * `MeBubbleAvatar -> file("me") -> dir()`，于是 `ctxRef!!` 直接 NPE 闪退
     * （R8 栈：AvatarStore.dir → file → MeBubbleAvatar → itemsIndexed → dispatchDraw）。
     *
     * 现在**永不抛异常**：没初始化就退回临时目录，最多是不显示自定义头像（显示「我」字），
     * 绝不再把聊天页带崩。MainActivity 同时补了 init，属于双保险。
     */
    private fun dir(): File = runCatching {
        val base = ctxRef?.filesDir
            ?: File(System.getProperty("java.io.tmpdir") ?: "/tmp")
        val d = File(base, "avatars")
        if (!d.exists()) d.mkdirs()
        d
    }.getOrElse {
        File(System.getProperty("java.io.tmpdir") ?: "/tmp")
    }

    /**
     * **统一读取点**（2026-11-17，176）。
     *
     * 本地有头像文件就用本地绝对路径，否则回落到服务端给的 remote。
     * 之前各处直接读 `me.avatar`（服务端字段），所以「我」页换了头像，
     * 聊天页我方气泡还是老图 —— 全部改成走这个函数即可一致。
     * ⚠️ 只影响**读取**，不影响上传。
     */
    fun displayOf(pid: String, remote: String?): String {
        val f = runCatching { file(pid) }.getOrNull()
        return if (f != null && f.exists() && f.length() > 64) f.absolutePath
        else remote.orEmpty()
    }

    fun file(pid: String): File = File(dir(), pid + ".jpg")

    /**
     * **远程头像的本地副本**（2026-12-11）。
     *
     * 为什么跟 [file] 分开存：`<pid>.jpg` 是「用户自己在设置里换的那张」，优先级最高、
     * 不该被服务端图冲掉；而 `/v1/media/<sha1>.jpg` 这种服务端头像是要下载缓存一份的。
     * 两者混用会出现「用户换完头像，下次进聊天被重新下载的旧图覆盖」。
     */
    fun remoteFile(pid: String): File = File(dir(), pid + ".remote.jpg")

    private fun srcPrefs(): android.content.SharedPreferences? = runCatching {
        ctxRef?.getSharedPreferences("aevis_avatar_src", Context.MODE_PRIVATE)
    }.getOrNull()

    /**
     * 读远程头像副本：**只有「下载时的来源 URL == 当前 URL」才算命中**。
     * 服务端换了 avatar_url 会自己重新下，不会永远显示一张过期图。
     */
    fun loadRemote(pid: String, url: String, maxSide: Int = 256): Bitmap? = runCatching {
        if (pid.isBlank() || url.isBlank()) return null
        val f = remoteFile(pid)
        if (!f.exists() || f.length() < 64) return null
        if (srcPrefs()?.getString(pid, "").orEmpty() != url) return null
        com.aevis.android.data.decodeSampledFile(f.absolutePath, maxSide, maxSide)
    }.getOrNull()

    /** 落盘远程头像副本（先写 tmp 再改名，写一半失败不会把旧缓存弄坏）。*/
    fun storeRemote(pid: String, url: String, bytes: ByteArray): Boolean = runCatching {
        if (pid.isBlank() || url.isBlank()) return false
        // 服务端头像一般几十 KB；超过 2MB 的一律不缓存（别把用户存储塞满）
        if (bytes.size < 64 || bytes.size > 2 * 1024 * 1024) return false
        val tmp = File(dir(), pid + ".remote.tmp")
        tmp.outputStream().use { it.write(bytes) }
        val dst = remoteFile(pid)
        if (dst.exists()) dst.delete()
        if (!tmp.renameTo(dst)) {
            tmp.copyTo(dst, overwrite = true)
            tmp.delete()
        }
        srcPrefs()?.edit()?.putString(pid, url)?.apply()
        true
    }.getOrDefault(false)

    /**
     * 头像「版本戳」（两个文件 mtime 混一起）。
     * 聊天页把它当 `remember` / `LaunchedEffect` 的 key —— 换了头像立刻重新解码，
     * 不用退出重进页面。
     */
    fun stamp(pid: String): Long = runCatching {
        val a = file(pid)
        val b = remoteFile(pid)
        (if (a.exists()) a.lastModified() else 0L) * 31 + (if (b.exists()) b.lastModified() else 0L)
    }.getOrDefault(0L)

    fun has(pid: String): Boolean =
        pid.isNotBlank() && runCatching { file(pid).exists() }.getOrDefault(false)

    /** 读本地头像；没有 / 解码失败 / 未初始化都返回 null，绝不抛异常。*/
    fun load(pid: String, maxSide: Int = 512): Bitmap? = runCatching {
        val f = file(pid)
        if (pid.isBlank() || !f.exists() || f.length() < 64) null
        else com.aevis.android.data.decodeSampledFile(f.absolutePath, maxSide, maxSide)
    }.getOrNull()

    /**
     * 从相册选的 Uri 导入。成功返回 true。
     *
     * 统一压成 512×512 的 JPEG（头像用不到更大，太大拖慢列表滚动），
     * 先写临时文件再改名，避免写一半失败把原来的头像弄坏。
     */
    fun import(ctx: Context, pid: String, uri: Uri): Boolean {
        if (pid.isBlank()) return false
        return runCatching {
            val src = ctx.contentResolver.openInputStream(uri)?.use { ins ->
                com.aevis.android.data.decodeSampled(ins, 512, 512)
            } ?: return false

            // 居中裁成正方形，再缩到 512
            val side = minOf(src.width, src.height)
            val x = (src.width - side) / 2
            val y = (src.height - side) / 2
            val square = Bitmap.createBitmap(src, x, y, side, side)
            val out = Bitmap.createScaledBitmap(square, 512, 512, true)

            val tmp = File(dir(), pid + ".tmp")
            tmp.outputStream().use { os ->
                out.compress(Bitmap.CompressFormat.JPEG, 88, os)
            }
            val dst = file(pid)
            if (dst.exists()) dst.delete()
            if (!tmp.renameTo(dst)) {
                tmp.copyTo(dst, overwrite = true)
                tmp.delete()
            }
            true
        }.getOrDefault(false)
    }

    /** 恢复成服务端原头像。*/
    fun reset(pid: String) {
        runCatching { file(pid).delete() }
    }
}
