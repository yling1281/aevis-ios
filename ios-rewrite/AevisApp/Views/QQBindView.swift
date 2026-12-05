import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// QQ 接入（2026-11-28 第三次口径：机器人是用户在 QQ 开放平台自己注册的，我们只提供通道）。
///
/// 用户原话：「QQ 机器人不应该是他们注册的吗，我们只是提供一个接口；
///            QQ 群不是有链接吗」——
///
///   1. 二维码内容是 QQ 开放平台的机器人入口（q.qq.com），不代注册；
///   2. 用户扫码后在 QQ 里创建/选择属于他自己的机器人；
///   3. 页面直接给出这个机器人的 AppID / AppSecret，复制回 App 填；
///   4. 服务端只做三件事：校验凭据、起一条连接、转发消息并按账号扣墨点。
///
/// 群聊不做群管理，只给一条邀请链接直接进群。
/// 一个账号只能绑一个机器人；换绑要先解绑。
struct QQBindView: View {
    @EnvironmentObject private var session: Session

    private static let stageScan = 0
    private static let stageCred = 1
    private static let stageBound = 2

    @State private var enabled = true
    @State private var stage = 0

    @State private var officialURL = ""
    @State private var officialQR: UIImage?
    @State private var qqGroup = ""

    @State private var appid = ""
    @State private var botName = ""
    @State private var linkState = ""

    @State private var appidIn = ""
    @State private var secretIn = ""
    @State private var showSecret = false

    @State private var busy = false
    @State private var err = ""

    @State private var personas: [Persona] = []
    @State private var persona = ""
    @State private var stateTask: Task<Void, Never>?

    /// 「在 QQ 里用这个人设回消息」的开关（2026-12-03）。
    /// 初值由服务端状态里的 `persona` 推导（非空 = 开）；切换后走现有 `bind/start`
    /// 的 persona 参数同步，不新增接口。
    @State private var chatEnabled = true
    /// 解除绑定的二次确认（危险操作，不允许一点就走）
    @State private var showUnbindConfirm = false

    /// 选择器（人设 / 模型）：用一个 `.sheet(item:)` 承载两种弹窗。
    /// 不在同一个视图上挂两个 `.sheet` —— SwiftUI 在部分版本会让后一个顶掉前一个。
    private enum QQPicker: String, Identifiable {
        case persona, model
        var id: String { rawValue }
    }
    @State private var picker: QQPicker?

