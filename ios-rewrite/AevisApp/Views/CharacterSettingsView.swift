import SwiftUI
import PhotosUI

// MARK: - 模型健康类型（本文件私有）
//
// 2026-12-11 重做中心页时，旧的「模型卡 / 温度卡 / 风格卡」连同它们的类型定义一起被删了，
// 但探测 `/v1/models/status` 的解析与展示还留着 —— 补回来，别再引用不存在的类型。

/// 实时四态：`providers[].alive` 是最近一次探测结论，优先于聚合 history。
/// 没有 providers 时看 `status` / `official_status`，两者都没有才「未监控」。
enum LiveState {
    case ok
    case unstable
    case down
    case unknown

    var text: String {
        switch self {
        case .ok: return "正常"
        case .unstable: return "不稳定"
        case .down: return "不可用"
        case .unknown: return "未监控"
        }
    }

    var color: Color {
        switch self {
        case .ok:
            return Color.adaptive(dark: Color.hex(0x6FCF97), light: Color.hex(0x1E7A4E))
        case .unstable:
            return Color.adaptive(dark: Color.hex(0xE8C36A), light: Color.hex(0xA9741B))
        case .down:
            return Color.adaptive(dark: Color.hex(0xF08A84), light: Color.hex(0xC0392B))
        case .unknown:
            return Color.adaptive(dark: Color.hex(0x9AA0A6), light: Color.hex(0x6B7075))
        }
    }
}

/// 一行 `/v1/models/status` 的解析结果。所有数字都已经被 `parseModelHealth` 归一化。
struct ModelHealth {
    /// 成功率 0~1；拿不到就是 nil，界面不画。
    var rate: Double?
    var live: LiveState
    /// 12pt 小竖条：true = 该桶通过，false = 该桶失败。
    var bars: [Bool]
    var rangeLabel: String
    var coverageMinutes: Int
    var avgLatency: Double?
    var officialDetail: String
}

