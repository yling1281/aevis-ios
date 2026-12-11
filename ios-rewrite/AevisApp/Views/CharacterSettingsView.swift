import SwiftUI
import PhotosUI

/// 角色设置（2026-11-24 新增）。
///
/// 用户明确要求「模型选择放在角色设置里，每个角色单独配」——所以模型不放在聊天页右上角，
/// 而是这里。每角色独立：模型 `aevisModel_<pid>`、温度 `aevisTemp_<pid>`。
///
/// **只放真正能用的东西**（用户反复强调「没实现的功能先不加按钮」）：
/// - 顶部角色卡：头像 + 名字 + tagline；统计：认识天数 / 消息数（第三个没数据就不放）
/// - 模型：右侧当前模型短名，点开模型选择 sheet（大厂 logo + 名称 + 状态胶囊）
/// - 温度：Slider 0.0–2.0，默认 1.0，按角色存；`/v1/llm/chat` 接受 temperature，会真实下发
/// - 清空聊天记录：清本地该 pid 消息（云端无按 pid 删除接口，仅清本地并提示）
///
/// **不放**：编辑资料（服务端 `PUT /v1/persona` 是「用户自画像」不是「角色卡」，
/// 无按 persona.id 的更新接口，宁可不做也不做存不下的表单）、记忆中心、我的人设、
/// 主动唤醒、聊天模式、气泡、头像框、猫粮/资产、礼物、画廊、日记、资源库、对话历史、
/// 拉黑、删除好友（这些后端都没有）。
///
/// 导入聊天记录：本项目无现成客户端导入入口（convert.aevis.cn 是网页工具），不做。
struct CharacterSettingsView: View {
    @EnvironmentObject private var session: Session
    let persona: Persona

    /// 从聊天右上角「编辑当前人设」进来时直接展开名字 / 头像编辑卡。
    var startInProfileEdit: Bool = false

    /// 表情包面板里「去广场下载」的通知，由 MainTabView 接住并打开表情包 tab。
    static let openStickerPlaza = Notification.Name("aevisOpenStickerPlaza")

    // 模型
    @State private var modelList: [APIClient.LLMModel] = []
    /// 服务端下发的默认模型 id（2026-12-01：**本地不再写死默认值**）。
    /// 空串 = 还没拉到模型列表 / 服务端没指定默认 —— 此时 `effectiveModelID` 也是空串，
    /// 后端按自己的默认模型处理（`/v1/llm/chat` 允许 model 为空）。
    @State private var modelDefaultID: String = ""
    @State private var selectedModelID: String = ""
    @State private var modelLoading = false
    @State private var modelError = ""
    @State private var showModelSheet = false
    @State private var modelToast = ""

    // 模型健康状态（GET /v1/models/status 的 rows[]，按 model 名匹配）
    @State private var statusByModel: [String: ModelHealth] = [:]

    // 人设资料（名字 / 头像）：本地覆盖，服务端接口上线后改这里一处即可
    @State private var showProfileEdit = false
    @State private var editName = ""
    @State private var editTagline = ""
    @State private var editPersona = ""
    @State private var editAvatar = ""
    /// 本地头像选择（2026-12-05：只存本地文件，不传云、不拉云）
    @State private var pickedAvatar: PhotosPickerItem?
    @State private var localAvatarImage: UIImage?
    @State private var profileTip = ""

    // 温度
    @State private var temperature: Double = 1.0

    // 清空确认 + 结果提示
    @State private var showClearConfirm = false
    @State private var toast = ""

    /// 一行模型状态。2.8 重做：不再只留一个成功率圆点，
    /// 现在同时带**当前四态**、**时间竖条**、范围/覆盖/平均响应/官方详情。
    struct ModelHealth {
        /// 0...1，nil = 无数据（保留字段，卡片仍显示成功率口径）。
        let rate: Double?
        /// 当前是否可用。不拿 history 推 —— 那是 30 分钟聚合，会滞后半小时。
        let live: LiveState
        /// 竖条序列：true 绿 / false 红；空数组 = 没探测数据，画灰占位。
        let bars: [Bool]
        /// 「近 30 分钟」/「近 24 小时」/「暂无探测数据」。
        let rangeLabel: String
        let coverageMinutes: Int
        let avgLatency: Double?
        /// 官方状态详情；`official_status.stale == true` 时留空，不展示过期结论。
        let officialDetail: String
    }

    /// 实时状态四档。与 ServerStatusView 的四态语义一致，但本文件独立实现，
    /// 不跨文件引用（team-lead 要求只改这一个文件）。
    enum LiveState: String {
        case ok
        case unstable
        case down
        case unknown

