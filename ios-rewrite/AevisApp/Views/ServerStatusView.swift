import SwiftUI
import UIKit
import Foundation

/// 服务器状态（2026-11-22 新增，照用户给的「服务器状态」参考图做）。
///
/// 两块内容都是**真实数据**，没有假按钮：
/// 1. 服务器：`APIClient.lines` 的每条线路（名字和条数都直接读 APIClient），
///    逐条 `APIClient.pingInfo(_:)` 实测延迟与 busy，列表按实测毫秒升序展示（不通置后，
///    busy 的显示「繁忙」标记但仍可选）；
///    点某行 = `APIClient.setActiveLine(id)`（持久化键 `apiLineId`，与 APIClient 内部一致）。
///    「自动选择」= 按 `APIClient.lines` 的回落顺序自动切，标记存 `apiAutoLine`。
/// 2. 模型：`GET /v1/models/status`（服务端 `srv_edit/aevis_providers.py` 里就是给官网
///    「模型状态」用的公开接口，不返回任何 key）。按 DeepSeek / 双子星(gemini) / Claude
///    三组展示，每组最多 6 张卡（优先有探测数据的），不把 162 个模型全铺满。
///    每个模型一张磨砂卡：模型名 + 实时状态标签 + 成功率 / 「平均响应」（后端给了才显示）/
///    一排细竖条（一根 = 一个时间点，绿=正常 红=异常）。
///
/// **实时状态与成功率分开看**（用户反馈过「模型挂了还显示正常」）：
/// - 状态标签（正常/波动/异常/未监控）来自 `rows[].providers[].alive`，是**最近一次**探测的结论；
/// - 百分比与竖条用 `beats`（型号级心跳，**48 格 × 30 分钟 = 近 24 小时**），
///   一格 = 一次探测 = 30 分钟（后端 `BEAT_STEP = 1800` / `BEAT_SLOTS = 48`）。
///   `beats` 里的 `null` = 那一格还没攒到探测（新上架 / 刚重启），画**浅灰**，
///   **不能画成红色失败**；只有 `0` 才是探测失败。
/// - `beats` 全是 null 时才回落 `recent`（provider 级近 30 分钟）/ `history`（30 分钟一桶），
///   范围标签按「格数 × 每格分钟」算出来，不写死字符串；
/// - 顶部「数据更新于…」用非空探测桶的 `t + bucket_sec` 判断，不用接口的 `at`（那是请求时刻）。
///
/// 2026-12-14：后端探测节奏改成「半小时一次、max_tokens=1、无上下文」，
/// 一格的时间含义从 60 秒变成 30 分钟 —— 页面口径必须跟着走，否则「近 30 分钟」
/// 只剩一个点，整排看起来是空的。
///
/// 本文件自己发请求（不改 APIClient，别的地方在用），复用 `APIClient.session`
/// （直连这条带自签证书 pinning，自己新建 URLSession 会 SSL 失败）。
struct ServerStatusView: View {
    @EnvironmentObject private var session: Session
    /// 自绘返回胶囊用。必须解析自**本页**（被 push 出来的那个视图），
    /// 拿上一层的 `dismiss` 只会 pop 上一层，点了没反应。
    @Environment(\.dismiss) private var dismiss

    /// 自动选择（按回落顺序切）。用户点了具体线路就置 false。
    @AppStorage("apiAutoLine") private var autoLine = true

    // 线路延迟：只存成功的，缺 = 不通
    @State private var latencies: [String: Int] = [:]
    /// 建连（DNS+TCP+TLS）耗时，毫秒。2026-12-01 起与 RTT 分开显示：
    /// 用户看到「82ms」会以为服务器慢，其实 60ms 是握手 —— 两个数字必须拆开。
    @State private var handshakes: [String: Int] = [:]
    /// 最近一次 /v1/ping 标记 busy=true 的线路 id（有则列表显示「繁忙」）。
    @State private var busyLines: Set<String> = []
    @State private var probed = false
    @State private var probing = false
    @State private var activeID = APIClient.activeLine.id

    // 模型状态（按 DeepSeek / 双子星 / Claude 三组展示）
    @State private var groups: [ModelGroup] = []
    @State private var modelsLoading = true
    @State private var modelsFailed = false
    /// 探测数据覆盖到的最后时刻（epoch 秒）= 所有非空 history 桶里 `t + bucket_sec` 的最大值。
    ///
    /// 为什么不用接口的 `data.at`：实测生产接口里 `at` 是**服务端处理请求的时刻**（`_now()`），
    /// 永远是「刚刚」，拿它算滞后永远不会变橙（超 10 分钟那条分支等于死代码），反而会告诉用户
    /// 「数据是新的」。history 的 `t` 是真实探测桶的起始时间（epoch，跨时区安全），
    /// 非空桶的 `t + bucket_sec` 才是「数据实际覆盖到哪一刻」，监控停了它就不动了。
    @State private var probeCoverageEnd: Int?
    /// 点开的那只模型的详情（2026-12-03：模型区改成每模型一行，点整行进详情）
    @State private var detailModel: ModelStatus?

    // MARK: - 数据模型

    fileprivate struct ModelStatus: Identifiable {
        let id: String          // model 名
        let live: LiveStatus    // 实时状态（来自 providers[].alive，最近一次探测）
        let rate: Double        // 0...1，时间范围内的成功率（只算有数据的那几格）
        /// 竖条：true = 正常（绿）/ false = 失败（红）/ **nil = 还没攒到探测（浅灰，不是失败）**。
        /// 按时间从左到右；`beats` 走这条路时是 48 格。
        let samples: [Bool?]
        /// 一格代表多少分钟。`beats` = 30（后端 `BEAT_STEP = 1800`），
        /// `recent` 回落 = 1（逐分钟），`history` 回落 = `bucket_sec / 60`。
        let stepMinutes: Int
        /// 这批 samples 的时间范围文案，**按「格数 × 每格分钟」算**，不写死。
        var rangeLabel: String { ModelStatus.rangeText(minutes: samples.count * stepMinutes) }
        let avgLatency: Double? // 平均响应秒数；服务端没给就是 nil，界面上不显示这一行
        let total: Int          // 时间范围内**有数据**的探测格数（用于排序）
        let probes: Int         // 服务端探测次数
        let hasData: Bool       // false = 没有任何时间序列数据（全是 nil 也算 false）
        let coverageMinutes: Int // 服务端 coverage_minutes：实际有探测数据的分钟数（老服务端 0）
        let recentSource: String // 服务端 recent_source："provider_aggregate"（老服务端空串）
        /// 官方状态来源文案（`rows[].official_status`，可能没有）。
        /// 2026-12-03：详情页要显示"官方状态来源"，服务端没给就留空，界面上如实说没有，不编。
        var official: String = ""
        /// 最近失败记录（`rows[].recent_errors[]`，后端 2026-12-03 上线）。
        /// 空数组 = 近期没失败，**不是**错误态。
        var recentErrors: [String] = []

        /// 格数 × 每格分钟 → 「近 N 分钟 / 近 N 小时」。
        /// 48 × 30 = 1440 → 「近 24 小时」；30 × 1 = 30 → 「近 30 分钟」。
        static func rangeText(minutes: Int) -> String {
            guard minutes > 0 else { return "暂无探测数据" }
            if minutes >= 24 * 60 { return "近 24 小时" }
            if minutes % 60 == 0 { return "近 \(minutes / 60) 小时" }
            return "近 \(minutes) 分钟"
        }
    }

    /// 一格 = 30 分钟（后端 `BEAT_STEP = 1800`）。
    ///
    /// 2026-12-14 用户定死「半小时一次、不管有没有人在线」之后，这里必须跟后端同一个数：
    /// 写死 1 分钟会让「一格」的时间窗全错，写死别的值会让标签和实际跨度对不上。
    private static let beatStepMinutes = 30
    /// 一屏 48 格（后端 `BEAT_SLOTS = 48`）→ 48 × 30 分钟 = 24 小时。
    private static let beatSlots = 48