/// 角色设置（2026-12-11 按用户 17 张参考图重做）。
///
/// 入口不变：聊天页右上角三个点 / 聊天列表左滑 → `CharacterSettingsView(persona:)`。
/// 版式改成**中心页**（照参考图）：
///   搜索聊天记录 → 角色卡（头像/名字/模型/编辑）→ 认识天数 / 消息数 →
///   常用（聊天模式 / 记忆中心 / 对话历史 / 主动唤醒）→ 设置（对话历史 / 清空 / 删除好友）
///
/// 原则没变：**只放真正能用的**。参考图里的「我的人设 / 气泡 / 头像框 / 猫粮 / 画像 /
/// 日记 / 资源库 / 导入聊天记录 / 拉黑」后端还没有对应接口，这一版**不摆假按钮**，
/// 等对应能力上线再逐块加（用户已确认按顺序推进）。
///
/// 隔离说明：本文件是唯一改动点（另有 ChatView 一行「时间感知」开关判断）。
/// 模型选择 sheet、模型状态探测、温度、名字/头像本地覆盖全部沿用原实现，没有搬去别处。
struct CharacterSettingsView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    let persona: Persona

    /// 从聊天右上角「编辑当前人设」进来时直接展开名字 / 头像编辑卡。
    var startInProfileEdit: Bool = false

    /// 表情包面板里「去广场下载」的通知，由 MainTabView 接住并打开表情包 tab。
    static let openStickerPlaza = Notification.Name("aevisOpenStickerPlaza")

    // 模型
    @State private var modelList: [APIClient.LLMModel] = []
    /// 模型选择 sheet 用的行数据（比 `LLMModel` 多计费口径字段，2026-12-11 新增）。
    @State private var modelOptions: [ModelOption] = []
    /// AI 生图模型（`/v1/llm/models` 的 `data.images[]`）。只在选择 sheet 里单独成组展示；
    /// 服务端没下发这个字段（老服务端）→ 空数组，生图分组整组不出现。
    @State private var imageOptions: [APIClient.LLMImageModel] = []
    /// 按次额度（`/v1/shop/ds-uses`）：含 DeepSeek 主池 / Claude 独立池余额 + 模型→池映射。
    /// nil = 没拿到，行里不显示「剩 N 次」。
    @State private var usesBalance: APIClient.UsesBalance?
    /// 服务端下发的默认模型 id（2026-12-01：**本地不再写死默认值**）。
    @State private var modelDefaultID: String = ""
    @State private var selectedModelID: String = ""
    @State private var modelLoading = false
    @State private var modelError = ""
    @State private var showModelSheet = false
    @State private var modelToast = ""

    // 模型健康状态（GET /v1/models/status 的 rows[]，按 model 名匹配）
    @State private var statusByModel: [String: ModelHealth] = [:]

    // 人设资料（名字 / 头像）：本地覆盖
    @State private var showProfileEdit = false
    @State private var editName = ""
    @State private var editPersona = ""
    @State private var editAvatar = ""
    @State private var pickedAvatar: PhotosPickerItem?
    @State private var localAvatarImage: UIImage?
    @State private var profileTip = ""

    // 温度
    @State private var temperature: Double = 1.0

    // 清空 / 删除确认 + 结果提示
    @State private var showClearConfirm = false
    @State private var showDeleteConfirm = false
    @State private var toast = ""

    // 聊天模式 sheet
    @State private var showChatMode = false
    /// 时间感知：关闭后发送消息不带「当前时间 / 城市 / 天气」环境段。
    @State private var timeAware = true

    /// 这个角色的回复风格（2026-12-05：风格属于人设，不属于全局）。
    /// 2026-12-14：读写统一走 `APIClient.outputStyle(forPersonaID:)` / `setOutputStyle(_:forPersonaID:)`
    /// （key 仍是 `aevisStyle_<id>`，不再在这里另拼一份，避免读写口径漂移）。
    @State private var outputStyle: String = "chat"

    private var modelKey: String { "aevisModel_\(persona.id)" }
    private var tempKey: String { "aevisTemp_\(persona.id)" }
    private var timeKey: String { "aevisTimeAware_\(persona.id)" }

    /// 模型行状态色：绿=正常，红=不可用 / 额度归零。
    private static let okColor = Color.adaptive(dark: Color.hex(0x6FCF97), light: Color.hex(0x1E7A4E))
    private static let badColor = Color.hex(0xE5484D)

    /// 当前生效模型 id（角色选过用选过，否则用服务端默认）。
    private var effectiveModelID: String {
        let c = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty { return c }
        return modelDefaultID
    }

    /// 展示名。空 id（还没拉到列表）时显示「服务器默认」。
    private var effectiveModelName: String {
        if let m = modelList.first(where: { $0.id == effectiveModelID }) { return m.label }
        // 生图模型只在 `data.images`（imageOptions）里，不在文本模型列表 modelList
        if let im = imageOptions.first(where: { $0.id == effectiveModelID }) {
            return im.label.isEmpty ? im.id : im.label
        }
        return effectiveModelID.isEmpty ? "跟随服务器默认" : effectiveModelID
    }

    /// 参考图角色卡上的「【按次】双子星 3.8」：计费口径取模型列表里的 billing。
    /// 生图模型单独标「【生图】」（它按次扣墨点、但不是文本模型）。
    private var modelChipText: String {
        if APIClient.isImageModel(effectiveModelID) { return "【生图】\(effectiveModelName)" }
        let billing = modelList.first(where: { $0.id == effectiveModelID })?.billing ?? ""
        let tag = billing == "per_token" ? "按量" : "按次"
        return "【\(tag)】\(effectiveModelName)"
    }

    private var chatMsgsCount: Int { LocalStore.load(pid: persona.id).count }

    /// 认识天数：本地首次打开这个角色时记一笔（云端不存数据，只有缓存）。
    /// 老用户第一次进新页面就从今天起算 —— 不编造历史天数。
    private var knownDays: Int {
        let key = "aevisFirstSeen_\(persona.id)"
        let d = UserDefaults.standard
        let ts: Double
        if let v = d.object(forKey: key) as? Double, v > 0 {
            ts = v
        } else {
            ts = Date().timeIntervalSince1970
            d.set(ts, forKey: key)
        }
        let days = (Date().timeIntervalSince1970 - ts) / 86400.0
        return max(1, Int(floor(days)) + 1)
    }

    var body: some View {
        // 2026-12-14：顶栏换成 `AEBackPill`（用户指定的磨砂返回胶囊），导航栏整条藏掉。
        // 口径与 ToolsView 一致：本页不再依赖系统导航栏，顶栏和内容一起排在安全区之内。
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    searchEntry
                    headerCard
                    if showProfileEdit { profileEditCard }
                    statsRow

                    sectionTitle("常用")
                    commonGrid

                    sectionTitle("设置")
                    settingsCard

                    dangerCard
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 34)
            }
        }
        // 整页透明：背景由 AppBackground 提供
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .hidesCapsuleDock()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showModelSheet) { modelSheet }
        .sheet(isPresented: $showChatMode) { chatModeSheet }
        .overlay(alignment: .bottom) {
            if !toast.isEmpty {
                Text(toast)
                    .font(.ae(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(AE.accentDeep.opacity(0.92)))
                    .padding(.bottom, 28)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .alert("清空聊天记录", isPresented: $showClearConfirm) {
            Button("清空", role: .destructive) { clearLocalChat() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空与「\(persona.name)」在本机的全部聊天记录，此操作不可恢复。")
        }
        .alert("删除好友", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) { deleteFriend() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从本机删除「\(persona.name)」这个角色，聊天记录一并清除，不可恢复。")
        }
        .onChange(of: pickedAvatar) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    await MainActor.run { localAvatarImage = img }
                }
            }
        }
        .task {
            let current = displayedPersona
            editName = current.name
            editPersona = current.persona
            editAvatar = current.avatar
            showProfileEdit = startInProfileEdit
            localAvatarImage = LocalAvatarStore.image(personaID: persona.id)
            selectedModelID = UserDefaults.standard.string(forKey: modelKey) ?? ""
            // 与聊天页同一口径读取（含老键 chatOutputStyle 兜底），不再自己拼 key。
            outputStyle = APIClient.outputStyle(forPersonaID: persona.id)
            if let t = UserDefaults.standard.object(forKey: tempKey) as? Double {
                temperature = t
            } else {
                temperature = 1.0
            }
            timeAware = UserDefaults.standard.object(forKey: timeKey) as? Bool ?? true
            await loadModels()
            await loadModelStatus()
            await loadProactiveIfNeeded()
        }
    }

    /// 当前展示用的角色（2.70：直接读 PersonaStore，本地唯一真源）。
    private var displayedPersona: Persona { PersonaStore.get(id: persona.id) ?? persona }

    // MARK: - 顶栏（2026-12-14）

    /// 左上角磨砂返回胶囊（用户给的参考图：半透明胶囊里「‹ 角色设置」）。
    /// 标题用页面名；参考图里还带角色名（「‹ 凌劜聿 | 角色设置」），要加就改这一处传参。
    private var topBar: some View {
        HStack(spacing: 0) {
            AEBackPill(title: "角色设置") { dismiss() }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    // MARK: - 搜索

    private var searchEntry: some View {
        NavigationLink { ChatLogsView().environmentObject(session) } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textSecondary)
                Text("搜索聊天记录")
                    .font(.ae(size: 13.5))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            // 2026-12-13（液态玻璃补全）：搜索框原来是 `Color.primary.opacity(0.05)` 扁平淡底。
            // 换成玻璃底座；高度 40 / 圆角 12 / 内边距没动。
            .glassSurface(cornerRadius: 12, interactive: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 角色卡

    private var headerCard: some View {
        HStack(alignment: .top, spacing: 12) {
            PersonaAvatar(persona: displayedPersona, size: 58,
                          scope: "persona:\(persona.id)")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(displayedPersona.name)
                        .font(.ae(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Button { showModelSheet = true } label: {
                        Text(modelChipText)
                            .font(.ae(size: 10.5, weight: .medium))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            // 2026-12-13：模型小胶囊原来是 `Color.primary.opacity(0.06)` 扁平块。
                            .glassSurface(in: Capsule(), interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                Text(displayedPersona.tagline.isEmpty ? " " : displayedPersona.tagline)
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Button { withAnimation(.easeInOut(duration: 0.18)) { showProfileEdit.toggle() } } label: {
                HStack(spacing: 3) {
                    Image(systemName: "square.and.pencil").font(.ae(size: 11))
                    Text("编辑").font(.ae(size: 12, weight: .medium))
                }
                .foregroundStyle(AE.accent)
                .padding(.horizontal, 10).padding(.vertical, 5)
                // 2026-12-13：编辑胶囊按钮同上，扁平淡底 → 玻璃胶囊（可点）。
                .glassSurface(in: Capsule(), interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: AE.cardRadius, material: .regular)
    }

    private var statsRow: some View {
        HStack(spacing: 0) {
            statItem(value: "\(knownDays)", label: "认识天数")
            Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 1, height: 30)
            statItem(value: "\(chatMsgsCount)", label: "消息")
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    private func statItem(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.ae(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(AE.textPrimary)
            Text(label)
                .font(.ae(size: 11))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// 人设名字 / 头像编辑（沿用原本地覆盖逻辑）。
    private var profileEditCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("编辑人设")
                Spacer()
                Button { showProfileEdit = false } label: {
                    Image(systemName: "xmark").font(.ae(size: 11, weight: .bold))
                        .foregroundStyle(AE.textSecondary)
                        .frame(width: 24, height: 24)
                        // 2026-12-13：实心 accentSoft 小圆 → 玻璃圆钮。
                        .glassSurface(in: Circle(), tint: AE.accent, fillOpacity: 0.16,
                                      darkFillOpacity: 0.22, glassTint: AE.accent, interactive: true)
                }
                .buttonStyle(.plain)
            }

            TextField("名字", text: $editName)
                .textFieldStyle(.plain)
                .font(.ae(size: 14))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 12).frame(height: 40)
                // 2026-12-13（液态玻璃补全）：人设编辑输入框原来是实心 `AE.accentSoft`。
                // 换成玻璃底（品牌色薄染），高度 40 / 圆角 10 没动。
                .glassSurface(cornerRadius: 10, tint: AE.accent, fillOpacity: 0.16,
                              darkFillOpacity: 0.22)

            VStack(alignment: .leading, spacing: 5) {
                Text("人设设定（聊天时作为她的性格与说话方式）")
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                TextEditor(text: $editPersona)
                    .font(.ae(size: 13.5))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 90)
                    .padding(6)
                    // 2026-12-13：人设正文编辑器同上，实心 accentSoft → 品牌色薄染玻璃。
                    .glassSurface(cornerRadius: 10, tint: AE.accent, fillOpacity: 0.16,
                                  darkFillOpacity: 0.22)
            }

            HStack(spacing: 10) {
                PhotosPicker(selection: $pickedAvatar, matching: .images) {
                    Text("从相册选头像")
                        .font(.ae(size: 12.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(height: 36)
                        .background(AE.accentDeep, in: Capsule())
                }
                if let img = localAvatarImage {
                    Image(uiImage: img)
                        .resizable().scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
                }
            }
            Text("头像只保存在这台设备上，不会上传服务器，也不会从服务器加载。")
                .font(.ae(size: 10.5))
                .foregroundStyle(AE.textSecondary)

            if !profileTip.isEmpty {
                Text(profileTip).font(.ae(size: 11)).foregroundStyle(AE.brandPurple)
            }

            Button { saveProfile() } label: {
                Text("保存人设资料")
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 38)
                    .background(AE.accentDeep, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(editName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(16)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    @MainActor
    private func saveProfile() {
        let name = editName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var avatar = editAvatar.trimmingCharacters(in: .whitespacesAndNewlines)
        if let img = localAvatarImage, let marker = LocalAvatarStore.save(img, personaID: persona.id) {
            avatar = marker
        } else if LocalAvatarStore.isLocal(editAvatar) {
            avatar = editAvatar
        } else if editAvatar.isEmpty {
            LocalAvatarStore.remove(personaID: persona.id)
            avatar = ""
        }
        var p = PersonaStore.get(id: persona.id) ?? persona
        p.name = name
        p.persona = editPersona.trimmingCharacters(in: .whitespacesAndNewlines)
        p.avatar = avatar
        PersonaStore.upsert(p)
        profileTip = "已保存到本机，聊天标题与列表已更新"
        withAnimation { toast = "人设资料已更新" }
    }

    // MARK: - 常用

    private var commonGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12)], spacing: 12) {
            Button { showChatMode = true } label: {
                entryTile(icon: "bubble.left.and.text.bubble.right",
                          title: "聊天模式",
                          sub: outputStyle == "narrative" ? "内心OS" : "普通",
                          tint: Color.hex(0x6C7BC4))
            }
            .buttonStyle(.plain)

            // 2026-12-11：记忆中心改成按竞品截图重做的 `MemoryCenterView`（本文件内）。
            // 原来这里推的是 `ContextMemoryView`（记忆方式 / 档位那一套配置页），
            // 配置项没删，挪到记忆中心页面底部的入口。
            NavigationLink { MemoryCenterView(personaID: persona.id).environmentObject(session) } label: {
                entryTile(icon: "brain.head.profile",
                          title: "记忆中心",
                          sub: "前情提要 · 记忆整理",
                          tint: Color.hex(0x48A88B))
            }
            .buttonStyle(.plain)

            NavigationLink { ChatLogsView().environmentObject(session) } label: {
                entryTile(icon: "clock.arrow.circlepath",
                          title: "对话历史",
                          sub: "每轮模型与用量",
                          tint: Color.hex(0xE8913F))
            }
            .buttonStyle(.plain)

            proactiveTile

            NavigationLink {
                AutoCallSettingsView()
            } label: {
                entryTile(icon: "phone.and.signal.meter",
                          title: "不定时打电话",
                          sub: "频率 · 时间段 · 开关",
                          tint: Color.hex(0x2C9FD8))
            }
            .buttonStyle(.plain)

            NavigationLink {
                VoicePickView(personaID: persona.id, personaName: persona.name)
            } label: {
                entryTile(icon: "waveform",
                          title: "声音",
                          sub: "选择音色 · 试听",
                          tint: Color.hex(0x7A5BC4))
            }
            .buttonStyle(.plain)

            NavigationLink {
                AIToolsSettingsView()
            } label: {
                entryTile(icon: "wrench.and.screwdriver",
                          title: "AI 工具权限",
                          sub: "剪贴板 · 日历 · 提醒 · 健康",
                          tint: Color.hex(0x3E8E6E))
            }
            .buttonStyle(.plain)
        }
    }

    private func entryTile(icon: String, title: String, sub: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .font(.ae(size: 13, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.ae(size: 10, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.5))
            }
            Text(title)
                .font(.ae(size: 14, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text(sub)
                .font(.ae(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    /// 主动唤醒：真的写服务端 `proactive_pref`（未登录 / 关闭时给明确提示）。
    private var proactiveTile: some View {
        Button { Task { await toggleProactive() } } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "bell.badge")
                        .font(.ae(size: 13, weight: .medium))
                        .foregroundStyle(Color.hex(0xC9743F))
                        .frame(width: 28, height: 28)
                        .background(Color.hex(0xC9743F).opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Spacer()
                    Toggle("", isOn: Binding(get: { proactiveOn },
                                             set: { _ in Task { await toggleProactive() } }))
                        .labelsHidden()
                        .tint(AE.accentDeep)
                        .scaleEffect(0.8)
                }
                Text("主动唤醒")
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("TA 会主动找你")
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: AE.cardRadius, material: .thin)
        }
        .buttonStyle(.plain)
    }

    @State private var proactiveOn = false
    @State private var proactiveLoaded = false

    @MainActor
    private func toggleProactive() async {
        guard let token = session.token else {
            toast = "登录后才能开启主动唤醒"
            return
        }
        let next = !proactiveOn
        proactiveOn = next
        do {
            try await APIClient.saveProactivePref(token: token,
                                                 personaID: persona.id,
                                                 enabled: next)
            toast = next ? "已开启：TA 会主动找你" : "已关闭主动唤醒"
        } catch {
            proactiveOn = !next
            toast = "设置失败：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func loadProactiveIfNeeded() async {
        guard !proactiveLoaded else { return }
        proactiveLoaded = true
        guard let token = session.token else { return }
        if let on = try? await APIClient.proactivePref(token: token, personaID: persona.id) {
            proactiveOn = on
        }
    }

    // MARK: - 设置

    private var settingsCard: some View {
        VStack(spacing: 0) {
            NavigationLink { ChatLogsView().environmentObject(session) } label: {
                settingsRow(icon: "clock.arrow.circlepath", title: "对话历史", value: "", chevron: true)
            }
            .buttonStyle(.plain)
            divider
            Button { showClearConfirm = true } label: {
                settingsRow(icon: "trash", title: "清空聊天记录", value: "", chevron: false)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.7)
    }

    private func settingsRow(icon: String, title: String, value: String, chevron: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.ae(size: 14))
                .foregroundStyle(AE.textPrimary.opacity(0.8))
                .frame(width: 24)
            Text(title)
                .font(.ae(size: 14, weight: .medium))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 0)
            if !value.isEmpty {
                Text(value).font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.ae(size: 10, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.5))
            }
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private var dangerCard: some View {
        VStack(spacing: 0) {
            Button { showDeleteConfirm = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "person.badge.minus").font(.ae(size: 14))
                    Text("删除好友").font(.ae(size: 14, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(Color.hex(0xE5484D))
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    // MARK: - 聊天模式 sheet

    private var chatModeSheet: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 14) {
                HStack {
                    Text("聊天模式")
                        .font(.ae(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                    Spacer()
                    Button("完成") { showChatMode = false }
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
                .padding(.horizontal, 20).padding(.top, 16)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("聊天模式")
                            .font(.ae(size: 11.5, weight: .semibold))
                            .foregroundStyle(AE.textSecondary)
                        modeOption(title: "普通", hint: "像微信一样，一条条消息弹出来（不逐字）",
                                   value: "chat",
                                   icon: "bubble.left.and.bubble.right")
                        modeOption(title: "内心 OS", hint: "带上 TA 的心里话和动作，逐字显示",
                                   value: "narrative",
                                   icon: "brain")

                        Text("聊天方式")
                            .font(.ae(size: 11.5, weight: .semibold))
                            .foregroundStyle(AE.textSecondary)
                            .padding(.top, 4)
                        HStack(spacing: 10) {
                            Image(systemName: "clock.badge.checkmark")
                                .font(.ae(size: 14))
                                .foregroundStyle(AE.accent)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("时间感知").font(.ae(size: 14, weight: .medium))
                                    .foregroundStyle(AE.textPrimary)
                                Text("关闭后发送不带当前时间 / 城市 / 天气")
                                    .font(.ae(size: 10.5))
                                    .foregroundStyle(AE.textSecondary)
                            }
                            Spacer()
                            Toggle("", isOn: $timeAware)
                                .labelsHidden()
                                .tint(AE.accentDeep)
                                .onChange(of: timeAware) { v in
                                    UserDefaults.standard.set(v, forKey: timeKey)
                                }
                        }
                        .padding(12)
                        .glassCard(cornerRadius: 14, material: .thin)

                        Text("模型与温度")
                            .font(.ae(size: 11.5, weight: .semibold))
                            .foregroundStyle(AE.textSecondary)
                            .padding(.top, 4)

                        Button {
                            showChatMode = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                showModelSheet = true
                            }
                        } label: {
                            HStack(spacing: 10) {
                                ModelBrandIcon(modelID: effectiveModelID)
                                    .frame(width: 26, height: 26)
                                Text(effectiveModelName)
                                    .font(.ae(size: 14, weight: .medium))
                                    .foregroundStyle(AE.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text("更改").font(.ae(size: 12)).foregroundStyle(AE.accent)
                                Image(systemName: "chevron.right")
                                    .font(.ae(size: 10, weight: .semibold))
                                    .foregroundStyle(AE.textSecondary.opacity(0.5))
                            }
                            .padding(12)
                            .glassCard(cornerRadius: 14, material: .thin)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("温度").font(.ae(size: 13, weight: .medium))
                                    .foregroundStyle(AE.textPrimary)
                                Spacer()
                                Text(String(format: "%.1f", temperature))
                                    .font(.ae(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundStyle(AE.accent)
                            }
                            Slider(value: $temperature, in: 0...2, step: 0.1) { editing in
                                if !editing { UserDefaults.standard.set(temperature, forKey: tempKey) }
                            }
                            .tint(AE.accentDeep)
                        }
                        .padding(12)
                        .glassCard(cornerRadius: 14, material: .thin)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
        }
        // iPad 自适应：sheet 内容封顶 680pt；iPhone 不受影响。
        .frame(maxWidth: 680)
        .presentationDetents([.medium, .large])
        .glassSheetBackground()
    }

    private func modeOption(title: String, hint: String, value: String, icon: String) -> some View {
        let on = outputStyle == value
        return Button {
            outputStyle = value
            // 2026-12-14：统一走 APIClient 唯一写入口（规整取值 + 落 UserDefaults + 广播通知），
            // 聊天页收到通知立刻按新模式刷新，不用退出重进。
            APIClient.setOutputStyle(value, forPersonaID: persona.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.ae(size: 14))
                    .foregroundStyle(on ? AE.accent : AE.textSecondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.ae(size: 14.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(AE.textPrimary)
                    Text(hint)
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.ae(size: 18))
                    .foregroundStyle(on ? AE.accent : AE.textSecondary.opacity(0.35))
            }
            .padding(12)
            .background(on ? AE.accent.opacity(0.08) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(on ? AE.accent.opacity(0.5) : Color.primary.opacity(0.06),
                            lineWidth: on ? 1.2 : 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s)
            .font(.ae(size: 12, weight: .semibold))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 模型选择 sheet（2026-12-11 按竞品截图重做：分组列表）

    @ViewBuilder
    private var modelSheet: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 10) {
                sheetHeader

                if modelLoading && modelOptions.isEmpty {
                    Spacer()
                    ProgressView()
                    Text("正在获取模型…")
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                    Spacer()
                } else if modelOptions.isEmpty && imageOptions.isEmpty {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.ae(size: 30)).foregroundStyle(AE.textSecondary)
                        Text(modelError.isEmpty ? "服务端暂未下发可用模型" : modelError)
                            .font(.ae(size: 13)).foregroundStyle(AE.textSecondary)
                            .multilineTextAlignment(.center).padding(.horizontal, 30)
                        Button {
                            Task { await loadModels(force: true) }
                        } label: {
                            Text("重试").font(.ae(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 26).padding(.vertical, 9)
                                .background(AE.accentDeep, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                } else if visibleOptions.isEmpty && imageOptions.isEmpty {
                    // 服务端只回了 V3 系列（已被展示层过滤掉）：不能给一块空白列表
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "hourglass")
                            .font(.ae(size: 28)).foregroundStyle(AE.textSecondary)
                        Text("V3 系列已下线，当前没有可选的 V4 Fly 模型")
                            .font(.ae(size: 13)).foregroundStyle(AE.textSecondary)
                            .multilineTextAlignment(.center).padding(.horizontal, 30)
                        Button {
                            Task { await loadModels(force: true) }
                        } label: {
                            Text("刷新").font(.ae(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 26).padding(.vertical, 9)
                                .background(AE.accentDeep, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 8) {
                            // 2027-01-01：列表顶部提示（只写展示名，不出现任何厂商 / 品牌词）。
                            Text("提示：双子星可能触发内容审核；想畅所欲言，建议优先选 德克士（无审核）。")
                                .font(.ae(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                            // 文本模型：现有分组逻辑原样不动（gemini-3.6-flash 由服务端下发后自动出现）。
                            if !visibleOptions.isEmpty {
                                // 分组只在后端真的给了计费口径时才出现；
                                // `billingMode` / `billing` / `modes` 全缺 → 一段平铺列表，不硬套标题。
                                if hasBillingGroups {
                                    if !perTokenOptions.isEmpty {
                                        groupHeader("按量计费")
                                        ForEach(perTokenOptions) { optionRow($0) }
                                    }
                                    if !perCallOptions.isEmpty {
                                        groupHeader("按次计费")
                                        ForEach(perCallOptions) { optionRow($0) }
                                    }
                                    if !plainOptions.isEmpty {
                                        groupHeader("其它")
                                        ForEach(plainOptions) { optionRow($0) }
                                    }
                                } else {
                                    ForEach(visibleOptions) { optionRow($0) }
                                }
                            }
                            // AI 生图（`data.images[]`）：单独一组，行上带「生图」标签 + 服务端计费文案。
                            // 点选后同样写 `selectedModelID`（同一个 `aevisModel_<角色>` key），
                            // 聊天页发送时据此分流到 `/v1/llm/image`。
                            if !imageOptions.isEmpty {
                                groupHeader("AI 生图")
                                ForEach(imageOptions) { imageOptionRow($0) }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 22)
                    }
                }
            }
        }
        // iPad 自适应：sheet 内容封顶 680pt；iPhone 不受影响。
        .frame(maxWidth: 680)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .glassSheetBackground()
        .task {
            await loadModels()
            await loadUsesLeft()
        }
    }

    private var sheetHeader: some View {
        ZStack {
            Text("选择模型")
                .font(.ae(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(AE.textPrimary)
            HStack {
                Button("取消") { showModelSheet = false }
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textSecondary)
                Spacer()
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
    }

    private func groupHeader(_ s: String) -> some View {
        HStack {
            Text(s)
                .font(.ae(size: 11.5, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
            Spacer()
        }
        .padding(.top, 6)
        .padding(.horizontal, 4)
    }

    /// 一行模型。版式照截图：左圆角头像 → 主标题 + 状态标签 / 副行 → 右侧「剩 N 次」+ 选中打勾。
    private func optionRow(_ m: ModelOption) -> some View {
        let isOn = (m.id == effectiveModelID)
        let tag = statusFor(m)
        let uses = usesTextFor(m)
        return Button {
            selectModel(m.id)
        } label: {
            HStack(spacing: 10) {
                ModelBrandIcon(modelID: m.id)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(m.displayLabel)
                            .font(.ae(size: 14.5, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        // 2026-12-18：供应商名（后端 /v1/llm/models 下发 provider，云控可改）
                        if !m.provider.isEmpty {
                            Text(m.provider)
                                .font(.ae(size: 9.5, weight: .medium))
                                .foregroundStyle(AE.textSecondary)
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(AE.textSecondary.opacity(0.12), in: Capsule())
                        }
                        // 「官方直连」标记（2026-12-13）：用户要求只用官方直连，行上必须看得出来
                        if m.isOfficialDirect {
                            Text("官方直连")
                                .font(.ae(size: 9.5, weight: .semibold))
                                .foregroundStyle(AE.accent)
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(AE.accentSoft, in: Capsule())
                        }
                        if !tag.text.isEmpty {
                            Text(tag.text)
                                .font(.ae(size: 10.5, weight: .medium))
                                .foregroundStyle(tag.ok ? Self.okColor : Self.badColor)
                                .padding(.horizontal, 6).padding(.vertical, 1.5)
                                .background((tag.ok ? Self.okColor : Self.badColor).opacity(0.13),
                                            in: Capsule())
                        }
                    }
                    if !m.subline.isEmpty {
                        Text(m.subline)
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                if let uses {
                    Text(uses.text)
                        .font(.ae(size: 11.5, weight: .medium))
                        .foregroundStyle(uses.zero ? Self.badColor : AE.textSecondary)
                        .lineLimit(1)
                }
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.ae(size: 13, weight: .bold))
                        .foregroundStyle(AE.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isOn ? AE.accentSoft : AE.card,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// AI 生图模型的一行（「AI 生图」分组）：版式同 `optionRow`，去掉文本模型才有的状态/额度，
    /// 换成固定的「生图」标签 + 服务端 `billingText` 计费文案（缺省按 `priceCall` 拼）。
    private func imageOptionRow(_ m: APIClient.LLMImageModel) -> some View {
        let isOn = (m.id == effectiveModelID)
        // 2027-01-01：label 为空 / 直接是原始模型 id 时不把 id 当标题露出来，统一叫「AI 生图」。
        let title = Self.displaySafeName(m.label, id: m.id, fallback: "AI 生图")
        return Button {
            selectModel(m.id)
        } label: {
            HStack(spacing: 10) {
                ModelBrandIcon(modelID: m.id)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.ae(size: 14.5, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text("生图")
                            .font(.ae(size: 9.5, weight: .semibold))
                            .foregroundStyle(AE.accent)
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(AE.accentSoft, in: Capsule())
                    }
                    Text(m.priceText)
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if isOn {
                    Image(systemName: "checkmark")
                        .font(.ae(size: 13, weight: .bold))
                        .foregroundStyle(AE.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isOn ? AE.accentSoft : AE.card,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: 分组（按后端 billingMode / billing / modes，缺字段就平铺）

    /// 展示层过滤（2026-12-13，用户原话：「选择模型的这里怎么还是 V3.2、V3.1…直接取消掉
    /// 改成 V4 Fly，因为 V3.2 有点太卡了，现在我们只用官方直连」）。
    ///
    /// **只在这里做**：`Core/APIClient.swift` 的 `/v1/llm/models` 解析是公共资产（聊天、QQ、
    /// 人设创建都在用），不动它；`modelOptions` 仍然保留服务端原样，只是不再渲染 V3 系列。
    /// 请求参数、`selectModel(id)` 写回的角色模型 id 一律不变 —— 过滤只影响「看见什么 / 能点什么」。
    private var visibleOptions: [ModelOption] {
        modelOptions.filter { !$0.isLegacyV3 }
    }

    private var perTokenOptions: [ModelOption] {
        visibleOptions.filter { $0.group == "per_token" }.sorted { a, b in
            let ka = a.estPointsPerMsg > 0 ? a.estPointsPerMsg : Double.greatestFiniteMagnitude
            let kb = b.estPointsPerMsg > 0 ? b.estPointsPerMsg : Double.greatestFiniteMagnitude
            return ka < kb
        }
    }

    /// `per_call` 组保持服务端顺序，**不重排**（服务端已按产品意图排好）。
    private var perCallOptions: [ModelOption] {
        visibleOptions.filter { $0.group == "per_call" }
    }

    private var plainOptions: [ModelOption] {
        visibleOptions.filter { $0.group != "per_call" && $0.group != "per_token" }
    }

    private var hasBillingGroups: Bool {
        !perTokenOptions.isEmpty || !perCallOptions.isEmpty
    }

    /// 状态标签：模型自己带了 `status` / `state` 就用它；
    /// 否则看 `/v1/models/status` 有没有这个模型的行，`未监控` 不显示（别硬塞「正常」）。
    private func statusFor(_ m: ModelOption) -> (text: String, ok: Bool) {
        if !m.statusText.isEmpty {
            return (Self.statusLabel(m.statusText), m.statusOK)
        }
        if let h = statusByModel[statusKeyFor(m.id)] {
            switch h.live {
            case .unknown: break        // 没探测过 → 不显示标签，别硬塞「正常」
            case .ok: return ("正常", true)
            case .unstable: return ("不稳定", false)
            case .down: return ("不可用", false)
            }
        }
        return ("", false)
    }

    /// 展示名兜底（2027-01-01）：label 为空、直接等于模型 id、或是英文 slug（带 `-` / `_` 且无中文）
    /// 时一律用 fallback，绝不把原始模型 id 当文案露给用户。中文伪装名原样返回。
    private static func displaySafeName(_ label: String, id: String, fallback: String) -> String {
        let t = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t == id { return fallback }
        let hasCJK = t.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        if !hasCJK && (t.contains("-") || t.contains("_")) { return fallback }
        return t
    }

    private static func statusLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "ok", "normal", "alive", "healthy", "up": return "正常"
        case "degraded", "warn", "unstable": return "不稳定"
        case "down", "error", "outage": return "不可用"
        default: return raw
        }
    }

    /// 「剩 N 次」只对按次计费、且确实有次数包的模型显示（数字来自 `/v1/shop/ds-uses`）。
    /// 按模型选池子：`rule.pools[模型]` 给出池名（墨雅 → claude、墨曜 → gemini、墨绘 → image），
    /// 没标池的走 ds 主池（墨羽）；次数取 `poolLeft[池名]`（来自 `data.balances.<池>.uses_left`）。
    /// 不在 `rule.models` 里的按次模型没有次数包，不显示。
    private func usesTextFor(_ m: ModelOption) -> (text: String, zero: Bool)? {
        guard m.group == "per_call", let b = usesBalance, b.models.contains(m.id) else { return nil }
        let pool = b.pools[m.id] ?? "ds"
        guard let left = b.poolLeft[pool] else { return nil }
        return ("剩 \(left) 次", left <= 0)
    }

    // MARK: - 数据

    @MainActor
    private func loadModels(force: Bool = false) async {
        // 2026-12-11：模型清单 5 分钟内直接用缓存，选择列表第一帧就有内容，
        // 不再每次打开 sheet 都同步等网络；过期缓存先画出来，后台再刷新。
        if !force, let cached = ModelStatusCache.cachedModels() {
            modelDefaultID = cached.defaultID
            modelList = cached.models
            modelOptions = cached.models.map { ModelOption(cached: $0) }
            modelLoading = false
        } else if let stale = ModelStatusCache.staleModels() {
            modelDefaultID = stale.defaultID
            modelList = stale.models
            modelOptions = stale.models.map { ModelOption(cached: $0) }
        }
        await fetchModelOptions()
    }

    /// 直接读 `/v1/llm/models` 的原始 JSON —— `APIClient.LLMModel` 只保留了老字段，
    /// 而分组/副行要用 `billingMode` / `billingText` / `modes` / `priceCall|priceIn|priceOut`，
    /// 所以这里按契约自己解析一份；字段缺就退化成老字段（见 `ModelOption`）。
    @MainActor
    private func fetchModelOptions() async {
        if modelOptions.isEmpty { modelLoading = true }
        modelError = ""
        do {
            let json = try await APIClient.request("/v1/llm/models")
            let d = (json["data"] as? [String: Any]) ?? json
            let rows = (d["models"] as? [[String: Any]])
                ?? (d["rows"] as? [[String: Any]])
                ?? []
            let declared = memString(d["default"]).isEmpty ? memString(json["default"])
                                                        : memString(d["default"])
            // AI 生图模型只在 `data.images[]`（不在 models）：缺失 / 空的旧服务端 → []，生图分组不出现
            let imgs = APIClient.parseImageModels(d)
            imageOptions = imgs.isEmpty ? APIClient.parseImageModels(json) : imgs
            let opts = rows.compactMap { ModelOption(row: $0) }
            if opts.isEmpty {
                if modelOptions.isEmpty { modelError = "服务端暂未下发可用模型" }
            } else {
                modelOptions = opts
                if declared.isEmpty {
                    modelDefaultID = opts.first(where: { $0.isDefault })?.id ?? (opts.first?.id ?? "")
                } else {
                    modelDefaultID = declared
                }
                // 角色卡上的「【按次】双子星 3.8」胶囊仍读 modelList，跟着同一份数据更新，
                // 不再为了老字段第二次请求同一个接口。
                modelList = opts.map { $0.asLLMModel(defaultID: modelDefaultID) }
                ModelStatusCache.saveModels(
                    APIClient.LLMModelList(defaultID: modelDefaultID, models: modelList))
            }
        } catch {
            if modelOptions.isEmpty {
                modelError = "模型列表获取失败：\(error.localizedDescription)"
            }
        }
        modelLoading = false
    }

    /// 按次额度：`/v1/shop/ds-uses`（App 里已有的封装，含 ds 池 / claude 池 / 模型→池映射）。
    /// 未登录 / 没买过按次包时接口会失败，这时右侧就不显示「剩 N 次」，不写死 0。
    @MainActor
    private func loadUsesLeft() async {
        guard let token = session.token else { return }
        if let b = try? await APIClient.dsUses(token: token) {
            usesBalance = b
        }
    }

    /// 拉模型健康状态（公开接口）。生产返回 `code:0` + `data.rows[]`，
    /// 老部署可能给 `code:200`——APIClient.request 两种都接受，这里再兜一次信封。
    ///
    /// 时间序列降级顺序：recent（近 30 分钟逐点）→ history（30 分钟一桶，近 24 小时）
    /// → 都没有就空 bars，界面写「暂无探测数据」，绝不画假绿。
    @MainActor
    private func loadModelStatus(force: Bool = false) async {
        // 状态 60 秒一探，TTL 内直接复用；每行只读内存字典，**不发网络请求**。
        if !force, let cached = ModelStatusCache.cachedStatusJSON() {
            statusByModel = Self.statusMap(from: cached, normalize: self.normalizedModel(_:),
                                           parse: self.parseModelHealth(_:))
            return
        }
        if let stale = ModelStatusCache.staleStatusJSON() {
            statusByModel = Self.statusMap(from: stale, normalize: self.normalizedModel(_:),
                                           parse: self.parseModelHealth(_:))
        }
        guard let json = try? await APIClient.request("/v1/models/status") else { return }
        if let code = (json["code"] as? NSNumber)?.intValue, code != 0 && code != 200 { return }
        ModelStatusCache.saveStatusJSON(json)
        statusByModel = Self.statusMap(from: json, normalize: self.normalizedModel(_:),
                                       parse: self.parseModelHealth(_:))
    }

    /// 纯函数：状态 JSON → 以模型 id 为键的健康表。抽出来自缓存和网络共用同一套解析。
    private static func statusMap(
        from json: [String: Any],
        normalize: (String) -> String,
        parse: ([String: Any]) -> ModelHealth
    ) -> [String: ModelHealth] {
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["rows"] as? [[String: Any]]) ?? []
        var map: [String: ModelHealth] = [:]
        for row in rows {
            guard let model = row["model"] as? String, !model.isEmpty else { continue }
            map[normalize(model)] = parse(row)
        }
        return map
    }

    /// 一行 status 数据 → ModelHealth。所有数字都走 NSNumber，兼容 Int / Double / NSNumber。
    private func parseModelHealth(_ row: [String: Any]) -> ModelHealth {
        let avg = (row["avg_latency_sec"] as? NSNumber)?.doubleValue
        let coverage = (row["coverage_minutes"] as? NSNumber)?.intValue ?? 0

        // 1) recent：1=正常 / 0=异常。兼容 [Int]、[NSNumber]、[Double] 三种桥接。
        var bars: [Bool] = []
        var range = ""
        var rate: Double? = nil
        if let raw = row["recent"] as? [Any], !raw.isEmpty {
            let values = raw.compactMap { boolNumber($0) }
            if values.count == raw.count {
                bars = values.map { $0 >= 0.5 }
                rate = Double(bars.filter { $0 }.count) / Double(bars.count)
                range = "近 30 分钟"
            }
        }

        // 2) history：只取 total>0 的桶，ok/total >= 0.5 记绿（team-lead 口径）。
        var okSum = 0
        var totalSum = 0
        var historyBarsValue: [Bool] = []
        let history = (row["history"] as? [[String: Any]]) ?? []
        for bucket in history {
            let total = (bucket["total"] as? NSNumber)?.intValue ?? 0
            guard total > 0 else { continue }
            let ok = (bucket["ok"] as? NSNumber)?.intValue ?? 0
            okSum += ok
            totalSum += total
            historyBarsValue.append(Double(ok) / Double(total) >= 0.5)
        }
        if bars.isEmpty && !historyBarsValue.isEmpty {
            bars = historyBarsValue
            rate = Double(okSum) / Double(totalSum)
            range = "近 24 小时"
        }
        if rate == nil {
            rate = (row["success_rate"] as? NSNumber)?.doubleValue
                ?? (row["rate"] as? NSNumber)?.doubleValue
        }
        if range.isEmpty { range = bars.isEmpty ? "暂无探测数据" : "近 30 分钟" }

        // 3) 官方状态：stale=true 的结论不展示，避免拿过期信息误导。
        var officialDetail = ""
        if let official = row["official_status"] as? [String: Any] {
            let stale = (official["stale"] as? NSNumber)?.boolValue ?? true
            if !stale { officialDetail = (official["detail"] as? String) ?? "" }
        }

        return ModelHealth(
            rate: rate,
            live: parseLiveState(row),
            bars: bars,
            rangeLabel: range,
            coverageMinutes: coverage,
            avgLatency: avg,
            officialDetail: officialDetail
        )
    }

    /// 实时四态：providers[].alive 是最近一次探测结论，优先于聚合 history。
    /// 没有 providers 时看 status / official_status，两者都没有才「未监控」。
    private func parseLiveState(_ row: [String: Any]) -> LiveState {
        let providers = (row["providers"] as? [[String: Any]]) ?? []
        let anyAlive = providers.contains { p in
            (p["alive"] as? NSNumber)?.boolValue ?? (p["alive"] as? Bool) ?? false
        }
        let status = ((row["status"] as? String) ?? "").lowercased()

        var officialState = ""
        var officialStale = true
        if let official = row["official_status"] as? [String: Any] {
            officialState = ((official["state"] as? String) ?? "").lowercased()
            officialStale = (official["stale"] as? NSNumber)?.boolValue ?? true
        }
        let officialBad = !officialStale
            && ["down", "outage", "incident", "major_outage"].contains(officialState)

        if officialBad || status == "down" || status == "error" { return .down }
        if status == "degraded" || status == "warn" || status == "unstable" { return .unstable }
        if providers.isEmpty { return .unknown }
        if anyAlive { return .ok }
        return .down
    }

    /// Bool / NSNumber / Int / Double 都归一化成 Double，供 recent 的 >=0.5 判定。
    private func boolNumber(_ value: Any) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let b = value as? Bool { return b ? 1 : 0 }
        return nil
    }

    /// 模型 id 归一到「品牌前缀」用于匹配 status 行（deepseek-flash → deepseek）。
    private func normalizedModel(_ id: String) -> String {
        if id.hasPrefix("deepseek") { return "deepseek" }
        if id.hasPrefix("gemini") { return "gemini" }
        if id.hasPrefix("claude") { return "claude" }
        return id
    }

    /// 状态行匹配 key：先按精确 id，再按品牌前缀。
    private func statusKeyFor(_ id: String) -> String {
        if statusByModel[id] != nil { return id }
        return normalizedModel(id)
    }

    @MainActor
    private func selectModel(_ id: String) {
        selectedModelID = (id == modelDefaultID) ? "" : id
        UserDefaults.standard.set(selectedModelID, forKey: modelKey)
        showModelSheet = false
        // 2027-01-01：toast 也只显示展示名；查不到时不再回落到原始模型 id（`?? id` 会把 id 露出来）。
        let name = modelOptions.first(where: { $0.id == id })?.displayLabel
            ?? imageOptions.first(where: { $0.id == id }).map {
                Self.displaySafeName($0.label, id: $0.id, fallback: "AI 生图")
            }
            ?? "所选模型"
        withAnimation { toast = "已切换到 \(name)" }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { withAnimation { toast = "" } }
        }
    }

    @MainActor
    private func clearLocalChat() {
        LocalStore.save(pid: persona.id, msgs: [])
        LocalStore.setUnread(persona.id, 0)
        withAnimation { toast = "已清空本机聊天记录" }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { withAnimation { toast = "" } }
        }
    }

    /// 删除好友 = 从本机角色库移除 + 清掉本机聊天记录，然后退出这一页。
    private func deleteFriend() {
        LocalStore.save(pid: persona.id, msgs: [])
        LocalStore.setUnread(persona.id, 0)
        LocalAvatarStore.remove(personaID: persona.id)
        PersonaStore.remove(id: persona.id)
        withAnimation { toast = "已删除「\(persona.name)」" }
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            await MainActor.run { dismiss() }
        }
    }
}

// MARK: - 记忆中心（2026-12-11 按竞品截图重做结构）

/// 数据来源：**本机优先**（`MemoryLocalStore`，`Documents/u-<账号>/aevis-memory.json`），
/// 服务端 `GET /v1/context/premise` 只在「服务端确实还有正文」时补位。
///
/// 2026-12-14 零砚：「记忆整理接口只是给它算力……只是存本地。」
/// 所以整理结果由客户端落盘，服务端不存正文也不会让这页变空。
///
/// 后端 `summary` 是按段拼出来的真实文本，形如：
///   第12版 · [11-25~12-06] 内容；内容
///            [12-05] 内容
/// 所以「分块」= 按行切段，日期取段头 `[...]`（后端切段时写入的真实日期，
/// 跨天合并会写成 `11-25~12-06`）。**后端没有**段标签（关系与称呼 / 正在进行的事 /
/// 重要事件 / 近况与情绪）与每段条数，这两项就不画 —— 不拿假文案凑成竞品那张图。
/// 将来 `sections[]` 真的下发（现在也可能是本机落盘的那份）时，标签胶囊与每段条数会自动出现。
struct MemoryCenterView: View {
    @EnvironmentObject private var session: Session
    /// 记忆按账号存（后端 `/v1/context/*` 以 uid 隔离），人设 id 只用于日志与后续按人设扩展。
    var personaID: String = ""

    @State private var premise = MemoryPremise()
    @State private var blocks: [MemoryBlock] = []
    @State private var loading = true
    @State private var compressBusy = false
    @State private var undoBusy = false
    @State private var errorText = ""

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                header
                content
                actions
                if !errorText.isEmpty {
                    Text(errorText)
                        .font(.ae(size: 12))
                        .foregroundStyle(Color.hex(0xE5484D))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                settingsEntry
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 34)
        }
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .navigationTitle("记忆中心")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .toolbar(.hidden, for: .tabBar)
        .task { await load() }
    }

    // MARK: 分组标题 + `v51 · 1,649 条 · ≈ 430 tokens`

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("前情提要")
                .font(.ae(size: 16, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 6)
            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    /// 版本号 / 条数 / 估算 token 各取各的，拿不到的那一段直接不写。
    /// token 估算用后端同一口径：1 token ≈ 2.5 字（`CHARS_PER_TOKEN`）。
    private var metaLine: String {
        var parts: [String] = []
        if premise.version > 0 { parts.append("v\(premise.version)") }
        if premise.msgCount > 0 { parts.append("\(Self.grouped(premise.msgCount)) 条") }
        if premise.chars > 0 {
            parts.append("≈ \(Self.grouped(max(1, Int(Double(premise.chars) / 2.5)))) tokens")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 分块卡片

    @ViewBuilder
    private var content: some View {
        if loading {
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.8)
                Text("正在读取前情提要…")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 18)
        } else if blocks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("还没有前情提要")
                    .font(.ae(size: 14.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("点下面的「立即整理」，把最近的聊天整理成一版摘要。")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            // 2026-12-13（液态玻璃补全）：空态提示卡原来是实色 `AE.card`（浅色纯白 / 深 #1E2028）
            // —— 背景图一点透不出来，是用户说的「扁平块」。换成统一玻璃底座，圆角 16 不变。
            .glassSurface(cornerRadius: 16)
        } else {
            ForEach(blocks) { block in
                blockCard(block)
            }
        }
    }

    /// 一块 = 左侧浅色标签胶囊（后端有 label 才画）+ 正文 14pt + 12pt 灰色「原文 …」。
    private func blockCard(_ b: MemoryBlock) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if !b.label.isEmpty {
                Text(b.label)
                    .font(.ae(size: 11.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AE.accentSoft, in: Capsule())
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(b.text)
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textPrimary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                if !b.auxLine.isEmpty {
                    Text(b.auxLine)
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 2026-12-13：记忆区块卡原来是实色 `AE.card` → 玻璃底座（圆角 16 不变）。
        .glassSurface(cornerRadius: 16)
    }

    // MARK: 两个全宽操作（左图标 + 文字，只有分隔线，无填充）

    private var actions: some View {
        VStack(spacing: 0) {
            Button {
                Task { await compressNow() }
            } label: {
                actionRow(icon: "arrow.triangle.2.circlepath",
                          title: compressBusy ? "正在整理…" : "立即整理",
                          busy: compressBusy)
            }
            .buttonStyle(.plain)
            .disabled(compressBusy || undoBusy)

            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.7)

            Button {
                Task { await undoNow() }
            } label: {
                actionRow(icon: "arrow.uturn.backward",
                          title: undoBusy ? "正在撤销…" : "撤销上一版",
                          busy: undoBusy)
            }
            .buttonStyle(.plain)
            .disabled(compressBusy || undoBusy)
        }
        // 2026-12-13：操作组原来是实色 `AE.card` → 玻璃底座（圆角 16 不变）。
        .glassSurface(cornerRadius: 16)
    }

    private func actionRow(icon: String, title: String, busy: Bool) -> some View {
        HStack(spacing: 10) {
            if busy {
                ProgressView()
                    .scaleEffect(0.7)
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: icon)
                    .font(.ae(size: 15))
                    .foregroundStyle(AE.accent)
                    .frame(width: 20, height: 20)
            }
            Text(title)
                .font(.ae(size: 14.5, weight: .medium))
                .foregroundStyle(busy ? AE.textSecondary : AE.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// 记忆方式 / 档位这些配置项没删，只是不再是主界面（截图里没有），收在这一行里。
    private var settingsEntry: some View {
        NavigationLink {
            ContextMemoryView().environmentObject(session)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                Text("记忆方式与档位")
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.ae(size: 10, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.5))
            }
            .padding(.horizontal, 4)
            .padding(.top, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 数据

    @MainActor
    private func load() async {
        guard let token = session.token else {
            loading = false
            errorText = "登录后才能查看记忆中心"
            return
        }
        // 1) 本机那份先上屏：正文只存本机，断网 / 服务端只回空壳时这页也不能白。
        if let cached = MemoryLocalStore.current(),
           !cached.ctxString("summary").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            apply(cached, key: nil)
            loading = false
        }
        do {
            let json = try await APIClient.contextPremise(token: token)
            let d = (json["data"] as? [String: Any]) ?? json
            // 服务端只出算力（空壳 / local_only）：不算错误，继续用本机那份。
            guard !MemoryLocalStore.isLocalOnly(d) else {
                errorText = ""
                loading = false
                return
            }
            // 服务端确实有正文：比本机新（或本机一版都没有）才采纳，并顺手落本机。
            if premise.summary.isEmpty || MemoryPremise.parse(d).version > premise.version {
                apply(MemoryLocalStore.promote(d, source: "server") ?? d, key: nil)
            }
            errorText = ""
        } catch {
            // 本机已有内容时，拉取失败只当「离线」，不再糊一屏红字。
            errorText = premise.summary.isEmpty ? friendly(error, action: "读取前情提要") : ""
        }
        loading = false
    }

    @MainActor
    private func compressNow() async {
        guard !compressBusy, !undoBusy else { return }
        guard let token = session.token else {
            errorText = "登录后才能整理记忆"
            return
        }
        compressBusy = true
        errorText = ""
        do {
            let json = try await APIClient.contextCompress(token: token)
            let d = (json["data"] as? [String: Any]) ?? json
            let raw = (d["premise"] as? [String: Any]) ?? d
            // 结果落本机（服务端只出算力）；promote 会把上一版推进历史，撤销才有东西可回。
            if let saved = MemoryLocalStore.promote(raw, source: "compress") {
                apply(saved, key: nil)
            } else if !MemoryLocalStore.isLocalOnly(raw) {
                errorText = "这次没有拿到新的整理结果"
            }
        } catch {
            errorText = friendly(error, action: "整理")
        }
        compressBusy = false
    }

    /// 撤销上一版：**纯本地回滚**，不发请求（服务端已不存正文）。
    @MainActor
    private func undoNow() async {
        guard !compressBusy, !undoBusy else { return }
        undoBusy = true
        errorText = ""
        if let prev = MemoryLocalStore.undo() {
            apply(prev, key: nil)
        } else {
            errorText = "本机没有可以撤销的上一版"
        }
        undoBusy = false
    }

    /// `ok()` 信封可能被摊平到顶层；`premise` / `current` 两种键都兜。
    private func apply(_ json: [String: Any], key: String?) {
        let d = (json["data"] as? [String: Any]) ?? json
        var raw = d
        if let key, let inner = d[key] as? [String: Any] { raw = inner }
        premise = MemoryPremise.parse(raw)
        blocks = MemoryBlock.blocks(from: raw)
    }

    /// 红色人话，不弹系统 alert；网络/登录问题各给一句能看懂的。
    private func friendly(_ error: Error, action: String) -> String {
        let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if msg.isEmpty { return "\(action)失败，请稍后再试" }
        return "\(action)失败：\(msg)"
    }

    private static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

/// 当前版前提摘要（只取界面要用的字段）。
struct MemoryPremise {
    var version = 0
    var summary = ""
    var msgCount = 0
    var chars = 0
    var dateFrom = ""
    var dateTo = ""

    static func parse(_ d: [String: Any]) -> MemoryPremise {
        var p = MemoryPremise()
        p.version = memInt(d["version"])
        p.summary = memString(d["summary"])
        p.msgCount = memInt(d["msgCount"])
        p.chars = memInt(d["chars"])
        p.dateFrom = memString(d["dateFrom"])
        p.dateTo = memString(d["dateTo"])
        return p
    }
}

/// 前情提要的一块。`label` 只有后端下发 `sections[]` 时才有；`msgCount` 同理。
fileprivate struct MemoryBlock: Identifiable {
    let id = UUID()
    var label = ""
    var text = ""
    var dateRange = ""
    var msgCount = 0

    /// 灰色辅助行：`原文 11-25 ~ 12-06 · 1547 条`，缺哪个就不写哪个。
    var auxLine: String {
        var s = ""
        if !dateRange.isEmpty { s = "原文 " + dateRange }
        if msgCount > 0 {
            s = s.isEmpty ? "\(msgCount) 条" : s + " · \(msgCount) 条"
        }
        return s
    }

    static func blocks(from d: [String: Any]) -> [MemoryBlock] {
        // 1) 结构化分段（后端将来上线；字段不在就不走这条路）
        if let sections = d["sections"] as? [[String: Any]], !sections.isEmpty {
            var out: [MemoryBlock] = []
            for s in sections {
                let text = memString(s["text"]).isEmpty ? memString(s["body"]) : memString(s["text"])
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                var b = MemoryBlock()
                let label = memString(s["label"]).isEmpty ? memString(s["title"]) : memString(s["label"])
                b.label = label
                b.text = text
                b.dateRange = normalDate(memString(s["dateRange"]).isEmpty
                                         ? dateSpan(memString(s["dateFrom"]), memString(s["dateTo"]))
                                         : memString(s["dateRange"]))
                b.msgCount = memInt(s["msgCount"])
                out.append(b)
            }
            if !out.isEmpty { return out }
        }

        // 2) 现网格式：summary 按段拼，段头是 `[日期]`
        let summary = memString(d["summary"])
        guard !summary.isEmpty else { return [] }
        var out: [MemoryBlock] = []
        for raw in summary.components(separatedBy: "\n") {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            // 第一行前面带着「第N版 · 」前缀
            if line.hasPrefix("第"), let r = line.range(of: "版 · ") {
                line = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
            var b = MemoryBlock()
            if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                b.dateRange = normalDate(String(line[line.index(after: line.startIndex)..<close])
                                            .trimmingCharacters(in: .whitespaces))
                line = String(line[line.index(after: close)...])
                    .trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty else { continue }
            b.text = line
            out.append(b)
        }
        return out
    }

    private static func dateSpan(_ from: String, _ to: String) -> String {
        if from.isEmpty { return to }
        if to.isEmpty || from == to { return from }
        return from + "~" + to
    }

    /// 后端切段用 `~` 连跨天区间（`11-25~12-06`），界面上要 `11-25 ~ 12-06`。
    private static func normalDate(_ s: String) -> String {
        s.replacingOccurrences(of: "~", with: " ~ ")
         .replacingOccurrences(of: "  ~  ", with: " ~ ")
    }
}

/// 模型选择列表的一行（比 `APIClient.LLMModel` 多后端新加的计费口径字段）。
fileprivate struct ModelOption: Identifiable {
    let id: String
    let label: String
    let note: String
    /// 供应商名（/v1/llm/models 下发；云控可改）。
    let provider: String
    /// `per_call` / `per_token`；后端新字段 `billingMode` 优先，老字段 `billing` 兜底。
    let billingMode: String
    /// 人话计费说明（如「按次 10 墨点/次」），后端没给就空。
    let billingText: String
    /// 该模型支持的计费方式数组（后端新字段）。
    let modes: [String]
    let priceCall: Double
    let priceIn: Double
    let priceOut: Double
    let estPointsPerMsg: Double
    let isDefault: Bool
    /// 后端下发的状态字样（`status` / `state`），空 = 没这个字段。
    let statusText: String

    var displayLabel: String {
        // 2027-01-01：服务端已把模型名伪装成中文别名（墨羽 · 轻速 / 墨锋 · 旗舰 …），
        // 带中文的 label 一律原样展示，不再被下面的「V4 Fly」收敛覆盖。
        let t = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.hasCJK(t) { return t }
        // 2026-12-13：官方直连那一档统一叫「V4 Fly」。
        // 服务端 label 可能还是 `deepseek-v4-flash` / `V4 Flash` 之类的 id 或别名，
        // 展示名收敛成产品名，id 原样保留（请求参数用的是 id，不是这个显示名）。
        if isV4Fly { return "V4 Fly" }
        // 2027-01-01：label 为空 / 等于模型 id / 是英文 slug 时，绝不把原始 id 当模型名展示。
        if t.isEmpty || t == id || t.contains("-") || t.contains("_") { return "AI 模型" }
        return t
    }

    /// 是否含中文（用来识别服务端下发的中文伪装名，和英文原始 label 区分开）。
    static func hasCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// V3 系列一律不展示（V3.1 / V3.2 / V3.5 / `deepseek-v3.2` / `v3-32b` … 同一族写法）。
    ///
    /// 判定口径：把 `id label note` 合起来转小写，按非字母数字切 token，
    /// 出现 `v3` 或 `v3` + 纯数字（`v32` / `v35`）就算 V3 —— `v4` / `v2` / `qwen3` 都不会误伤。
    var isLegacyV3: Bool {
        let hay = "\(id) \(label) \(note)".lowercased()
        let tokens = hay.split { !($0.isLetter || $0.isNumber) }
        for t in tokens {
            if t == "v3" { return true }
            if t.hasPrefix("v3"), t.count > 2 {
                let rest = t.dropFirst(2).drop { $0 == "0" }
                if !rest.isEmpty, rest.allSatisfy({ $0.isNumber }) { return true }
            }
        }
        return false
    }

    /// 官方直连的 V4 档：id / label / note 里出现 `v4` 或 `fly`。
    /// 这是「只用官方直连」之后唯一保留的一档模型。
    var isV4Fly: Bool {
        let hay = "\(id) \(label) \(note)".lowercased()
        return hay.contains("v4") || hay.contains("fly")
    }

    /// 是否官方直连通道：后端显式标了 `official` / `direct` / `官方`，
    /// 或者本身就是 V4 Fly（这一档只有官方直连）。行上给一个小胶囊，避免和转发的混在一起。
    var isOfficialDirect: Bool {
        let hay = "\(id) \(label) \(note)".lowercased()
        return isV4Fly || hay.contains("official") || hay.contains("direct") || hay.contains("官方")
    }

    /// 分组键：`billingMode` → 老 `billing` → `modes` 只有一种时用它；
    /// 三者都没有就返回空串，页面据此退化成**不分组的平铺列表**。
    var group: String {
        if billingMode == "per_call" || billingMode == "per_token" { return billingMode }
        if modes.count == 1, let m = modes.first, m == "per_call" || m == "per_token" { return m }
        return ""
    }

    /// 状态是否「正常」。非空的异常字样一律按异常处理。
    var statusOK: Bool {
        switch statusText.lowercased() {
        case "ok", "normal", "alive", "healthy", "up", "正常": return true
        default: return false
        }
    }

    /// 副行：后端 `billingText` 优先 → 按价格拼 → 最后才用 `note`。
    var subline: String {
        let t = billingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let fmt = { (v: Double) in APIClient.LLMModel.formatPoints(v) }
        switch group {
        case "per_call":
            if priceCall > 0 { return "按次计费 · \(fmt(priceCall)) 墨点 / 次" }
            if estPointsPerMsg > 0 { return "按次计费 · \(fmt(estPointsPerMsg)) 墨点 / 条" }
        case "per_token":
            if priceIn > 0 || priceOut > 0 {
                return "按量计费 · 输入 \(fmt(priceIn)) / 输出 \(fmt(priceOut)) 墨点"
            }
            if estPointsPerMsg > 0 { return "按量计费 · 约 \(fmt(estPointsPerMsg)) 墨点 / 条" }
        default:
            if estPointsPerMsg > 0 { return "约 \(fmt(estPointsPerMsg)) 墨点 / 条" }
        }
        return note
    }

    init(row r: [String: Any]) {
        let rawID = memString(r["id"]).isEmpty ? memString(r["name"]) : memString(r["id"])
        id = rawID
        let lab = memString(r["label"])
        let nm = memString(r["name"])
        label = lab.isEmpty ? (nm.isEmpty ? rawID : nm) : lab
        note = memString(r["note"])
        provider = memString(r["provider"])
        let bm = memString(r["billingMode"])
        let b = memString(r["billing"])
        billingMode = bm.isEmpty ? b : bm
        billingText = memString(r["billingText"])
        modes = (r["modes"] as? [String]) ?? []
        priceCall = memDouble(r["priceCall"])
        priceIn = memDouble(r["priceIn"])
        priceOut = memDouble(r["priceOut"])
        let est = memDouble(r["estPointsPerMsg"])
        estPointsPerMsg = est != 0 ? est : memDouble(r["perCallPoints"])
        isDefault = (r["default"] as? Bool)
            ?? ((r["default"] as? NSNumber)?.boolValue ?? false)
        let st = memString(r["status"])
        statusText = st.isEmpty ? memString(r["state"]) : st
    }

    /// 缓存里的老结构 → 行数据（新字段一律空，副行按价格兜底）。
    init(cached m: APIClient.LLMModel) {
        id = m.id
        label = m.label
        note = m.note
        provider = ""
        billingMode = m.billing
        billingText = ""
        modes = []
        priceCall = 0
        priceIn = 0
        priceOut = 0
        estPointsPerMsg = m.estPointsPerMsg
        isDefault = m.isDefault
        statusText = ""
    }

    /// 回写给 `ModelStatusCache` / 角色卡胶囊用的老结构。
    func asLLMModel(defaultID: String) -> APIClient.LLMModel {
        APIClient.LLMModel(id: id,
                           label: displayLabel,
                           note: note,
                           billing: group,
                           isDefault: id == defaultID,
                           estPointsPerMsg: estPointsPerMsg > 0 ? estPointsPerMsg : priceCall)
    }
}

// MARK: - 小工具（本文件私有，避免和别的文件的同名扩展打架）

private func memString(_ v: Any?) -> String {
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return ""
}

private func memInt(_ v: Any?) -> Int {
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String { return Int(s) ?? 0 }
    return 0
}

private func memDouble(_ v: Any?) -> Double {
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) ?? 0 }
    return 0
}

/// 模型 logo（28×28 圆角 8，调用点签名不变）。
///
/// 优先用后台热更新 `hotcfg.assets.models` 下发的**真 logo**（SVG 由 `ModelLogoStore`
/// 栅格化 + 按 ver 缓存）；没配 / 下载失败 / JS 渲染失败时回落本地厂商自绘，绝不白屏。
/// 每个型号右下角还有稳定的角标（颜色 + 形状），解决同一厂商多个型号长得一模一样的问题。
struct ModelBrandIcon: View {
    let modelID: String
    @State private var remote: UIImage?

    var body: some View {
        ZStack {
            if let image = remote ?? ModelLogoStore.shared.cachedImage(for: modelID) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(vendor.fill)
                glyph(for: vendor)
                    .foregroundStyle(.white)
            }
            ModelAccentPip(modelID: modelID)
        }
        .frame(width: 28, height: 28)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: modelID) {
            // 先塞磁盘缓存（首帧就有图），没有再走下载 / 栅格化。
            remote = ModelLogoStore.shared.cachedImage(for: modelID)
            if remote == nil { remote = await ModelLogoStore.shared.image(for: modelID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelLogoStore.didUpdate)) { _ in
            remote = ModelLogoStore.shared.cachedImage(for: modelID)
        }
    }

    private enum Vendor {
        case deepseek, kimi, glm, gemini, claude, openai, grok, qwen, minimax, generic

        init(_ id: String) {
            let s = id.lowercased()
            if s.hasPrefix("deepseek") { self = .deepseek }
            else if s.hasPrefix("kimi") || s.hasPrefix("moonshot") { self = .kimi }
            else if s.hasPrefix("glm") || s.hasPrefix("zhipu") { self = .glm }
            else if s.hasPrefix("gemini") { self = .gemini }
            else if s.hasPrefix("claude") { self = .claude }
            else if s.hasPrefix("gpt") || s.hasPrefix("o1") || s.hasPrefix("o3")
                    || s.hasPrefix("codex") || s.hasPrefix("openai") { self = .openai }
            else if s.hasPrefix("grok") { self = .grok }
            else if s.hasPrefix("qwen") || s.hasPrefix("tongyi") { self = .qwen }
            else if s.hasPrefix("minimax") { self = .minimax }
            else { self = .generic }
        }

        var fill: AnyShapeStyle {
            switch self {
            case .deepseek:
                return AnyShapeStyle(Color.hex(0x4D6BFE))
            case .kimi:
                return AnyShapeStyle(LinearGradient(
                    colors: [Color.hex(0x171A3A), Color.hex(0x3A2B72)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            case .glm:
                return AnyShapeStyle(LinearGradient(
                    colors: [Color.hex(0x3B43D6), Color.hex(0x8B5CF6)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            case .gemini:
                return AnyShapeStyle(LinearGradient(
                    colors: [Color.hex(0x4E7BFF), Color.hex(0x9B72FF)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            case .claude:
                return AnyShapeStyle(Color.hex(0xD97757))
            case .openai:
                return AnyShapeStyle(Color.hex(0x16171B))
            case .grok:
                return AnyShapeStyle(Color.hex(0x08080A))
            case .qwen:
                return AnyShapeStyle(Color.hex(0x615CED))
            case .minimax:
                return AnyShapeStyle(LinearGradient(
                    colors: [Color.hex(0x0FA697), Color.hex(0x34D399)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            case .generic:
                return AnyShapeStyle(Color.hex(0x8A8F99))
            }
        }
    }

    private var vendor: Vendor { Vendor(modelID) }

    @ViewBuilder
    private func glyph(for vendor: Vendor) -> some View {
        switch vendor {
        case .deepseek:
            WhaleGlyph().frame(width: 18, height: 18)
        case .kimi:
            KimiMoonGlyph().frame(width: 18, height: 18)
        case .glm:
            GLMZGlyph().frame(width: 17, height: 17)
        case .gemini:
            FourPointStar().frame(width: 16, height: 16)
        case .claude:
            StarBurst().frame(width: 17, height: 17)
        case .openai:
            OpenAIFlowerGlyph().frame(width: 18, height: 18)
        case .grok:
            GrokBladeGlyph().frame(width: 18, height: 18)
        case .qwen:
            QwenFoldGlyph().frame(width: 18, height: 18)
        case .minimax:
            MiniMaxGlyph().frame(width: 18, height: 18)
        case .generic:
            Image(systemName: "sparkles").font(.ae(size: 14, weight: .semibold))
        }
    }
}

/// 型号角标：FNV-1a（对 id 的 UTF-8 逐字节滚动求和）是跨进程稳定的，绝不用 `hashValue`。
/// 10 色 × 3 形状，当前线上 9 个 deepseek-* 型号两两不重样；角标不改品牌底色。
private enum ModelAccent {
    static let palette: [Color] = [
        0xFFFFFF, 0xFFD54A, 0x4ADE80, 0xFF7A6B, 0x35D0E0,
        0xC79BFF, 0xFF9F45, 0xB4EC51, 0xFF8FD0, 0x7FD3FF
    ].map { Color.hex($0) }

    static func index(for id: String) -> (color: Int, shape: Int) {
        var h: UInt32 = 0x811c9dc5
        for b in id.lowercased().utf8 {
            h ^= UInt32(b)
            h = h &* 0x01000193
        }
        return (Int(h % UInt32(palette.count)), Int((h / UInt32(palette.count)) % 3))
    }

    static func color(at i: Int) -> Color { palette[i % palette.count] }
}

/// 右下角 4pt 小圆点 / 空心圈 / 菱形，外加一个深色小底座保证浅色角标在亮底上也看得见。
private struct ModelAccentPip: View {
    let modelID: String

    var body: some View {
        let accent = ModelAccent.index(for: modelID)
        let color = ModelAccent.color(at: accent.color)
        ZStack {
            Circle().fill(Color.black.opacity(0.22)).frame(width: 6.5, height: 6.5)
            switch accent.shape {
            case 0:
                Circle().fill(color).frame(width: 4, height: 4)
            case 1:
                Circle().stroke(color, lineWidth: 1.4).frame(width: 4.4, height: 4.4)
            default:
                RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                    .fill(color)
                    .frame(width: 3.8, height: 3.8)
                    .rotationEffect(.degrees(45))
            }
        }
        .padding(.trailing, 3)
        .padding(.bottom, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
}

/// Kimi：夜蓝紫底上的月牙 + 两颗星点。
private struct KimiMoonGlyph: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Path { p in
                p.move(to: CGPoint(x: w * 0.66, y: h * 0.08))
                p.addQuadCurve(to: CGPoint(x: w * 0.22, y: h * 0.90),
                               control: CGPoint(x: w * 0.02, y: h * 0.45))
                p.addQuadCurve(to: CGPoint(x: w * 0.66, y: h * 0.08),
                               control: CGPoint(x: w * 0.48, y: h * 0.52))
                p.addEllipse(in: CGRect(x: w * 0.76, y: h * 0.18, width: w * 0.12, height: h * 0.12))
                p.addEllipse(in: CGRect(x: w * 0.84, y: h * 0.52, width: w * 0.08, height: h * 0.08))
            }
            .fill(.white)
        }
    }
}

/// GLM：蓝紫渐变底上的「Z」形光带。
private struct GLMZGlyph: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Path { p in
                p.move(to: CGPoint(x: w * 0.16, y: h * 0.22))
                p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.22))
                p.addLine(to: CGPoint(x: w * 0.16, y: h * 0.78))
                p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.78))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: w * 0.15, lineCap: .round, lineJoin: .round))
        }
    }
}

/// OpenAI / GPT / Codex：近黑底上的六瓣花结（六片叶形首尾相接）。
private struct OpenAIFlowerGlyph: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let cx = w / 2, cy = h / 2
            Path { p in
                for i in 0..<6 {
                    let a = Double(i) / 6.0 * 2.0 * .pi - .pi / 2
                    let tip = CGPoint(x: cx + cos(a) * w * 0.44, y: cy + sin(a) * h * 0.44)
                    let c1 = CGPoint(x: cx + cos(a - 0.55) * w * 0.22,
                                     y: cy + sin(a - 0.55) * h * 0.22)
                    let c2 = CGPoint(x: cx + cos(a + 0.55) * w * 0.22,
                                     y: cy + sin(a + 0.55) * h * 0.22)
                    p.move(to: CGPoint(x: cx, y: cy))
                    p.addQuadCurve(to: tip, control: c1)
                    p.addQuadCurve(to: CGPoint(x: cx, y: cy), control: c2)
                }
            }
            .fill(.white)
        }
    }
}

/// Grok：黑底上的斜刃 + 短十字。
private struct GrokBladeGlyph: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Path { p in
                p.move(to: CGPoint(x: w * 0.20, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.16))
                p.move(to: CGPoint(x: w * 0.46, y: h * 0.54))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.72))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: w * 0.13, lineCap: .round))
        }
    }
}

/// 通义 / Qwen：紫底上的水滴轮廓 + 抽象折线（不写中文字）。
private struct QwenFoldGlyph: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Path { p in
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.08))
                p.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.62),
                               control: CGPoint(x: w * 0.80, y: h * 0.20))
                p.addQuadCurve(to: CGPoint(x: w * 0.14, y: h * 0.62),
                               control: CGPoint(x: w * 0.50, y: h * 0.84))
                p.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.08),
                               control: CGPoint(x: w * 0.20, y: h * 0.20))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: w * 0.085, lineCap: .round, lineJoin: .round))
            Path { p in
                p.move(to: CGPoint(x: w * 0.34, y: h * 0.62))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.34))
                p.addLine(to: CGPoint(x: w * 0.52, y: h * 0.56))
                p.addLine(to: CGPoint(x: w * 0.70, y: h * 0.42))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: w * 0.085, lineCap: .round, lineJoin: .round))
        }
    }
}

/// MiniMax：青绿底上的双 M 折线。
private struct MiniMaxGlyph: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Path { p in
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.74))
                p.addLine(to: CGPoint(x: w * 0.14, y: h * 0.34))
                p.addLine(to: CGPoint(x: w * 0.32, y: h * 0.60))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.34))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.74))
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.74))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.34))
                p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.60))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.34))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.74))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: w * 0.085, lineCap: .round, lineJoin: .round))
        }
    }
}

