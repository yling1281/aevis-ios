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
/// 2026-12-11 用户纠正三点（原话：「发言方式和模型这些都是可以调的，表情包也是可以……
/// 就是那个可用工具它是所有的……在我们主页就是单独做一个工具，这个东西它是所有全局的」）：
///   1. 「发言方式」不再是只弹说明的假入口 —— 点开真能选，选中 `POST /v1/qqbot/speak`；
///   2. 「表情包」不再只有一个总开关 —— 能挑具体哪几套，`POST /v1/qqbot/sticker {packs:[...]}`；
///   3. 「工具」是**全局**的，不在这里按机器人各存一份 —— 本行改成跳主页那个 `ToolsView()`，
///      原来的 `toolsetSheet` 与 `QQToolStore` 全部删掉。
/// 用户明确砍掉的能力（画图 / 语音回复 / 资源库 / 动态 / 发红包 / 送礼物）这里不出现。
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

    // MARK: - 已绑定：发言方式 / 表情包 / 全局工具

    /// 发言方式：`split`（一句话一条，像真人连着发）/ `single`（一次发完一整段）。
    /// 真值来自 `/v1/qqbot/status` 的 `speak`，读不到默认分段。
    @State private var speakMode = "split"
    /// 已选的表情包（空数组 = 一套都不发，服务端只有这一处判断）。
    @State private var stickerPacks: [String] = []
    /// 云端可选的表情包（`GET /v1/qqbot/sticker/options`）；空 = 真的没有，不摆假列表。
    @State private var stickerOptions: [StickerPackOption] = []
    @State private var stickerOptionsLoading = false
    /// 全局工具开关（跟 QQ 页无关，只用来在「工具」那一行显示已开启几项）
    @State private var gtools: [String: Bool] = GlobalToolsStore.load()

    // MARK: - 页面态

    @State private var busy = false
    @State private var err = ""
    @State private var notice = ""
    @State private var showUnbindConfirm = false
    @State private var stateTask: Task<Void, Never>?
    /// 「工具」那一行不是弹窗，而是 push 到全局工具页
    @State private var showTools = false

    private enum Popup: String, Identifiable {
        case persona, model, speak, sticker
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
            case .speak:   speakSheet
            case .sticker: stickerSheet
            }
        }
        .navigationDestination(isPresented: $showTools) {
            ToolsView().environmentObject(session)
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
                rowButton("发言方式", speakRowValue) { popup = .speak }
                divider
                rowButton("模型", modelRowValue) { popup = .model }
                divider
                rowButton("表情包", stickerRowValue) { popup = .sticker }
                divider
                // 工具是全局的（对所有角色 + QQ 回复统一生效），所以这一行只是跳过去，不再各存一份
                rowButton("工具", "全局 · \(enabledToolCount) 项") { showTools = true }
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

    // MARK: - 发言方式 / 表情包 / 全局工具 的显示值

    /// `split` = 分段回复（默认，也是服务端缺省）
    private var speakRowValue: String {
        speakMode == "single" ? "整段回复" : "分段回复"
    }

    /// 「已选 N 套」/「未选」：空的时候不要写「表情包」，那等于没说
    private var stickerRowValue: String {
        stickerPacks.isEmpty ? "未选" : "已选 \(stickerPacks.count) 套"
    }

    /// 全局工具已开启项数（工具对所有角色 + QQ 里的回复统一生效，这里只做展示）
    private var enabledToolCount: Int {
        GlobalToolsStore.enabledCount(gtools)
    }

    /// `GET /v1/qqbot/sticker/options` 的一行：`{id, name, cover, count}`
    private struct StickerPackOption: Identifiable {
        let id: String
        let name: String
        let cover: String
        let count: Int
    }

    // MARK: - Sheets

    // MARK: - 发言方式（真选择器，不再是说明弹窗）

    /// 两项二选一。选中先乐观更新本地显示值，`POST /v1/qqbot/speak` 成功才算数，失败回滚并提示。
    private var speakSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    speakOption(id: "split", label: "分段回复",
                                note: "一句话一条，像真人连着发")
                    speakOption(id: "single", label: "整段回复",
                                note: "一次发完一整段")
                    hint("改完马上生效，QQ 里下一句就按新的方式发。")
                        .padding(.top, 4)
                }
                .padding(16)
            }
            .navigationTitle("发言方式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { popup = nil }
                }
            }
        }
        .glassSheetBackground()
        .presentationDetents([.medium])
    }

    private func speakOption(id: String, label: String, note: String) -> some View {
        Button {
            chooseSpeak(id)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    Text(note)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if speakMode == id {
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

    // MARK: - 表情包（挑具体哪几套）

    /// 总开关 + 具体哪几套。真值只有一个 `stickerPacks`：
    /// 空数组 = 一套都不发 —— 服务端只按这一处判断，不再有第二个会打架的开关。
    /// 语音回复没有 TTS，这里**不出现**语音项。
    private var stickerSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    masterRow

                    if stickerOptionsLoading && stickerOptions.isEmpty {
                        ProgressView().padding(.top, 10)
                    } else if stickerOptions.isEmpty {
                        // 真的没有就直说，不摆一份假列表让用户白点
                        hint("云端还没有表情包")
                            .padding(.top, 4)
                    } else {
                        HStack(spacing: 8) {
                            Text("挑哪几套发")
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                            Spacer(minLength: 8)
                            Button("全不选") { choosePacks([]) }
                                .font(.system(size: 12))
                                .foregroundStyle(AE.accent)
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 2)

                        ForEach(stickerOptions) { opt in
                            packRow(opt)
                        }
                    }

                    hint("表情包只在合适的时候发，不会每句都贴一张。")
                        .padding(.top, 2)
                }
                .padding(16)
            }
            .navigationTitle("表情包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { popup = nil }
                }
            }
            .task { await loadStickerOptions() }
        }
        .glassSheetBackground()
        .presentationDetents([.medium, .large])
    }

    /// 总开关：开 = 至少选一套，关 = 清空（给服务端的就是空数组）
    private var masterRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "face.smiling")
                .font(.system(size: 15))
                .foregroundStyle(AE.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text("发送表情包")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                Text("关掉就是一套都不发")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: stickerMasterBinding)
                .labelsHidden()
                .tint(AE.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.18)
    }

    private var stickerMasterBinding: Binding<Bool> {
        Binding(
            get: { !stickerPacks.isEmpty },
            set: { on in
                if on {
                    // 打开但一套都没选 = 全选（不想要哪套再勾掉）
                    choosePacks(stickerOptions.isEmpty ? stickerPacks : stickerOptions.map { $0.id })
                } else {
                    choosePacks([])
                }
            }
        )
    }

    private func packRow(_ opt: StickerPackOption) -> some View {
        let selected = stickerPacks.contains(opt.id)
        return Button {
            var next = stickerPacks
            if let i = next.firstIndex(of: opt.id) { next.remove(at: i) } else { next.append(opt.id) }
            choosePacks(next)
        } label: {
            HStack(spacing: 12) {
                CachedRemoteImage(url: APIClient.mediaURL(opt.cover), scope: "qqsticker:\(opt.id)") {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(AE.accentSoft)
                        .overlay(
                            Image(systemName: "face.smiling")
                                .font(.system(size: 15))
                                .foregroundStyle(AE.accent.opacity(0.7))
                        )
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(opt.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text("\(opt.count) 张")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(selected ? AE.accent : AE.textSecondary.opacity(0.35))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.18)
        }
        .buttonStyle(.plain)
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

        // 发言方式：读不到（老服务端）就当分段回复
        let sp = (d["speak"] as? String) ?? ""
        speakMode = (sp == "single") ? "single" : "split"
        // 表情包：服务端给的是「已选哪几套」，空数组 = 一套都不发
        stickerPacks = (d["sticker_packs"] as? [String]) ?? stickerPacks
        // 全局工具：只用来在「工具」那一行显示已开启几项，真正改动在 ToolsView
        if let t = d["tools"] as? [String: Any] {
            var m: [String: Bool] = [:]
            for tool in GlobalTool.allCases {
                if let b = t[tool.rawValue] as? Bool {
                    m[tool.rawValue] = b
                } else if let n = t[tool.rawValue] as? NSNumber {
                    m[tool.rawValue] = n.boolValue
                } else {
                    m[tool.rawValue] = true
                }
            }
            gtools = m
            GlobalToolsStore.save(m)
        } else {
            gtools = GlobalToolsStore.load()
        }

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

    /// 发言方式：`POST /v1/qqbot/speak`，body `{"mode":"split"|"single"}`。
    /// 先乐观改本地显示值（勾选立刻跟着走），失败回滚到 `previous` 并提示 —— 不让界面骗人。
    private func chooseSpeak(_ mode: String) {
        let previous = speakMode
        popup = nil
        guard mode != previous else { return }
        speakMode = mode
        Task { await applySpeak(mode, previous: previous) }
    }

    private func applySpeak(_ mode: String, previous: String) async {
        guard let token = session.token, !token.isEmpty else {
            speakMode = previous
            notice = "未登录，发言方式没保存"
            clearNoticeLater()
            return
        }
        do {
            let json = try await APIClient.request(
                "/v1/qqbot/speak", method: "POST", body: ["mode": mode], token: token)
            let codeNum = (json["code"] as? NSNumber)?.intValue ?? 0
            if codeNum != 0 && codeNum != 200 {
                speakMode = previous
                notice = (json["msg"] as? String) ?? "发言方式保存失败"
                clearNoticeLater()
            }
        } catch {
            speakMode = previous
            notice = "发言方式保存失败：\(error.localizedDescription)"
            clearNoticeLater()
        }
    }

    /// 表情包：`POST /v1/qqbot/sticker`，body `{"packs":[...]}`（空数组 = 都不发）。
    /// 失败同样回滚到 `previous`，并把本地已选值还原。
    private func choosePacks(_ next: [String]) {
        let previous = stickerPacks
        guard next != previous else { return }
        stickerPacks = next
        Task { await saveStickers(previous: previous) }
    }

    private func saveStickers(previous: [String]) async {
        guard let token = session.token, !token.isEmpty else {
            stickerPacks = previous
            notice = "未登录，表情包没保存"
            clearNoticeLater()
            return
        }
        do {
            let json = try await APIClient.request(
                "/v1/qqbot/sticker", method: "POST",
                body: ["packs": stickerPacks], token: token)
            let codeNum = (json["code"] as? NSNumber)?.intValue ?? 0
            if codeNum != 0 && codeNum != 200 {
                stickerPacks = previous
                notice = (json["msg"] as? String) ?? "表情包保存失败"
                clearNoticeLater()
            }
        } catch {
            stickerPacks = previous
            notice = "表情包保存失败：\(error.localizedDescription)"
            clearNoticeLater()
        }
    }

    /// 云端可选的表情包：`GET /v1/qqbot/sticker/options` → `[{id,name,cover,count}]`。
    /// 失败或空就是真的没有（界面显示「云端还没有表情包」），绝不摆一份假列表。
    private func loadStickerOptions() async {
        guard stickerOptions.isEmpty, !stickerOptionsLoading else { return }
        stickerOptionsLoading = true
        defer { stickerOptionsLoading = false }
        guard let token = session.token, !token.isEmpty else { return }
        guard let j = try? await APIClient.request("/v1/qqbot/sticker/options", token: token) else {
            return
        }
        let rows = (j["data"] as? [[String: Any]]) ?? []
        stickerOptions = rows.compactMap { r in
            let ident: String
            if let s = r["id"] as? String, !s.isEmpty {
                ident = s
            } else if let n = r["id"] as? NSNumber {
                ident = n.stringValue
            } else {
                return nil
            }
            return StickerPackOption(
                id: ident,
                name: (r["name"] as? String) ?? "未命名表情包",
                cover: (r["cover"] as? String) ?? "",
                count: (r["count"] as? NSNumber)?.intValue ?? 0
            )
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

// 工具开关的本地存储已搬走：工具是**全局**的，不再是按机器人一份的
// `aevis.qq.tools.<account>`。现在统一在 `ToolsView.swift` 的 `GlobalToolsStore`
// （key `aevis.tools.global`）里，QQ 页只负责显示「全局 · N 项」。

