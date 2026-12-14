import SwiftUI

/// 全局「工具」（2026-12-11 用户明确纠正）。
///
/// 用户原话：发言方式 / 模型 / 表情包这些都是**可以调的**，只有「可用工具」是全局的 ——
/// 「你要单独做一个叫工具这个东西……在我们主页就是单独做一个工具，这个东西它是所有全局的」。
/// 所以这些开关从 QQ 接入页里搬出来，**不再按机器人各存一份**：
///   · 一次改动 = 整份对象提交 `POST /v1/qqbot/tools`，body `{"tools":{key:bool,...}}`；
///   · 冷启动先读本机缓存 `aevis.tools.global`（没登录也能看、也能改），
///     登录后以 `GET /v1/qqbot/status` 的 `tools` 为准（服务端没配过 = 全 true）；
///   · 失败一律回滚到上一份并提示，不假装保存成功。
///
/// 合法工具键就是下面 8 个：`sticker, search, revise, memory, notebook, profile,
/// diary, mood` —— 与**服务端能力清单**逐条对齐（2026-12-14 清理假能力）：
///   · 删 `wake`（唤醒器）：服务端提示词明确写「没有：主动叫醒、闹钟式叫你起床」。
///     真·主动消息是**按角色**在「角色设置 → 主动唤醒」里控制的，不是这个全局开关；
///     而且服务端 `_tool_on("wake")` 从来没有调用点，这个开关关掉也不会有任何效果。
///   · 删 `silence`（适时不回）：全仓没有任何实现，服务端能力清单里也没有这一项 ——
///     摆出来就是让用户以为能让 TA 闭嘴。
///   · 服务端 `TOOL_KEYS` 仍然收这两个键（缺省 true），这里少传不会报错、不会 400。
/// 别加回画图 / 语音回复 / 资源库 / 动态 / 送礼 / 红包 / 转账，
/// 那些是用户明确砍掉的（后端也没有对应实现）。
struct ToolsView: View {
    @EnvironmentObject private var session: Session
    /// 返回用（左上角磨砂返回胶囊）。本页不再走系统导航栏，所以必须自己 dismiss。
    @Environment(\.dismiss) private var dismiss

    /// 工具开关（整份对象）。初值取本机缓存，进页面后再被服务端覆盖。
    @State private var tools: [String: Bool] = GlobalToolsStore.load()
    @State private var tip = ""
    @State private var busy = false

    private var enabledCount: Int { GlobalToolsStore.enabledCount(tools) }

