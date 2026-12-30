package com.aevis.android.core

import android.content.Context
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.aggregate.AggregateMetric
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ActiveCaloriesBurnedRecord
import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.RestingHeartRateRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * 健康数据（2026-12-31 / Android 2.0.12，连接器中心 → 健康数据）。
 *
 * 数据只来自本机 Android Health Connect（系统健康数据仓库），由用户在系统授权页逐项允许后
 * **只读**读取：步数、距离、活动消耗、心率、静息心率、睡眠、运动记录。
 * 不直接连接手环 / 手表，不做小米运动健康、华为健康云端同步，也不向 Health Connect 写任何数据。
 * 凭据 / 健康数据都不上传到 Aevis 服务器；AI 工具只把聚合后的文字摘要放进对话上下文。
 */
object HealthCenter {
    private const val PREF_UI = "aevis_connector"
    private const val PREF_AI = "healthAi"
    private const val IO_TIMEOUT_MS = 15_000L

    /** 只读权限集合：对应 Manifest 里的 android.permission.health.READ_*。 */
    val READ_PERMISSIONS: Set<String> = setOf(
        HealthPermission.getReadPermission(StepsRecord::class),
        HealthPermission.getReadPermission(DistanceRecord::class),
        HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class),
        HealthPermission.getReadPermission(HeartRateRecord::class),
        HealthPermission.getReadPermission(RestingHeartRateRecord::class),
        HealthPermission.getReadPermission(SleepSessionRecord::class),
        HealthPermission.getReadPermission(ExerciseSessionRecord::class),
    )

    /** 人类可读的权限说明，与 READ_PERMISSIONS 一一对应（顺序一致）。 */
    val PERMISSION_LABELS: List<Pair<String, String>> = listOf(
        HealthPermission.getReadPermission(StepsRecord::class) to "步数",
        HealthPermission.getReadPermission(DistanceRecord::class) to "距离",
        HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class) to "活动消耗（千卡）",
        HealthPermission.getReadPermission(HeartRateRecord::class) to "心率",
        HealthPermission.getReadPermission(RestingHeartRateRecord::class) to "静息心率",
        HealthPermission.getReadPermission(SleepSessionRecord::class) to "睡眠",
        HealthPermission.getReadPermission(ExerciseSessionRecord::class) to "运动记录",
    )

    // ---------------- 可用性 ----------------

    /** 当前设备是否有可用的 Health Connect（或系统自带健康数据模块）。失败按不可用处理。 */
    fun sdkStatus(ctx: Context): Int = runCatching { HealthConnectClient.getSdkStatus(ctx) }
        .getOrDefault(HealthConnectClient.SDK_UNAVAILABLE)

    fun isAvailable(ctx: Context): Boolean = sdkStatus(ctx) == HealthConnectClient.SDK_AVAILABLE

    /** 列表副标题（根据已授予权限）：不含任何健康数据，可在 IO 线程调用后回填 UI。 */
    fun grantedNote(granted: Set<String>): String = when {
        granted.isEmpty() -> "未授权 · 读取步数、心率、睡眠等（只读）"
        granted.containsAll(READ_PERMISSIONS) -> "已授权 · 只读本机健康数据"
        else -> "部分授权（已允许 ${granted.count { it in READ_PERMISSIONS }} / ${READ_PERMISSIONS.size} 项）· 点击查看"
    }

    /** 列表副标题（SDK 不可用时）。 */
    fun unavailableNote(status: Int): String =
        if (status == HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED) "需要更新 Health Connect · 点击查看"
        else "本机未安装 Health Connect · 点击查看"

    /** 连接器中心列表的副标题：同步取一次状态（调用方放 IO 线程）。 */
    fun listNote(ctx: Context): String {
        val st = sdkStatus(ctx)
        return if (st == HealthConnectClient.SDK_AVAILABLE) grantedNote(grantedBlocking(ctx).filter { it in READ_PERMISSIONS }.toSet())
        else unavailableNote(st)
    }

    // ---------------- 偏好开关 ----------------

    fun aiControlEnabled(ctx: Context): Boolean = runCatching {
        ctx.applicationContext.getSharedPreferences(PREF_UI, Context.MODE_PRIVATE).getBoolean(PREF_AI, true)
    }.getOrDefault(true)

    fun setAiControlEnabled(ctx: Context, on: Boolean) {
        runCatching {
            ctx.applicationContext.getSharedPreferences(PREF_UI, Context.MODE_PRIVATE).edit().putBoolean(PREF_AI, on).apply()
        }
    }

    // ---------------- 授权状态 ----------------

    private fun clientOrNull(ctx: Context): HealthConnectClient? =
        if (isAvailable(ctx)) runCatching { HealthConnectClient.getOrCreate(ctx.applicationContext) }.getOrNull() else null

    /** suspend：已授予的只读权限（只返回本页关心的 7 项）。 */
    suspend fun grantedPermissions(ctx: Context): Set<String> {
        val c = clientOrNull(ctx) ?: return emptySet()
        return runCatching { c.permissionController.getGrantedPermissions() }.getOrDefault(emptySet()).toSet()
    }

    /** 同步给 gating 用（调用方应在 IO 线程；有超时，无权限返回空集）。 */
    fun grantedBlocking(ctx: Context): Set<String> = runCatching {
        runBlocking(Dispatchers.IO) {
            withTimeoutOrNull(4_000L) { grantedPermissions(ctx) } ?: emptySet()
        }
    }.getOrDefault(emptySet())

    /** AI 工具 gating：Health Connect 可用且至少授予了一项只读权限。 */
    fun hasReadPermission(ctx: Context): Boolean = grantedBlocking(ctx).any { it in READ_PERMISSIONS }

    /** AI 工具是否应下发给模型：有权限 + 用户没有在连接器里关掉健康数据 AI 开关。 */
    fun aiToolsReady(ctx: Context): Boolean = aiControlEnabled(ctx) && hasReadPermission(ctx)

    // ---------------- 数据模型 ----------------

    /**
     * 一次快照。所有数值为 null 表示“没有读到/没授权/没有记录”，绝不填 0 冒充。
     * [granted] 为本次已授予的权限；[missing] 为未授予的权限标签。
     */
    data class Snapshot(
        val dayStart: Instant,
        val at: Instant,
        val steps: Long? = null,
        val distanceKm: Double? = null,
        val activeKcal: Double? = null,
        val heartRate: Long? = null,
        val heartRateAt: Instant? = null,
        val restingHeartRate: Long? = null,
        val restingHeartRateAt: Instant? = null,
        val sleepMinutes: Int? = null,
        val sleepWindows: Int = 0,
        val lastWorkout: Workout? = null,
        val granted: Set<String> = emptySet(),
        val notes: List<String> = emptyList(),
    ) {
        val missing: List<String> get() = PERMISSION_LABELS.filter { it.first !in granted }.map { it.second }
    }

    data class Workout(
        val exerciseType: Int,
        val title: String,
        val start: Instant,
        val end: Instant,
    ) {
        val minutes: Int get() = ((end.toEpochMilli() - start.toEpochMilli()) / 60000L).toInt().coerceAtLeast(0)
    }

    // ---------------- 读取：真实调用 Health Connect ----------------

    /**
     * 读取一次摘要（今日步数/距离/活动千卡，最近 24h 内心率与睡眠，最近静息心率，近 14 天最近一次运动）。
     * 每个指标单独判断权限、单独捕获异常，某一项失败不影响其他项。
     */
    suspend fun snapshot(ctx: Context): Snapshot {
        val now = Instant.now()
        val zone = ZoneId.systemDefault()
        val dayStart = ZonedDateTime.now(zone).toLocalDate().atStartOfDay(zone).toInstant()
        val c = clientOrNull(ctx) ?: return Snapshot(dayStart, now, notes = listOf("本机没有可用的 Health Connect"))
        val granted = runCatching { c.permissionController.getGrantedPermissions() }.getOrDefault(emptySet()).intersect(READ_PERMISSIONS)
        val notes = ArrayList<String>()
        fun has(perm: String) = perm in granted
        suspend fun <T> part(label: String, block: suspend () -> T): T? {
            return try {
                block()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: SecurityException) {
                notes.add("${label}：系统未授权或权限被收回")
                null
            } catch (e: Throwable) {
                notes.add("${label}：读取失败（${(e.message ?: e.javaClass.simpleName).take(60)}）")
                null
            }
        }

        // 今日：步数 / 距离 / 活动消耗
        val todayRange = TimeRangeFilter.between(dayStart, now)
        val steps = if (has(HealthPermission.getReadPermission(StepsRecord::class))) part("步数") {
            val r = c.aggregate(AggregateRequest(setOf(StepsRecord.COUNT_TOTAL), todayRange))
            if (r.contains(StepsRecord.COUNT_TOTAL)) r[StepsRecord.COUNT_TOTAL] else null
        } else null
        val distanceKm = if (has(HealthPermission.getReadPermission(DistanceRecord::class))) part("距离") {
            val r = c.aggregate(AggregateRequest(setOf(DistanceRecord.DISTANCE_TOTAL), todayRange))
            if (r.contains(DistanceRecord.DISTANCE_TOTAL)) r[DistanceRecord.DISTANCE_TOTAL]?.inKilometers else null
        } else null
        val kcal = if (has(HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class))) part("活动消耗") {
            val r = c.aggregate(AggregateRequest(setOf(ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL), todayRange))
            if (r.contains(ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL)) r[ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL]?.inKilocalories else null
        } else null

        // 最近一次心率（过去 24h，取最新记录里时间最晚的采样）
        var hr: Long? = null
        var hrAt: Instant? = null
        if (has(HealthPermission.getReadPermission(HeartRateRecord::class))) part("心率") {
            val res = c.readRecords(ReadRecordsRequest(
                recordType = HeartRateRecord::class,
                timeRangeFilter = TimeRangeFilter.between(now.minus(Duration.ofHours(24)), now),
                ascendingOrder = false,
                pageSize = 30,
            ))
            val newest = res.records.flatMap { it.samples }.maxByOrNull { it.time }
            hr = newest?.beatsPerMinute
            hrAt = newest?.time
        }

        // 最近一次静息心率（过去 14 天）
        var rhr: Long? = null
        var rhrAt: Instant? = null
        if (has(HealthPermission.getReadPermission(RestingHeartRateRecord::class))) part("静息心率") {
            val res = c.readRecords(ReadRecordsRequest(
                recordType = RestingHeartRateRecord::class,
                timeRangeFilter = TimeRangeFilter.between(now.minus(Duration.ofDays(14)), now),
                ascendingOrder = false,
                pageSize = 1,
            ))
            val newest = res.records.maxByOrNull { it.time }
            rhr = newest?.beatsPerMinute
            rhrAt = newest?.time
        }

        // 过去 24h 睡眠：只累加“已睡着”的阶段（深睡/浅睡/REM/笼统的睡眠），排除清醒、卧床、离床、未知。
        var sleepMin: Int? = null
        var windows = 0
        if (has(HealthPermission.getReadPermission(SleepSessionRecord::class))) part("睡眠") {
            val from = now.minus(Duration.ofHours(24))
            val res = c.readRecords(ReadRecordsRequest(
                recordType = SleepSessionRecord::class,
                timeRangeFilter = TimeRangeFilter.between(from, now),
                ascendingOrder = false,
                pageSize = 100,
            ))
            var ms = 0L
            for (s in res.records) {
                val stages = s.stages
                if (stages.isEmpty()) {
                    // 没有分期信息的睡眠会话：按会话整体计为睡眠，但仍裁到 24h 窗口内。
                    ms += overlapMs(maxOf(s.startTime, from), minOf(s.endTime, now))
                } else {
                    for (st in stages) {
                        val asleep = when (st.stage) {
                            SleepSessionRecord.STAGE_TYPE_SLEEPING,
                            SleepSessionRecord.STAGE_TYPE_LIGHT,
                            SleepSessionRecord.STAGE_TYPE_DEEP,
                            SleepSessionRecord.STAGE_TYPE_REM -> true
                            else -> false
                        }
                        if (asleep) ms += overlapMs(maxOf(st.startTime, from), minOf(st.endTime, now))
                    }
                }
            }
            windows = res.records.size
            sleepMin = if (ms > 0) (ms / 60000L).toInt() else null
        }

        // 近 14 天运动记录：最近一次
        val lastWorkout: Workout? = if (has(HealthPermission.getReadPermission(ExerciseSessionRecord::class))) part("运动记录") {
            val res = c.readRecords(ReadRecordsRequest(
                recordType = ExerciseSessionRecord::class,
                timeRangeFilter = TimeRangeFilter.between(now.minus(Duration.ofDays(14)), now),
                ascendingOrder = false,
                pageSize = 30,
            ))
            res.records.maxByOrNull { it.startTime }?.let { e ->
                Workout(
                    exerciseType = e.exerciseType,
                    title = (e.title ?: "").trim(),
                    start = e.startTime,
                    end = e.endTime,
                )
            }
        } else null

        return Snapshot(
            dayStart = dayStart,
            at = now,
            steps = steps,
            distanceKm = distanceKm,
            activeKcal = kcal,
            heartRate = hr,
            heartRateAt = hrAt,
            restingHeartRate = rhr,
            restingHeartRateAt = rhrAt,
            sleepMinutes = sleepMin,
            sleepWindows = windows,
            lastWorkout = lastWorkout,
            granted = granted,
            notes = notes,
        )
    }

    private fun overlapMs(a: Instant, b: Instant): Long = if (b.isAfter(a)) Duration.between(a, b).toMillis() else 0L

    /** 近 [days] 天运动记录（新的在前，最多 50 条）。 */
    suspend fun workouts(ctx: Context, days: Int): List<Workout> {
        val now = Instant.now()
        val from = now.minus(Duration.ofDays(days.toLong()))
        val c = clientOrNull(ctx) ?: return emptyList()
        val granted = runCatching { c.permissionController.getGrantedPermissions() }.getOrDefault(emptySet())
        if (HealthPermission.getReadPermission(ExerciseSessionRecord::class) !in granted) return emptyList()
        val res = c.readRecords(ReadRecordsRequest(
            recordType = ExerciseSessionRecord::class,
            timeRangeFilter = TimeRangeFilter.between(from, now),
            ascendingOrder = false,
            pageSize = 50,
        ))
        return res.records.sortedByDescending { it.startTime }.map { e ->
            Workout(exerciseType = e.exerciseType, title = (e.title ?: "").trim(), start = e.startTime, end = e.endTime)
        }
    }

    // ---------------- 展示格式 ----------------

    /** 运动类型 → 中文。Health Connect 的标准运动类型（其它归为“其它运动”）。 */
    fun exerciseName(type: Int, title: String = ""): String {
        val zh = when (type) {
            ExerciseSessionRecord.EXERCISE_TYPE_BADMINTON -> "羽毛球"
            ExerciseSessionRecord.EXERCISE_TYPE_BASKETBALL -> "篮球"
            ExerciseSessionRecord.EXERCISE_TYPE_BIKING -> "骑行"
            ExerciseSessionRecord.EXERCISE_TYPE_DANCING -> "跳舞"
            ExerciseSessionRecord.EXERCISE_TYPE_ELLIPTICAL -> "椭圆机"
            ExerciseSessionRecord.EXERCISE_TYPE_HIGH_INTENSITY_INTERVAL_TRAINING -> "高强度间歇训练"
            ExerciseSessionRecord.EXERCISE_TYPE_HIKING -> "徒步"
            ExerciseSessionRecord.EXERCISE_TYPE_PILATES -> "普拉提"
            ExerciseSessionRecord.EXERCISE_TYPE_RUNNING -> "跑步"
            ExerciseSessionRecord.EXERCISE_TYPE_RUNNING_TREADMILL -> "跑步机"
            ExerciseSessionRecord.EXERCISE_TYPE_STAIR_CLIMBING -> "爬楼梯"
            ExerciseSessionRecord.EXERCISE_TYPE_STAIR_CLIMBING_MACHINE -> "爬楼机"
            ExerciseSessionRecord.EXERCISE_TYPE_STRENGTH_TRAINING -> "力量训练"
            ExerciseSessionRecord.EXERCISE_TYPE_SWIMMING_OPEN_WATER -> "公开水域游泳"
            ExerciseSessionRecord.EXERCISE_TYPE_SWIMMING_POOL -> "泳池游泳"
            ExerciseSessionRecord.EXERCISE_TYPE_TABLE_TENNIS -> "乒乓球"
            ExerciseSessionRecord.EXERCISE_TYPE_TENNIS -> "网球"
            ExerciseSessionRecord.EXERCISE_TYPE_VOLLEYBALL -> "排球"
            ExerciseSessionRecord.EXERCISE_TYPE_WALKING -> "步行"
            ExerciseSessionRecord.EXERCISE_TYPE_YOGA -> "瑜伽"
            else -> "其它运动"
        }
        return if (title.isNotBlank()) "$zh · ${title.take(30)}" else zh
    }

    fun formatDuration(minutes: Int): String {
        val h = minutes / 60
        val m = minutes % 60
        return if (h > 0) "${h} 小时 ${m} 分钟" else "${m} 分钟"
    }

    fun formatKm(km: Double): String = String.format(Locale.US, "%.2f km", km)

    fun formatKcal(kcal: Double): String = "${kcal.toInt()} 千卡"

    private val timeFmt = DateTimeFormatter.ofPattern("MM-dd HH:mm", Locale.CHINA).withZone(ZoneId.systemDefault())
    fun formatTime(t: Instant?): String = t?.let { timeFmt.format(it) } ?: ""

    // ---------------- AI 工具文本（中文、不抛异常） ----------------

    private const val HINT = "请如实告诉用户没有读到，不要编造数字，也不要做医疗诊断。"

    /** `get_health_summary`：今日指标 + 最近心率/静息心率/睡眠/最近运动。 */
    fun toolSummary(ctx: Context): String {
        val s = runBlocking(Dispatchers.IO) {
            withTimeoutOrNull(IO_TIMEOUT_MS) { runCatching { snapshot(ctx) }.getOrElse { e ->
                Snapshot(Instant.now(), Instant.now(), notes = listOf("读取失败（${(e.message ?: e.javaClass.simpleName).take(60)}）"))
            } }
        } ?: return "失败：读取健康数据超时。$HINT"
        if (s.granted.isEmpty()) {
            return "失败：用户还没有授权 Aevis 读取健康数据。请让用户到 设置 → 连接器中心 → 健康数据 里授权，$HINT"
        }
        val sb = StringBuilder()
        sb.append("健康数据摘要（来自手机 Health Connect，只读；时间 ${formatTime(s.at)}）\n")
        sb.append("今日（自 ${formatTime(s.dayStart)} 起）：")
        val today = ArrayList<String>()
        s.steps?.let { today.add("步数 $it 步") }
        s.distanceKm?.let { today.add("距离 ${formatKm(it)}") }
        s.activeKcal?.let { today.add("活动消耗 ${formatKcal(it)}") }
        sb.append(today.joinToString("，").ifEmpty { "没有读到今日步数/距离/活动消耗的记录" }).append("\n")
        val sleep = s.sleepMinutes
        sb.append("睡眠（过去 24 小时已睡着时长）：")
        if (sleep != null) sb.append(formatDuration(sleep)) else if (s.missing.contains("睡眠")) sb.append("未授权睡眠权限") else sb.append("过去 24 小时没有读到睡眠记录")
        sb.append("\n")
        sb.append("最近一次心率（过去 24 小时）：")
        if (s.heartRate != null) sb.append("${s.heartRate} 次/分（${formatTime(s.heartRateAt)}）") else if (s.missing.contains("心率")) sb.append("未授权心率权限") else sb.append("过去 24 小时没有读到心率记录")
        sb.append("\n")
        sb.append("最近一次静息心率（过去 14 天）：")
        if (s.restingHeartRate != null) sb.append("${s.restingHeartRate} 次/分（${formatTime(s.restingHeartRateAt)}）") else if (s.missing.contains("静息心率")) sb.append("未授权静息心率权限") else sb.append("过去 14 天没有读到静息心率记录")
        sb.append("\n")
        sb.append("最近一次运动（过去 14 天）：")
        val w = s.lastWorkout
        sb.append(if (w != null) "${exerciseName(w.exerciseType, w.title)}，${formatTime(w.start)} 开始，时长约 ${formatDuration(w.minutes)}" else if (s.missing.contains("运动记录")) "未授权运动记录权限" else "过去 14 天没有读到运动记录")
        sb.append("\n")
        if (s.missing.isNotEmpty()) sb.append("未授权/未读取的项：${s.missing.joinToString("、")}。")
        if (s.notes.isNotEmpty()) sb.append("读取备注：${s.notes.joinToString("；")}。")
        sb.append("以上只是本机记录到的数据；缺失的项含义是“没读到”，不代表身体没有活动。$HINT")
        return sb.toString().trim()
    }

    /** `get_health_workouts`：近 N 天运动记录。 */
    fun toolWorkouts(ctx: Context, daysRaw: Int): String {
        val days = daysRaw.coerceIn(1, 90)
        val r = runBlocking(Dispatchers.IO) {
            withTimeoutOrNull(IO_TIMEOUT_MS) { runCatching { workouts(ctx, days) }.getOrNull() }
        }
        if (r == null) {
            val granted = grantedBlocking(ctx)
            if (granted.isEmpty()) return "失败：用户还没有授权 Aevis 读取健康数据。请让用户到 设置 → 连接器中心 → 健康数据 里授权，$HINT"
            val hasExercise = HealthPermission.getReadPermission(ExerciseSessionRecord::class) in granted
            if (!hasExercise) return "用户没有授权“运动记录”权限，读不到运动数据。请让用户到 设置 → 连接器中心 → 健康数据 里补充授权，$HINT"
            return "失败：读取运动记录超时或出错。$HINT"
        }
        if (r.isEmpty()) {
            val granted = runCatching { runBlocking(Dispatchers.IO) { withTimeoutOrNull(4_000L) { grantedPermissions(ctx) } } }.getOrNull().orEmpty()
            return if (HealthPermission.getReadPermission(ExerciseSessionRecord::class) !in granted)
                "用户没有授权“运动记录”权限，读不到运动数据。请让用户到 设置 → 连接器中心 → 健康数据 里补充授权，$HINT"
            else "过去 $days 天没有读到运动记录（没有记录就是没读到，不要编造）。"
        }
        val sb = StringBuilder()
        sb.append("近 $days 天的运动记录（来自手机 Health Connect；最多列出 50 条，按时间从新到旧）：\n")
        for (w in r) {
            sb.append("- ${exerciseName(w.exerciseType, w.title)}｜${formatTime(w.start)}｜约 ${formatDuration(w.minutes)}\n")
        }
        sb.append("以上只是本机记录到的运动；没有记录就是没读到，不要编造。$HINT")
        return sb.toString().trim()
    }
}
