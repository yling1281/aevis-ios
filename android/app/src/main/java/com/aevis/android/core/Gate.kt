package com.aevis.android.core

import android.content.Context
import com.aevis.android.data.Api
import org.json.JSONArray
import org.json.JSONObject

/**
 * 启动门禁 + 服务端配置快照（2026-11-29 建，2026-12-30 改为真客户端冷启动）。
 *
 * ## 一句话
 * 功能开关 / 线路 / 模型仍由服务端下发，但**首屏不再锁死在公网请求上**：
 * 本地签名缓存先渲染进主界面，`/v1/app/gate` 在后台短超时异步校验；
 * 真有维护 / 封禁再弹拦截，弱网 / 超时 / 断网一律静默沿用缓存。
 *
 * ```text
 * 启动 ──▶ [cachedAllow] 签名缓存 ──有──▶ 主界面（同时后台异步 checkFast）
 *              │ 无                         │
 *              ▼                            ├─ ALLOW      → 更新快照
 *         极短等待（≤2.5s）                   ├─ MAINTENANCE/BLOCKED → 弹拦截
 *              │                            └─ NEED_NETWORK → 静默忽略
 *              └──▶ 放行（fail-open），后台继续校验
 * ```
 *
 * ## 硬规矩
 * 1. 落盘缓存必须过 [CacheSig] HMAC 校验，篡改 / 损坏一律当没有。
 * 2. 服务端明确 `maintenance=true` 或 `allow=false` 时仍然拦得住（后置弹层）。
 * 3. 老服务端还没有 `/v1/app/gate`（404）时降级走 `/v1/app/config`，标记 `legacy`。
 *
 * ## 快照
 * [Snapshot] 是「服务端说了算」的全部内容，进门后由 `Api.applySnapshot()` 灌进运行时，
 * 同时用 [CacheSig] 签名落盘当**离线骨架**（7 天有效，超时作废）。
 */
object Gate {

    /** 缓存槽名。签名不过 / 过期 → 读出来就是 null。*/
    private const val K_SNAPSHOT = "gate_snapshot_v1"

    /** 离线骨架有效期：7 天。用于冷启动秒进，后台异步校验会不断刷新它。*/
    private const val SNAPSHOT_TTL = 7 * 24 * 3600L

    /**
     * 门禁状态。`ALLOW` 是唯一能进主界面的状态。
     *
     * `MAINTENANCE`（2026-12-05，1.1.118）：服务端 `maintenance=true` 时的**整页拦截** ——
     * 不管 `allow` 给的是真是假都停在这一页，只有「重试」能出去。对齐 iOS 2.37。
     */
    enum class State { CHECKING, ALLOW, NEED_NETWORK, BLOCKED, MAINTENANCE }

    /** 一条可用线路（界面只显示 [label] / [note]，地址只在网络层用）。*/
    data class LineSpec(
        val id: Int,
        val base: String,
        val label: String,
        val note: String,
        val chat: Boolean = true
    )

    /** 一个可选模型（`label` 由后台配，客户端不自己编名字）。*/
    data class ModelSpec(
        val id: String,
        val label: String,
        val note: String = "",
        val points: Double = 0.0
    )

    /** 服务端配置快照。*/
    data class Snapshot(
        val features: Map<String, Boolean> = emptyMap(),
        val lines: List<LineSpec> = emptyList(),
        val models: List<ModelSpec> = emptyList(),
        val notice: String = "",
        val minVersion: String = "",
        val fetchedAt: Long = 0L,
        /** 服务端有没有下发 `features`（没下发 = 老后端，未出现的键按「开」兼容）。*/
        val featureSynced: Boolean = false,
        /** 这份配置有没有通过签名校验。*/
        val trusted: Boolean = false
    )

    /** [check] 的返回值。*/
    data class Result(
        val state: State,
        val message: String = "",
        val snapshot: Snapshot? = null,
        /** true = 老服务端没有门禁接口，走的是降级路径。*/
        val legacy: Boolean = false,
        /** 维护页标题（`maintenance` 是对象时服务端给的原话，空 = 客户端兜底文案）。*/
        val title: String = "",
        /** 维护预计恢复时间（`ends_at` / `endsAt`，空 = 不显示）。*/
        val endsAt: String = ""
    )

