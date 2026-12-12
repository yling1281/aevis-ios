import SwiftUI

/// 上下文与记忆（2026-12-11 新增，照用户给的 4 张截图逐项落地）。
///
/// 页面结构（顺序与截图一致）:
///   跟随全局设置 + 编辑全局设置 → 记忆方式 → 记忆档位 → 每次发送（4 个数字框）
///   → 前提提长度 → 记忆检索（V2 开关灰色不可关） → 前提摘要状态卡 + 3 个操作 + 重建前提提要
///
/// 所有值来自 `/v1/context/config` 与 `/v1/context/premise`，改动即刻 POST 保存；
/// 本地只保留输入框的草稿字符串，不缓存一份会和服务器打架的配置。
struct ContextMemoryView: View {
    @EnvironmentObject private var session: Session

    @State private var cfg = ContextConfigData()
    @State private var globalCfg = ContextConfigData()
    @State private var premise = ContextPremiseData()
    /// 数字框的草稿值：键与后端 camelCase 字段同名。
    @State private var numbers: [String: String] = [:]
    @State private var tip = ""
    @State private var busy = false
    @State private var showLast = false
    @State private var showIndex = false

    private let memoryModes = [("auto", "自动压缩"), ("recent", "只带最近几轮")]
    private let tiers = [("economy", "省钱"), ("balanced", "均衡"),
                         ("long", "长记忆"), ("custom", "自定义")]
    private let premiseLengths = [("short", "短"), ("medium", "中"), ("long", "长")]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: AE.groupGap) {
                // MARK: 跟随全局设置
                sectionCard(title: "全局", icon: "globe") {
                    HStack(spacing: 10) {
                        Image(systemName: "switch.2")
                            .font(.system(size: 15))
                            .foregroundStyle(AE.accent)
                            .frame(width: 22)
                        Text("跟随全局设置")
                            .font(.system(size: 14.5))
                            .foregroundStyle(AE.textPrimary)
                        Spacer(minLength: 8)
                        Toggle("", isOn: Binding(
                            get: { cfg.followGlobal },
                            set: { newValue in
                                cfg.followGlobal = newValue
                                Task { await save(scope: "user") }
                            }
                        ))
                        .labelsHidden()
                        .tint(AE.accent)
                    }
                    innerDivider
                    NavigationLink {
                        ContextGlobalEditView(config: $globalCfg)
                            .environmentObject(session)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15))
                                .foregroundStyle(AE.accent)
                                .frame(width: 22)
                            Text("编辑全局设置")
                                .font(.system(size: 14.5))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(AE.textSecondary.opacity(0.55))
                        }
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                // MARK: 记忆方式
                sectionCard(title: "记忆方式", icon: "brain") {
                    choiceRow(memoryModes, selected: cfg.memoryMode) { value in
                        cfg.memoryMode = value
                        Task { await save(scope: "user") }
                    }
                    hint("自动压缩会把较早的聊天整理成前提摘要；只带最近几轮则原样带上最近的消息。")
                }

                // MARK: 记忆档位
                sectionCard(title: "记忆档位", icon: "dial.high") {
                    choiceRow(tiers, selected: cfg.tier) { value in
                        cfg.tier = value
                        Task { await save(scope: "user") }
                    }
                    Text(cfg.tierDesc.isEmpty ? "带得多，记得细，花费更高" : cfg.tierDesc)
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }

                // MARK: 每次发送
                sectionCard(title: "每次发送", icon: "arrow.up.message") {
                    numberRow("每次最多带（字）", key: "maxContextChars")
                    innerDivider
                    numberRow("回复最长（字）", key: "maxReplyChars")
                    innerDivider
                    numberRow("每次回复最多查几次", key: "maxQueryPerReply")
                    innerDivider
                    numberRow("最多带原文（条）", key: "maxRawMsgs")
                }

                // MARK: 前提提长度
                sectionCard(title: "前提提长度", icon: "text.alignleft") {
                    choiceRow(premiseLengths, selected: cfg.premiseLength) { value in
                        cfg.premiseLength = value
                        Task { await save(scope: "user") }
                    }
                }

                // MARK: 记忆检索
                sectionCard(title: "记忆检索", icon: "magnifyingglass") {
                    HStack(spacing: 10) {
                        Text("启用 V2 检索（自动压缩时）")
                            .font(.system(size: 14))
                            .foregroundStyle(AE.textPrimary)
                        Spacer(minLength: 8)
                        Toggle("", isOn: .constant(true))
                            .labelsHidden()
                            .disabled(true)
                            .opacity(0.55)
                    }
                    hint("V2 检索已为所有用户开启，不能关闭")
                }

                // MARK: 前提摘要状态卡
                sectionCard(title: "前提摘要", icon: "doc.text") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(premise.versionLabel)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Text("\(premise.dateRange) 的 \(premise.msgCount) 条聊天 · \(premise.segments) 段 · 约≈\(premise.chars) 字")
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                        if !premise.summary.isEmpty {
                            Text(premise.summary)
                                .font(.system(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                                .lineLimit(3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)

                    HStack(spacing: 8) {
                        smallButton("记忆索引") { showIndex = true }
                        smallButton("立即压缩") { Task { await compress() } }
                        smallButton("撤销上一版") { Task { await undo() } }
                    }
                    fullButton(busy ? "处理中…" : "重建前提提要") {
                        Task { await rebuild() }
                    }
                    .disabled(busy)

                    fullButton("这次带了什么") { showLast = true }
                }

                if !tip.isEmpty {
                    Text(tip)
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(18)
            .padding(.bottom, 36)
        }
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .navigationTitle("上下文与记忆")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .toolbar(.hidden, for: .tabBar)
        .task { await load() }
        .sheet(isPresented: $showLast) {
            ContextLastSheet(onOpenSettings: nil)
                .environmentObject(session)
        }
        .sheet(isPresented: $showIndex) {
            ContextIndexSheet()
                .environmentObject(session)
        }
    }

    // MARK: - 子控件

    private func sectionCard<Content: View>(
        title: String, icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(AE.accent)
                Text(title)
                    .font(.system(size: AE.sectionTitle, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var innerDivider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.16))
            .frame(height: 0.5)
    }

    /// 一排等宽选项按钮：选中态是深墨底白字，和设置页分段控件观感一致。
    private func choiceRow(_ items: [(String, String)], selected: String,
                           onPick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.0) { item in
                Button {
                    onPick(item.0)
                } label: {
                    Text(item.1)
                        .font(.system(size: 12.5, weight: selected == item.0 ? .semibold : .regular))
                        .foregroundStyle(selected == item.0 ? .white : AE.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selected == item.0 ? AE.accentDeep : AE.accentSoft)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func numberRow(_ title: String, key: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            TextField("", text: numberBinding(key))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(AE.textPrimary)
                .frame(width: 110)
                .onSubmit { Task { await saveNumbers() } }
        }
        .frame(height: 34)
    }

    private func numberBinding(_ key: String) -> Binding<String> {
        Binding(
            get: { numbers[key] ?? "" },
            set: { numbers[key] = $0 }
        )
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AE.accent)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func fullButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 数据

    private func load() async {
        do {
            let json = try await APIClient.contextConfig(token: session.token)
            let d = (json["data"] as? [String: Any]) ?? json
            let g = ContextConfigData.parse(d["global"] as? [String: Any])
            let u = ContextConfigData.parse(d["user"] as? [String: Any])
            let eff = ContextConfigData.parse(d["effective"] as? [String: Any])
            let p = ContextPremiseData.parse(d["premise"] as? [String: Any])
            let pj = try? await APIClient.contextPremise(token: session.token)
            let premiseData = pj.map { ContextPremiseData.parse(($0["data"] as? [String: Any]) ?? $0) } ?? p
            await MainActor.run {
                globalCfg = g
                cfg = eff
                cfg.followGlobal = u.followGlobal || eff.followGlobal
                premise = premiseData
                numbers = [
                    "maxContextChars": String(cfg.maxContextChars),
                    "maxReplyChars": String(cfg.maxReplyChars),
                    "maxQueryPerReply": String(cfg.maxQueryPerReply),
                    "maxRawMsgs": String(cfg.maxRawMsgs)
                ]
            }
        } catch {
            await MainActor.run { tip = "配置加载失败：\(error.localizedDescription)" }
        }
    }

    /// 数字框提交：写回 cfg 并整份保存（后端按白名单字段更新，不会覆盖别处）。
    private func saveNumbers() async {
        for key in ["maxContextChars", "maxReplyChars", "maxQueryPerReply", "maxRawMsgs"] {
            guard let raw = numbers[key], let v = Int(raw) else { continue }
            switch key {
            case "maxContextChars": cfg.maxContextChars = v
            case "maxReplyChars": cfg.maxReplyChars = v
            case "maxQueryPerReply": cfg.maxQueryPerReply = v
            case "maxRawMsgs": cfg.maxRawMsgs = v
            default: break
            }
        }
        await save(scope: "user")
    }

    private func save(scope: String) async {
        do {
            _ = try await APIClient.contextSaveConfig(token: session.token, scope: scope,
                                                      body: cfg.body)
            await MainActor.run { tip = "" }
        } catch {
            await MainActor.run { tip = "保存失败：\(error.localizedDescription)" }
        }
    }

    private func rebuild() async {
        await MainActor.run { busy = true }
        do {
            let json = try await APIClient.contextPremiseRebuild(token: session.token)
            await MainActor.run {
                premise = ContextPremiseData.parse((json["data"] as? [String: Any]) ?? json)
                tip = "已重建 \(premise.versionLabel)"
                busy = false
            }
        } catch {
            await MainActor.run { tip = "重建失败：\(error.localizedDescription)"; busy = false }
        }
    }

    private func compress() async {
        await MainActor.run { busy = true }
        do {
            let json = try await APIClient.contextCompress(token: session.token)
            let d = (json["data"] as? [String: Any]) ?? json
            await MainActor.run {
                premise = ContextPremiseData.parse(d["premise"] as? [String: Any])
                tip = "已压缩并刷新统计"
                busy = false
            }
        } catch {
            await MainActor.run { tip = "压缩失败：\(error.localizedDescription)"; busy = false }
        }
    }

    private func undo() async {
        await MainActor.run { busy = true }
        do {
            let json = try await APIClient.contextPremiseUndo(token: session.token)
            let d = (json["data"] as? [String: Any]) ?? json
            await MainActor.run {
                premise = ContextPremiseData.parse(d["current"] as? [String: Any])
                tip = "已撤销上一版，现在用 \(premise.versionLabel)"
                busy = false
            }
        } catch {
            await MainActor.run { tip = "撤销失败：\(error.localizedDescription)"; busy = false }
        }
    }
}

/// 「编辑全局设置」二级页：同一个配置字段集，但 POST 的 scope=global。
struct ContextGlobalEditView: View {
    @EnvironmentObject private var session: Session
    @Binding var config: ContextConfigData

    @State private var tip = ""
    @State private var numbers: [String: String] = [:]

    private let memoryModes = [("auto", "自动压缩"), ("recent", "只带最近几轮")]
    private let tiers = [("economy", "省钱"), ("balanced", "均衡"),
                         ("long", "长记忆"), ("custom", "自定义")]
    private let premiseLengths = [("short", "短"), ("medium", "中"), ("long", "长")]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: AE.groupGap) {
                card(title: "全局记忆方式", icon: "brain") {
                    choiceRow(memoryModes, selected: config.memoryMode) { v in
                        config.memoryMode = v
                        Task { await save() }
                    }
                }
                card(title: "全局记忆档位", icon: "dial.high") {
                    choiceRow(tiers, selected: config.tier) { v in
                        config.tier = v
                        Task { await save() }
                    }
                    Text(config.tierDesc.isEmpty ? "带得多，记得细，花费更高" : config.tierDesc)
                        .font(.system(size: 12)).foregroundStyle(AE.textSecondary)
                }
                card(title: "全局每次发送", icon: "arrow.up.message") {
                    numberRow("每次最多带（字）", key: "maxContextChars")
                    Divider().opacity(0.2)
                    numberRow("回复最长（字）", key: "maxReplyChars")
                    Divider().opacity(0.2)
                    numberRow("每次回复最多查几次", key: "maxQueryPerReply")
                    Divider().opacity(0.2)
                    numberRow("最多带原文（条）", key: "maxRawMsgs")
                }
                card(title: "全局前提提长度", icon: "text.alignleft") {
                    choiceRow(premiseLengths, selected: config.premiseLength) { v in
                        config.premiseLength = v
                        Task { await save() }
                    }
                }
                if !tip.isEmpty {
                    Text(tip).font(.system(size: 12)).foregroundStyle(AE.textSecondary)
                }
            }
            .padding(18)
            .padding(.bottom, 36)
        }
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .navigationTitle("编辑全局设置")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            if numbers.isEmpty {
                numbers = [
                    "maxContextChars": String(config.maxContextChars),
                    "maxReplyChars": String(config.maxReplyChars),
                    "maxQueryPerReply": String(config.maxQueryPerReply),
                    "maxRawMsgs": String(config.maxRawMsgs)
                ]
            }
        }
    }

    private func card<Content: View>(title: String, icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 15)).foregroundStyle(AE.accent)
                Text(title).font(.system(size: AE.sectionTitle, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
    }

    private func choiceRow(_ items: [(String, String)], selected: String,
                           onPick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.0) { item in
                Button { onPick(item.0) } label: {
                    Text(item.1)
                        .font(.system(size: 12.5, weight: selected == item.0 ? .semibold : .regular))
                        .foregroundStyle(selected == item.0 ? .white : AE.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected == item.0 ? AE.accentDeep : AE.accentSoft))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func numberRow(_ title: String, key: String) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 14)).foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            TextField("", text: Binding(
                get: { numbers[key] ?? "" },
                set: { numbers[key] = $0 }
            ))
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(AE.textPrimary)
            .frame(width: 110)
            .onSubmit { Task { await saveNumbers() } }
        }
        .frame(height: 34)
    }

    private func saveNumbers() async {
        for key in ["maxContextChars", "maxReplyChars", "maxQueryPerReply", "maxRawMsgs"] {
            guard let v = numbers[key].flatMap({ Int($0) }) else { continue }
            switch key {
            case "maxContextChars": config.maxContextChars = v
            case "maxReplyChars": config.maxReplyChars = v
            case "maxQueryPerReply": config.maxQueryPerReply = v
            case "maxRawMsgs": config.maxRawMsgs = v
            default: break
            }
        }
        await save()
    }

    private func save() async {
        do {
            _ = try await APIClient.contextSaveConfig(token: session.token, scope: "global",
                                                      body: config.body)
            await MainActor.run { tip = "" }
        } catch {
            await MainActor.run { tip = "保存失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 配置 → 请求体
extension ContextConfigData {
    var body: [String: Any] {
        [
            "followGlobal": followGlobal,
            "memoryMode": memoryMode,
            "tier": tier,
            "maxContextChars": maxContextChars,
            "maxReplyChars": maxReplyChars,
            "maxQueryPerReply": maxQueryPerReply,
            "maxRawMsgs": maxRawMsgs,
            "premiseLength": premiseLength,
            "v2Retrieval": v2Retrieval
        ]
    }
}
