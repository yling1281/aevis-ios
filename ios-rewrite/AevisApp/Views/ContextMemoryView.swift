import SwiftUI

/// 上下文与记忆（2026-12-11 新增，照用户给的 4 张截图逐项落地）。
///
/// 页面结构（顺序与截图一致）:
///   跟随全局设置 + 编辑全局设置 → 记忆方式 → 记忆档位 → 每次发送（4 个数字框）
///   → 前提提长度 → 记忆检索（V2 开关灰色不可关） → 前提摘要状态卡 + 3 个操作 + 重建前提提要
///
/// 所有值来自 `/v1/context/config` 与 `/v1/context/premise`，改动即刻 POST 保存；
/// 本地只保留输入框的草稿字符串，不缓存一份会和服务器打架的配置。
///
/// 2026-12-14 零砚：「记忆整理接口……只是说给它算力……只是存本地。」
/// → 前提摘要的**正文只存本机**（`MemoryLocalStore`，账号 + 角色隔离），
///   服务端只做算力（AI 读聊天 + 扣墨点）；页面优先读本机那份，
///   服务端返回空壳 / `local_only` 时不报错、也不拿空壳盖掉本机结果。
struct ContextMemoryView: View {
    @EnvironmentObject private var session: Session
    /// 自绘返回胶囊要用：本页藏掉了系统导航栏，返回只能自己发。
    @Environment(\.dismiss) private var dismiss