    /// QQ 回复用哪个模型（2026-12-03 用户要求「这一页要能选模型」）。
    /// 与聊天页同一个模型列表（`/v1/llm/models`），但存**独立的 key**：
    /// QQ 里用的模型不该和 App 内聊天互相覆盖。
    @AppStorage("qqModel") private var qqModel: String = ""
    @State private var models: [APIClient.LLMModel] = []
    @State private var modelsLoading = false
    /// 绑定页里的机器人 QQ（`/v1/qqbot/model` 的 account 参数）
    @State private var botAccount = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !enabled {
                    emptyCard("QQ 接入暂未开放", "后台打开开关后这里就能用")
                } else if stage == Self.stageBound {
                    // 2026-12-03 用户给了参考图：绑定完之后不该还是「一张卡 + 一个按钮」，
                    // 要按「接入 / 聊天 / 人设 / 机器人 / 解绑」分组。
                    boundSections
                } else {
                    stepBar
                    Text("机器人是你在 QQ 开放平台自己注册的，Aevis 只提供一条通道：帮你连上、帮你回消息、按你的账号扣墨点。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                    mainCard
                    if !err.isEmpty {
                        Text(err).font(.system(size: 12.5)).foregroundStyle(.red)
                            .padding(.horizontal, 4)
                    }
                    actionButton
                    personaSection
                    if !qqGroup.isEmpty { groupRow }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("QQ 接入")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .task { await load() }
        .onDisappear { stateTask?.cancel() }
        // 2026-12-03 用户：「点击 QQ 接入下面那个 Doc 栏居然还在，这不是一个单独的吗」——
        // 这一页是从设置页 push 进来的二级页，底部 TabBar 必须收起（与更新日志等页同一写法）。
        .toolbar(.hidden, for: .tabBar)
        .sheet(item: $picker) { kind in
            switch kind {
            case .persona: personaPickerSheet
            case .model: modelPickerSheet
            }
        }
        .alert("解除绑定？", isPresented: $showUnbindConfirm) {
            Button("取消", role: .cancel) {}
            Button("解除绑定", role: .destructive) { Task { await doUnbind() } }
        } message: {
            Text("解除后 QQ 里就不能再用这个机器人回消息了，重新绑定要再填一次 AppID / AppSecret。")
        }
    }

    // MARK: - 已绑定：分组列表（2026-12-03 重做）

    @ViewBuilder
    private var boundSections: some View {
        // 保存失败之类的即时提示（2.5 秒自动消失）
        if !err.isEmpty {
            Text(err)
                .font(.system(size: 12.5))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }

        // ---- QQ 接入 ----
        groupTitle("QQ 接入")
        card {
            HStack(spacing: 12) {
                // QQ 头像：服务端没给图片就退化成品牌色首字，绝不空白
                Circle()
                    .fill(AE.accent.opacity(0.15))
                    .frame(width: 42, height: 42)
                    .overlay(
                        Text(String((botName.isEmpty ? "Q" : botName).prefix(1)))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(AE.accent)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(botName.isEmpty ? "QQ 机器人" : botName)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(appid.isEmpty ? "已绑定" : "AppID \(appid)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(linkBadgeText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(linkColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(linkColor.opacity(0.12), in: Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }

        // ---- 聊天 ----
        groupTitle("聊天")
        card {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(AE.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("在 QQ 里用这个人设回消息")
                        .font(.system(size: 13.5))
                        .foregroundStyle(AE.textPrimary)
                    Text(chatEnabled ? "开 · 回复时会带上人设" : "关 · 只做普通对话")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $chatEnabled)
                    .labelsHidden()
                    .tint(AE.accent)
                    .onChange(of: chatEnabled) { _ in Task { await applyChatToggle() } }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }

        // ---- 人设 ----
        // 2026-12-03 用户要求：这里的「人设」行要能**切换已有人设**，
        // 不要直接进「创建人设」。创建走人设广场/我的人设那条路，
        // 而且创建完还要单独决定要不要提交到广场 —— 两条路径不能混在一个按钮里。
        groupTitle("人设")
        card {
            Button {
                picker = .persona
            } label: {
                HStack(spacing: 12) {
                    personaAvatar(boundPersona)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(boundPersona?.name ?? "还没有选择人设")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        Text(personas.isEmpty
                             ? "还没有人设，先去「人设广场」创建"
                             : "点这里切换 QQ 里用的人设")
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(personas.isEmpty)
        }

        // ---- 模型 ----
        // 和聊天页同一个模型列表（`/v1/llm/models`），选择存在 `qqModel`。
        groupTitle("模型")
        card {
            Button {
                picker = .model
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "cpu")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.accent)
                        .frame(width: 38, height: 38)
                        .background(AE.accent.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(currentModelLabel)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        Text("QQ 里回复用这个模型")
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if modelsLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AE.textSecondary.opacity(0.7))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        // ---- 机器人 ----
        groupTitle("机器人")
        card {
            infoRow("机器人账号",
                    botName.isEmpty ? "—" : (appid.isEmpty ? botName : "\(botName) · \(appid)"))
            divider
            infoRow("连接状态", linkText)
            divider
            Button {
                // 换绑 = 回到填密钥那一步，不动已有绑定
                stage = Self.stageCred
                appidIn = ""
                secretIn = ""
                err = ""
            } label: {
                HStack {
                    Text("换绑机器人")
                        .font(.system(size: 13.5))
                        .foregroundStyle(AE.accent)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                }
                .padding(.horizontal, 14)
                .frame(height: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        if !qqGroup.isEmpty { groupRow }

        // ---- 唯一的危险操作 ----
        Button {
            showUnbindConfirm = true
        } label: {
            Text("解除绑定")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.hex(0xE5484D))
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(AE.card)
                .clipShape(RoundedRectangle(cornerRadius: AE.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .padding(.top, 4)
    }

    private var linkBadgeText: String {
        switch linkState {
        case "online": return "已连接"
        case "error": return "连接异常"
        default: return "连接中"
        }
    }

    /// 当前绑定的人设（`persona` 存的是 id）
    private var boundPersona: Persona? {
        personas.first(where: { $0.id == persona })
    }

    @ViewBuilder
    private func personaAvatar(_ p: Persona?) -> some View {
        let url = (p?.avatar).flatMap { APIClient.mediaURL($0) }
        if let url {
            CachedRemoteImage(url: url, scope: "qqpersona:\(p?.id ?? "")") {
                Circle().fill(AE.accent.opacity(0.15))
            }
            .frame(width: 38, height: 38)
            .clipShape(Circle())
        } else {
            Circle()
                .fill(AE.accent.opacity(0.15))
                .frame(width: 38, height: 38)
                .overlay(
                    Text(String((p?.name ?? "?").prefix(1)))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AE.accent)
                )
        }
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(spacing: 12) {
            Text(k)
                .font(.system(size: 13.5))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 8)
            Text(v)
                .font(.system(size: 13.5))
                .foregroundStyle(AE.textPrimary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.12))
            .frame(height: 0.7)
            .padding(.leading, 14)
    }

    private func groupTitle(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(AE.textSecondary)
            .padding(.leading, 4)
            .padding(.top, 2)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AE.card)
            .clipShape(RoundedRectangle(cornerRadius: AE.cardRadius, style: .continuous))
    }

    /// 开关变化 → 用现有 `bind/start` 的 persona 参数同步（不新增接口）。
    /// 关掉时传空串，服务端就会按"不带人设"处理。
    private func applyChatToggle() async {
        guard let token = session.token, !token.isEmpty else { return }
        let want = chatEnabled ? persona : ""
        _ = try? await APIClient.request(
            "/v1/qqbot/bind/start", method: "POST",
            body: ["persona": want], token: token)
    }

    // MARK: - 选择器（人设 / 模型）

    private var currentModelLabel: String {
        if let m = models.first(where: { $0.id == qqModel }) { return m.label }
        return qqModel.isEmpty ? "跟随服务器默认" : qqModel
    }

    /// 人设切换弹窗：**只切换已有的人设**，不在这里创建。
    /// 创建走「人设广场 / 我的人设」，那条路才有「创建后是否提交广场」的分叉。
    private var personaPickerSheet: some View {
        NavigationStack {
            List {
                ForEach(personas) { p in
                    Button {
                        persona = p.id
                        picker = nil
                        Task { await applyPersona() }
                    } label: {
                        HStack(spacing: 12) {
                            personaAvatar(p)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(AE.textPrimary)
                                if !p.tagline.isEmpty {
                                    Text(p.tagline)
                                        .font(.system(size: 11))
                                        .foregroundStyle(AE.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            if p.id == persona {
                                Image(systemName: "checkmark").foregroundStyle(AE.accent)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("切换人设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { picker = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var modelPickerSheet: some View {
        NavigationStack {
            List {
                if modelsLoading && models.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在拉取模型列表…").font(.system(size: 13))
                    }
                }
                ForEach(models) { m in
                    Button {
                        qqModel = m.id
                        picker = nil
                        Task { await applyModel() }
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.label)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(AE.textPrimary)
                                if !m.note.isEmpty {
                                    Text(m.note)
                                        .font(.system(size: 11))
                                        .foregroundStyle(AE.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            if m.id == qqModel {
                                Image(systemName: "checkmark").foregroundStyle(AE.accent)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                if models.isEmpty && !modelsLoading {
                    Text("服务器没有下发模型列表")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { picker = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task { await loadModels() }
    }

    private func loadModels() async {
        guard models.isEmpty else { return }
        modelsLoading = true
        defer { modelsLoading = false }
        if let list = try? await APIClient.llmModels() {
            models = list.models
            if qqModel.isEmpty { qqModel = list.defaultID }
        }
    }

    /// 人设切换：借现有 `bind/start` 的 `persona` 参数同步（不新增接口）。
    private func applyPersona() async {
        guard let token = session.token, !token.isEmpty else { return }
        _ = try? await APIClient.request(
            "/v1/qqbot/bind/start", method: "POST",
            body: ["persona": persona], token: token)
    }

    /// 模型切换：后端目前**没有**「单独改 QQ 机器人模型」的接口，
    /// 这里把选择塞进现有 `bind/start` 的 body（多一个 `model` 字段，旧后端会忽略），
    /// 同时落到本地 `qqModel`，换绑时也会带上去。
    /// ⚠️ 要让「选完立刻对 QQ 回复生效」，需要后端加一个能持久化 model 的接口。
    /// 模型切换（2026-12-03 接口已上线）：
    /// `POST /v1/qqbot/model`，body `{"account": <机器人QQ>, "model": <id>}`；
    /// `model: ""` = 恢复默认。
    ///
    /// 本地 `@AppStorage("qqModel")` **先记住**（离线也能选），接口失败只提示，不回滚选择 ——
    /// 用户选了就该看到选中态，网络问题不该让他反复点。
    private func applyModel() async {
        guard let token = session.token, !token.isEmpty else { return }
        guard !botAccount.isEmpty else {
            err = "没取到机器人 QQ，模型只在本地生效"
            clearErrLater()
            return
        }
        do {
            let json = try await APIClient.request(
                "/v1/qqbot/model", method: "POST",
                body: ["account": botAccount, "model": qqModel], token: token)
            let code = (json["code"] as? NSNumber)?.intValue ?? 0
            if code != 0 && code != 200 {
                err = (json["msg"] as? String) ?? "保存失败"
                clearErrLater()
            }
        } catch {
            err = "保存失败：\(error.localizedDescription)"
            clearErrLater()
        }
    }

    private func clearErrLater() {
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            await MainActor.run { if !err.isEmpty { err = "" } }
        }
    }

    // MARK: - 步骤条

    private var stepBar: some View {
        let labels = ["扫码", "填密钥", "完成"]
        return HStack(spacing: 6) {
            ForEach(Array(labels.enumerated()), id: \.offset) { i, t in
                let done = stage > i
                let cur = stage == i
                ZStack {
                    Circle()
                        .fill(done ? AE.accentDeep
                              : (cur ? AE.accent.opacity(0.18) : AE.textSecondary.opacity(0.12)))
                        .frame(width: 18, height: 18)
                    Text(done ? "✓" : "\(i + 1)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(done ? .white
                                         : (cur ? AE.accent : AE.textSecondary.opacity(0.7)))
                }
                Text(t)
                    .font(.system(size: 11))
                    .foregroundStyle(cur ? AE.accent : AE.textSecondary.opacity(done ? 0.85 : 0.6))
                if i < labels.count - 1 {
                    Rectangle()
                        .fill(AE.textSecondary.opacity(0.18))
                        .frame(height: 1)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: - 主卡

    private var mainCard: some View {
        VStack(spacing: 10) {
            if stage == Self.stageScan {
                Text("第 1 步 · 用手机 QQ 扫这个码")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("在 QQ 里创建或选择你自己的机器人（注册在 QQ 那边，不是我们替你建）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)

                if let img = officialQR {
                    Image(uiImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 190, height: 190)
                        .padding(10)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    ProgressView().frame(height: 190)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("1. 手机 QQ 扫码，进 QQ 开放平台的机器人页")
                    Text("2. 在 QQ 里点「创建机器人」，或用你已经有的那个")
                    Text("3. 复制页面上这个机器人的 AppID 和 AppSecret")
                    Text("4. 回来点「我复制好了」，填进来就绑上了")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            } else if stage == Self.stageCred {
                Text("第 2 步 · 填你自己机器人的凭据")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("在开放平台那个机器人的「开发设置」里能看到")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)

                VStack(alignment: .leading, spacing: 10) {
                    field("AppID", text: $appidIn, placeholder: "纯数字，例如 1905697056", numeric: true)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("AppSecret")
                                .font(.system(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                            Spacer()
                            Button(showSecret ? "隐藏" : "显示") { showSecret.toggle() }
                                .font(.system(size: 11.5))
                                .foregroundStyle(AE.accent)
                        }
                        Group {
                            if showSecret {
                                TextField("32 位字符串", text: $secretIn)
                            } else {
                                SecureField("32 位字符串", text: $secretIn)
                            }
                        }
                        .font(.system(size: 13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(AE.textSecondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    Text("密钥只存服务端、只写不读，后台和 App 都不会回显")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                }
                .padding(.top, 4)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color.hex(0x34C759))
                Text("已绑定你的机器人")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AE.accent)
                if !botName.isEmpty {
                    Text(botName)
                        .font(.system(size: 12.5))
                        .foregroundStyle(AE.textSecondary)
                }
                if !appid.isEmpty {
                    Text("AppID \(appid)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary.opacity(0.8))
                }
                Text(linkText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(linkColor)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 16)
        .background(AE.card)
        .clipShape(RoundedRectangle(cornerRadius: AE.cardRadius, style: .continuous))
    }

    private func field(_ label: String, text: Binding<String>,
                       placeholder: String, numeric: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
            TextField(placeholder, text: text)
                .font(.system(size: 13))
                .keyboardType(numeric ? .numberPad : .default)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(AE.textSecondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var linkText: String {
        switch linkState {
        case "online": return "连接正常，可以在 QQ 里直接聊"
        case "error": return "连接异常，检查密钥或开放平台 IP 白名单"
        case "pending", "": return "正在连接…"
        default: return linkState
        }
    }

    private var linkColor: Color {
        switch linkState {
        case "online": return Color.hex(0x34C759)
        case "error": return .red
        default: return AE.textSecondary
        }
    }

    private func emptyCard(_ title: String, _ sub: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: 14)).foregroundStyle(AE.textPrimary)
            Text(sub).font(.system(size: 12)).foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .background(AE.card)
        .clipShape(RoundedRectangle(cornerRadius: AE.cardRadius, style: .continuous))
    }

    // MARK: - 主按钮

    private var canGo: Bool {
        if busy { return false }
        if stage == Self.stageCred { return appidIn.count >= 5 && secretIn.count >= 16 }
        return true
    }

    private var actionButton: some View {
        Button {
            Task { await primaryAction() }
        } label: {
            Text(busy ? "请稍候…"
                 : (stage == Self.stageScan ? "我复制好了，去填"
                    : (stage == Self.stageCred ? "绑定这个机器人" : "换绑机器人")))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(canGo ? Color.white : AE.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(canGo ? AE.accentDeep : AE.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canGo)
    }

    private var personaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("QQ 里用哪个人设回你")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textSecondary)
            if personas.isEmpty {
                Text("还没有人设，先去通讯录加一个")
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary.opacity(0.8))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(personas.prefix(20)) { p in
                            let on = p.id == persona
                            Button { persona = p.id } label: {
                                VStack(spacing: 4) {
                                    Circle()
                                        .fill(AE.accent.opacity(0.15))
                                        .frame(width: 44, height: 44)
                                        .overlay(
                                            Text(String(p.name.prefix(1)))
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(AE.accent)
                                        )
                                        .overlay(Circle().stroke(on ? AE.accent : .clear, lineWidth: 2))
                                    Text(p.name)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(on ? AE.accent : AE.textSecondary)
                                        .lineLimit(1)
                                        .frame(maxWidth: 56)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(.top, 2)
    }

    /// 群入口：后台只配一条邀请链接（或群号），点一下直接进群，不做群管理。
    private var groupURL: URL? {
        let s = qqGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.lowercased().hasPrefix("http") { return URL(string: s) }
        if s.allSatisfy({ $0.isNumber }) {
            return URL(string: "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=\(s)&card_type=group&source=qrcode")
        }
        return nil
    }

    private var groupRow: some View {
        Group {
            if let u = groupURL {
                Link(destination: u) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.3.fill").font(.system(size: 13))
                        Text("进 QQ 群").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .foregroundStyle(AE.accent)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(AE.card)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var unbindRow: some View {
        Button {
            Task { await doUnbind() }
        } label: {
            Text("解除绑定")
                .font(.system(size: 13))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 动作

    private func primaryAction() async {
        switch stage {
        case Self.stageBound:
            await doUnbind()
        case Self.stageScan:
            err = ""
            stage = Self.stageCred
            if officialURL.isEmpty { await loadEntry() }
        default:
            await bindCred()
        }
    }

    private func load() async {
        guard let token = session.token, !token.isEmpty else {
            err = "未登录"
            return
        }
        if let j = try? await APIClient.request("/v1/qqbot/status", token: token),
           let d = j["data"] as? [String: Any] {
            enabled = (d["enabled"] as? Bool) ?? true
            officialURL = (d["official_url"] as? String) ?? ""
            appid = (d["appid"] as? String) ?? ""
            botName = (d["bot_name"] as? String) ?? ""
            linkState = (d["state"] as? String) ?? ""
            botAccount = (d["bot_account"] as? String)
                ?? (d["qq"] as? String)
                ?? (d["uin"] as? String) ?? ""
            persona = (d["persona"] as? String) ?? ""
            qqGroup = (d["qq_group"] as? String) ?? ""
            if qqGroup.isEmpty { qqGroup = (d["join_url"] as? String) ?? "" }
            let mine = (d["bound_mine"] as? Bool) ?? false
            let bound = (d["bound"] as? Bool) ?? false
            stage = (mine || (bound && !appid.isEmpty)) ? Self.stageBound : Self.stageScan
            // 服务端没给 persona = 没开"带人设回消息"，开关照实反映，不要猜成开
            chatEnabled = !persona.isEmpty
            // 服务端如果回了 model 就以它为准（覆盖本地缓存）
            if let m = d["model"] as? String, !m.isEmpty { qqModel = m }
        }
        if let list = try? await APIClient.myPersonas(token: token, email: session.email) {
            personas = list
            // 只有「还没绑定」时才默认选第一个（填密钥那步要带 persona）。
            // 已绑定时服务端没配人设就是没配，不能拿列表第一条冒名顶替。
            if persona.isEmpty, stage != Self.stageBound, let f = list.first { persona = f.id }
        }
        // 模型列表只有已绑定时才用得上（绑定前那一步没有选模型的入口）
        if stage == Self.stageBound { await loadModels() }
        if stage != Self.stageBound && enabled {
            await loadEntry()
        }
        if stage == Self.stageBound { startStatePolling() }
    }

    /// 拿官方扫码入口（内容就是 q.qq.com 的 OpenClaw 页面），本地画二维码。
    private func loadEntry() async {
        guard let token = session.token else { return }
        if officialURL.isEmpty {
            if let j = try? await APIClient.request("/v1/qqbot/bind/start", method: "POST",
                                                    body: ["persona": persona], token: token),
               let d = j["data"] as? [String: Any] {
                officialURL = (d["official_url"] as? String) ?? (d["url"] as? String) ?? ""
            }
        }
        if officialURL.isEmpty {
            officialURL = "https://q.qq.com/qqbot/openclaw/login.html"
        }
        officialQR = makeQR(officialURL)
    }

    private func bindCred() async {
        guard let token = session.token else { return }
        busy = true
        err = ""
        let body: [String: Any] = [
            "appid": appidIn.trimmingCharacters(in: .whitespacesAndNewlines),
            "secret": secretIn.trimmingCharacters(in: .whitespacesAndNewlines),
            "persona": persona
        ]
        let j = try? await APIClient.request("/v1/qqbot/bind/cred", method: "POST",
                                             body: body, token: token)
        busy = false
        if let j, (j["code"] as? Int ?? 1) == 0, let d = j["data"] as? [String: Any] {
            appid = (d["appid"] as? String) ?? appidIn
            botName = (d["bot_name"] as? String) ?? ""
            linkState = (d["state"] as? String) ?? "pending"
            secretIn = ""
            stage = Self.stageBound
            startStatePolling()
        } else {
            err = errorText(j) ?? "绑定失败，检查 AppID / AppSecret"
        }
    }

    /// 绑完等服务端把连接建起来：pending → online / error。
    private func startStatePolling() {
        stateTask?.cancel()
        guard let token = session.token else { return }
        stateTask = Task {
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { return }
                guard let j = try? await APIClient.request("/v1/qqbot/status", token: token),
                      let d = j["data"] as? [String: Any] else { continue }
                let st = (d["state"] as? String) ?? ""
                await MainActor.run {
                    linkState = st
                    botName = (d["bot_name"] as? String) ?? botName
                }
                if st == "online" || st == "error" { return }
            }
        }
    }

    private func doUnbind() async {
        guard let token = session.token else { return }
        busy = true
        _ = try? await APIClient.request("/v1/qqbot/unbind", method: "POST",
                                         body: [:], token: token)
        busy = false
        stateTask?.cancel()
        stage = Self.stageScan
        appid = ""
        botName = ""
        linkState = ""
        appidIn = ""
        secretIn = ""
        err = ""
    }

    // MARK: - 工具

    private func errorText(_ j: [String: Any]?) -> String? {
        guard let j else { return nil }
        let m = (j["msg"] as? String) ?? ""
        return m.isEmpty ? nil : m
    }

    private func makeQR(_ text: String) -> UIImage? {
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