        var text: String {
            switch self {
            case .ok: return "正常"
            case .unstable: return "波动"
            case .down: return "异常"
            case .unknown: return "未监控"
            }
        }

        var color: Color {
            switch self {
            case .ok: return Color.adaptive(dark: Color.hex(0x6FCF97), light: Color.hex(0x1E7A4E))
            case .unstable: return Color.adaptive(dark: Color.hex(0xF0B36B), light: Color.hex(0xB26A00))
            case .down: return Color.adaptive(dark: Color.hex(0xF08A84), light: Color.hex(0xC0392B))
            case .unknown: return AE.textSecondary
            }
        }
    }

    private var modelKey: String { "aevisModel_\(persona.id)" }
    private var tempKey: String { "aevisTemp_\(persona.id)" }
    /// 这个角色的回复风格（2026-12-05 用户要求：风格属于人设，不属于全局）。
    private var styleKey: String { "aevisStyle_\(persona.id)" }
    @State private var outputStyle: String = "chat"

    /// 当前生效模型 id（角色选过用选过，否则用服务端默认）。
    /// 2026-12-01：去掉 `"deepseek-flash"` 这个本地兜底 —— 模型清单全部由
    /// `/v1/llm/models` 下发，客户端不替服务端做产品决定。
    private var effectiveModelID: String {
        let c = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty { return c }
        return modelDefaultID
    }

    /// 展示名。空 id（还没拉到列表）时显示「服务器默认」，不要显示一片空白。
    private var effectiveModelName: String {
        if let m = modelList.first(where: { $0.id == effectiveModelID }) { return m.label }
        return effectiveModelID.isEmpty ? "跟随服务器默认" : effectiveModelID
    }

