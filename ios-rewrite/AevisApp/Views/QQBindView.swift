import SwiftUI
import UIKit

/// QQ 接入（2026-12-11 整页重写：官方扫码 → 在 QQ 里给机器人发 6 位验证码 → 自动绑定）。
///
/// 旧的三步手工流（扫码 → 自己去开放平台建机器人 → 填 AppID / AppSecret）**整段删掉**，
/// 服务端也不再接受客户端提交密钥（`/v1/qqbot/bind/cred` 不再从这里调）。
///
/// 未绑定：
///   `POST /v1/qqbot/bind/start` 拿 `code / qr / expire / bot_uin`，
///   二维码直接显示服务端 PNG（`/v1/qqbot/qr?c=code`，客户端不再自己画码），
///   然后 `.task(id: code)` 每 2 秒轮询 `/v1/qqbot/bind/poll?code=`，`done` 即切成已绑定。
///
/// 已绑定：机器人卡 + 两组列表（聊天 5 行 / 机器人 2 行），
/// 所有值来自 `/v1/qqbot/status`，模型写到 `/v1/qqbot/model`，解绑走 `/v1/qqbot/unbind`。
///
/// 「可用工具」的 10 个开关**先只存本机**（`UserDefaults`，key `aevis.qq.tools.<account>` 存 JSON），
/// 服务端工具接口上线后再接；用户明确砍掉的能力（画图 / 语音回复 / 资源库 / 动态 / 发红包 / 送礼物）这里不出现。
struct QQBindView: View {
    @EnvironmentObject private var session: Session

    // MARK: - 服务端状态

    @State private var enabled = true
    @State private var bound = false
    @State private var botUin = ""
    @State private var botName = ""
    @State private var appid = ""
    @State private var linkState = ""

    // MARK: - 未绑定：扫码 + 验证码

    @State private var code = ""
    @State private var qrURL: URL?
    /// 二维码「重新加载」计数：只用来改 `CachedRemoteImage` 的 scope，强制再拉一次图。
    @State private var qrRetry = 0
    @State private var expireSeconds = 600
    @State private var starting = false
    /// 页面生命周期内要过几次码（防止 4004 与刷新状态互相弹回）
    @State private var startAttempts = 0
    /// 验证码过期的一句话提示（轮询里给，不当作请求错误）
    @State private var expiredTip = ""

    // MARK: - 已绑定：人设 / 模型

    @State private var persona = ""
    @State private var personas: [Persona] = []
    @State private var models: [APIClient.LLMModel] = []
    @State private var modelsLoading = false
    /// QQ 回复用哪个模型（和 App 内聊天分开存，互不覆盖）。
    @AppStorage("qqModel") private var qqModel: String = ""
    /// 人设切换：未绑定随 `bind/start` 提交；已绑定走 `/v1/qqbot/persona` 立即生效。

    /// 工具本地开关（表情包也在这里，`sticker` 一个 key 两处共用，不会出现两个开关打架）
    @State private var tools: [String: Bool] = [:]

    // MARK: - 页面态

    @State private var busy = false
    @State private var err = ""
    @State private var notice = ""
    @State private var showUnbindConfirm = false
    @State private var stateTask: Task<Void, Never>?

    private enum Popup: String, Identifiable {
        case persona, model, toolset, sticker
        var id: String { rawValue }
    }
    @State private var popup: Popup?

