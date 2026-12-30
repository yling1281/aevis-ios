import SwiftUI

/// 设置 → 健康数据：本机 Apple 健康（HealthKit）只读概览与授权入口。
struct HealthDataView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = HealthDataCenter.shared
    @State private var busy = false
    @AppStorage("aevisAITool_health") private var aiToolOn = true
    @State private var authDone = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    AEBackPill(title: "健康数据") { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)

                Text("通过 Apple 健康（HealthKit）在本机读取，数据只存在这台手机上，不上传服务器；AI 也只在你同意后才能看到摘要。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)

                if !center.isAvailable {
                    infoCard(icon: "heart.slash", title: "这台设备不支持 Apple 健康", detail: "健康数据只能在 iPhone 上读取。")
                } else {
                    card {
                        HStack(spacing: 12) {
                            Image(systemName: "heart.text.square.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(AE.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(authorized ? "已请求健康数据权限" : "尚未请求健康数据权限")
                                    .font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                                Text("只读：步数、距离、活动能量、心率、静息心率、睡眠、运动记录。")
                                    .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                            }
                            Spacer(minLength: 6)
                            Button {
                                Task { await askAndRefresh() }
                            } label: {
                                Text(authorized ? "刷新" : "去授权")
                                    .font(.ae(size: 13, weight: .semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(AE.accentDeep, in: Capsule())
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(busy)
                        }
                    }

                    if authorized {
                        HStack(spacing: 12) {
                            statTile(icon: "figure.walk", title: "今日步数", value: center.steps.map { "\($0)" } ?? "—")
                            statTile(icon: "flame.fill", title: "活动能量", value: center.activeKcal.map { String(format: "%.0f 千卡", $0) } ?? "—")
                        }
                        HStack(spacing: 12) {
                            statTile(icon: "road.lanes", title: "今日距离", value: center.distanceKm.map { String(format: "%.2f 公里", $0) } ?? "—")
                            statTile(icon: "bed.double.fill", title: "近 24h 睡眠", value: center.sleepMinutes.map { HealthDataCenter.minutesText($0) } ?? "—")
                        }
                        HStack(spacing: 12) {
                            statTile(icon: "heart.fill", title: "最近心率", value: center.heartRate.map { String(format: "%.0f 次/分", $0) } ?? "—")
                            statTile(icon: "heart.text.square", title: "静息心率", value: center.restingHeartRate.map { String(format: "%.0f 次/分", $0) } ?? "—")
                        }
                        card {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("最近运动（近 14 天）")
                                    .font(.ae(size: 14, weight: .semibold)).foregroundStyle(AE.textPrimary)
                                if center.workouts.isEmpty {
                                    Text("没有查到运动记录（或未授权读取）。")
                                        .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                                } else {
                                    ForEach(center.workouts) { w in
                                        HStack {
                                            Text("\(w.name) · \(HealthDataCenter.timeText(w.start))")
                                                .font(.ae(size: 12.5)).foregroundStyle(AE.textPrimary)
                                            Spacer(minLength: 6)
                                            Text("\(w.minutes) 分钟").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary)
                                        }
                                    }
                                }
                            }
                        }
                        if let t = center.lastRefresh {
                            Text("更新于 \(HealthDataCenter.timeText(t))。没有数值的项目表示还没读到记录（可能该项未授权或确实没有数据）。")
                                .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                        }
                        if !center.errorText.isEmpty {
                            Text(center.errorText).font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                        }

                        card {
                            HStack(spacing: 12) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(AE.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("允许 AI 读取健康摘要").font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                                    Text("开启后聊天里问「我昨晚睡了多久 / 今天走了多少步」时 AI 可调用本机 HealthKit 读取。")
                                        .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                                }
                                Spacer(minLength: 6)
                                Toggle("", isOn: $aiToolOn).labelsHidden().tint(AE.accentDeep).scaleEffect(0.85)
                            }
                        }
                    }
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Text("去系统设置 → Apple 健康 / Aevis 里调整读取权限")
                            .font(.ae(size: 13)).foregroundStyle(AE.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 40)
        }
        .appBackground()
        .toolbar(.hidden, for: .navigationBar)
        .hidesCapsuleDock()
        .task { await onAppear() }
    }

    private var authorized: Bool { authDone && center.isAvailable }

    private func onAppear() async {
        guard center.isAvailable else { return }
        await center.refreshAuthState()
        authDone = center.authState == "requested"
        if authDone { await center.refresh() }
    }

    private func askAndRefresh() async {
        busy = true
        let ok = await center.requestAuthorization()
        if ok {
            authDone = true
            await center.refresh()
        }
        busy = false
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(.horizontal, 12).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16, tintOpacity: 0.10)
    }

    private func infoCard(icon: String, title: String, detail: String) -> some View {
        card {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(AE.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                    Text(detail).font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func statTile(icon: String, title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(AE.accent)
                Text(title).font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
            }
            Text(value).font(.ae(size: 19, weight: .semibold)).foregroundStyle(AE.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, tintOpacity: 0.10)
    }
}