    /// 实时状态。**不用 history 推**：history 是 30 分钟聚合，模型刚挂时那一桶还是绿的，
    /// 最多滞后半小时（用户就是这么发现「挂了还显示正常」的）。
    /// 这里取 `rows[].providers[].alive`，那个是监控进程每 60 秒探一次的最新结论。
    fileprivate enum LiveStatus: Equatable {
        case ok          // 至少一条 alive，且没有失败计数
        case unstable    // 至少一条 alive，但最近失败过（正在恢复）
        case down        // 一条 alive 都没有（全挂了）
        case unknown     // providers 为空：没有可判断的数据，不能当正常

        var text: String {
            switch self {
            case .ok:       return "正常"
            case .unstable: return "波动"
            case .down:     return "异常"
            case .unknown:  return "未监控"
            }
        }
    }

    /// 一组模型（DeepSeek / 双子星 / Claude）。
    /// `matched` = 该关键词命中的模型总数；四个 count 是**整组**的实时状态汇总
    /// （不是只统计列出来的几行），这样没调用数据的模型也不会被藏起来。
    private struct ModelGroup: Identifiable {
        let id: String
        let title: String
        let matched: Int
        let okCount: Int
        let unstableCount: Int
        let downCount: Int
        let unknownCount: Int
        let models: [ModelStatus]
    }

    /// 分组规则：model 名（不区分大小写）包含 key 就归到这组。
    ///
    /// **必须覆盖全部在售模型**：2026-11-26 用户「我们不是只做 7 个模型吗」——
    /// 接口 `/v1/models/status` 就返回 7 个（deepseek-chat/flash/reasoner/v4-pro、
    /// glm-5.3、kimi-k3、kimi-k3.1）。以前只分 DeepSeek/双子星/Claude 三组，
    /// GLM 和 Kimi 不落任何一组 → 整张卡被丢掉，用户看到的就是「显示不全」。
    /// 以后新增厂商，**先在这里加一条**，否则等于隐藏。
    private let groupSpecs: [(id: String, title: String, key: String)] = [
        ("deepseek", "DeepSeek", "deepseek"),
        ("glm",      "智谱 GLM",  "glm"),
        ("kimi",     "Kimi",     "kimi"),
        ("gemini",   "双子星",    "gemini"),
        ("claude",   "Claude",   "claude")
    ]

    // 状态语义色：与登录页线路四档（LK）同一套色值，浅色/深色各一套。
    // 两边都是「同一个意思同一种绿」，避免用户连着看发现两页配色不一致。
    // （暂时各自复制在这里，没有抽公共常量；若以后统一到 AE / GlassComponents，两边一起换引用即可。）
    private let goodGreen = Color.adaptive(dark: Color.hex(0x6FCF97), light: Color.hex(0x1E7A4E))
    /// 次优（80–200ms）：黄绿
    private let limeGreen = Color.adaptive(dark: Color.hex(0xB7D06A), light: Color.hex(0x6B8F1B))
    private let warnOrange = Color.adaptive(dark: Color.hex(0xF0B36B), light: Color.hex(0xB26A00))
    private let badRed = Color.adaptive(dark: Color.hex(0xF08A84), light: Color.hex(0xC0392B))
    /// 模型百分比 < 95% 时的橙色（参考图指定 #E2932F）
    private let percentWarn = Color.hex(0xE2932F)

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                currentCard

                // 模型状态是独立功能模块（modelStatus），默认关闭；线路列表与手动/自动换线不受影响。
                if AevisHosts.featureEnabled("modelStatus") {
                    freshnessRow
                }

                groupCard(title: "服务器") {
                    autoRow
                    ForEach(displayLines) { line in
                        divider
                        lineRow(line)
                    }
                    // 2026-12-01：线路全部接口驱动。云端一条都没下发时，这一页**如实说明**，
                    // 而不是把内置兜底那三条当成"服务器配置"展示（那是在骗人）。
                    if !APIClient.hasServerLines {
                        divider
                        Text("线路表尚未由服务器下发，当前显示的是客户端引导线路（仅用于首次建连）。请联系管理员在服务端配置线路。")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineSpacing(1.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10)
                    }
                }

                if AevisHosts.featureEnabled("modelStatus") {
                    modelsBlock

                    hint("模型左侧标签（正常 / 波动 / 异常 / 未监控）按服务端最近一次探测的 providers 判定，是「此刻还能不能用」；右侧百分比与那排格子统一是近 24 小时的探测结果（48 格 × 每格 30 分钟，服务端没有心跳序列时才回落），两者不是一回事。浅灰格 = 那一格还没攒到探测，不是失败。延迟超过 3 秒记为不通。")
                    if usesProviderAggregate {
                        hint("百分比与竖条为 provider 级聚合：按模型挂载渠道的探测合并，非逐模型对话探测。")
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            // 底部安全区：最后一行要能滚到 home indicator 之上（原来 40 会被吞掉一截）。
            .padding(.bottom, 48)
        }
        .background(Color.clear)   // 整页透明：背景由 AppBackground 提供
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        // 2026-12-14：和设置里其它二级页同一套顶栏 —— 自绘磨砂返回胶囊 + 刷新，
        // 不再靠系统导航栏（用户实测「有页面但退不出去」，就当成了没做）。
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .hidesCapsuleDock()
        .navigationTitle("服务器状态")
        .navigationBarTitleDisplayMode(.inline)
        // 从设置 tab push 进来时收起底部原生 TabBar（系统不会自动收，由目的页声明）；
        // 返回设置页会自动恢复。与 ChatView 同一写法。
        .toolbar(.hidden, for: .tabBar)
        // 系统导航栏整条藏掉：否则会和自绘胶囊叠成两条顶栏。
        // 边缘右滑返回由 `AEPopGestureGate` 保着（SettingsView 的 NavigationStack 根上装的）。
        .toolbar(.hidden, for: .navigationBar)
        .task { await refreshAll() }
        // 周期测速 / 登录页半窗改线后，顶部卡与「使用中」标记立即跟上（UserDefaults 本身不触发重绘）。
        .onReceive(NotificationCenter.default.publisher(for: APIClient.lineDidChange)) { _ in
            activeID = APIClient.activeLine.id
            autoLine = APIClient.autoLineEnabled
        }
        // 模型详情（2026-12-03）：点某一行打开
        .sheet(item: $detailModel) { m in
            ModelDetailSheet(model: m, coverageEnd: probeCoverageEnd)
        }
    }

    // MARK: - 自绘顶栏