    /// 说明型弹窗（不是假跳转：点开就一句话讲清，不假装能进某个页面）
    private struct Note: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }
    @State private var note: Note?

    // MARK: - body

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: AE.groupGap) {
                if !enabled {
                    emptyCard("QQ 接入暂未开放", "后台打开开关后这里就能用")
                } else if bound {
                    boundContent
                } else {
                    scanContent
                }

                if !err.isEmpty {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(LK.bad)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                }
                if !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        .background(Color.clear)
        .navigationTitle("QQ 接入")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .toolbar(.hidden, for: .tabBar)
        .task { await loadStatus() }
        .task(id: code) { await pollLoop() }
        .onDisappear { stateTask?.cancel() }
        .sheet(item: $popup) { kind in
            switch kind {
            case .persona: personaSheet
            case .model:   modelSheet
            case .toolset: toolsetSheet
            case .sticker: stickerSheet
            }
        }
        .alert(item: $note) { n in
            Alert(title: Text(n.title),
                  message: Text(n.text),
                  dismissButton: .default(Text("知道了")))
        }
        .confirmationDialog("解绑 QQ？", isPresented: $showUnbindConfirm, titleVisibility: .visible) {
            Button("解绑", role: .destructive) { Task { await doUnbind() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("解绑后 QQ 里的机器人就不再回消息了，重新绑定要再扫一次码。")
        }
    }

    // MARK: - A. 未绑定

    private var scanContent: some View {
        VStack(alignment: .leading, spacing: AE.groupGap) {
            introCard
            qrCard
            codeCard
            if !botUin.isEmpty { botUinCard }

            if !expiredTip.isEmpty {
                Text(expiredTip)
                    .font(.system(size: 12))
                    .foregroundStyle(LK.warn)
                    .padding(.horizontal, 2)
            }
            refreshButton
        }
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("三步绑定")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            stepLine("1", "用手机 QQ 扫下面的二维码")
            stepLine("2", "在 QQ 里打开机器人，把下面的 6 位验证码发给它")
            stepLine("3", "发完自动绑定，不用回来点确认")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private func stepLine(_ n: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text(n)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(AE.accentDeep, in: Circle())
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var qrCard: some View {
        VStack(spacing: 12) {
            if let qrURL {
                CachedRemoteImage(url: qrURL, scope: "qqbind:\(code)#\(qrRetry)") {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("二维码加载中…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white)
                }
                .frame(width: 220, height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 220, height: 220)
                    .overlay {
                        VStack(spacing: 10) {
                            if starting {
                                ProgressView()
                                Text("正在获取二维码…")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(AE.textSecondary)
                            } else {
                                Image(systemName: "qrcode")
                                    .font(.system(size: 34))
                                    .foregroundStyle(AE.textSecondary.opacity(0.6))
                                Button("重新获取") { startAttempts = 0; Task { await startBind() } }
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(AE.accent)
                            }
                        }
                    }
            }

            if qrURL != nil {
                Button {
                    qrRetry += 1
                } label: {
                    Text("二维码没出来？点这里重试")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private var codeCard: some View {
        VStack(spacing: 10) {
            Text("把这段验证码发给机器人")
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)

            Text(displayCode)
                .font(.system(size: 28, weight: .semibold, design: .monospaced))
                .kerning(2)
                .foregroundStyle(AE.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button {
                copyToPasteboard(code, "验证码已复制")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.doc").font(.system(size: 12))
                    Text("复制验证码").font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(code.isEmpty)
            .opacity(code.isEmpty ? 0.5 : 1)

            Text("验证码 \(max(1, expireSeconds / 60)) 分钟内有效，过期后点下面的「重新获取」。")
                .font(.system(size: 11))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private var displayCode: String {
        code.isEmpty ? "－－－－－－" : code
    }

    private var botUinCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("机器人 QQ")
                    .font(.system(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Text(botUin)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(AE.textSecondary)
                Button("复制") { copyToPasteboard(botUin, "机器人 QQ 已复制") }
                    .font(.system(size: 12))
                    .foregroundStyle(AE.accent)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .frame(height: 50)

            divider

            Button {
                openQQ(uin: botUin)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.accent)
                    Text("在 QQ 里打开")
                        .font(.system(size: 14.5))
                        .foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.45))
                }
                .padding(.horizontal, 16)
                .frame(height: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private var refreshButton: some View {
        Button {
            startAttempts = 0
            Task { await startBind() }
        } label: {
            HStack(spacing: 6) {
                if starting { ProgressView().controlSize(.small) }
                Text(starting ? "正在获取…" : "重新获取二维码")
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(AE.accent)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(starting)
    }

    // MARK: - B. 已绑定

    private var boundContent: some View {
        VStack(alignment: .leading, spacing: AE.groupGap) {
            botHeaderCard

            groupTitle("聊天")
            card {
                rowButton("发言方式", "分段回复") {
                    note = Note(title: "发言方式",
                                text: "QQ 里一条话太长时会按段落分成几条发出来，读起来更像真人。目前固定为分段回复，暂时不能改成合并成一条。")
                }
                divider
                rowButton("模型", modelRowValue) { popup = .model }
                divider
                rowButton("表情包与语音", "表情包") { popup = .sticker }
                divider
                rowButton("可用工具", "\(enabledToolCount) 项") { popup = .toolset }
                divider
                rowButton("人设", personaName) { popup = .persona }
            }

            groupTitle("机器人")
            card {
                rowButton("切回软件", "") {
                    note = Note(title: "切回软件",
                                text: "QQ 侧与 App 侧共用同一份人设与记忆，回 App 里继续聊还是同一段关系，不用重新认识。")
                }
                divider
                Button {
                    showUnbindConfirm = true
                } label: {
                    HStack(spacing: 10) {
                        Text("解绑 QQ")
                            .font(.system(size: 14.5))
                            .foregroundStyle(Color.hex(0xE5484D))
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }

            if !stateHint.isEmpty {
                Text(stateHint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.horizontal, 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 机器人卡：暖色底首字头像 + 名字 + 状态点 + 一句「在 QQ 里陪你」。
    private var botHeaderCard: some View {
        HStack(spacing: 14) {
            Circle()
                .fill(
                    LinearGradient(colors: [Color.hex(0xF3C39B), Color.hex(0xDE9A63)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .frame(width: 50, height: 50)
                .overlay(
                    Text(String(botDisplayName.prefix(1)))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(botDisplayName)
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(stateDotColor)
                        .frame(width: 6, height: 6)
                    Text(stateText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private var botDisplayName: String {
        if !botName.isEmpty { return botName }
        if !botUin.isEmpty { return botUin }
        return "QQ 机器人"
    }

    private var stateText: String {
        switch linkState {
        case "online": return "在 QQ 里陪你"
        case "error":  return "连接异常，稍后自动重试"
        case "pending": return "正在连接…"
        default:       return "在 QQ 里陪你"
        }
    }

    private var stateDotColor: Color {
        switch linkState {
        case "online", "": return LK.ok
        case "error":      return Color.hex(0xE5484D)
        default:           return LK.warn
        }
    }

    private var stateHint: String {
        if linkState == "error" { return "机器人暂时连不上 QQ，通常在 1 分钟内自动重连；一直不行可以解绑后重新扫码。" }
        if !appid.isEmpty { return "已绑定机器人 · AppID \(appid)" }
        return ""
    }

    // MARK: - 行 / 卡 / 分组

    private func rowButton(_ title: String, _ value: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
            .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
            .padding(.leading, 16)
    }

    private func groupTitle(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(AE.textSecondary)
            .padding(.leading, 4)
            .padding(.top, 2)
    }

    private func emptyCard(_ title: String, _ sub: String) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 14)).foregroundStyle(AE.textPrimary)
            Text(sub).font(.system(size: 12)).foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 人设 / 模型 的显示值

    private var effectivePersonaID: String { persona }

    private var personaName: String {
        let id = effectivePersonaID
        if id.isEmpty { return "未设置" }
        return personas.first(where: { $0.id == id })?.name ?? "已选角色"
    }

    private var modelRowValue: String {
        if qqModel.isEmpty { return "跟随角色" }
        return models.first(where: { $0.id == qqModel })?.label ?? qqModel
    }

    // MARK: - C. 工具本地开关（10 项，先只存本机）

    /// 用户在 QQ 里实际有的工具。**不要**加回画图 / 画图前先给我看看 / 语音回复（没有 TTS）/
    /// 资源库 / 动态 / 发红包 / 送礼物 —— 这些是明确砍掉的。
    private enum QQTool: String, CaseIterable, Identifiable {
        case sticker, memory, notebook, wake, silence, revise, mood, profile, diary, search

        var id: String { rawValue }

        var title: String {
            switch self {
            case .sticker:  return "表情包"
            case .memory:   return "记忆检索"
            case .notebook: return "笔记本"
            case .wake:     return "唤醒器"
            case .silence:  return "适时不回"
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
            case .wake:     return "隔一段时间没聊，会主动来找你"
            case .silence:  return "不想说话的时候可以不回你"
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
            case .wake:     return "alarm"
            case .silence:  return "moon.zzz"
            case .revise:   return "slider.horizontal.3"
            case .mood:     return "theatermasks"
            case .profile:  return "person.text.rectangle"
            case .diary:    return "book.closed"
            case .search:   return "magnifyingglass"
            }
        }
    }

    /// 工具开关的存储作用域：优先用机器人 QQ 号，取不到就给一个固定占位，
    /// 避免不同账号的开关串在一起。
    private var toolScope: String {
        botUin.isEmpty ? "no-uin" : botUin
    }

    private var enabledToolCount: Int {
        QQTool.allCases.filter { toolOn($0) }.count
    }

    private func toolOn(_ t: QQTool) -> Bool {
        tools[t.rawValue] ?? true
    }

    private func toolToggle(_ t: QQTool) -> Binding<Bool> {
        Binding(
            get: { toolOn(t) },
            set: { v in
                var m = tools
                m[t.rawValue] = v
                tools = m
                QQToolStore.save(m, account: toolScope)
            }
        )
    }

    // MARK: - Sheets

    private var toolsetSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    ForEach(QQTool.allCases) { t in
                        toolRow(t)
                    }
                    hint("关掉后 TA 在 QQ 里就不会用这项能力。开关先存在本机，服务端工具接口上线后自动生效。")
                        .padding(.top, 4)
                }
                .padding(16)
            }
            .navigationTitle("可用工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { popup = nil }
                }
            }
        }
        .glassSheetBackground()
        .presentationDetents([.large])
    }

    private func toolRow(_ t: QQTool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: t.icon)
                .font(.system(size: 15))
                .foregroundStyle(AE.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                Text(t.note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: toolToggle(t))
                .labelsHidden()
                .tint(AE.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.18)
    }

    /// 表情包：只有一个开关。语音回复没有 TTS，这里**不出现**语音项。
    private var stickerSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: QQTool.sticker.icon)
                            .font(.system(size: 15))
                            .foregroundStyle(AE.accent)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("表情包")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(AE.textPrimary)
                            Text(QQTool.sticker.note)
                                .font(.system(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: toolToggle(.sticker))
                            .labelsHidden()
                            .tint(AE.accent)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.18)

                    hint("表情包只在合适的时候发，不会每句都贴一张。")
                }
                .padding(16)
            }
            .navigationTitle("表情包与语音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { popup = nil }
                }
            }
        }
        .glassSheetBackground()
        .presentationDetents([.medium])
    }

    private var modelSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    modelOption(id: "", label: "跟随角色", note: "和 App 里聊天用同一个模型")
                    ForEach(models) { m in
                        modelOption(id: m.id, label: m.label, note: m.priceText)
                    }
                    if models.isEmpty {
                        if modelsLoading {
                            ProgressView().padding(.top, 12)
                        } else {
                            hint("服务器没有下发模型列表").padding(.top, 8)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { popup = nil }
                }
            }
        }
        .glassSheetBackground()
        .presentationDetents([.medium, .large])
        .task { await loadModels() }
    }

    private func modelOption(id: String, label: String, note: String) -> some View {
        Button {
            qqModel = id
            popup = nil
            Task { await applyModel() }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    if !note.isEmpty {
                        Text(note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if qqModel == id {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AE.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.18)
        }
        .buttonStyle(.plain)
    }

    /// 人设：只切换已有的人设，不在这里创建（创建走「人设广场 / 我的人设」）。
    /// 人设是随 `bind/start` 提交的，所以这里选完先记本机，解绑重绑时带上 —— 不假装已经生效。
    private var personaSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    if personas.isEmpty {
                        hint("还没有人设，先去「人设广场」创建一个人设。")
                            .padding(.bottom, 4)
                    }
                    ForEach(personas) { p in
                        personaOption(p)
                    }
                    if !personas.isEmpty {
                        hint(bound ? "已绑定后切换人设立即生效，QQ 侧下一句就用新的人设回你。"
                                    : "人设会在绑定时一起提交给服务端。")
                            .padding(.top, 4)
                    }
                }
                .padding(16)
            }
            .navigationTitle("切换人设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { popup = nil }
                }
            }
        }
        .glassSheetBackground()
        .presentationDetents([.medium, .large])
    }

    private func personaOption(_ p: Persona) -> some View {
        Button {
            persona = p.id
            popup = nil
            Task { await applyPersona() }
        } label: {
            HStack(spacing: 12) {
                PersonaAvatar(persona: p, size: 38, scope: "persona:\(p.id)")
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    if !p.tagline.isEmpty {
                        Text(p.tagline)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if p.id == effectivePersonaID {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AE.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.18)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 网络

    private func loadStatus() async {
        guard let token = session.token, !token.isEmpty else {
            err = "未登录"
            return
        }
        guard let j = try? await APIClient.request("/v1/qqbot/status", token: token),
              let d = j["data"] as? [String: Any] else { return }

        enabled = (d["enabled"] as? Bool) ?? true
        let isBound = (d["bound"] as? Bool) ?? false
        let mine = (d["bound_mine"] as? Bool) ?? false
        bound = isBound || mine
        botName = (d["bot_name"] as? String) ?? ""
        appid = (d["appid"] as? String) ?? ""
        linkState = (d["state"] as? String) ?? ""
        let uin = (d["bot_uin"] as? String) ?? ""
        if !uin.isEmpty && uin != "11111" { botUin = uin }
        let p = (d["persona"] as? String) ?? ""
        if !p.isEmpty { persona = p }

        personas = PersonaStore.all()
        tools = QQToolStore.load(account: botUin.isEmpty ? "no-uin" : botUin)

        if bound {
            expiredTip = ""
            code = ""
            startAttempts = 0
            await loadModels()
            if linkState != "online" && linkState != "error" { startStatePolling() }
        } else if enabled && code.isEmpty {
            await startBind()
        }
    }

    /// 拿一张新的绑定码 + 二维码（服务端出 PNG，客户端不画码）。
    private func startBind() async {
        guard let token = session.token, !token.isEmpty else {
            err = "未登录"
            return
        }
        if starting { return }
        // 防止「4004 → 刷新状态 → 又去要码」互相弹回把栈打穿
        startAttempts += 1
        guard startAttempts <= 3 else {
            starting = false
            err = "拿不到二维码，请检查网络后重试"
            return
        }
        starting = true
        err = ""
        expiredTip = ""

        var req: [String: Any] = [:]
        let pid = effectivePersonaID
        if !pid.isEmpty { req["persona"] = pid }

        let j = try? await APIClient.request("/v1/qqbot/bind/start", method: "POST",
                                             body: req, token: token)
        starting = false

        guard let j else {
            err = "网络不通，稍后重试"
            return
        }
        let codeNum = (j["code"] as? NSNumber)?.intValue ?? 0
        guard codeNum == 0 || codeNum == 200 else {
            err = (j["msg"] as? String) ?? "获取二维码失败"
            // 4004 = 已经绑过了：直接切到已绑定视图，不要留在扫码页
            if codeNum == 4004 { await loadStatus() }
            return
        }
        guard let d = j["data"] as? [String: Any] else {
            err = "服务端没返回二维码数据"
            return
        }

        let c = (d["code"] as? String) ?? ""
        let q = (d["qr"] as? String) ?? ""
        let exp = (d["expire"] as? NSNumber)?.intValue ?? 600
        let uin = (d["bot_uin"] as? String) ?? ""

        qrRetry = 0
        qrURL = q.isEmpty ? nil : URL(string: q)
        expireSeconds = exp
        if !uin.isEmpty { botUin = uin }
        // code 一改，`.task(id: code)` 自动重启轮询
        code = c
        if let p = d["persona"] as? String, !p.isEmpty { persona = p }
    }

    /// 每 2 秒问一次：`done` → 刷新 status 切到已绑定；`expired` → 提示过期。
    private func pollLoop() async {
        guard !bound, !code.isEmpty else { return }
        let deadline = Date().addingTimeInterval(Double(expireSeconds) + 10)
        while !Task.isCancelled && Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            guard let token = session.token, !token.isEmpty else { return }
            guard let j = try? await APIClient.request(
                "/v1/qqbot/bind/poll?code=\(code)", token: token),
                  let d = j["data"] as? [String: Any] else { continue }

            let st = (d["status"] as? String) ?? ""
            if st == "done" {
                await loadStatus()
                if bound {
                    await MainActor.run {
                        code = ""
                        expiredTip = ""
                    }
                }
                return
            }
            if st == "expired" {
                await MainActor.run {
                    expiredTip = "验证码已过期，点下面的「重新获取二维码」换一个新的"
                    code = ""
                }
                return
            }
        }
    }

    private func loadModels() async {
        guard models.isEmpty else { return }
        modelsLoading = true
        defer { modelsLoading = false }
        if let list = try? await APIClient.llmModels() {
            models = list.models
        }
    }

    /// 模型切换：`POST /v1/qqbot/model`，body `{account: 机器人QQ, model: id}`；
    /// `model: ""` = 跟随角色。本地 `qqModel` 先记住（离线也能选），接口失败只提示、不回滚选择。
    private func applyModel() async {
        guard let token = session.token, !token.isEmpty else { return }
        guard !botUin.isEmpty else {
            notice = "没取到机器人 QQ，模型只在本机记住"
            clearNoticeLater()
            return
        }
        do {
            let json = try await APIClient.request(
                "/v1/qqbot/model", method: "POST",
                body: ["account": botUin, "model": qqModel], token: token)
            let codeNum = (json["code"] as? NSNumber)?.intValue ?? 0
            if codeNum != 0 && codeNum != 200 {
                notice = (json["msg"] as? String) ?? "模型保存失败"
                clearNoticeLater()
            }
        } catch {
            notice = "模型保存失败：\(error.localizedDescription)"
            clearNoticeLater()
        }
    }

    /// 人设：未绑定随 bind/start 提交；已绑定直接调 `/v1/qqbot/persona`，无需解绑重扫。
    private func applyPersona() async {
        guard let token = session.token, !token.isEmpty, !persona.isEmpty else { return }
        if bound {
            do {
                _ = try await APIClient.request("/v1/qqbot/persona", method: "POST",
                                                body: ["persona": persona], token: token)
                notice = "已切换人设"
            } catch {
                notice = "切换失败：\(error.localizedDescription)"
            }
            clearNoticeLater()
            return
        }
        _ = try? await APIClient.request("/v1/qqbot/bind/start", method: "POST",
                                         body: ["persona": persona], token: token)
    }

    /// 绑完等服务端把连接建起来：pending → online / error。
    private func startStatePolling() {
        stateTask?.cancel()
        guard let token = session.token, !token.isEmpty else { return }
        stateTask = Task {
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { return }
                guard let j = try? await APIClient.request("/v1/qqbot/status", token: token),
                      let d = j["data"] as? [String: Any] else { continue }
                let st = (d["state"] as? String) ?? ""
                let name = (d["bot_name"] as? String) ?? ""
                await MainActor.run {
                    linkState = st
                    if !name.isEmpty { botName = name }
                }
                if st == "online" || st == "error" { return }
            }
        }
    }

    private func doUnbind() async {
        guard let token = session.token, !token.isEmpty else { return }
        busy = true
        _ = try? await APIClient.request("/v1/qqbot/unbind", method: "POST",
                                         body: [:], token: token)
        busy = false
        stateTask?.cancel()
        bound = false
        botName = ""
        appid = ""
        linkState = ""
        code = ""
        qrURL = nil
        expiredTip = ""
        err = ""
        await startBind()
    }

    // MARK: - 小动作

    private func copyToPasteboard(_ text: String, _ tip: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        UIPasteboard.general.string = t
        notice = tip
        clearNoticeLater()
    }

    private func clearNoticeLater() {
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await MainActor.run { notice = "" }
        }
    }

    /// 打开 QQ 的机器人资料卡。没装 QQ / 深链被拦时提示直接搜号，不假装打开成功。
    private func openQQ(uin: String) {
        let s = uin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        let deep = "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=\(s)&card_type=person&source=qrcode"
        guard let u = URL(string: deep) else { return }
        UIApplication.shared.open(u, options: [:]) { ok in
            guard !ok else { return }
            DispatchQueue.main.async {
                notice = "没打开 QQ？直接在 QQ 里搜号 \(s)"
            }
        }
    }
}

// MARK: - 工具开关的本地存储
//
// 先只存本机：`UserDefaults` 里一个 JSON 字符串，key `aevis.qq.tools.<account>`。
// 服务端工具接口上线后，这里换成读服务端配置即可，页面不用改。
private enum QQToolStore {
    static func key(_ account: String) -> String {
        "aevis.qq.tools.\(account)"
    }

    static func load(account: String) -> [String: Bool] {
        guard let raw = UserDefaults.standard.string(forKey: key(account)),
              let data = raw.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: Bool].self, from: data) else {
            return [:]
        }
        return map
    }

    static func save(_ map: [String: Bool], account: String) {
        guard let data = try? JSONEncoder().encode(map),
              let raw = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(raw, forKey: key(account))
    }
}