/// 鲸鱼剪影（简洁弧线 + 尾鳍）。
private struct WhaleGlyph: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Path { p in
                // 身体：一条饱满的弧
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.62))
                p.addQuadCurve(to: CGPoint(x: w * 0.82, y: h * 0.5),
                               control: CGPoint(x: w * 0.45, y: h * 0.18))
                p.addQuadCurve(to: CGPoint(x: w * 0.12, y: h * 0.62),
                               control: CGPoint(x: w * 0.45, y: h * 0.92))
                // 尾鳍
                p.move(to: CGPoint(x: w * 0.82, y: h * 0.5))
                p.addLine(to: CGPoint(x: w * 0.96, y: h * 0.34))
                p.addLine(to: CGPoint(x: w * 0.92, y: h * 0.56))
                p.addLine(to: CGPoint(x: w * 0.98, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.8, y: h * 0.56))
            }
            .fill(.white)
        }
    }
}

/// 四角星芒（Gemini 近似）。
private struct FourPointStar: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Path { p in
                p.move(to: CGPoint(x: w * 0.5, y: 0))
                p.addQuadCurve(to: CGPoint(x: w, y: h * 0.5),
                               control: CGPoint(x: w * 0.5, y: h * 0.5))
                p.addQuadCurve(to: CGPoint(x: w * 0.5, y: h),
                               control: CGPoint(x: w * 0.5, y: h * 0.5))
                p.addQuadCurve(to: CGPoint(x: 0, y: h * 0.5),
                               control: CGPoint(x: w * 0.5, y: h * 0.5))
                p.addQuadCurve(to: CGPoint(x: w * 0.5, y: 0),
                               control: CGPoint(x: w * 0.5, y: h * 0.5))
            }
            .fill(.white)
        }
    }
}