    var body: some View {
        // 2026-12-14：**不再用系统导航栏**（用户截图：左上角那颗磨砂返回胶囊 + 顶部被灵动岛压住）。
        //
        // 原来的写法是 `.navigationTitle("工具") + .toolbar(.visible, for: .navigationBar)`：
        // 主页那个 NavigationStack 根页把导航栏 `.toolbar(.hidden)` 了，push 到本页时再显式要回来 ——
        // 于是「这一页到底有没有 44pt 导航栏」在 SwiftUI 里来回变，ScrollView 的顶部安全区在
        // 一次布局里按「没有导航栏」算好了（只留状态栏 59pt），导航栏随后才出现并压在 59–103 这段，
        // 首行卡片（「已开启 N / 8」那行字）就正好画在导航栏底下、紧贴灵动岛 ——
        // 截图里被截掉一半的残留文字就是它。同时导航栏从 MainTabView 继承的是
        // `Color.paper.opacity(0.97)` 实色纸底，也不是用户要的磨砂玻璃。
        //
        // 现在按工程里二级页已有的做法（PromotionView / ActivityRulesView / InviteView 同款）：
        // 导航栏整条藏掉，顶栏自己做（`topBar` = `AEBackPill`），它和 ScrollView 一起排在
        // **真实安全区之内** —— 没有 44pt 导航栏参与布局，就不存在「安全区算早一拍」的问题，
        // 内容永远不会顶到灵动岛下面。
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: AE.groupGap) {
                    headerCard

                    ForEach(GlobalToolGroup.allCases) { g in
                        groupCard(g)
                    }

                    // 2026-12：工具页补一个「QQ」入口 —— 这些开关本来就是给 QQ 里的回复用的，
                    // 用户找不到 QQ 绑定/机器人页就会以为工具是「空开关」。
                    // 直接 push 已有的 `QQBindView`（QQ 接入整页），**不新建空壳页**。
                    qqCard

                    if !tip.isEmpty {
                        Text(tip)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 2)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 40)
            }
        }
        .background(Color.clear)
        // 2026-12-12：push 进来的页面系统会给不透明宿主底色，根层背景透不上来 —— 自己垫一张
        .appBackground()
        // 导航栏藏掉后返回箭头/右滑手势都要自己给：箭头 = topBar 里的 AEBackPill。
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .task { await loadFromServer() }
    }

    // MARK: - 顶栏（2026-12-14）

    /// 左上角磨砂返回胶囊。高度 38 / 圆角全圆 / 底是 ultraThinMaterial（见 `AEBackPill`）。
    /// 顶栏高度按「胶囊 38 + 上下各 2 / 6」排，**不额外留 44pt 导航栏高度**。
    private var topBar: some View {
        HStack(spacing: 0) {
            AEBackPill(title: "工具") { dismiss() }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    // MARK: - 顶部说明

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("已开启 \(enabledCount) / \(GlobalTool.allCases.count)")
                    .font(.ae(size: 15.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                if busy {
                    ProgressView().controlSize(.small)
                }
            }
            // 措辞按**实际生效范围**写，不许比后端做得多：
            // 服务端 `srv_edit/aevis_qqbot.py` 里真正读这两个键的只有 sticker（2001/2091/3458）
            // 和 search（2500-2502），memory / notebook / revise / mood / profile / diary
            // 只被收下存进 site_config.qq_tools，回复链路没有任何 `_tool_on(...)` 判断 ——
            // 所以只说「硬开关」是表情包和联网搜索，其余是偏好，别写成「关掉就绝不会用」。
            Text("这些开关对所有角色、以及 QQ 里的回复统一生效。表情包、联网搜索是硬开关；"
                 + "其余几项目前只是记下你的偏好。")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    // MARK: - 分组卡

    private func groupCard(_ g: GlobalToolGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: g.icon)
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.accent)
                Text(g.title)
                    .font(.ae(size: 12.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 8)
                Text("\(onCount(g)) / \(g.tools.count)")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 13)
            .padding(.bottom, 9)

            ForEach(g.tools) { t in
                row(t)
                if t.id != g.tools.last?.id { divider }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    // MARK: - QQ 入口（2026-12）

    /// 「QQ」卡：和上面的分组卡同一套长相（磨砂 + 圆角 18 + 同款阴影），
    /// 里面只有一行，点进去是**已有的** `QQBindView`（QQ 接入：扫码 / 六位码确认绑定 / 机器人设置）。
    ///
    /// 为什么不新建页面：QQ 绑定 / 机器人配置早就有整页了（账号与安全 → QQ 接入 也是它），
    /// 这里只是给「工具」补一条能过去的路，页内结构一个字没动。
    private var qqCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.accent)
                Text("QQ")
                    .font(.ae(size: 12.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .padding(.top, 13)
            .padding(.bottom, 9)

            NavigationLink {
                QQBindView()
                    .environmentObject(session)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.ae(size: 15))
                        .foregroundStyle(AE.accent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("QQ 接入")
                            .font(.ae(size: 14, weight: .medium))
                            .foregroundStyle(AE.textPrimary)
                        Text("绑定 QQ / 机器人；上面这些工具在 QQ 里回复时同样生效")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.ae(size: 11.5, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.45))
                        .padding(.top, 3)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private func row(_ t: GlobalTool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: t.icon)
                .font(.ae(size: 15))
                .foregroundStyle(AE.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.ae(size: 14, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                Text(t.note)
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: toolBinding(t))
                .labelsHidden()
                .tint(AE.accent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
            .padding(.leading, 16)
    }

    private func onCount(_ g: GlobalToolGroup) -> Int {
        g.tools.filter { tools[$0.rawValue] ?? true }.count
    }

    // MARK: - 开关与保存

    private func toolBinding(_ t: GlobalTool) -> Binding<Bool> {
        Binding(
            get: { tools[t.rawValue] ?? true },
            set: { v in
                let previous = tools
                var next = previous
                next[t.rawValue] = v
                // 先落本机（切页/杀进程都不丢），再整份提交服务端；失败回滚
                tools = next
                GlobalToolsStore.save(next)
                Task { await submit(next, previous: previous) }
            }
        )
    }

    /// 整份对象提交：`POST /v1/qqbot/tools {"tools":{...}}`。
    /// 服务端只认一份全局配置，所以不做「只提交变化项」的增量，避免两端合并出诡异状态。
    private func submit(_ next: [String: Bool], previous: [String: Bool]) async {
        guard let token = session.token, !token.isEmpty else {
            // 没登录：本机先记住，等登录后以服务端为准（不报错、不红字）
            tip = "未登录，开关先存在本机"
            busy = false
            return
        }
        busy = true
        defer { busy = false }
        do {
            let json = try await APIClient.request(
                "/v1/qqbot/tools", method: "POST",
                body: ["tools": next], token: token)
            let code = (json["code"] as? NSNumber)?.intValue ?? 0
            if code != 0 && code != 200 {
                tools = previous
                GlobalToolsStore.save(previous)
                tip = (json["msg"] as? String) ?? "保存失败，已还原"
                clearTipLater()
                return
            }
            tip = ""
        } catch {
            tools = previous
            GlobalToolsStore.save(previous)
            tip = "保存失败，已还原：\(error.localizedDescription)"
            clearTipLater()
        }
    }

    // MARK: - 冷启动 / 登录后拉服务端

    private func loadFromServer() async {
        guard let token = session.token, !token.isEmpty else { return }
        guard let j = try? await APIClient.request("/v1/qqbot/status", token: token),
              let d = j["data"] as? [String: Any],
              let raw = d["tools"] as? [String: Any] else { return }
        var m: [String: Bool] = [:]
        for t in GlobalTool.allCases {
            if let b = raw[t.rawValue] as? Bool {
                m[t.rawValue] = b
            } else if let n = raw[t.rawValue] as? NSNumber {
                m[t.rawValue] = n.boolValue
            } else {
                m[t.rawValue] = true     // 服务端没这一项 = 没配过 = 开着
            }
        }
        tools = m
        GlobalToolsStore.save(m)
    }

    private func clearTipLater() {
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            await MainActor.run { tip = "" }
        }
    }
}

// MARK: - 工具清单（8 项，分 3 组）

enum GlobalTool: String, CaseIterable, Identifiable {
    case sticker, search, revise, memory, notebook, profile, diary, mood

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sticker:  return "表情包"
        case .memory:   return "记忆检索"
        case .notebook: return "笔记本"
        case .revise:   return "修改设定"
        case .mood:     return "情绪控制"
        case .profile:  return "资料卡"
        case .diary:    return "日记与周记"
        case .search:   return "联网搜索"
        }
    }

    var note: String {
        switch self {
        case .sticker:  return "按聊天内容挑合适的表情包发出来"
        case .memory:   return "翻以前的聊天记录，记得你说过什么"
        case .notebook: return "你说「记一下」的事会写进笔记本"
        case .revise:   return "能按你说的改自己的设定和说话方式"
        case .mood:     return "有自己的情绪起伏，会开心也会闹脾气"
        case .profile:  return "能看、能补自己的资料卡"
        case .diary:    return "每天写日记，每周写一篇周记"
        case .search:   return "查新闻、时事和网页"
        }
    }

    var icon: String {
        switch self {
        case .sticker:  return "face.smiling"
        case .memory:   return "brain"
        case .notebook: return "book"
        case .revise:   return "slider.horizontal.3"
        case .mood:     return "theatermasks"
        case .profile:  return "person.text.rectangle"
        case .diary:    return "book.closed"
        case .search:   return "magnifyingglass"
        }
    }

    var group: GlobalToolGroup {
        switch self {
        case .sticker, .search, .revise:      return .chat
        case .memory, .notebook, .profile, .diary: return .memory
        case .mood:                           return .company
        }
    }
}

enum GlobalToolGroup: String, CaseIterable, Identifiable {
    case chat, memory, company

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat:    return "聊天增强"
        case .memory:  return "记忆"
        case .company: return "陪伴"
        }
    }

    var icon: String {
        switch self {
        case .chat:    return "bubble.left.and.bubble.right"
        case .memory:  return "archivebox"
        case .company: return "heart"
        }
    }

    var tools: [GlobalTool] {
        GlobalTool.allCases.filter { $0.group == self }
    }
}

// MARK: - 本机缓存（没登录也要能显示）

/// 全 App 唯一一份工具开关缓存，key `aevis.tools.global`（**不带账号 / 不带机器人**，
/// 因为工具本来就是全局的，按机器人分份正是这次要修掉的错）。
enum GlobalToolsStore {
    static let key = "aevis.tools.global"

    static func load() -> [String: Bool] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: Bool].self, from: data) else {
            return [:]
        }
        return map
    }

    static func save(_ map: [String: Bool]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// 已开启项数（没存过的 key 按 true 算 —— 和服务端「没配过 = 全开」一致）
    static func enabledCount(_ map: [String: Bool]) -> Int {
        GlobalTool.allCases.filter { map[$0.rawValue] ?? true }.count
    }
}
