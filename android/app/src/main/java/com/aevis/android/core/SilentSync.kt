package com.aevis.android.core

import android.content.Context
import com.aevis.android.data.Api
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 静默预拉（2026-12-11）。
 *
 * 用户原话：「APP 端始终就是个空壳，数据还是从服务器上下发进行一个缓存，
 * 然后实时读取是否有更新，有更新的话就**后台静默更新**，不是必须到打开这个功能才开始更新。」
 *
 * 所以广场人设 / 表情包这类「重内容」不能等用户点开才去拉：配置指纹一变
 * （[AppBootstrap.onChanged] → [onBootstrapChanged]）就在后台把它们预拉下来写进
 * [PlazaCache]，页面下次进来直接读缓存即可（**不弹窗、不 toast、不刷 UI**）。
 *
 * 三个触发点：
 * 1. [onBootstrapChanged]：`/v1/app/bootstrap` 的指纹变了（实时）
 * 2. [warmStart]：冷启动 / 回前台，**节流 5 分钟**（缓存空的话立刻拉，见「补偿」）
 * 3. [afterLogin]：登录成功（`Api.save` 里调），补「我的上传 / 我的表情包」这种要 token 的
 *
 * 约束：
 * - **single-flight**：上一轮没跑完直接不做，绝不叠加。
 * - 维护中（`AppBootstrap.maintenance()==true`）整轮跳过。
 * - 每个接口 8 秒超时；单项失败**跳过该项**，缓存里原有的那份原样保留（失败绝不清空）。
 * - 一次都没成功 → 根本不动盘；内容签名没变也不动盘（省写入）。
 * - 全程 catch，任何异常都不外抛（预拉失败不该影响任何功能）。
 */
object SilentSync {

    /** 回前台触发的节流：5 分钟。*/
    private const val THROTTLE_MS = 5L * 60 * 1000

    /** 配置变化的触发至少间隔 15 秒 —— 防止后台疯狂改配置时把预拉打成风暴。*/
    private const val MIN_GAP_MS = 15_000L

    /** 单个接口的超时：8 秒。*/
    private const val ITEM_TIMEOUT_MS = 8_000L

    /** 广场人设每页条数（hot / new 各一页）。*/
    private const val PERSONA_LIMIT = 24

    /** 表情包每页条数（new / hot 各一页）。*/
    private const val PACK_LIMIT = 30

    private val busy = AtomicBoolean(false)

    /** 预拉专用线程池（daemon，进程死了不会拖着不退）。*/
    private val io: ExecutorService = Executors.newCachedThreadPool { r ->
        Thread(r, "aevis-silentsync").also { it.isDaemon = true }
    }

    @Volatile
    private var installed = false

    /** 上一轮做了什么（诊断用，不参与逻辑）。*/
    @Volatile
    var lastResult: String = ""
        private set

    /** 上一轮什么时候跑的（诊断用）。*/
    @Volatile
    var lastRunAt: Long = 0L
        private set

    /**
     * 挂上配置变化的订阅（幂等，随便调）。
     * 用 [AppBootstrap.addListener] 而不是抢 `onChanged` 那个单槽位。
     */
    fun install() {
        if (installed) return
        installed = true
        runCatching { AppBootstrap.addListener { onBootstrapChanged() } }
    }

    // ---------------- 三个触发点 ----------------

    /** 触发点 1：云端配置指纹变了。*/
    fun onBootstrapChanged() {
        install()
        kick("配置变化", MIN_GAP_MS, bypassIfEmpty = false)
    }

    /** 触发点 2：冷启动 / 回前台（节流 5 分钟；缓存是空的新装包立刻拉）。*/
    fun warmStart() {
        install()
        kick("回前台", THROTTLE_MS, bypassIfEmpty = true)
    }

    /** 触发点 3：登录成功（要 token 的「我的上传 / 我的表情包」靠这个补）。*/
    fun afterLogin() {
        install()
        kick("登录成功", 0L, bypassIfEmpty = false)
    }

    // ---------------- 调度 ----------------

    private fun ctxOrNull(): Context? =
        runCatching { Api.appCtx }.getOrNull()

    /**
     * @param minGapMs 两次预拉之间至少隔多久（0 = 不限制，仍受 single-flight 约束）
     * @param bypassIfEmpty 缓存是空的就无视节流（第一次装 / 缓存被清时的补偿）
     */
    private fun kick(why: String, minGapMs: Long, bypassIfEmpty: Boolean) {
        val ctx = ctxOrNull() ?: return
        // single-flight：上一轮没跑完直接不做
        if (!busy.compareAndSet(false, true)) return
        runCatching {
            io.execute {
                try {
                    // 节流判断放到 IO 线程：读缓存要动盘，不能占主线程
                    val elapsed = System.currentTimeMillis() - lastRunAt
                    if (minGapMs > 0 && elapsed in 0 until minGapMs) {
                        val empty = bypassIfEmpty &&
                            runCatching { PlazaCache.load(ctx).isEmpty }.getOrDefault(false)
                        if (!empty) {
                            lastResult = "$why：节流中（${elapsed / 1000}s < ${minGapMs / 1000}s）"
                            return@execute
                        }
                    }
                    runCatching { round(ctx, why) }
                } finally {
                    busy.set(false)
                }
            }
        }.onFailure { busy.set(false) }
    }