/// 放射星芒（Claude 近似，8 条短线）。
private struct StarBurst: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let cx = w / 2, cy = h / 2
            Path { p in
                let n = 8
                for i in 0..<n {
                    let a = Double(i) / Double(n) * 2 * .pi
                    let inner = min(w, h) * 0.14
                    let outer = min(w, h) * 0.5
                    p.move(to: CGPoint(x: cx + cos(a) * inner, y: cy + sin(a) * inner))
                    p.addLine(to: CGPoint(x: cx + cos(a) * outer, y: cy + sin(a) * outer))
                }
            }
            .stroke(.white, style: StrokeStyle(lineWidth: max(1.6, min(w, h) * 0.1),
                                               lineCap: .round))
        }
    }
}


/// 角色头像本地存储（2026-12-05 用户要求：头像只在本地，不要访问云服务器）。
///
/// 存法：`Documents/Personas/<personaID>.jpg`，UserDefaults 里只记 `local://<personaID>`。
/// 读取永远走本地文件；`local://` 开头的串**不会**被当成 URL 去发请求。
enum LocalAvatarStore {
    private static var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Personas", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        return d
    }

    static func fileURL(personaID: String) -> URL {
        dir.appendingPathComponent("\(personaID).jpg")
    }

    /// 存一张图，返回要写进 UserDefaults 的串（`local://<id>`）。
    static func save(_ image: UIImage, personaID: String) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.88) else { return nil }
        do {
            try data.write(to: fileURL(personaID: personaID), options: .atomic)
            return "local://" + personaID
        } catch {
            NSLog("[LocalAvatarStore] save failed: \(error)")
            return nil
        }
    }

    static func image(personaID: String) -> UIImage? {
        UIImage(contentsOfFile: fileURL(personaID: personaID).path)
    }

    /// 串是不是本地头像。
    static func isLocal(_ s: String) -> Bool { s.hasPrefix("local://") }

    static func remove(personaID: String) {
        try? FileManager.default.removeItem(at: fileURL(personaID: personaID))
    }
}