    /**
     * 读维护标记（2026-12-05）。兼容三种下发形状：
     *   · `"maintenance": true`
     *   · `"maintenance": {"enabled": true, "title": …, "message": …, "ends_at": …}`
     *   · 顶层 `"maint_enabled" / "maintenance_enabled"`（老后台）
     */
    private class Maint(
        val on: Boolean,
        val title: String,
        val message: String,
        val endsAt: String
    )

    private fun maintOf(data: JSONObject): Maint {
        val o = data.opt("maintenance")
        if (o is JSONObject) {
            return Maint(
                on = o.optBoolean("enabled", false) || o.optBoolean("on", false),
                title = o.optString("title"),
                message = o.optString("message").ifBlank { o.optString("msg") },
                endsAt = o.optString("ends_at").ifBlank { o.optString("endsAt") }
            )
        }
        val on = (o is Boolean && o) ||
                data.optBoolean("maint_enabled", false) ||
                data.optBoolean("maintenance_enabled", false)
        return Maint(
            on = on,
            title = data.optString("maintenance_title"),
            message = data.optString("maintenance_message").ifBlank {
                data.optString("maintenance_msg")
            },
            endsAt = data.optString("maintenance_ends_at").ifBlank {
                data.optString("maintenance_endsAt")
            }
        )
    }

    /**
     * 过一次门禁。**必须在 IO 线程调**（会阻塞网络）。
     *
     * @param ctx 用于读写签名骨架缓存
     * @param fast 启动异步校验用：只打一条线、硬超时 3 秒，失败静默
     */
    fun check(ctx: Context, fast: Boolean = false): Result {
        val raw = if (fast) Api.fetchGateFast() else Api.fetchGate()

        // ---- 网络层失败：断网 / 超时 / DNS ----
        if (raw.code <= 0) {
            return Result(State.NEED_NETWORK, raw.msg.ifBlank { "连不上服务器" })
        }
        // ---- 端点还没上线（后端未部署门禁接口）：降级 /v1/app/config ----
        // fast 模式下不二次打网络：首屏已放行，AppBootstrap 2 秒轮询会兜住配置。
        if (raw.code == 404 || raw.code == 501) {
            return if (fast) Result(State.NEED_NETWORK, raw.msg) else legacyCheck(ctx)
        }
        if (raw.code !in 200..299) {
            // 5xx 也算「暂时进不去」，让用户重试，不要放行
            return Result(State.NEED_NETWORK, raw.msg.ifBlank { "服务器返回 ${raw.code}" })
        }

        val data = raw.data ?: return Result(State.NEED_NETWORK, "服务器没给配置")

        // ---- 签名：有 sig 就必须过；不过 = 当作没联上 ----
        val hasSig = data.optString("sig").isNotBlank()
        if (hasSig && (!CacheSig.verify(data) || !CacheSig.fresh(data))) {
            return Result(State.NEED_NETWORK, "服务器校验未通过，请重试")
        }

        // ---- 维护模式（2026-12-05）：**先于 allow 判断** ----
        // 用户口径：「maintenance=true 时无论 allow 与否都进维修页」。
        // 所以这里必须放在 `allow` 之前 —— 维护期间后台可能仍然 allow=true，
        // 只看 allow 的话维护公告就永远挡不住人。
        // 也放在 `has("allow")` 判断之前：维护中的后端可能整段配置都不下发。
        val m = maintOf(data)
        if (m.on) {
            return Result(
                State.MAINTENANCE,
                m.message.ifBlank { "我们正在升级服务，请稍后再来。" },
                snapshotOf(data, trusted = hasSig),
                legacy = false,
                title = m.title,
                endsAt = m.endsAt
            )
        }

        // 端点存在但**还没实现 allow 字段**（灰度上线中间态）→ 按「未部署」走降级，
        // 不然半个接口会把所有用户挡在门外。
        if (!data.has("allow")) return if (fast) Result(State.NEED_NETWORK, "") else legacyCheck(ctx)

        // ---- allow ----
        if (!data.optBoolean("allow", false)) {
            val msg = data.optString("msg").ifBlank { "服务暂时不可用，请稍后再试" }
            return Result(State.BLOCKED, msg)
        }

        val snap = snapshotOf(data, trusted = hasSig)
        Api.applySnapshot(snap)
        saveSkeleton(ctx, snap)
        return Result(State.ALLOW, data.optString("msg"), snap, legacy = false)
    }