    /// 顶栏不占布局行（`safeAreaInset`），起手时内容从胶囊下方开始，往上滑时从胶囊底下穿过去。
    /// 右边那颗刷新是**从系统导航栏搬过来的**：导航栏藏掉后若不搬，手动刷新入口就没了
    /// （这一页的状态只在进页 / 点刷新 / 换线路时拉一次，没有刷新就只能退出重进）。
    @ViewBuilder
    private var topBar: some View {
        HStack(spacing: 8) {
            AEBackPill(title: "服务器状态") { dismiss() }
            Spacer(minLength: 0)
            if probing || modelsLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            } else {
                AEGlassCircleButton(systemName: "arrow.clockwise") {
                    Task { await refreshAll(forceModels: true) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    // MARK: - 顶部：当前状态

    private var currentCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 3) {
                Text(currentLineName)
                    .font(.ae(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(AE.textPrimary)
                Text(regionText(for: currentLine))
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
            }

            Spacer(minLength: 6)

            if autoLine {
                Text("自动")
                    .font(.ae(size: 11, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AE.accentSoft, in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: AE.cardRadius, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    // MARK: - 数据时间（页面顶部）

    /// 模型状态的数据时间：用「探测桶覆盖到的最后时刻」（history 里非空桶的 `t + bucket_sec`），
    /// 不是接口的 `data.at`（那个是请求时刻，永远显示「刚刚」）。
    /// 超过 10 分钟标橙，提示监控可能停了；完全没有探测数据时明确写「暂无探测数据」。
    @ViewBuilder
    private var freshnessRow: some View {
        if modelsLoading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在获取模型数据…")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        } else if modelsFailed {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.ae(size: 10, weight: .semibold))
                    .foregroundStyle(warnOrange)
                Text("模型数据获取失败，下方标签可能不是最新")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        } else if hasFreshnessInfo {
            let minutes = freshMinutes
            // 2026-12-14：探测改成 30 分钟一格，滞后门槛必须跟着放宽。
            // 原来写 >10 分钟就标橙 —— 半小时一次的话「最新一格」天然就可能是 20 多分钟前，
            // 于是永远橙色「可能已滞后」，等于把正常状态误报成异常。
            // 现在 2 格 + 10 分钟余量 = 70 分钟才算真滞后。
            let staleLimit = Self.beatStepMinutes * 2 + 10
            let stale = (minutes ?? 0) > staleLimit
            HStack(spacing: 6) {
                Image(systemName: stale ? "clock.badge.exclamationmark" : "clock")
                    .font(.ae(size: 10.5, weight: .medium))
                    .foregroundStyle(stale ? warnOrange : AE.textSecondary)
                Text(freshnessText(minutes, stale: stale))
                    .font(.ae(size: 11.5))
                    .foregroundStyle(stale ? warnOrange : AE.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        } else {
            EmptyView()
        }
    }

    /// 距数据覆盖时刻的分钟数；没有探测数据时返回 nil
    private var freshMinutes: Int? {
        guard let end = probeCoverageEnd else { return nil }
        return max(0, Int(Date().timeIntervalSince1970) - end) / 60
    }

    /// 有没有可展示的数据时间（= 至少有一个非空探测桶）
    private var hasFreshnessInfo: Bool {
        probeCoverageEnd != nil
    }

    private func freshnessText(_ minutes: Int?, stale: Bool) -> String {
        guard let m = minutes else {
            // 全表 24 小时内没有任何探测记录：别拿接口的 at 充数，直接说没有数据
            return "暂无探测数据（监控可能未运行）"
        }
        let base: String
        if m <= 0 {
            base = "数据刚刚更新"
        } else if m < 60 {
            base = "数据更新于 \(m) 分钟前"
        } else if m < 60 * 24 {
            base = "数据更新于 \(m / 60) 小时前"
        } else {
            base = "数据更新于 \(m / 60 / 24) 天前"
        }
        return stale ? base + " · 可能已滞后" : base
    }

    // MARK: - 服务器分组

    private var autoRow: some View {
        Button {
            selectAuto()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "wand.and.stars")
                    .font(.ae(size: 15, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 22)
                Text("自动选择")
                    .font(.ae(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                if autoLine {
                    Image(systemName: "checkmark")
                        .font(.ae(size: 13, weight: .bold))
                        .foregroundStyle(AE.accent)
                }
            }
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func lineRow(_ line: APIClient.Line) -> some View {
        Button {
            select(line)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor(for: line))
                    .frame(width: 8, height: 8)

                Text(line.name)
                    .font(.ae(size: 15.5))
                    .foregroundStyle(AE.textPrimary)

                // 「最快」按实测动态判定 displayLines.first；不写回 line.note（它保持静态语义）。
                // 其余短注（备用等）照旧显示，与登录页线路胶囊文案保持一致。
                if isFastest(line) {
                    Text("最快")
                        .font(.ae(size: 10.5, weight: .medium))
                        .foregroundStyle(goodGreen)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(goodGreen.opacity(0.14), in: Capsule())
                } else if !line.note.isEmpty && line.note != "最快" {
                    Text(line.note)
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }

                // 服务器人多：/v1/ping 的 busy=true 时如实标出来（线路仍可选，不禁用）
                if busyLines.contains(line.id) {
                    Text("繁忙")
                        .font(.ae(size: 10.5, weight: .medium))
                        .foregroundStyle(warnOrange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(warnOrange.opacity(0.14), in: Capsule())
                }

                if activeID == line.id {
                    Text("使用中")
                        .font(.ae(size: 10.5, weight: .medium))
                        .foregroundStyle(AE.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(AE.accentSoft, in: Capsule())
                }

                Spacer(minLength: 8)

                // 两行：主行是**RTT**（复用连接上的真实往返），次行是握手成本。
                // 只有真的发生握手（`handshake > 0`）才显示第二行 —— 复用连接时写
                // 「握手 0ms」既没信息量又像 bug。
                VStack(alignment: .trailing, spacing: 1) {
                    Text(latencyText(for: line))
                        .font(.ae(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(latencyColor(for: line))
                    if let hs = handshakes[line.id], hs > 0, latencies[line.id] != nil {
                        Text("握手 \(hs) ms")
                            .font(.ae(size: 9.5))
                            .monospacedDigit()
                            .foregroundStyle(AE.textSecondary)
                    }
                }

                if activeID == line.id {
                    Image(systemName: "checkmark")
                        .font(.ae(size: 12, weight: .bold))
                        .foregroundStyle(AE.accent)
                }
            }
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 模型分组

    /// 模型区：标题行（左「模型」右时间范围）+ 三组卡片。
    /// 每个模型是**独立磨砂卡**（20 圆角 / 16 内边距 / 10 间距，照参考图），
    /// 所以这一块不再套 `groupCard`，避免卡片套卡片。
    private var modelsBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("模型")
                    .font(.ae(size: 12.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                Spacer()
                if !groups.isEmpty {
                    // 2026-12-14：一格 = 一次探测 = 30 分钟，标题底下必须写清楚，
                    // 否则用户会拿「近 30 分钟」的印象去看这排 48 格。
                    Text("\(seriesRangeLabel) · 每格 \(seriesStepMinutes) 分钟")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .padding(.horizontal, 4)

            modelsSection
        }
    }

    @ViewBuilder
    private var modelsSection: some View {
        if modelsLoading {
            // 顶部 freshnessRow 已经有「正在获取模型数据…」文案，这里只留一个居中转圈
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                Spacer()
            }
            .frame(height: 44)
        } else if modelsFailed {
            VStack(alignment: .leading, spacing: 10) {
                Text("状态获取失败")
                    .font(.ae(size: 13.5))
                    .foregroundStyle(AE.textSecondary)
                Button {
                    Task { await loadModels() }
                } label: {
                    Text("重试")
                        .font(.ae(size: 13, weight: .medium))
                        .foregroundStyle(AE.accent)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(AE.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassCard(cornerRadius: AE.cardRadius, material: .regular, tintOpacity: 0.18)
        } else if groups.isEmpty {
            Text("暂无模型数据")
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 48)
                .padding(.horizontal, 4)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(groups) { g in
                    modelGroupBlock(g)
                }
            }
        }
    }

    /// 一组（DeepSeek / 双子星 / Claude）：组名 + 命中数 + 整组实时状态汇总，
    /// 下面最多 6 张模型卡。
    private func modelGroupBlock(_ g: ModelGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(g.title)
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("\(g.matched) 个")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 4)
                countsRow(g)
            }
            .padding(.horizontal, 4)

            if g.models.isEmpty {
                Text("暂无调用记录（实时状态见组头汇总）")
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            } else {
                VStack(spacing: 10) {
                    ForEach(g.models) { m in
                        // 2026-12-03：卡片改成**一行**，点整行看详情
                        Button { detailModel = m } label: {
                            modelRow(m)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// 「正常 3 · 波动 19 · 异常 15」——只显示非零项，颜色与标签一致。
    /// 用 HStack 而不是 Text 拼接，避免 `.foregroundColor` 在 iOS 17 上的弃用告警。
    private func countsRow(_ g: ModelGroup) -> some View {
        var items: [(String, Color)] = []
        if g.okCount > 0 { items.append(("正常 \(g.okCount)", goodGreen)) }
        if g.unstableCount > 0 { items.append(("波动 \(g.unstableCount)", warnOrange)) }
        if g.downCount > 0 { items.append(("异常 \(g.downCount)", badRed)) }
        if g.unknownCount > 0 { items.append(("未监控 \(g.unknownCount)", AE.textSecondary)) }

        return HStack(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { pair in
                if pair.offset > 0 {
                    Text("·")
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Text(pair.element.0)
                    .font(.ae(size: 10.5, weight: .medium))
                    .foregroundStyle(pair.element.1)
                    .lineLimit(1)
            }
        }
        .minimumScaleFactor(0.85)
    }

    /// 单个模型卡（照参考图）：模型名 / 右侧「实时状态胶囊 + 百分比」/ 平均响应（有才显示）/ 竖条序列。
    private func modelCard(_ m: ModelStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // 2.9 窄屏适配：名字 + 状态胶囊 + 百分比挤不下时换成两行，
            // 不让三者互相压扁；深色下颜色沿用各语义色的 adaptive 版本。
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(displayName(m.id))
                        .font(.ae(size: 17, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Spacer(minLength: 8)

                    statusBadge(m.live)

                    Text(m.hasData ? percentText(m.rate) : "—")
                        .font(.ae(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(m.hasData ? percentColor(m.rate) : AE.textSecondary)
                        .layoutPriority(1)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Text(displayName(m.id))
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        statusBadge(m.live)
                    }
                    Text(m.hasData ? percentText(m.rate) : "—")
                        .font(.ae(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(m.hasData ? percentColor(m.rate) : AE.textSecondary)
                }
            }

            // 只有服务端给了 avg_latency_sec 才显示，没给就不占位、不编数字
            if let avg = m.avgLatency {
                Text("平均响应 \(latencySecondsText(avg))")
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
            }

            seriesBars(m.samples)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: AE.cardRadius, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    /// 一根根细竖条：目标 3pt 宽、14pt 高、圆角 1.5，从左到右是时间顺序。
    /// 根数不写死（`beats` 48 格 / 回落 `recent`、`history` 各有几格画几格）；
    /// 根数少时把多余宽度摊进间距把整行铺满，根数多时自动变细以免溢出。
    /// 算每根竖条的宽度与间距：根数少时把富余宽度摊进间距，根数多时自动变细，整行铺满不溢出。
    /// ⚠️ 必须放在普通函数里：ViewBuilder 闭包内不允许 `var` 与赋值语句
    /// （会报 `'buildExpression' is unavailable: this expression does not conform to 'View'`）。
    private func barMetrics(count n: Int, usable: CGFloat) -> (w: CGFloat, gap: CGFloat) {
        guard n > 0 else { return (3, 2) }
        var barW: CGFloat = 3
        var gap: CGFloat = 2
        let needed = barW * CGFloat(n) + gap * CGFloat(n - 1)
        if needed > usable {
            gap = 1
            barW = max(1, (usable - gap * CGFloat(n - 1)) / CGFloat(n))
        } else {
            gap = min(8, (usable - barW * CGFloat(n)) / CGFloat(max(n - 1, 1)))
        }
        return (barW, gap)
    }

    /// 一格的颜色：绿 = 正常，红 = 失败，**浅灰 = 还没攒到数据**。
    ///
    /// 后端 `model_beats` 返回 `[None] * n + [0/1 ...]` —— `null` 是「这格还没探过」，
    /// 不是「探了但失败」。画成红色等于把新上架的型号直接判死（用户会当成服务挂了）。
    private func beatColor(_ ok: Bool?) -> Color {
        guard let ok else { return AE.textSecondary.opacity(0.16) }
        return ok ? goodGreen : badRed
    }

    private func seriesBars(_ samples: [Bool?]) -> some View {
        GeometryReader { geo in
            let usable = max(geo.size.width, 1)
            let m = barMetrics(count: samples.count, usable: usable)

            ZStack(alignment: .leading) {
                // 一条很淡的轴线：数据点还少（新上架的型号前面全是浅灰）时，
                // 也不至于看起来像「卡片空了一行」，能看出这是条时间轴。
                RoundedRectangle(cornerRadius: 1)
                    .fill(AE.textSecondary.opacity(0.10))
                    .frame(width: usable, height: 2)

                HStack(spacing: m.gap) {
                    if samples.isEmpty {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(AE.textSecondary.opacity(0.14))
                            .frame(width: usable, height: 14)
                    } else {
                        ForEach(Array(samples.enumerated()), id: \.offset) { pair in
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(beatColor(pair.element))
                                .frame(width: m.w, height: 14)
                        }
                    }
                }
                .frame(width: usable, alignment: .leading)
            }
            .frame(width: usable, height: 14, alignment: .leading)
        }
        .frame(height: 14)
    }

    /// 实时状态小胶囊。颜色与延迟四档同一套语义色。
    private func statusBadge(_ s: LiveStatus) -> some View {
        let tint = statusColor(s)
        return Text(s.text)
            .font(.ae(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .fixedSize()
    }

    private func statusColor(_ s: LiveStatus) -> Color {
        switch s {
        case .ok:       return goodGreen
        case .unstable: return warnOrange
        case .down:     return badRed
        case .unknown:  return AE.textSecondary
        }
    }

    /// 百分比配色：≥95% 用主文字色（墨色），低于 95% 用橙色
    private func percentColor(_ rate: Double) -> Color {
        rate >= 0.95 ? AE.textPrimary : percentWarn
    }

    /// 平均响应：一位小数 + 秒
    private func latencySecondsText(_ sec: Double) -> String {
        String(format: "%.1f 秒", sec)
    }

    // MARK: - 通用小组件

    @ViewBuilder
    private func groupCard<Content: View>(
        title: String, trailing: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.ae(size: 12.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 2)

            VStack(spacing: 0) { content() }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
                .glassCard(cornerRadius: AE.cardRadius, material: .regular, tintOpacity: 0.18)
                .shadow(color: AE.shadowColor, radius: 8, y: 3)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
    }

    // MARK: - 展示文案

    private var currentLine: APIClient.Line {
        APIClient.lines.first(where: { $0.id == activeID }) ?? APIClient.activeLine
    }

    private var currentLineName: String {
        autoLine ? "自动选择 · \(currentLine.name)" : currentLine.name
    }

    /// 展示排序（纯视图语义，与回落顺序完全解耦 —— 不改 `APIClient.orderedLines` 一行）：
    /// 1. 有实测延迟（`latencies`）的按毫秒升序；同毫秒按 `APIClient.lines` 原序，稳定不跳；
    /// 2. 不通/未测的排在后面，彼此仍保持 `APIClient.lines` 原序。
    /// 只喂给线路列表的 `ForEach`；`select(_:)` / `currentLine` / `activeID` / 失败记忆全部按 id
    /// 工作，不受展示顺序影响 —— 用户手动选择不会被「最快」标识覆盖。
    private var displayLines: [APIClient.Line] {
        APIClient.lines.enumerated().sorted { a, b in
            let ma = latencies[a.element.id]
            let mb = latencies[b.element.id]
            switch (ma, mb) {
            case let (la?, lb?):
                return la == lb ? a.offset < b.offset : la < lb
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): return a.offset < b.offset
            }
        }.map { $0.element }
    }

    /// 动态「最快」：只有排在第一且确有实测延迟的行才显示，不改写 `line.note`。
    private func isFastest(_ line: APIClient.Line) -> Bool {
        guard latencies[line.id] != nil else { return false }
        return displayLines.first?.id == line.id
    }

    /// 地域描述按线路**名字**匹配（不写死 id，线路表改名/增删这里自动跟上）
    /// 只出纯地名：直连 / 北京，不上屏 IP 或工程词；无匹配时原样返回名字。
    private func regionText(for line: APIClient.Line) -> String {
        let n = line.name
        if n.contains("北京") { return "中国·北京" }
        if n.contains("直连") { return "直连" }
        return n
    }

    private var statusDotColor: Color {
        if !probed { return AE.textSecondary.opacity(0.4) }
        return latencies[currentLine.id] != nil ? goodGreen : badRed
    }

    private func dotColor(for line: APIClient.Line) -> Color {
        guard probed else { return AE.textSecondary.opacity(0.35) }
        return latencies[line.id] != nil ? goodGreen : badRed
    }

    private func latencyText(for line: APIClient.Line) -> String {
        if probing && latencies.isEmpty { return "…" }
        guard probed else { return "—" }
        if let ms = latencies[line.id] { return "\(ms) ms" }
        return "不通"
    }

    /// 延迟四档（与登录页线路选择同一套阈值）：
    /// ≤80ms 绿 / 80–200ms 黄绿 / 200–500ms 橙 / >500ms 红；不通整段红。
    private func latencyColor(for line: APIClient.Line) -> Color {
        guard let ms = latencies[line.id] else {
            return probed ? badRed : AE.textSecondary
        }
        if ms <= 80 { return goodGreen }
        if ms <= 200 { return limeGreen }
        if ms <= 500 { return warnOrange }
        return badRed
    }

    /// 卡片右上角的大号百分比：整数即可（参考图就是 100% / 98% 这种）
    private func percentText(_ rate: Double) -> String {
        String(format: "%.0f%%", rate * 100)
    }

    /// 顶部右侧的时间范围：取「跨度最大的那批格子」的口径，**算出来**而不是写死。
    ///
    /// 2026-12-14 起一格 = 30 分钟、一屏 48 格 → 48 × 30 = 「近 24 小时」。
    /// 逐格回落的 `recent`（30 × 1 分钟）跨度更短，不会盖掉 24 小时口径；
    /// 一条数据都没有时也写默认的 24 小时口径（这是页面实际在等的跨度）。
    private var seriesRangeLabel: String {
        let spans = groups.flatMap { $0.models }.filter { $0.hasData }
            .map { $0.samples.count * $0.stepMinutes }
        return ModelStatus.rangeText(minutes: spans.max() ?? (Self.beatSlots * Self.beatStepMinutes))
    }

    /// 每格多少分钟（给标题底下的小字用）。没有数据时按后端节奏写 30。
    private var seriesStepMinutes: Int {
        groups.flatMap { $0.models }.first { $0.hasData }?.stepMinutes ?? Self.beatStepMinutes
    }

    /// 服务端是否下发了「provider 级聚合」口径（方案 A 新增可选字段）。
    /// 老服务端缺字段时不显示这条说明，保持向后兼容。
    private var usesProviderAggregate: Bool {
        groups.flatMap { $0.models }.contains { $0.recentSource == "provider_aggregate" }
    }

    /// 我们实际在用的三个模型（probes 常为 0，但必须列出来）
    private static func isCoreModel(_ id: String) -> Bool {
        switch id.lowercased() {
        case "deepseek-flash", "deepseek-chat", "deepseek-reasoner": return true
        default: return false
        }
    }

    /// deepseek-flash → DeepSeek Flash（只做展示，id 仍用于匹配）
    private func displayName(_ id: String) -> String {
        id.split(separator: "-").map { part -> String in
            let s = String(part)
            if s.lowercased() == "deepseek" { return "DeepSeek" }
            return String(s.prefix(1)).uppercased() + String(s.dropFirst())
        }
        .joined(separator: " ")
    }

    // MARK: - 切换线路

    private func selectAuto() {
        // 2026-12-11：原来这里只是 `setActiveLine(lines[0].id)` ——
        // 自动模式下 `orderedLines` 根本不看 apiLineId，等于「点了自动选择什么都没发生」。
        // 正确做法：开自动模式 + 清旧的最快记录 + 清失败标记，然后**当场测速**选出最快线路。
        APIClient.setAutoLineEnabled(true)
        autoLine = true
        for l in APIClient.lines { APIClient.clearLineFailed(l.id) }
        activeID = APIClient.activeLine.id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            await APIClient.reevaluateLines(reason: "用户点自动选择")
            await refreshAll()
        }
    }

    private func select(_ line: APIClient.Line) {
        autoLine = false
        // `setActiveLine` 现在会同时关掉自动模式并清掉旧的自动最快值，
        // 登录页线路半窗与这里共用同一口径，手动选线不会再被自动排序悄悄覆盖。
        APIClient.setActiveLine(line.id)
        activeID = APIClient.activeLine.id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await refreshAll() }
    }

    // MARK: - 网络

    private func refreshAll(forceModels: Bool = false) async {
        // 先把「当前生效线路」对齐一次：APIClient.activeLine 现算 UserDefaults，
        // 别处（登录页线路半窗 / request 自动回落）改过 apiLineId 后 SwiftUI 不会自动重绘，
        // 所以每次进页 / 点刷新都重新读一遍，避免顶部卡还停在旧线路上。
        //
        // **必须在 Task 启动之前对齐**：`loadModels()` 内部读 `APIClient.activeLine`
        // 决定去哪台机器拉 `/v1/models/status`，并发闭包里再改 activeID 就晚了。
        activeID = APIClient.activeLine.id

        // 2026-12-01「模型状态很卡」修复：原来是 `await probeAll(); await loadModels()` 串行 ——
        // `pingInfo` 每条线连打 3 次（第 1 次建连 + 2 次复用），单条最坏 3×2s，
        // 用户先卡一轮测速，再卡一轮模型状态，加起来 10s 级。
        //
        // 改成两条**独立数据流并发**：各自在自己的 `MainActor.run` 里更新自己的 state，
        // 谁先回来谁先显示；`modelsLoading` 由 `loadModels()` 一启动就置 true，
        // 所以测速期间顶部就已经显示「正在拉取模型状态」，符合用户预期。
        //
        // 用 `async let` 而不是两个 `Task`：`Task {}` 里的闭包会捕获 struct self，
        // 在这里既绕不过 Sendable 检查又容易拿到过期快照；`async let` 的并发子任务
        // 直接调用同样的方法，两边互不读取对方的状态，没有竞态。
        // 两个函数都不抛错，所以 await 处不需要 try（自检第 3 项也按这个口径检查）。
        async let probeDone: Void = probeAll()
        async let modelsDone: Void = loadModels(force: forceModels)
        _ = await (probeDone, modelsDone)
    }

    private func probeAll() async {
        await MainActor.run { probing = true }
        let lines = APIClient.lines
        var result: [String: Int] = [:]
        var handshake: [String: Int] = [:]
        var busy: Set<String> = []
        // 一次 /v1/ping 同时拿 RTT 与 busy：少一轮网络，且延迟口径与自动换线一致。
        // 2026-12-01：RTT 是「3 次取最小、复用连接」，另带握手耗时（见 APIClient.pingInfo）。
        //
        // **单条线总时限 ≤ 4s**：`pingInfo` 内部连打 3 次，默认每次 `timeout=2` →
        // 一条废线最坏 6s，用户进页面就卡在那一条上。这里把每次的超时压到 1.2s，
        // 3 次合计 3.6s，留 0.4s 余量给 JSON 解析与回调调度 —— 口径没动：
        // 仍然 3 次取最小、握手单独算，只是单次等待时间变短（超时即判不可达并跳过）。
        //
        // 为什么不用「 race 一个 4s Timer 后 cancelAll()」：结构化并发的
        // `withTaskGroup` 在退出作用域时**必须等所有子任务结束**，cancelAll 只是发取消信号，
        // URLSession 的 data task 不保证立刻停 —— 那样 4s 的 deadline 形同虚设，
        // 页面依旧要等 6s。压超时参数才是真能兑现的上限。
        await withTaskGroup(of: (String, APIClient.PingSample?).self) { group in
            for l in lines {
                group.addTask {
                    let info = await APIClient.pingInfo(l, timeout: 1.2)
                    if let info {
                        AevisHosts.recordPing(l.id, rtt: info.rtt, busy: info.busy,
                                             handshake: info.handshake)
                    }
                    return (l.id, info)
                }
            }
            for await (id, info) in group {
                if let info {
                    result[id] = info.rtt
                    handshake[id] = info.handshake
                    if info.busy { busy.insert(id) }
                }
            }
        }
        let finalResult = result
        let finalHandshake = handshake
        let finalBusy = busy
        await MainActor.run {
            latencies = finalResult
            handshakes = finalHandshake
            busyLines = finalBusy
            probed = true
            probing = false
        }
    }

    private func loadModels(force: Bool = false) async {
        // 2026-12-11「模型列表卡」修复：
        // 1) 先把缓存画出来（同步读 UserDefaults，零网络），第一帧就有内容；
        // 2) 网络在后台跑，回来覆盖；失败时保留旧缓存，不白屏、不标红。
        // 每行**不发任何请求**——状态只在进页 / 点刷新 / 切线路时拉一次。
        if !force, let cached = ModelStatusCache.staleStatusJSON() {
            await MainActor.run { applyModelRows(cached) }
        } else {
            await MainActor.run { modelsLoading = true; modelsFailed = false }
        }
        do {
            let json = try await fetchModelStatus()
            ModelStatusCache.saveStatusJSON(json)
            await MainActor.run { applyModelRows(json) }
        } catch {
            let hasCached = ModelStatusCache.staleStatusJSON() != nil
            await MainActor.run {
                modelsFailed = !hasCached
                modelsLoading = false
            }
        }
    }

    /// 解析模型 JSON 并落到界面状态。只在 MainActor 上调用。
    private func applyModelRows(_ json: [String: Any]) {
        let parsed = parseModels(json)
        let data = (json["data"] as? [String: Any]) ?? json
        // 真实数据覆盖时刻：非空 history 桶的 t + bucket_sec 取最大
        // （接口的 data.at 是请求时刻，永远是「刚刚」，不能用来判断滞后）
        groups = parsed
        probeCoverageEnd = latestProbeCoverageEnd(data)
        modelsFailed = false
        modelsLoading = false
    }

    /// GET /v1/models/status。走 `APIClient.request` 的线路回落：
    /// 原来自己拼 `activeLine + 8s 超时`，用户手动选到一条慢/挂的线路时，
    /// 整个模型区转圈 8 秒还拿不到数据；现在坏线路会被自动跳过。
    private func fetchModelStatus() async throws -> [String: Any] {
        try await APIClient.request("/v1/models/status")
    }

    /// 探测数据覆盖到的最后时刻（epoch 秒）：所有「非空」history 桶的 `t + bucket_sec` 取最大。
    ///
    /// `t` 是桶起始时间（epoch，服务端 `probe_history` 生成），跨时区无歧义；
    /// 空桶（total == 0）不算，否则没探测过的时段也会被当成「有数据」。
    /// 全部为空时返回 nil，界面显示「暂无探测数据」。
    private func latestProbeCoverageEnd(_ data: [String: Any]) -> Int? {
        let bucket = (data["bucket_sec"] as? NSNumber)?.intValue ?? 1800
        let rows = (data["rows"] as? [[String: Any]]) ?? []
        var newest: Int?
        for row in rows {
            for h in (row["history"] as? [[String: Any]]) ?? [] {
                let total = (h["total"] as? NSNumber)?.intValue ?? 0
                guard total > 0 else { continue }
                let t = (h["t"] as? NSNumber)?.intValue ?? 0
                guard t > 0 else { continue }
                let end = t + bucket
                if newest == nil || end > newest! { newest = end }
            }
        }
        return newest
    }

    // MARK: - 解析

    /// 把 162 个 model 行按 DeepSeek / 双子星 / Claude 分组。
    ///
    /// 行列表（每组最多 6 行）只放「有调用数据」+「我们实际在用的 deepseek 三个」：
    /// 没有 history 的模型，各种排序都只能按名字挑，容易挑出一堆恰好全挂的名字，
    /// 看起来像整组都坏了（实测 Gemini/Claude 组就会这样）。
    /// 所以这类模型的实时状态改用**组头汇总**呈现（正常 X · 波动 Y · 异常 Z），
    /// 统计的是整组，不遗漏。
    private func parseModels(_ root: [String: Any]) -> [ModelGroup] {
        let data = (root["data"] as? [String: Any]) ?? root
        let rows = (data["rows"] as? [[String: Any]]) ?? []

        // 先全部解析一遍，避免重复计算 history
        var parsed: [ModelStatus] = []
        var matchedCount: [String: Int] = [:]
        for row in rows {
            guard let model = (row["model"] as? String)?.lowercased(),
                  !model.isEmpty else { continue }
            for spec in groupSpecs where model.contains(spec.key) {
                matchedCount[spec.id, default: 0] += 1
            }
            if let m = build(row) {
                var mm = m
                // 官方状态来源：可能是字符串，也可能是 {detail/text/source} 对象，两种都认
                if let s = row["official_status"] as? String {
                    mm.official = s
                } else if let o = row["official_status"] as? [String: Any] {
                    mm.official = (o["detail"] as? String)
                        ?? (o["text"] as? String)
                        ?? (o["source"] as? String)
                        ?? ""
                }
                if let arr = row["recent_errors"] as? [[String: Any]] {
                    mm.recentErrors = arr.prefix(5).map { e in
                        let raw = (e["at"] as? String) ?? ""
                        // "2026-12-03T13:57:35Z" → "12-03 13:57"
                        var at = raw
                        if let t = raw.firstIndex(of: "T") {
                            let d = String(raw[raw.startIndex..<t])
                            let rest = String(raw[raw.index(after: t)...].prefix(5))
                            at = d.count >= 10 ? String(d.suffix(5)) + " " + rest : rest
                        }
                        let prov = (e["provider"] as? String) ?? ""
                        let reason = (e["reason"] as? String) ?? ""
                        return [at, prov, reason].filter { !$0.isEmpty }.joined(separator: " · ")
                    }
                }
                parsed.append(mm)
            }
        }

        return groupSpecs.map { spec in
            let candidates = parsed.filter { $0.id.lowercased().contains(spec.key) }

            // 整组实时状态汇总
            var ok = 0, unstable = 0, down = 0, unknown = 0
            for m in candidates {
                switch m.live {
                case .ok:       ok += 1
                case .unstable: unstable += 1
                case .down:     down += 1
                case .unknown:  unknown += 1
                }
            }

            var list = candidates.filter { $0.hasData || Self.isCoreModel($0.id) }
            list.sort { a, b in
                if a.probes != b.probes { return a.probes > b.probes }
                // 探测数都为 0 时，先列我们实际在用的三个
                let pa = Self.isCoreModel(a.id) ? 0 : 1
                let pb = Self.isCoreModel(b.id) ? 0 : 1
                if pa != pb { return pa < pb }
                if a.total != b.total { return a.total > b.total }
                return a.id < b.id      // 同分时按名字，保证每次刷新顺序一致
            }
            return ModelGroup(
                id: spec.id,
                title: spec.title,
                matched: matchedCount[spec.id] ?? 0,
                okCount: ok,
                unstableCount: unstable,
                downCount: down,
                unknownCount: unknown,
                models: list
            )
        }
        // 空组不显示：没在卖的厂商不该占一条「暂无调用记录」的位置。
        .filter { !$0.models.isEmpty || $0.matched > 0 }
    }

    /// 解析一行模型。时间序列**按格子的真实步长算**（2026-12-14 起一格 = 30 分钟）：
    /// 1. `beats`（型号级心跳，48 格 × 30 分钟 = 近 24 小时）→ 竖条与百分比都用它。
    ///    `null` = 那格还没攒到探测 → 保留成 nil（画浅灰），**不当失败**。
    /// 2. `beats` 全是 null 才回落 `recent`（provider 级近 30 分钟，逐分钟一格），
    ///    范围标签按 30 格 × 1 分钟算出来。
    /// 3. 两者都没有才回落 `history`（`bucket_sec` 一桶，48 桶 = 24 小时），只取有探测量的桶。
    /// 4. 全都没有 → `hasData = false`，卡片显示「—」和一条灰色占位条。
    ///
    /// `avg_latency_sec` 有才显示「平均响应」（延迟），没有就 nil（界面不占位、不编数字）。
    private func build(_ row: [String: Any]) -> ModelStatus? {
        let model = (row["model"] as? String) ?? ""
        guard !model.isEmpty else { return nil }

        let avg = (row["avg_latency_sec"] as? NSNumber)?.doubleValue

        /// 一份序列 + 它的格子步长；rate / total 只统计**有数据**的格子。
        func tally(_ seq: [Bool?]) -> (samples: [Bool?], rate: Double, total: Int) {
            let known = seq.compactMap { $0 }
            let ok = known.filter { $0 }.count
            return (seq, known.isEmpty ? 0 : Double(ok) / Double(known.count), known.count)
        }

        var samples: [Bool?] = []
        var stepMinutes = Self.beatStepMinutes
        var rate = 0.0
        var total = 0

        // 1) beats：型号级心跳（后端 `model_beats` → `[None]*n + [0/1 ...]`）。
        //    2026-12-14 探测改成 30 分钟一次，这一排 48 格 **就是** 24 小时；
        //    前面那些 null 全部留着当浅灰，不补绿也不补红。
        let beatsRaw = row["beats"] as? [Any]
        if let raw = beatsRaw, !raw.isEmpty {
            // 只留**最近的** 48 格：来源里的 beats 可能比 48 长（上游给 50 格），
            // 取 prefix 会把最新那两格丢掉，等于整排右移两格。
            let tail: [Any] = raw.count > Self.beatSlots ? Array(raw.suffix(Self.beatSlots)) : raw
            var seq: [Bool?] = tail.map { (v: Any) -> Bool? in
                guard let n = v as? NSNumber else { return nil }   // NSNull → nil = 无数据
                return n.doubleValue >= 0.5
            }
            // 服务端给的格子可能不足 48（新上架 / 刚重启）：左边补 nil，让「没数据」靠左对齐。
            if seq.count < Self.beatSlots {
                seq = [Bool?](repeating: nil, count: Self.beatSlots - seq.count) + seq
            }
            if seq.contains(where: { $0 != nil }) {
                let t = tally(seq)
                samples = t.samples
                stepMinutes = Self.beatStepMinutes
                rate = t.rate
                total = t.total
            }
        }

        // 2) beats 全是 null（老服务端没有 beats / 一次都没探到）→ 回落 recent。
        //    契约 1=正常 / 0=异常；按 ≥0.5 判绿。30 个点 × 1 分钟 = 近 30 分钟。
        if samples.isEmpty {
            let recentRaw = row["recent"] as? [Any]
            if let raw = recentRaw, !raw.isEmpty {
                let values = raw.compactMap { ($0 as? NSNumber)?.doubleValue }
                if values.count == raw.count, !values.isEmpty {
                    let t = tally(values.map { (v: Double) -> Bool? in v >= 0.5 })
                    samples = t.samples
                    stepMinutes = 1
                    rate = t.rate
                    total = t.total
                }
            }
        }

        // 3) 两个都没有 → 回落 history（`bucket_sec` 一桶）。空桶跳过，
        //    不把「没探测过」画成红；步长按 bucket_sec 算（老服务端 1800 秒 = 30 分钟）。
        if samples.isEmpty {
            let history = (row["history"] as? [[String: Any]]) ?? []
            var okSum = 0
            var totalSum = 0
            var histSamples: [Bool?] = []
            for h in history {
                let t = (h["total"] as? NSNumber)?.intValue ?? 0
                guard t > 0 else { continue }
                let ok = (h["ok"] as? NSNumber)?.intValue ?? 0
                okSum += ok
                totalSum += t
                histSamples.append(ok >= t)     // 一格里全成功才绿
            }
            if totalSum > 0 {
                let bucketMin = max(1, ((row["bucket_sec"] as? NSNumber)?.intValue ?? 1800) / 60)
                samples = histSamples
                stepMinutes = bucketMin
                rate = Double(okSum) / Double(totalSum)
                total = totalSum
            }
        }

        let probes = (row["probes"] as? NSNumber)?.intValue ?? total
        // 方案 A 新增可选字段：老服务端没有这两个键时给 0 / ""，客户端照旧降级，不崩、不 forcing update。
        let coverageMinutes = (row["coverage_minutes"] as? NSNumber)?.intValue ?? 0
        let recentSource = (row["recent_source"] as? String) ?? ""

        return ModelStatus(
            id: model,
            live: liveStatus(row),
            rate: min(max(rate, 0), 1),
            samples: samples,
            stepMinutes: stepMinutes,
            avgLatency: avg,
            total: total,
            probes: probes,
            hasData: samples.contains { $0 != nil },
            coverageMinutes: coverageMinutes,
            recentSource: recentSource
        )
    }

    /// 实时状态判定（来自 `rows[].providers[]`，监控每 60 秒探一次）。
    ///
    /// ⚠️ 不按「任一 alive == false 就异常」：实测生产 162 个模型里有 133 个至少挂着一个
    /// 已废弃的 provider（如「线路一」2026-11-16 后就没成功过，却仍挂在模型上），
    /// 照字面判会把 82% 的模型涂红，其中大多数其实靠备用线路正常服务。
    /// 所以按「**还有没有可用线路**」判：
    /// - providers 为空              → 未监控（灰，绝不显示正常）
    /// - 没有任何 provider alive      → 异常（红，真的没有路可走）
    /// - 有 alive，但 alive 的 provider 有 fail_count → 波动（黄，最近失败过、正在恢复）
    /// - 其余（至少一条 alive 且干净）→ 正常（绿）
    /// 挂掉的冗余线路不直接决定颜色；它们的影响体现在「可用线路是否只剩 0 条」。
    private func liveStatus(_ row: [String: Any]) -> LiveStatus {
        let providers = (row["providers"] as? [[String: Any]]) ?? []
        guard !providers.isEmpty else { return .unknown }

        var aliveCount = 0
        var aliveFailSum = 0
        for p in providers {
            guard (p["alive"] as? Bool) == true else { continue }
            aliveCount += 1
            aliveFailSum += (p["fail_count"] as? NSNumber)?.intValue ?? 0
        }
        if aliveCount == 0 { return .down }
        return aliveFailSum > 0 ? .unstable : .ok
    }
}

// MARK: - 模型：一行一只 + 详情（2026-12-03）

/// 用 extension 而不是插进原 struct：`private` 在 Swift 里是**文件级**可见，
/// 同文件 extension 照样能拿到 `ModelStatus` / `LiveStatus` / 配色常量，
/// 这样不用在原文件中间做括号手术，改动面最小。
extension ServerStatusView {

    /// 一行一只模型：状态点 + 名称 + 实时状态 + 平均响应 + 检测时间 + 可用率 + chevron，
    /// 下面再压一排格子（2026-12-14 恢复：一格 = 一次探测 = 30 分钟，48 格 = 24 小时）。
    ///
    /// 为什么把格子放回行里：顶部标题写的是「近 24 小时 · 每格 30 分钟」，
    /// 行里没有格子的话这句话没有落点；用户截图里每行也都是「百分比 + 平均响应 + 一排格子」。
    @ViewBuilder
    fileprivate func modelRow(_ m: ServerStatusView.ModelStatus) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor(m.live))
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 2) {
                    Text(m.id)
                        .font(.ae(size: 13.5, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(m.live.text)
                            .font(.ae(size: 10.5))
                            .foregroundStyle(dotColor(m.live))
                        if let ms = m.avgLatency {
                            Text(String(format: "%.2fs", ms))
                                .font(.ae(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(AE.textSecondary)
                        }
                        Text(coverageLabel)
                            .font(.ae(size: 10.5))
                            .foregroundStyle(AE.textSecondary)
                    }
                }

                Spacer(minLength: 8)

                Text(m.hasData ? "\(Int((m.rate * 100).rounded()))%" : "—")
                    .font(.ae(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(m.hasData ? dotColor(m.live) : AE.textSecondary)

                Image(systemName: "chevron.right")
                    .font(.ae(size: 10.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.6))
            }

            // 左边缩进 17pt，和上面的模型名对齐（躲开状态点）。
            seriesBars(m.samples)
                .padding(.leading, 17)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }

    private func dotColor(_ s: LiveStatus) -> Color {
        switch s {
        case .ok:       return goodGreen
        case .unstable: return warnOrange
        case .down:     return badRed
        case .unknown:  return AE.textSecondary
        }
    }

    /// 「检测于 HH:mm」——用**探测数据覆盖时刻**而不是请求时刻（接口的 `at` 永远显示“刚刚”）。
    private var coverageLabel: String {
        guard let e = probeCoverageEnd else { return "暂无检测时间" }
        // 2026-12-11：DateFormatter 构造很贵，原来每行渲染都 new 一个，
        // ScrollView 滚动时反复创建是列表卡顿的一个直接来源。改成静态单例。
        return "检测于 " + Self.coverageFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(e)))
    }

    private static let coverageFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// 第 `index` 格（0 = 最左）的时间窗：**结束 = 这一格的起始时刻 + 一格**。
    ///
    /// 后端 `beats` 只给「最近 48 次心跳」的 1/0/null，**不逐格给时间戳**；
    /// 唯一可靠的锚点是 `coverageEnd`（最新一格探测到的时刻，见 `latestProbeCoverageEnd`）。
    /// 所以从右往左倒推：最右一格 = coverageEnd − step … coverageEnd，往左每格再减一个 step。
    ///
    /// 2026-12-14 起 `stepMinutes = 30`（后端 `BEAT_STEP = 1800`）——
    /// 原来按 1 分钟 / 30 秒推的算法在半小时一次的节奏下会把「昨天 13:30–14:00」
    /// 算成「13:30–13:31」，所以这里必须用每格自己的步长，不能写死。
    fileprivate static func beatWindow(index: Int, count: Int, stepMinutes: Int,
                                       coverageEnd: Int) -> (start: Date, end: Date)? {
        guard count > 0, stepMinutes > 0, index >= 0, index < count else { return nil }
        let step = Double(stepMinutes) * 60
        let end = Double(coverageEnd) - Double(count - 1 - index) * step
        return (Date(timeIntervalSince1970: end - step), Date(timeIntervalSince1970: end))
    }
}

/// 模型详情页。
///
/// 只展示**服务端真给了的**字段：
/// - 可用率：用 `samples`（48 格 × 30 分钟 = 24 小时）算出来的 `rate`，范围和格数都按
///   实际数据算（`model.rangeLabel` / `model.stepMinutes`），不写死「近 30 分钟」；
/// - 最近一格的时间窗：`beatWindow` 按每格 30 分钟倒推（结束 = 起始 + 一格）；
/// - 最近 5 次失败原因：`rows[]` 里**没有这个字段**，如实写「接口暂未提供」，不编；
/// - 官方状态来源：`official_status` 解析出来的文案，没有就写「未配置」。
private struct ModelDetailSheet: View {
    let model: ServerStatusView.ModelStatus
    let coverageEnd: Int?

    @Environment(\.dismiss) private var dismiss

    private var coverageText: String {
        guard let e = coverageEnd else { return "—" }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(e)))
    }

    /// 最新一格的时间窗（「昨天 13:30–14:00」那种）。按每格 30 分钟推，锚点是数据覆盖时刻。
    private var latestBeatText: String {
        guard let e = coverageEnd, !model.samples.isEmpty,
              let w = ServerStatusView.beatWindow(index: model.samples.count - 1,
                                                  count: model.samples.count,
                                                  stepMinutes: model.stepMinutes,
                                                  coverageEnd: e) else { return "—" }
        let f = ModelDetailSheet.beatFormatter
        return f.string(from: w.start) + "–" + f.string(from: w.end)
    }

    private static let beatFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    info("模型", model.id)
                    info("实时状态", model.live.text)
                    // 范围/格数都从这批数据算出来：48 格 × 30 分钟 → 「近 24 小时」。
                    info("可用率", model.hasData
                         ? "\(Int((model.rate * 100).rounded()))%（\(model.rangeLabel)）"
                         : "暂无数据")
                    info("平均响应", model.avgLatency.map { String(format: "%.2f s", $0) } ?? "—")
                    info("格子步长", "每格 \(model.stepMinutes) 分钟 · 共 \(model.samples.count) 格")
                    info("最近一格", latestBeatText)
                    info("探测次数", "\(model.probes)")
                    info("数据覆盖", coverageText)

                    sectionTitle("最近 5 次失败原因")
                    if model.recentErrors.isEmpty {
                        // 后端约定：空数组 = 近期没失败。**不是**加载失败，别画成错误态。
                        Text("暂无失败记录")
                            .font(.ae(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(model.recentErrors, id: \.self) { e in
                                Text(e)
                                    .font(.ae(size: 12))
                                    .foregroundStyle(AE.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    sectionTitle("官方状态来源")
                    Text(model.official.isEmpty ? "未配置官方状态来源" : model.official)
                        .font(.ae(size: 12.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            // 整页透明：背景由 AppBackground 提供
            .background(Color.clear)
            .navigationTitle(model.id)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s)
            .font(.ae(size: 12.5, weight: .semibold))
            .foregroundStyle(AE.textPrimary)
            .padding(.top, 4)
    }

    private func info(_ k: String, _ v: String) -> some View {
        HStack(spacing: 12) {
            Text(k).font(.ae(size: 13)).foregroundStyle(AE.textSecondary)
            Spacer(minLength: 8)
            Text(v)
                .font(.ae(size: 13.5, weight: .medium))
                .foregroundStyle(AE.textPrimary)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 30)
    }
}

// MARK: - 供登录页「切换服务器」半窗复用的小工具

/// 登录页的半屏「切换服务器」`ServerSwitchSheet` 与本页读的是**同一份** `/v1/ping` 结果：
/// `APIClient.pingInfo` 给出 `rtt / busy / load5 / cpus`，这里只把 `load5 ÷ cpus` 折成
/// 整数百分比，保证「负载 19%」在两处是同一个算法、同一个数。
/// 读不到负载（`load5 <= 0`，老服务端没下发）返回 nil —— 调用方显示「—」，**不编数字**。
extension ServerStatusView {
    static func loadPercent(load5: Double, cpus: Int) -> Int? {
        guard load5 > 0 else { return nil }
        let cores = max(cpus, 1)
        return Int(((load5 / Double(cores)) * 100).rounded())
    }
}