    // ---------------- 一轮预拉 ----------------

    private fun round(ctx: Context, why: String) {
        lastRunAt = System.currentTimeMillis()
        // 维护中整轮跳过（服务端可能正在迁库，拉了也是半截数据）
        if (AppBootstrap.maintenance()) {
            lastResult = "$why：维护中，跳过"
            return
        }
        val old = runCatching { PlazaCache.load(ctx) }.getOrDefault(PlazaCache.Payload())
        val signedIn = runCatching { Api.signedIn() }.getOrDefault(false)

        // 全部并行发，各自 8 秒；谁失败谁的 items 为空 → 合并时不会覆盖旧缓存
        val hotP = submit { Api.personasChecked(sort = "hot", limit = PERSONA_LIMIT) }
        val newP = submit { Api.personasChecked(sort = "new", limit = PERSONA_LIMIT) }
        val newE = submit { Api.emojiPacksChecked(sort = "new", limit = PACK_LIMIT) }
        val hotE = submit { Api.emojiPacksChecked(sort = "hot", limit = PACK_LIMIT) }
        val mineP = if (signedIn) submit { Api.squareMine() } else null
        val mineE = if (signedIn) submit { Api.emojiMine() } else null

        val personaPages = ArrayList<List<Api.Persona>>(3)
        listOfNotNull(hotP, newP, mineP).forEach { f ->
            val r = await(f) ?: return@forEach
            if (r.ok && r.items.isNotEmpty()) personaPages.add(r.items)
        }
        val packPages = ArrayList<List<Api.EmojiPack>>(3)
        listOfNotNull(newE, hotE, mineE).forEach { f ->
            val r = await(f) ?: return@forEach
            if (r.ok && r.items.isNotEmpty()) packPages.add(r.items)
        }

        val freshP = dedupe(personaPages) { it.id }
        val freshE = dedupe(packPages) { it.id }
        if (freshP.isEmpty() && freshE.isEmpty()) {
            // 一个都没成功：**一行都不写**，缓存保持原样
            lastResult = "$why：全部失败，保留缓存（人设 ${old.personas.size} / 表情 ${old.packs.size}）"
            return
        }

        // 合并口径：新拉的排前面，旧缓存里「这轮没拉到」的补在后面 —— 用户自己那份不会被清掉
        val personas = merge(old.personas, freshP) { it.id }
        val packs = merge(old.packs, freshE) { it.id }
        val sig = PlazaCache.signature(personas, packs)
        if (sig == old.signature && personas.size == old.personas.size && packs.size == old.packs.size) {
            lastResult = "$why：内容没变，不写盘"
            return
        }
        runCatching {
            // 写缓存就用这一个函数（加密签名落盘，失败静默）
            PlazaCache.save(
                ctx,
                PlazaCache.Payload(
                    personas = personas,
                    packs = packs,
                    signature = sig,
                    checkedAt = System.currentTimeMillis()
                )
            )
        }
        lastResult = "$why：已缓存 人设 ${personas.size} / 表情 ${packs.size}"
    }

    // ---------------- 小工具 ----------------

    private fun <T> submit(block: () -> Api.ListResult<T>): Future<Api.ListResult<T>> =
        io.submit(Callable { block() })

    /** 拿结果；超时 / 异常一律 null（= 这一项跳过）。*/
    private fun <T> await(f: Future<Api.ListResult<T>>): Api.ListResult<T>? = try {
        f.get(ITEM_TIMEOUT_MS, TimeUnit.MILLISECONDS)
    } catch (e: TimeoutException) {
        runCatching { f.cancel(true) }
        null
    } catch (e: Exception) {
        null
    }

    /** 多页合并去重：先到先得（hot 那页在前）。*/
    private fun <T> dedupe(pages: List<List<T>>, id: (T) -> String): List<T> {
        if (pages.isEmpty()) return emptyList()
        val out = LinkedHashMap<String, T>()
        for (page in pages) for (x in page) {
            val k = runCatching { id(x) }.getOrDefault("")
            if (k.isEmpty() || out.containsKey(k)) continue
            out[k] = x
        }
        return out.values.toList()
    }

    /** 新数据优先，旧缓存里没被覆盖的保留（顺序：新在前、旧在后）。*/
    private fun <T> merge(base: List<T>, fresh: List<T>, id: (T) -> String): List<T> {
        if (fresh.isEmpty()) return base
        val out = LinkedHashMap<String, T>()
        for (x in fresh) {
            val k = runCatching { id(x) }.getOrDefault("")
            if (k.isNotEmpty()) out[k] = x
        }
        for (x in base) {
            val k = runCatching { id(x) }.getOrDefault("")
            if (k.isNotEmpty() && !out.containsKey(k)) out[k] = x
        }
        return out.values.toList()
    }
}
