import Foundation
import HealthKit

/// 本机 Apple 健康（HealthKit）读取中心。
/// 所有查询都在这台手机上通过 HealthKit 官方接口完成，数据不经过 Aevis 服务器。
final class HealthDataCenter: ObservableObject {
    static let shared = HealthDataCenter()

    private let store = HKHealthStore()

    /// unavailable / notDetermined / requested
    @Published var authState: String = "notDetermined"
    @Published var lastRefresh: Date?
    @Published var errorText: String = ""

    // 今日概览
    @Published var steps: Int?
    @Published var distanceKm: Double?
    @Published var activeKcal: Double?
    // 心率
    @Published var heartRate: Double?
    @Published var heartRateAt: Date?
    @Published var restingHeartRate: Double?
    // 睡眠
    @Published var sleepMinutes: Int?
    // 最近运动
    @Published var workouts: [RecentWorkout] = []

    struct RecentWorkout: Identifiable {
        let id = UUID()
        let name: String
        let start: Date
        let minutes: Int
        let kcal: Double?
    }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private init() {
        if !HKHealthStore.isHealthDataAvailable() { authState = "unavailable" }
    }

    // MARK: - 需要读取的类型

    private var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = []
        for id in [HKQuantityTypeIdentifier.stepCount,
                   .distanceWalkingRunning,
                   .activeEnergyBurned,
                   .heartRate,
                   .restingHeartRate] {
            if let t = HKQuantityType.quantityType(forIdentifier: id) { types.insert(t) }
        }
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { types.insert(sleep) }
        types.insert(HKObjectType.workoutType())
        return types
    }

    // MARK: - 授权

    /// 弹出系统健康授权面板（只读）。返回系统是否接受本次授权请求（HealthKit 出于隐私不告知用户是否逐项允许了读取）。
    @MainActor
    func requestAuthorization() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else {
            authState = "unavailable"
            return false
        }
        let types = readTypes
        do {
            let status = try await withCheckedThrowingContinuation { (c: CheckedContinuation<HKAuthorizationRequestStatus, Error>) in
                store.getRequestStatusForAuthorization(toShare: [], read: types) { st, err in
                    if let err { c.resume(throwing: err) } else { c.resume(returning: st) }
                }
            }
            if status == .shouldRequest {
                try await store.requestAuthorization(toShare: [], read: types)
            }
            authState = "requested"
            return true
        } catch {
            errorText = "请求健康权限失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 刷新当前授权状态（不弹窗）。已经请求过就记为 requested。
    @MainActor
    func refreshAuthState() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            authState = "unavailable"
            return
        }
        let types = readTypes
        let status: HKAuthorizationRequestStatus? = try? await withCheckedThrowingContinuation { (c: CheckedContinuation<HKAuthorizationRequestStatus, Error>) in
            store.getRequestStatusForAuthorization(toShare: [], read: types) { st, err in
                if let err { c.resume(throwing: err) } else { c.resume(returning: st) }
            }
        }
        if status == .unnecessary { authState = "requested" }
        else if status == .shouldRequest { authState = "notDetermined" }
    }

    // MARK: - 查询

    @MainActor
    func refresh() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            authState = "unavailable"
            return
        }
        errorText = ""
        let now = Date()
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: now)

        if let t = HKQuantityType.quantityType(forIdentifier: .stepCount) {
            let v = await sum(t, unit: .count(), from: dayStart, to: now)
            steps = v.map { Int($0.rounded()) }
        }
        if let t = HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning) {
            let v = await sum(t, unit: .meterUnit(with: .kilo), from: dayStart, to: now)
            distanceKm = v
        }
        if let t = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) {
            let v = await sum(t, unit: .kilocalorie(), from: dayStart, to: now)
            activeKcal = v
        }
        if let t = HKQuantityType.quantityType(forIdentifier: .heartRate) {
            let samples = await samples(t, from: now.addingTimeInterval(-24 * 3600), to: now, limit: 1)
            if let s = samples.first as? HKQuantitySample {
                heartRate = s.quantity.doubleValue(for: HKUnit.count().unitDivided(by: HKUnit.minute()))
                heartRateAt = s.endDate
            } else {
                heartRate = nil
                heartRateAt = nil
            }
        }
        if let t = HKQuantityType.quantityType(forIdentifier: .restingHeartRate) {
            let samples = await samples(t, from: now.addingTimeInterval(-3 * 24 * 3600), to: now, limit: 1)
            if let s = samples.first as? HKQuantitySample {
                restingHeartRate = s.quantity.doubleValue(for: HKUnit.count().unitDivided(by: HKUnit.minute()))
            } else {
                restingHeartRate = nil
            }
        }
        if let t = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) {
            let list = await samples(t, from: now.addingTimeInterval(-24 * 3600), to: now, limit: HKObjectQueryNoLimit)
            sleepMinutes = HealthDataCenter.sleepMinutes(from: list)
        }
        workouts = await fetchWorkouts(days: 14, limit: 8)
        lastRefresh = Date()
    }

    /// 一段睡眠里的实际睡着时长（分钟）：只统计 asleep 各阶段并合并重叠区间。
    nonisolated static func sleepMinutes(from list: [HKSample]) -> Int? {
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
        ]
        var spans: [(Date, Date)] = []
        for s in list {
            guard let c = s as? HKCategorySample, asleep.contains(c.value), c.endDate > c.startDate else { continue }
            spans.append((c.startDate, c.endDate))
        }
        guard !spans.isEmpty else { return nil }
        spans.sort { $0.0 < $1.0 }
        var total: TimeInterval = 0
        var curStart = spans[0].0
        var curEnd = spans[0].1
        for (s, e) in spans.dropFirst() {
            if s <= curEnd {
                if e > curEnd { curEnd = e }
            } else {
                total += curEnd.timeIntervalSince(curStart)
                curStart = s
                curEnd = e
            }
        }
        total += curEnd.timeIntervalSince(curStart)
        guard total > 0 else { return nil }
        return Int((total / 60).rounded())
    }

    private func fetchWorkouts(days: Int, limit: Int) async -> [RecentWorkout] {
        let now = Date()
        let d = max(1, min(90, days))
        let list = await samples(HKObjectType.workoutType(), from: now.addingTimeInterval(-Double(d) * 86400), to: now, limit: limit)
        return list.compactMap { s -> RecentWorkout? in
            guard let w = s as? HKWorkout else { return nil }
            var kcal: Double?
            if let t = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
               let q = w.statistics(for: t)?.sumQuantity() {
                kcal = q.doubleValue(for: .kilocalorie())
            }
            let mins = Int((w.endDate.timeIntervalSince(w.startDate) / 60).rounded())
            return RecentWorkout(name: HealthDataCenter.workoutName(w.workoutActivityType), start: w.startDate, minutes: max(0, mins), kcal: kcal)
        }
    }

    nonisolated static func workoutName(_ t: HKWorkoutActivityType) -> String {
        switch t {
        case .running: return "跑步"
        case .walking: return "步行"
        case .cycling: return "骑行"
        case .swimming: return "游泳"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "力量训练"
        case .highIntensityIntervalTraining: return "高强度间歇训练"
        case .yoga: return "瑜伽"
        case .pilates: return "普拉提"
        case .coreTraining: return "核心训练"
        case .badminton: return "羽毛球"
        case .basketball: return "篮球"
        case .tableTennis: return "乒乓球"
        case .soccer: return "足球"
        case .tennis: return "网球"
        case .hiking: return "徒步"
        case .stairClimbing: return "爬楼"
        case .rowing: return "划船"
        case .jumpRope: return "跳绳"
        case .dance: return "舞蹈"
        case .elliptical: return "椭圆机"
        case .mixedCardio: return "混合有氧"
        default: return "其他运动"
        }
    }

    private func sum(_ type: HKQuantityType, unit: HKUnit, from: Date, to: Date) async -> Double? {
        let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        return await withCheckedContinuation { (c: CheckedContinuation<Double?, Never>) in
            let q = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: pred, options: .cumulativeSum) { _, stats, _ in
                let v = stats?.sumQuantity()?.doubleValue(for: unit)
                c.resume(returning: v)
            }
            store.execute(q)
        }
    }

    private func samples(_ type: HKSampleType, from: Date, to: Date, limit: Int) async -> [HKSample] {
        let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return await withCheckedContinuation { (c: CheckedContinuation<[HKSample], Never>) in
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: limit, sortDescriptors: [sort]) { _, list, _ in
                c.resume(returning: list ?? [])
            }
            store.execute(q)
        }
    }

    // MARK: - 格式化（喂给模型 / 页面显示共用）

    nonisolated static func timeText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        if Calendar.current.isDateInToday(d) {
            f.dateFormat = "今天 HH:mm"
        } else if Calendar.current.isDateInYesterday(d) {
            f.dateFormat = "昨天 HH:mm"
        } else {
            f.dateFormat = "M月d日 HH:mm"
        }
        return f.string(from: d)
    }

    nonisolated static func minutesText(_ m: Int) -> String {
        if m >= 60 { return "\(m / 60) 小时 \(m % 60) 分钟" }
        return "\(m) 分钟"
    }

    /// 给 AI 的今日健康摘要文本。
    @MainActor
    func toolSummary() async -> String {
        guard HKHealthStore.isHealthDataAvailable() else {
            return "这台设备不支持 Apple 健康（HealthKit），拿不到健康数据。请如实告诉用户。"
        }
        await refresh()
        var lines: [String] = []
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 HH:mm"
        lines.append("【本机 Apple 健康摘要】生成于 \(f.string(from: Date()))，数据只来自这台手机的 HealthKit，没有上传服务器。")
        if let steps = steps { lines.append("今日步数：\(steps) 步") } else { lines.append("今日步数：没有记录（可能尚未授权读取，或今天还没有步数数据）") }
        if let distanceKm = distanceKm, distanceKm > 0 { lines.append(String(format: "今日步行+跑步距离：%.2f 公里", distanceKm)) } else { lines.append("今日步行+跑步距离：没有记录") }
        if let activeKcal = activeKcal, activeKcal > 0 { lines.append(String(format: "今日活动能量：%.0f 千卡", activeKcal)) } else { lines.append("今日活动能量：没有记录") }
        if let heartRate = heartRate {
            let when = heartRateAt.map { HealthDataCenter.timeText($0) } ?? ""
            lines.append(String(format: "最近一次心率：%.0f 次/分", heartRate) + (when.isEmpty ? "" : "（\(when)）"))
        } else {
            lines.append("最近一次心率：过去 24 小时没有记录")
        }
        if let restingHeartRate = restingHeartRate { lines.append(String(format: "最近静息心率：%.0f 次/分（最近一次记录）", restingHeartRate)) } else { lines.append("最近静息心率：最近 3 天没有记录") }
        if let sleepMinutes = sleepMinutes { lines.append("过去 24 小时睡眠合计：\(HealthDataCenter.minutesText(sleepMinutes))（只统计已睡着的阶段）") } else { lines.append("过去 24 小时睡眠：没有记录（或未授权读取睡眠数据）") }
        if let w = workouts.first {
            var s = "最近一次运动：\(w.name)，\(HealthDataCenter.timeText(w.start)) 开始，时长 \(w.minutes) 分钟"
            if let k = w.kcal { s += String(format: "，消耗 %.0f 千卡", k) }
            lines.append(s)
        } else {
            lines.append("最近一次运动：过去 14 天没有运动记录")
        }
        lines.append("注意：没有列出数值的项目就是没有读到记录，请直接说没有记录或可能没授权，不要编造数字，也不要把它当成医疗诊断。")
        return lines.joined(separator: "\n")
    }

    /// 给 AI 的最近运动记录。
    @MainActor
    func toolWorkouts(days: Int) async -> String {
        guard HKHealthStore.isHealthDataAvailable() else {
            return "这台设备不支持 Apple 健康（HealthKit），拿不到运动记录。"
        }
        let d = max(1, min(90, days))
        let list = await fetchWorkouts(days: d, limit: 20)
        guard !list.isEmpty else { return "过去 \(d) 天没有在 Apple 健康里查到运动记录（可能未授权读取，或确实没有记录）。如实告诉用户，不要编造。" }
        var lines: [String] = ["最近 \(d) 天的运动记录（来自本机 Apple 健康，共 \(list.count) 条，最多列 20 条）："]
        for w in list {
            var s = "- \(w.name)：\(HealthDataCenter.timeText(w.start)) 开始，\(w.minutes) 分钟"
            if let k = w.kcal { s += String(format: "，约 %.0f 千卡", k) }
            lines.append(s)
        }
        return lines.joined(separator: "\n")
    }
}
