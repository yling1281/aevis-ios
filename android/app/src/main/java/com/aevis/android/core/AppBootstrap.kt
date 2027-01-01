package com.aevis.android.core

import android.content.Context
import com.aevis.android.data.Api
import org.json.JSONArray
import org.json.JSONObject

/**
 * 云端引导快照（2026-12-11）。
 *
 * 用户要求：「一两秒、两三秒就去云端拉一次 JSON，一次拉回来就是所有配置 ——
 * 开关、更新、服务器是否维修，维护阶段还要专门弹维护页。」
 *
 * 所以这里**只留一条轮询**：前台时每 [BASE_MS]（2 秒）打一次
 * `GET /v1/app/bootstrap`，一次拿回 功能开关 / 维护 / 更新 / 公告 / 线路 / 热配置。
 * 维护中把节奏提到 [MAINT_MS]（1 秒）—— 维护结束要**立刻**收起遮罩；
 * 失败按 [backoff]（2→4→6→8 秒）退避，成功一次马上回到 2 秒，避免弱网把电池打穿。
 *
 * 规矩：
 * - 读永远走内存快照（冷启动先读磁盘），**不阻塞 UI**。
 * - 一律 fail-open：拉不到就沿用上一份快照，没有快照就按「全开、不维护、不更新」。
 * - `features` 键**整个不出现** = 后台没配过 = 全部按开；键在但没这个 name = 关。
 */
object AppBootstrap {

    private const val PREFS = "aevis_bootstrap"
    private const val K_SNAPSHOT = "snapshot"
    private const val K_V = "v"
    private const val K_SAVED_AT = "saved_at"

    /** 正常节奏：2 秒。*/
    private const val BASE_MS = 2_000L
    /** 维护中：1 秒（要尽快看到「恢复」）。*/
    private const val MAINT_MS = 1_000L
    /** 失败退避上限：8 秒。*/
    private const val BACKOFF_MAX_MS = 8_000L

    /** 快照变化回调（在轮询线程，UI 侧自行切主线程）。*/
    @Volatile
    var onChanged: (() -> Unit)? = null

    @Volatile
    private var snapObj: JSONObject? = null

    /** 当前快照（只读）。首次读会先把磁盘上的那份顶上，冷启动也有内容。*/
    val snapshot: JSONObject?
        get() {
            ensureLoaded()
            return snapObj
        }

    /** 上一次成功的时间戳（诊断用）。*/
    @Volatile
    var lastOkAt: Long = 0L
        private set

    /** 更新字段（update/force/latest/url）变化时 +1 —— 更新轮询据此立刻重查 /v1/app/update。*/
    @Volatile
    var updateSeq: Int = 0
        private set

    @Volatile
    private var loaded = false

    @Volatile
    private var wake = false

    @Volatile
    private var worker: Thread? = null

    private val lock = Object()

    /** 一个极简的「公告」。*/
    data class Notice(
        val id: String = "",
        val title: String = "",
        val body: String = ""
    )

    /**
     * 附加订阅者（2026-12-11）。
     *
     * [onChanged] 只有一个槽位，MainActivity 已经占了；[SilentSync] 这类「配置变了就后台预拉」
     * 的消费者用这个登记，互不抢占。回调在轮询线程上执行，实现方自己负责切线程 / 别阻塞。
     */
    private val listeners = java.util.concurrent.CopyOnWriteArrayList<() -> Unit>()

    fun addListener(l: () -> Unit) {
        if (!listeners.contains(l)) listeners.add(l)
    }

    fun removeListener(l: () -> Unit) {
        listeners.remove(l)
    }

    // ---------------- 生命周期（MainActivity onStart / onStop）----------------

    fun start() {
        if (worker != null) return
        ensureLoaded()
        val t = Thread({ loop() }, "aevis-bootstrap")
        t.isDaemon = true
        worker = t
        t.start()
    }

    fun stop() {
        val t = worker
        worker = null
        synchronized(lock) { lock.notifyAll() }
        runCatching { t?.interrupt() }
    }

    /** 立即拉一次（不等下一个节拍）；停着的时候会在 [start] 后先拉一次。*/
    fun refreshNow() {
        synchronized(lock) {
            wake = true
            lock.notifyAll()
        }
    }

    // ---------------- 轮询 ----------------

    private fun loop() {
        val me = Thread.currentThread()
        var fails = 0
        synchronized(lock) { wake = false }
        while (worker === me) {
            val ok = runCatching { fetchOnce() }.getOrDefault(false)
            if (worker !== me) return
            fails = if (ok) 0 else (fails + 1).coerceAtMost(4)
            val delay = when {
                !ok -> backoff(fails)
                maintenance() -> MAINT_MS
                else -> BASE_MS
            }
            synchronized(lock) {
                if (worker === me) {
                    if (wake) {
                        wake = false
                    } else {
                        try {
                            lock.wait(delay)
                        } catch (e: InterruptedException) {
                            return
                        }
                    }
                }
            }
        }
    }

    /** 2→4→6→8 秒（第 1 次失败等 2 秒）。*/
    private fun backoff(fails: Int): Long =
        (BASE_MS * fails.coerceAtLeast(1)).coerceAtMost(BACKOFF_MAX_MS)