    /**
     * 老后端降级路径：`/v1/app/config` 有 `features` / `lines` 就先用着。
     * 拿不到配置（断网）→ 依然不放行。
     */
    private fun legacyCheck(ctx: Context): Result {
        val raw = Api.fetchAppConfig()
        if (raw.code <= 0) return Result(State.NEED_NETWORK, raw.msg.ifBlank { "连不上服务器" })
        if (raw.code !in 200..299) {
            return Result(State.NEED_NETWORK, raw.msg.ifBlank { "服务器返回 ${raw.code}" })
        }
        val data = raw.data ?: return Result(State.NEED_NETWORK, "服务器没给配置")
        val hasSig = data.optString("sig").isNotBlank()
        if (hasSig && (!CacheSig.verify(data) || !CacheSig.fresh(data))) {
            return Result(State.NEED_NETWORK, "服务器校验未通过，请重试")
        }
        // 老后端也可能带维护标记（同一套字段），一样拦。
        val m = maintOf(data)
        if (m.on) {
            return Result(
                State.MAINTENANCE,
                m.message.ifBlank { "我们正在升级服务，请稍后再来。" },
                snapshotOf(data, trusted = hasSig),
                legacy = true,
                title = m.title,
                endsAt = m.endsAt
            )
        }
        val snap = snapshotOf(data, trusted = hasSig)
        Api.applySnapshot(snap)
        saveSkeleton(ctx, snap)
        return Result(State.ALLOW, "", snap, legacy = true)
    }

    /** 解析服务端数据 → [Snapshot]。缺字段一律当空，不猜。*/
    private fun snapshotOf(data: JSONObject, trusted: Boolean): Snapshot {
        val features = LinkedHashMap<String, Boolean>()
        val f = data.optJSONObject("features")
        if (f != null) {
            val it = f.keys()
            while (it.hasNext()) {
                val k = it.next()
                val v = f.opt(k)
                features[k] = when (v) {
                    is Boolean -> v
                    is Number -> v.toInt() != 0
                    is String -> v.equals("true", ignoreCase = true) || v == "1"
                    else -> false
                }
            }
        }

        val lines = ArrayList<LineSpec>()
        val la = data.optJSONArray("lines")
        if (la != null) {
            for (i in 0 until la.length()) {
                val o = la.optJSONObject(i) ?: continue
                val base = o.optString("base").trim()
                if (!base.startsWith("http")) continue
                lines.add(
                    LineSpec(
                        id = o.optInt("id", i + 1),
                        base = base,
                        label = o.optString("label").ifBlank { "线路 ${i + 1}" },
                        note = o.optString("note"),
                        chat = o.optBoolean("chat", true)
                    )
                )
            }
        }

        val models = ArrayList<ModelSpec>()
        val ma = data.optJSONArray("models")
        if (ma != null) {
            for (i in 0 until ma.length()) {
                val o = ma.optJSONObject(i) ?: continue
                val id = o.optString("id").ifBlank { o.optString("model") }
                if (id.isBlank()) continue
                models.add(
                    ModelSpec(
                        id = id,
                        label = o.optString("label").ifBlank { id },
                        note = o.optString("note"),
                        points = o.optDouble("points", 0.0)
                    )
                )
            }
        }

        return Snapshot(
            features = features,
            lines = lines,
            models = models,
            notice = data.optString("notice"),
            minVersion = data.optString("min_version").ifBlank { data.optString("minVersion") },
            fetchedAt = System.currentTimeMillis(),
            featureSynced = features.isNotEmpty(),
            trusted = trusted
        )
    }