    @State private var cfg = ContextConfigData()
    @State private var globalCfg = ContextConfigData()
    @State private var premise = ContextPremiseData()
    /// 数字框的草稿值：键与后端 camelCase 字段同名。
    @State private var numbers: [String: String] = [:]
    @State private var tip = ""
    /// 最近一次整理（重建 / 压缩）的墨点回报，直接显示在「前提摘要」卡里。
    @State private var billLine = ""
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
                            .font(.ae(size: 15))
                            .foregroundStyle(AE.accent)
                            .frame(width: 22)
                        Text("跟随全局设置")
                            .font(.ae(size: 14.5))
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
                                .font(.ae(size: 15))
                                .foregroundStyle(AE.accent)
                                .frame(width: 22)
                            Text("编辑全局设置")
                                .font(.ae(size: 14.5))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.ae(size: 12, weight: .semibold))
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
                        .font(.ae(size: 12))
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
                    hint("灰字是默认值，想改就直接填数字；留空仍按默认值生效。")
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
                            .font(.ae(size: 14))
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
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Text("\(premise.dateRange) 的 \(premise.msgCount) 条聊天 · \(premise.segments) 段 · 约≈\(premise.chars) 字")
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                        if !premise.summary.isEmpty {
                            Text(premise.summary)
                                .font(.ae(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                                .lineLimit(3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)

                    // 2026-12-12 用户原话：「记忆中心整理要拿墨点去搞」——
                    // 花墨点这件事必须在按钮旁边讲清楚，不能等扣完了用户才发现。
                    hint(premise.msgCount > 0
                         ? "整理会用 AI 阅读最近 \(premise.msgCount) 条聊天，按实际用量扣墨点，花了多少会显示在下面。"
                         : "整理会用 AI 阅读最近的聊天记录，按实际用量扣墨点，花了多少会显示在下面。")
                    // 2026-12-14：正文只在本机 —— 这件事同样要讲清楚，
                    // 用户要知道换机 / 卸载会丢，而不是以为「云端还留着一份」。
                    hint("整理结果只保存在这台手机（按账号分开放），服务端只出算力、不留正文，也不会同步到云端；换机或卸载 App 后需要重新整理。")

                    if !billLine.isEmpty {
                        Text(billLine)
                            .font(.ae(size: 11.5, weight: .medium))
                            .foregroundStyle(AE.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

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
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(18)
            // 底部安全区：最后一行要能滚到 home indicator 之上（36 会被吞掉一截）。
            .padding(.bottom, 48)
        }
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        // 2026-12-14：和设置里其它二级页同一套顶栏 —— 自绘磨砂返回胶囊。
        // 父页已经把导航栏藏了，这里再靠系统返回键就是「进得去、退不出来」。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                AEBackPill(title: "上下文与记忆") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        // 系统导航栏整条藏掉：否则会和自绘胶囊叠成两条顶栏。
        .toolbar(.hidden, for: .navigationBar)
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
                    .font(.ae(size: 15))
                    .foregroundStyle(AE.accent)
                Text(title)
                    .font(.ae(size: AE.sectionTitle, weight: .semibold))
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
            .font(.ae(size: 11.5))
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
                        .font(.ae(size: 12.5, weight: selected == item.0 ? .semibold : .regular))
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
                .font(.ae(size: 14))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            // 空串时把默认值显示成**占位符**（灰字），不写进值里，免得没改也当自定义保存。
            TextField("", text: numberBinding(key), prompt: Text(numberPlaceholder(key)))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(.ae(size: 14, weight: .medium))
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

    /// 数字框草稿：**等于后端默认值的项不预填**，交给占位符显示，
    /// 用户一眼能看出「这还是默认」；留空也不会覆盖配置（`saveNumbers` 跳过空串）。
    private func draftNumbers(_ c: ContextConfigData) -> [String: String] {
        let d = ContextConfigData()          // 初值就是后端 `CFG_FIELDS` 的默认值
        var out: [String: String] = [:]
        if c.maxContextChars != d.maxContextChars { out["maxContextChars"] = String(c.maxContextChars) }
        if c.maxReplyChars != d.maxReplyChars { out["maxReplyChars"] = String(c.maxReplyChars) }
        if c.maxQueryPerReply != d.maxQueryPerReply { out["maxQueryPerReply"] = String(c.maxQueryPerReply) }
        if c.maxRawMsgs != d.maxRawMsgs { out["maxRawMsgs"] = String(c.maxRawMsgs) }
        return out
    }

    /// 占位符内容 = 当前生效值（没自定义过时正好是 65536 / 4096 / 0 / 100）。
    private func numberPlaceholder(_ key: String) -> String {
        switch key {
        case "maxContextChars": return String(cfg.maxContextChars)
        case "maxReplyChars": return String(cfg.maxReplyChars)
        case "maxQueryPerReply": return String(cfg.maxQueryPerReply)
        case "maxRawMsgs": return String(cfg.maxRawMsgs)
        default: return ""
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(AE.accent)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func fullButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.ae(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 数据

    private func load() async {
        // 1) 本机那份先上屏：正文只在本机，服务端随时可能只回空壳。
        //    这一步不联网、不阻塞，进页面第一帧就能看到上次整理的结果。
        let cached = MemoryLocalStore.current()
        if let cached, !cached.ctxString("summary").isEmpty {
            await MainActor.run { premise = ContextPremiseData.parse(cached) }
        }
        do {
            let json = try await APIClient.contextConfig(token: session.token)
            let d = (json["data"] as? [String: Any]) ?? json
            let g = ContextConfigData.parse(d["global"] as? [String: Any])
            let u = ContextConfigData.parse(d["user"] as? [String: Any])
            let eff = ContextConfigData.parse(d["effective"] as? [String: Any])
            let p = ContextPremiseData.parse(d["premise"] as? [String: Any])
            let pj = try? await APIClient.contextPremise(token: session.token)
            let serverRaw = pj.map { ($0["data"] as? [String: Any]) ?? $0 }
            // 2) 服务端真有正文（老服务端 / 迁移期 / 别的设备）才认：版本比本机新才采纳，
            //    免得把本机刚整理的那版盖回旧的；空壳 / local_only 一律忽略，不报错。
            var shown = cached.map { ContextPremiseData.parse($0) } ?? p
            if let serverRaw, !MemoryLocalStore.isLocalOnly(serverRaw) {
                let sp = ContextPremiseData.parse(serverRaw)
                if shown.summary.isEmpty || sp.version > shown.version {
                    if let saved = MemoryLocalStore.promote(serverRaw, source: "server") {
                        shown = ContextPremiseData.parse(saved)
                    }
                }
            }
            await MainActor.run {
                globalCfg = g
                cfg = eff
                cfg.followGlobal = u.followGlobal || eff.followGlobal
                premise = shown
                numbers = draftNumbers(cfg)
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
        await MainActor.run { busy = true; billLine = "" }
        do {
            // requestId 由 APIClient 的默认参数**每次调用生成新的 UUID**（服务端按它做幂等去重）；
            // 只有「同一次动作的原样重试」才该复用同一个 id，所以这里不缓存。
            let json = try await APIClient.contextPremiseRebuild(token: session.token)
            let bill = MemoryBilling.parse(json)
            let raw = (json["data"] as? [String: Any]) ?? json
            // 结果落本机（服务端只出算力）：promote 会把上一版推进历史，供「撤销上一版」。
            let saved = MemoryLocalStore.promote(raw, source: "rebuild")
            let localOnly = MemoryLocalStore.isLocalOnly(raw)
            await MainActor.run {
                if let saved {
                    premise = ContextPremiseData.parse(saved)
                    tip = "已重建 \(premise.versionLabel)（已存本机）"
                } else if localOnly {
                    // 服务端只出算力、这次没带回正文：继续用本机那份，不报错、不显示空版本。
                    tip = "服务端只提供算力，这次没带回摘要；继续用本机那一版"
                } else {
                    tip = "这次没有拿到新的整理结果"
                }
                billLine = bill?.line ?? ""
                busy = false
            }
        } catch {
            // 失败文案一律走 `APIError.userFacingMessage`（402 墨点不足 / 409 聊天太少 / 503 …），
            // 这里绝不再写死「网络不太稳定」。
            await MainActor.run { billLine = ""; tip = "重建失败：\(error.localizedDescription)"; busy = false }
        }
    }

    private func compress() async {
        await MainActor.run { busy = true; billLine = "" }
        do {
            // 同上：每次点「立即压缩」都是新的 requestId（新的一次算力消费）。
            let json = try await APIClient.contextCompress(token: session.token)
            let d = (json["data"] as? [String: Any]) ?? json
            let bill = MemoryBilling.parse(json)
            // 压缩的正文在 `data.premise` 里；老服务端也可能直接摊在 `data` 上。
            let raw = (d["premise"] as? [String: Any]) ?? d
            let saved = MemoryLocalStore.promote(raw, source: "compress")
            let localOnly = MemoryLocalStore.isLocalOnly(raw)
            await MainActor.run {
                if let saved {
                    premise = ContextPremiseData.parse(saved)
                    tip = "已压缩 \(premise.versionLabel)（已存本机）"
                } else if localOnly {
                    tip = "服务端只提供算力，这次没带回摘要；继续用本机那一版"
                } else {
                    tip = "这次没有拿到新的整理结果"
                }
                billLine = bill?.line ?? ""
                busy = false
            }
        } catch {
            await MainActor.run { billLine = ""; tip = "压缩失败：\(error.localizedDescription)"; busy = false }
        }
    }

    /// 撤销上一版：**纯本地回滚**，一次网络请求都不发（服务端已经不存正文了）。
    private func undo() async {
        await MainActor.run { busy = true }
        if let prev = MemoryLocalStore.undo() {
            let p = ContextPremiseData.parse(prev)
            await MainActor.run {
                premise = p
                billLine = ""
                tip = "已撤销上一版，现在用 \(p.versionLabel)（本机）"
                busy = false
            }
        } else {
            await MainActor.run {
                tip = "本机没有可以撤销的上一版"
                busy = false
            }
        }
    }
}

/// 「编辑全局设置」二级页：同一个配置字段集，但 POST 的 scope=global。
struct ContextGlobalEditView: View {
    @EnvironmentObject private var session: Session
    /// 自绘返回胶囊要用：本页藏掉了系统导航栏，返回只能自己发。
    @Environment(\.dismiss) private var dismiss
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
                        .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                }
                card(title: "全局每次发送", icon: "arrow.up.message") {
                    numberRow("每次最多带（字）", key: "maxContextChars")
                    Divider().opacity(0.2)
                    numberRow("回复最长（字）", key: "maxReplyChars")
                    Divider().opacity(0.2)
                    numberRow("每次回复最多查几次", key: "maxQueryPerReply")
                    Divider().opacity(0.2)
                    numberRow("最多带原文（条）", key: "maxRawMsgs")
                    hint("灰字是默认值，想改就直接填数字；留空仍按默认值生效。")
                }
                card(title: "全局前提提长度", icon: "text.alignleft") {
                    choiceRow(premiseLengths, selected: config.premiseLength) { v in
                        config.premiseLength = v
                        Task { await save() }
                    }
                }
                if !tip.isEmpty {
                    Text(tip).font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                }
            }
            .padding(18)
            // 底部安全区：最后一行要能滚到 home indicator 之上（36 会被吞掉一截）。
            .padding(.bottom, 48)
        }
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        // 2026-12-14：父页（上下文与记忆）已藏系统导航栏，这一层同样要自绘胶囊，
        // 否则就是「进得去、退不出来」。标题沿用本页 `navigationTitle` 的文案。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                AEBackPill(title: "编辑全局设置") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        // 系统导航栏整条藏掉：否则会和自绘胶囊叠成两条顶栏。
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("编辑全局设置")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            if numbers.isEmpty {
                numbers = draftNumbers(config)
            }
        }
    }

    private func card<Content: View>(title: String, icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.ae(size: 15)).foregroundStyle(AE.accent)
                Text(title).font(.ae(size: AE.sectionTitle, weight: .semibold))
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
                        .font(.ae(size: 12.5, weight: selected == item.0 ? .semibold : .regular))
                        .foregroundStyle(selected == item.0 ? .white : AE.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected == item.0 ? AE.accentDeep : AE.accentSoft))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func numberRow(_ title: String, key: String) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.ae(size: 14)).foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            TextField("", text: Binding(
                get: { numbers[key] ?? "" },
                set: { numbers[key] = $0 }
            ), prompt: Text(numberPlaceholder(key)))
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .font(.ae(size: 14, weight: .medium))
            .foregroundStyle(AE.textPrimary)
            .frame(width: 110)
            .onSubmit { Task { await saveNumbers() } }
        }
        .frame(height: 34)
    }

    /// 与主页同一套口径：等于默认值的项不预填，交给占位符显示。
    private func draftNumbers(_ c: ContextConfigData) -> [String: String] {
        let d = ContextConfigData()
        var out: [String: String] = [:]
        if c.maxContextChars != d.maxContextChars { out["maxContextChars"] = String(c.maxContextChars) }
        if c.maxReplyChars != d.maxReplyChars { out["maxReplyChars"] = String(c.maxReplyChars) }
        if c.maxQueryPerReply != d.maxQueryPerReply { out["maxQueryPerReply"] = String(c.maxQueryPerReply) }
        if c.maxRawMsgs != d.maxRawMsgs { out["maxRawMsgs"] = String(c.maxRawMsgs) }
        return out
    }

    private func numberPlaceholder(_ key: String) -> String {
        switch key {
        case "maxContextChars": return String(config.maxContextChars)
        case "maxReplyChars": return String(config.maxReplyChars)
        case "maxQueryPerReply": return String(config.maxQueryPerReply)
        case "maxRawMsgs": return String(config.maxRawMsgs)
        default: return ""
        }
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

// MARK: - 整理计费回报（墨点）
//
// 「记忆中心整理要拿墨点去搞」：`/v1/context/premise/rebuild`、`/v1/context/compress`
// 成功时后端会在返回体里带 `costPoints`（这次花了多少）/ `pointsLeft`（还剩多少）；
// 有的版本写成 `cost` / `left`，压缩还把两个数摊在 `data` 顶层与 `data.premise` 里。
// 这里把所有已知别名都收一遍，一个都读不到就返回 nil —— **绝不自己编数字**。
private struct MemoryBilling {
    var cost: Int?
    var left: Int?

    static func parse(_ json: [String: Any]) -> MemoryBilling? {
        let data = (json["data"] as? [String: Any]) ?? json
        let premise = (data["premise"] as? [String: Any]) ?? [:]
        let nested = (data["billing"] as? [String: Any])
            ?? (json["billing"] as? [String: Any])
            ?? [:]
        let costKeys = ["costPoints", "cost_points", "cost"]
        let leftKeys = ["pointsLeft", "points_left", "balance", "left"]
        let cost = intValue(costKeys, data)
            ?? intValue(costKeys, premise)
            ?? intValue(costKeys, nested)
        let left = intValue(leftKeys, data)
            ?? intValue(leftKeys, premise)
            ?? intValue(leftKeys, nested)
        if cost == nil && left == nil { return nil }
        return MemoryBilling(cost: cost, left: left)
    }

    private static func intValue(_ keys: [String], _ d: [String: Any]) -> Int? {
        for key in keys {
            if let v = d[key] as? Int { return v }
            if let v = d[key] as? Double { return Int(v) }
            if let v = d[key] as? String, let n = Int(v) { return n }
        }
        return nil
    }

    /// 「本次整理花费 12 墨点，余额 988」；只报真正拿到的那部分。
    var line: String {
        var parts: [String] = []
        if let c = cost {
            parts.append(c > 0 ? "本次整理花费 \(c) 墨点" : "本次整理没有消耗墨点")
        }
        if let l = left { parts.append("余额 \(l)") }
        return parts.joined(separator: "，")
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