    private var chatMsgsCount: Int { LocalStore.load(pid: persona.id).count }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                headerCard
                if showProfileEdit { profileEditCard }
                modelCard
                temperatureCard
                styleCard
                dangerCard
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
        .background(Color.paper)
        .hidesCapsuleDock()
        .navigationTitle("角色设置")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showModelSheet) { modelSheet }
        .overlay(alignment: .bottom) {
            if !toast.isEmpty {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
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
            editTagline = current.tagline
            editPersona = current.persona
            editAvatar = current.avatar
            showProfileEdit = startInProfileEdit
            localAvatarImage = LocalAvatarStore.image(personaID: persona.id)
            selectedModelID = UserDefaults.standard.string(forKey: modelKey) ?? ""
            outputStyle = UserDefaults.standard.string(forKey: styleKey) ?? "chat"
            if let t = UserDefaults.standard.object(forKey: tempKey) as? Double {
                temperature = t
            } else {
                temperature = 1.0
            }
            await loadModels()
            await loadModelStatus()
        }
    }

    /// 当前展示用的角色（2.70：直接读 PersonaStore，本地唯一真源）。
    private var displayedPersona: Persona { PersonaStore.get(id: persona.id) ?? persona }

    // MARK: - 顶部角色卡

    private var headerCard: some View {
        VStack(spacing: 12) {
            brandAvatar
                .frame(width: 72, height: 72)

            VStack(spacing: 4) {
                Text(displayedPersona.name)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(AE.textPrimary)
                if !displayedPersona.tagline.isEmpty {
                    Text(displayedPersona.tagline)
                        .font(.system(size: 12.5))
                        .foregroundStyle(AE.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
            }

            // 只放真实可得的统计：消息数（LocalStore 可数）。
            // 「认识天数」没有可靠数据源（本地不存会话创建时间），按「没实现不放」原则不做。
            HStack(spacing: 0) {
                statItem(value: "\(chatMsgsCount)", label: "消息数")
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .glassCard(cornerRadius: AE.cardRadius, material: .regular)
    }

    private func statItem(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(AE.textPrimary)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// 人设名字 / 头像编辑。当前后端没有按 persona.id 改角色卡的接口，
    /// 所以写本地覆盖并广播通知；服务端接口上线后只需改 `saveProfile()` 一处。
    private var profileEditCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("编辑人设")
                Spacer()
                Button { showProfileEdit = false } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(AE.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(AE.accentSoft, in: Circle())
                }
                .buttonStyle(.plain)
            }

            TextField("名字", text: $editName)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 12).frame(height: 40)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            TextField("一句话标签", text: $editTagline)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 12).frame(height: 40)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                Text("人设设定（聊天时作为她的性格与说话方式）")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                TextEditor(text: $editPersona)
                    .font(.system(size: 13.5))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 90)
                    .padding(6)
                    .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 10) {
                PhotosPicker(selection: $pickedAvatar, matching: .images) {
                    Text("从相册选头像")
                        .font(.system(size: 12.5, weight: .medium))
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
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)

            if !profileTip.isEmpty {
                Text(profileTip).font(.system(size: 11)).foregroundStyle(AE.brandPurple)
            }

            Button { saveProfile() } label: {
                Text("保存人设资料")
                    .font(.system(size: 13, weight: .semibold))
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
        // 2.70：直接改 Persona 本体并落盘（PersonaStore 负责发唯一一条变更通知）。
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
        p.tagline = editTagline.trimmingCharacters(in: .whitespacesAndNewlines)
        p.persona = editPersona.trimmingCharacters(in: .whitespacesAndNewlines)
        p.avatar = avatar
        PersonaStore.upsert(p)
        profileTip = "已保存到本机，聊天标题与列表已更新"
        withAnimation { toast = "人设资料已更新" }
    }

    /// 顶部角色头像：统一走 `PersonaAvatar`（local:// → 远程 → 哈希色占位）。
    private var brandAvatar: some View {
        PersonaAvatar(persona: displayedPersona, size: 72, scope: "persona:\(persona.id)")
    }

    // MARK: - 模型卡

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("模型")
            Button { showModelSheet = true } label: {
                HStack(spacing: 10) {
                    ModelBrandIcon(modelID: effectiveModelID)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(effectiveModelName)
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        if let h = statusByModel[statusKeyFor(effectiveModelID)] {
                            Text(h.live.text)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(h.live.color)
                        }
                    }
                    Spacer(minLength: 0)
                    Text("更改")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AE.accent)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.5))
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    // MARK: - 温度卡

    private var temperatureCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("温度")
                Spacer()
                Text(String(format: "%.1f", temperature))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(AE.accent)
            }
            Slider(value: $temperature, in: 0...2, step: 0.1) { editing in
                // 松手才落盘，拖动中不写
                if !editing { UserDefaults.standard.set(temperature, forKey: tempKey) }
            }
            .tint(AE.accentDeep)
            HStack {
                Text("更严谨").font(.system(size: 10.5)).foregroundStyle(AE.textSecondary)
                Spacer()
                Text("更发散").font(.system(size: 10.5)).foregroundStyle(AE.textSecondary)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    // MARK: - 回复风格（按人设）

    private var styleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("回复风格")
            HStack(spacing: 10) {
                styleOption("微信短句", value: "chat", hint: "一行一句，不写动作括号")
                styleOption("括号叙事", value: "narrative", hint: "括号写动作心理")
            }
            Text(outputStyle == "narrative"
                 ? "当前：括号里写动作和心理，括号外说话。"
                 : "当前：像微信一样一行一句，只写说出口的话。")
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
        }
        .padding(16)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    private func styleOption(_ title: String, value: String, hint: String) -> some View {
        let on = outputStyle == value
        return Button {
            outputStyle = value
            UserDefaults.standard.set(value, forKey: styleKey)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? AE.accent : AE.textPrimary)
                Text(hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(on ? AE.accent.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(on ? AE.accent : AE.textSecondary.opacity(0.25), lineWidth: on ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 危险操作卡

    private var dangerCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { showClearConfirm = true } label: {
                HStack {
                    Image(systemName: "trash")
                        .font(.system(size: 14))
                    Text("清空聊天记录")
                        .font(.system(size: 14.5, weight: .medium))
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

    private func sectionTitle(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(AE.textSecondary)
    }

    // MARK: - 模型选择 sheet

    @ViewBuilder
    private var modelSheet: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 12) {
                HStack {
                    Text("选择模型")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                    Spacer()
                    Button("完成") { showModelSheet = false }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
                .padding(.horizontal, 20).padding(.top, 16)

                if modelLoading {
                    Spacer(); ProgressView()
                    Text("正在获取模型…").font(.system(size: 12)).foregroundStyle(AE.textSecondary)
                    Spacer()
                } else if !modelError.isEmpty && modelList.isEmpty {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 30)).foregroundStyle(AE.textSecondary)
                        Text(modelError)
                            .font(.system(size: 13)).foregroundStyle(AE.textSecondary)
                            .multilineTextAlignment(.center).padding(.horizontal, 30)
                        Button { Task { await loadModels() } } label: {
                            Text("重试").font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 26).padding(.vertical, 9)
                                .background(AE.accentDeep, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                } else {
                    ScrollView {
                        VStack(spacing: 8) {
                            // 按 billing 分组（有 billing 才分组，否则平铺）
                            // 2026-11-25：`per_token` 组内按单价**升序**（便宜的在上面），
                            // 用户一眼能看到同组价差（0.9 vs 3.18 vs 7.27）。
                            // 未知价（0，老服务端）排到最后 —— 不能让它冒充「最便宜」。
                            let perToken = modelList
                                .filter { $0.billing == "per_token" }
                                .sorted { a, b in
                                    let ka = a.estPointsPerMsg > 0 ? a.estPointsPerMsg : Double.greatestFiniteMagnitude
                                    let kb = b.estPointsPerMsg > 0 ? b.estPointsPerMsg : Double.greatestFiniteMagnitude
                                    return ka < kb
                                }
                            // `per_call` 组保持服务端顺序，**不重排**：
                            // 这组只有两三档，服务端已经按产品意图排好（deepseek-web 在最前）。
                            let perCall = modelList.filter { $0.billing == "per_call" }
                            let others = modelList.filter { $0.billing != "per_token" && $0.billing != "per_call" }

                            if !perToken.isEmpty {
                                groupHeader("按量计费")
                                ForEach(perToken) { modelRow($0) }
                            }
                            if !perCall.isEmpty {
                                groupHeader("按次计费")
                                ForEach(perCall) { modelRow($0) }
                            }
                            if !others.isEmpty {
                                if !perToken.isEmpty || !perCall.isEmpty { groupHeader("其它") }
                                ForEach(others) { modelRow($0) }
                            }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 16)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .glassSheetBackground()
    }

    private func groupHeader(_ s: String) -> some View {
        HStack {
            Text(s)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
            Spacer()
        }
        .padding(.top, 6).padding(.horizontal, 4)
    }

    @ViewBuilder
    private func modelRow(_ m: APIClient.LLMModel) -> some View {
        let isOn = (m.id == effectiveModelID)
        Button { selectModel(m.id) } label: {
            HStack(alignment: .top, spacing: 10) {
                ModelBrandIcon(modelID: m.id)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    // 窄屏：胶囊挤不下就换行，不让名字被压成一条线。
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(m.label.isEmpty ? m.id : m.label)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            if let h = statusByModel[statusKeyFor(m.id)] {
                                Text(h.live.text)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(h.live.color)
                                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                                    .background(h.live.color.opacity(0.14), in: Capsule())
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.label.isEmpty ? m.id : m.label)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                                .lineLimit(1)
                            if let h = statusByModel[statusKeyFor(m.id)] {
                                Text(h.live.text)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(h.live.color)
                                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                                    .background(h.live.color.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        if !m.note.isEmpty {
                            Text(m.note)
                                .font(.system(size: 10.5))
                                .foregroundStyle(AE.textSecondary)
                                .lineLimit(1)
                        }
                        // 计费方式 + 单价（2026-11-25）：同组价差最大 72 倍，
                        // 点选之前必须能看见「这条消息大概扣多少墨点」，
                        // 否则用户聊两句发现额度掉一大块，观感就是「有毒」。
                        // 2.9：计费方式必须有明确标识，不能只写价格让用户猜。
                        if !m.billingText.isEmpty {
                            HStack(spacing: 2) {
                                Image(systemName: m.billing == "per_call" ? "ticket.fill" : "dot.radiowaves.left.and.right")
                                Text(m.billingText)
                            }
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(m.billing == "per_call" ? AE.brandPurple : AE.accent)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(
                                (m.billing == "per_call" ? AE.brandLilac : AE.accentSoft),
                                in: Capsule()
                            )
                            .lineLimit(1)
                        }
                        if !m.priceText.isEmpty {
                            Text(m.priceText)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(m.isPricey ? AE.memberBadge : AE.accent)
                                .lineLimit(1)
                        }
                    }

                    // 2.8：History 竖条 + 探测元信息。无数据时只写灰字，不画假绿。
                    if let h = statusByModel[statusKeyFor(m.id)] {
                        historyBlock(h)
                    }
                }
                Spacer(minLength: 0)
                if isOn {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(AE.accent)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            // 2026-12-11：这一块在 ScrollView 里一次铺十几个模型。
            // 每行都用 `.thin` 材质会让系统对整行做实时背景模糊，滚动时是主要掉帧来源。
            // 状态胶囊和整卡底色已经足够区分选中态，这里换成纯色填充 + 描边。
            .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isOn ? AE.brandPurple : AE.textSecondary.opacity(0.18),
                            lineWidth: isOn ? 1.6 : 0.8)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 历史竖条（本文件内实现，不跨文件引用）

    /// 12pt 高竖条：绿=通过、红=失败，宽度按可用宽度自适应铺满。
    /// 用 GeometryReader 而不是固定宽度，卡片在 iPad / 分屏下也能铺满。
    private func historyBars(_ bars: [Bool]) -> some View {
        // 2026-12-11：最多画 48 根。更密的桶肉眼分辨不出来，却要多画上百个圆角矩形，
        // 在滚动列表里是实打实的掉帧来源。
        let shown = Array(bars.prefix(48))
        GeometryReader { geo in
            let usable = max(geo.size.width, 1)
            let count = max(shown.count, 1)
            let gap: CGFloat = shown.count > 32 ? 1 : 2
            let width = max(1, (usable - gap * CGFloat(count - 1)) / CGFloat(count))
            HStack(spacing: gap) {
                ForEach(Array(shown.enumerated()), id: \.offset) { pair in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(pair.element
                              ? Color.adaptive(dark: Color.hex(0x6FCF97), light: Color.hex(0x1E7A4E))
                              : Color.adaptive(dark: Color.hex(0xF08A84), light: Color.hex(0xC0392B)))
                        .frame(width: width, height: 12)
                }
            }
            .frame(width: usable, alignment: .leading)
        }
        .frame(height: 12)
    }

    private func historyBlock(_ h: ModelHealth) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if h.bars.isEmpty {
                Text("暂无探测数据")
                    .font(.system(size: 10))
                    .foregroundStyle(AE.textSecondary)
            } else {
                historyBars(h.bars)
                HStack(spacing: 6) {
                    Text(h.rangeLabel)
                    if h.coverageMinutes > 0 {
                        Text("覆盖 \(h.coverageMinutes) 分钟")
                    }
                    if let avg = h.avgLatency {
                        Text("平均响应 \(String(format: "%.1f", avg)) 秒")
                    }
                    if !h.officialDetail.isEmpty {
                        Text(h.officialDetail)
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 9.5))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }
        }
        .padding(.top, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 数据

    @MainActor
    private func loadModels(force: Bool = false) async {
        // 2026-12-11：模型清单 5 分钟内直接用缓存，选择列表第一帧就有内容，
        // 不再每次打开 sheet 都同步等网络；过期缓存先画出来，后台再刷新。
        if !force, let cached = ModelStatusCache.cachedModels() {
            modelDefaultID = cached.defaultID
            modelList = cached.models
            modelLoading = false
            return
        }
        if let stale = ModelStatusCache.staleModels() {
            modelDefaultID = stale.defaultID
            modelList = stale.models
        }
        modelLoading = true
        modelError = ""
        do {
            let list = try await APIClient.llmModels()
            modelDefaultID = list.defaultID
            modelList = list.models
            ModelStatusCache.saveModels(list)
            if modelList.isEmpty { modelError = "服务端暂未下发可用模型" }
        } catch {
            modelError = modelList.isEmpty
                ? "模型列表获取失败：\(error.localizedDescription)" : ""
        }
        modelLoading = false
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
        let name = modelList.first(where: { $0.id == id })?.label ?? id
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
}

/// 大厂模型 logo（SwiftUI 矢量自绘，28×28 圆角 8）。
/// 用户要求「搬运那些大厂的头像」但没有网络图片资源，这里用近似标志：
/// deepseek → 深蓝底白鲸鱼；gemini → 蓝紫渐变白四角星；claude → 橙棕底白星芒；
/// 其它（codex 等）→ 中性灰底 sparkles。按 id 前缀匹配。
struct ModelBrandIcon: View {
    let modelID: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(brand.background)
            brand.glyph
                .foregroundStyle(.white)
        }
        .frame(width: 28, height: 28)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private enum Brand { case deepseek, gemini, claude, generic }

    private var brand: (background: AnyShapeStyle, glyph: AnyView) {
        let id = modelID.lowercased()
        if id.hasPrefix("deepseek") {
            return (
                AnyShapeStyle(Color.hex(0x4D6BFE)),
                AnyView(WhaleGlyph().frame(width: 18, height: 18))
            )
        }
        if id.hasPrefix("gemini") {
            return (
                AnyShapeStyle(LinearGradient(colors: [Color.hex(0x4E7BFF), Color.hex(0x9B72FF)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)),
                AnyView(FourPointStar().frame(width: 16, height: 16))
            )
        }
        if id.hasPrefix("claude") {
            return (
                AnyShapeStyle(Color.hex(0xD97757)),
                AnyView(StarBurst().frame(width: 17, height: 17))
            )
        }
        return (
            AnyShapeStyle(Color.hex(0x8A8F99)),
            AnyView(Image(systemName: "sparkles").font(.system(size: 14, weight: .semibold)))
        )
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