    /** 拉一次；返回 true = 这一趟拿到有效响应。*/
    private fun fetchOnce(): Boolean {
        ensureLoaded()
        // 没网就别硬打：三条线 × 3 秒超时会白白卡 9 秒，直接把节拍让给退避。
        if (!runCatching { Api.online() }.getOrDefault(true)) return false
        val old = snapObj
        val v = prefs()?.getString(K_V, "").orEmpty()
        val data = Api.bootstrap(v) ?: return false
        lastOkAt = System.currentTimeMillis()
        val nv = data.optString("v")
        // 2026-12-14：服务端「有主动消息未读」指令。带登录态时服务端每次（含
        // changed:false）都会附 `proactive:{unread, latest, items}`；收到 unread>0
        // 就更新 ProactiveHint，主界面的轮询循环立刻去拉 /v1/proactive/pending。
        data.optJSONObject("proactive")?.let { h ->
            val u = h.optInt("unread", 0)
            if (u > 0) {
                val pids = ArrayList<String>()
                h.optJSONArray("items")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val pid = arr.optJSONObject(i)?.optString("persona_id").orEmpty()
                        if (pid.isNotEmpty()) pids.add(pid)
                    }
                }
                ProactiveHint.onHint(u, h.optLong("latest", 0L), pids)
            } else {
                ProactiveHint.clear()
            }
        }
        // 服务端没变化时只回 {v, changed:false}，别把整份快照覆盖成一行
        if (!data.optBoolean("changed", true)) {
            if (nv.isNotEmpty() && nv != v) {
                prefs()?.edit()?.putString(K_V, nv)?.apply()
            }
            return true
        }
        snapObj = data
        save(data, nv)
        val before = old
        val sameHot = before != null &&
            before.optJSONObject("hotcfg")?.toString() == data.optJSONObject("hotcfg")?.toString()
        val sameFeatures = before != null &&
            before.optJSONObject("features")?.toString() ==
            data.optJSONObject("features")?.toString()
        // 2027-01-01：开关变化时立刻 bump Compose 版本（Api.featureEnabled 读本快照，
        // 但 UI 要重组才会重新求值；以前只靠 5 分钟一次的 refreshConfig 才 bump，
        // 所以「每隔几秒向服务器拉开关」拉到了也不生效）。
        if (!sameFeatures) {
            runCatching { Api.bumpFeatureVer() }
        }
        val sameUpdate = before != null &&
            before.optBoolean("update", false) == data.optBoolean("update", false) &&
            before.optBoolean("force", false) == data.optBoolean("force", false) &&
            before.optString("latest") == data.optString("latest") &&
            before.optString("url") == data.optString("url")
        if (!sameUpdate) {
            updateSeq++
        }
        if (!sameHot || !sameFeatures || !sameUpdate) {
            runCatching { onChanged?.invoke() }
        }
        // 2026-12-11：任何一份新快照（指纹变了）都通知订阅者 —— `SilentSync` 靠这个在
        // 后台把广场 / 表情包预拉一遍，**不用等用户点开那个页面**。
        if (listeners.isNotEmpty()) {
            for (l in listeners) runCatching { l() }
        }
        return true
    }

    // ---------------- 磁盘 ----------------

    private fun prefs(): android.content.SharedPreferences? = runCatching {
        Api.appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    }.getOrNull()

    private fun ensureLoaded() {
        if (loaded) return
        loaded = true
        val p = prefs() ?: return
        val raw = p.getString(K_SNAPSHOT, null) ?: return
        snapObj = runCatching { JSONObject(raw) }.getOrNull()
    }

    private fun save(data: JSONObject, v: String) {
        val p = prefs() ?: return
        p.edit()
            .putString(K_SNAPSHOT, data.toString())
            .putString(K_V, v)
            .putLong(K_SAVED_AT, System.currentTimeMillis())
            .apply()
    }

    // ---------------- 读取（同步，走内存快照）----------------

    /** 功能开关表；`null` = 后台从没配过（调用方按「全开」处理）。*/
    fun features(): JSONObject? = snapshot?.optJSONObject("features")

    /** 某开关是否开。键不在 → 关；整个 features 不在 → 开（后台没配过）。*/
    fun featureEnabled(name: String): Boolean {
        val j = snapshot ?: return true
        val f = j.optJSONObject("features") ?: return true
        return f.optBoolean(name, false)
    }

    /** 服务端有没有接管过开关。*/
    fun featuresConfigured(): Boolean = snapshot?.has("features") == true

    fun allow(): Boolean = snapshot?.optBoolean("allow", true) ?: true

    fun maintenance(): Boolean = snapshot?.optBoolean("maintenance", false) == true

    fun maintenanceTitle(): String = snapshot?.optString("maintenance_title").orEmpty()

    fun maintenanceText(): String = snapshot?.optString("maintenance_text").orEmpty()

    fun maintenanceEndsAt(): String = snapshot?.optString("maintenance_ends_at").orEmpty()

    fun update(): Boolean = snapshot?.optBoolean("update", false) == true

    fun force(): Boolean = snapshot?.optBoolean("force", false) == true

    fun latest(): String = snapshot?.optString("latest").orEmpty()

    fun minVersion(): String = snapshot?.optString("minVersion").orEmpty()

    fun updateUrl(): String = snapshot?.optString("url").orEmpty()

    fun updateSize(): Long = snapshot?.optLong("size", 0L) ?: 0L

    fun updateMd5(): String = snapshot?.optString("md5").orEmpty()

    fun notes(): String = snapshot?.optString("notes").orEmpty()

    fun notice(): Notice? {
        val j = snapshot ?: return null
        val title = j.optString("notice_title")
        val body = j.optString("notice_body")
        val id = j.optString("notice_id")
        if (title.isBlank() && body.isBlank()) return null
        return Notice(id, title, body)
    }

    fun announcement(): String = snapshot?.optString("announcement").orEmpty()

    /**
     * 服务端下发的可用线路（纯地址）。
     *
     * 契约（2026-12-11 实测）：`lines` 是**对象数组** `{"name","base"}`（和 `/v1/app/config` 一致），
     * 另有 `line_urls` 是纯地址数组。取值顺序：
     * 1. `line_urls` 非空字符串数组 → 直接用；
     * 2. 否则读 `lines`：字符串元素直接取，对象元素取 `base`（空的跳过），混着也能取；
     * 3. 都没有 → 空列表（调用方按「没有云端线路」处理，绝不抛）。
     */
    fun lines(): List<String> {
        val j = snapshot ?: return emptyList()
        j.optJSONArray("line_urls")?.let { arr ->
            val urls = strings(arr)
            if (urls.isNotEmpty()) return urls
        }
        val arr = j.optJSONArray("lines") ?: return emptyList()
        val out = ArrayList<String>(arr.length())
        for (i in 0 until arr.length()) {
            val v = arr.opt(i)
            val s = when (v) {
                is String -> v
                is JSONObject -> v.optString("base")
                else -> ""
            }.trim()
            if (s.isNotEmpty()) out.add(s)
        }
        return out
    }

    /** 热配置子对象（goods / channels / payPlan / payStyle）。*/
    fun hotcfg(): JSONObject? = snapshot?.optJSONObject("hotcfg")

    fun hotcfgVersion(): Int = snapshot?.optInt("hotcfg_ver", 0) ?: 0

    /** 服务端时间（展示用）。*/
    fun serverTime(): String = snapshot?.optString("server_time").orEmpty()

    // 说明：`maintenance == true` 时把节拍压到 1 秒，是为了「维护一结束、遮罩立刻收起」；
    // 更新（update/force/latest/url）这块**只提供数据**，弹窗由调用方决定怎么弹。

    /** 只收字符串元素的数组（对象/数字一律跳过，免得把 `{"name":…}` 的 toString 当地址用）。*/
    private fun strings(arr: JSONArray): List<String> {
        val out = ArrayList<String>(arr.length())
        for (i in 0 until arr.length()) {
            val s = (arr.opt(i) as? String)?.trim().orEmpty()
            if (s.isNotEmpty()) out.add(s)
        }
        return out
    }
}