    // ---------------- 只读骨架 ----------------

    /**
     * 冷启动**网络之前**先把上次的骨架读出来（签名验过才用）。
     *
     * 2026-12-30 起这份缓存同时承担「离线放行」：只有服务端 `allow=true`
     * 时才会写它，所以读得到就说明上次被服务端允许过，可以直接渲染主界面，
     * 云端校验放到后台跑。篡改 / 过期 / 损坏由 [CacheSig.get] 一律挡掉。
     */
    fun loadSkeleton(ctx: Context): Snapshot? {
        val payload = CacheSig.get(ctx, K_SNAPSHOT) ?: return null
        return runCatching { snapshotFromJson(JSONObject(payload)) }.getOrNull()
    }

    /** 离线放行入口：[loadSkeleton] 有可信缓存就把快照灌进运行时并返回它。*/
    fun cachedAllow(ctx: Context): Snapshot? {
        val snap = runCatching { loadSkeleton(ctx) }.getOrNull() ?: return null
        runCatching { Api.applySnapshot(snap) }
        return snap
    }

    /** 落一份签名骨架（供 [loadSkeleton] 冷启动用，也给 `Api.refreshConfig` 复用）。*/
    fun persist(ctx: Context, snap: Snapshot) = saveSkeleton(ctx, snap)

    private fun saveSkeleton(ctx: Context, snap: Snapshot) {
        val o = JSONObject()
            .put("notice", snap.notice)
            .put("min_version", snap.minVersion)
            .put("feature_synced", snap.featureSynced)
            .put("trusted", snap.trusted)
            .put("fetched_at", snap.fetchedAt)
        val fa = JSONObject()
        for ((k, v) in snap.features) fa.put(k, v)
        o.put("features", fa)
        val la = JSONArray()
        for (l in snap.lines) {
            la.put(
                JSONObject().put("id", l.id).put("base", l.base)
                    .put("label", l.label).put("note", l.note).put("chat", l.chat)
            )
        }
        o.put("lines", la)
        val ma = JSONArray()
        for (m in snap.models) {
            ma.put(JSONObject().put("id", m.id).put("label", m.label)
                .put("note", m.note).put("points", m.points))
        }
        o.put("models", ma)
        CacheSig.put(ctx, K_SNAPSHOT, o.toString(), SNAPSHOT_TTL)
    }

    private fun snapshotFromJson(o: JSONObject): Snapshot {
        val features = LinkedHashMap<String, Boolean>()
        o.optJSONObject("features")?.let { f ->
            val it = f.keys()
            while (it.hasNext()) {
                val k = it.next()
                features[k] = f.optBoolean(k, false)
            }
        }
        val lines = ArrayList<LineSpec>()
        o.optJSONArray("lines")?.let { la ->
            for (i in 0 until la.length()) {
                val x = la.optJSONObject(i) ?: continue
                lines.add(
                    LineSpec(
                        x.optInt("id", i + 1), x.optString("base"),
                        x.optString("label"), x.optString("note"), x.optBoolean("chat", true)
                    )
                )
            }
        }
        val models = ArrayList<ModelSpec>()
        o.optJSONArray("models")?.let { ma ->
            for (i in 0 until ma.length()) {
                val x = ma.optJSONObject(i) ?: continue
                models.add(
                    ModelSpec(
                        x.optString("id"), x.optString("label"),
                        x.optString("note"), x.optDouble("points", 0.0)
                    )
                )
            }
        }
        return Snapshot(
            features = features, lines = lines, models = models,
            notice = o.optString("notice"), minVersion = o.optString("min_version"),
            fetchedAt = o.optLong("fetched_at"), featureSynced = o.optBoolean("feature_synced"),
            trusted = o.optBoolean("trusted")
        )
    }
}