/**
 * 2026-12-14：服务端「有主动消息」指令（随 2 秒一次的 `/v1/app/bootstrap` 下发）。
 *
 * 后端生成端在服务器写好 `proactive_msg` 后，`bootstrap` 给带登录态的请求附一个
 * `proactive:{unread, latest, items}`。这里只存「有没有新未读」：
 * - [seq] 每次出现**新的 latest** 就 +1 → 主界面轮询循环立刻去拉 pending；
 * - [unread] 仍 > 0 说明还没 ack 成功 → 循环每 15 秒兜底重试一次。
 * 服务端回了 unread=0 就 [clear]。
 */
object ProactiveHint {
    @Volatile var unread: Int = 0
        private set
    @Volatile var latest: Long = 0L
        private set
    @Volatile var seq: Long = 0L
        private set
    /** 有未读的角色 id（服务端 hint.items[].persona_id）——本地 pref 没记到也能拉到。 */
    @Volatile private var pids: List<String> = emptyList()

    fun hasPid(pid: String): Boolean = pids.contains(pid)
    fun pids(): List<String> = pids

    @Synchronized
    fun onHint(u: Int, latestId: Long, pidList: List<String> = emptyList()) {
        if (u <= 0) { clear(); return }
        unread = u
        if (pidList.isNotEmpty()) pids = pidList
        if (latestId != latest) {
            latest = latestId
            seq++
        }
    }

    @Synchronized
    fun clear() {
        unread = 0
        latest = 0L
        pids = emptyList()
    }

    @Volatile private var lastReqAt = 0L

    /**
     * 冷启动 / 回前台（MainActivity.onStart/onResume）主动敲一下：主界面循环
     * 看到 seq 变了就立刻去拉 pending（500ms 内合并多次调用，onStart+onResume 不双拉）。
     */
    @Synchronized
    fun requestRefresh() {
        val now = System.currentTimeMillis()
        if (now - lastReqAt < 500L) return
        lastReqAt = now
        seq++
    }
}
