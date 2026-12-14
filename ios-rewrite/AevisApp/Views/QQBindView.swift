import SwiftUI
import UIKit

/// QQ 接入（2026-12-11 官方通道重写：扫码勾选自己的机器人 → QQ 里回一句话确认 → 自动绑定）。
///
/// 后端契约（三台已实测）：
///   `POST /v1/qqbot/bind/start` → `data{mode, task_id, qr(PNG URL), qr_url, expire, persona}`，
///                                 已绑定（bound=active）时回 4004；
///   `GET  /v1/qqbot/bind/poll?task_id=` → `pending` / `done + stage=cred`（带 6 位 code）/
///                                          `done + stage=linked`（已确认绑定）；
///   `GET  /v1/qqbot/bind/code` → 同一个账号复用同一张码（兜底 / 重新取码）；
///   `GET  /v1/qqbot/status` → `bind_mode / bound(只认 active) / stage / bot_appid / speak / sticker_packs / tools`。
///
/// 页面四个状态（`bindStage` + `bound`）：
///   1. 未开始 —— 副标题「用自己的 QQ 机器人接入」+「生成绑定码」；
///   2. 出码中 —— 服务端 PNG 二维码 + 「用 QQ 扫码，勾选你的机器人」+ 等待态 + 剩余秒数；
///   3. 等待验证码（stage=cred）—— 二维码收起，大字显示 6 位码，让用户在 QQ 里发给机器人；
///   4. 已绑定 —— 机器人卡 + 聊天 5 行（发言人设 / 发言方式 / 模型 / 表情包 / 工具）。
///
/// 轮询：**每 3 秒一次**（腾讯上游 2 秒必被限频，retcode 30012），单次请求最多等 5 秒，
/// 失败不弹错、连续 3 次才显示一行淡色「网络有点慢」；整条流程 600 秒超时即停。
/// 二维码**只显示服务端 PNG**，客户端不再用 CoreImage 自己画码。
///
/// 已绑定：所有值来自 `/v1/qqbot/status`，模型写到 `/v1/qqbot/model`，解绑走 `/v1/qqbot/unbind`。
///
/// 2026-12-11 用户纠正三点（原话：「发言方式和模型这些都是可以调的，表情包也是可以……
/// 就是那个可用工具它是所有的……在我们主页就是单独做一个工具，这个东西它是所有全局的」）：
///   1. 「发言方式」不再是只弹说明的假入口 —— 点开真能选，选中 `POST /v1/qqbot/speak`；
///   2. 「表情包」不再只有一个总开关 —— 能挑具体哪几套，`POST /v1/qqbot/sticker {packs:[...]}`；
///   3. 「工具」是**全局**的，不在这里按机器人各存一份 —— 本行改成跳主页那个 `ToolsView()`，
///      原来的 `toolsetSheet` 与 `QQToolStore` 全部删掉。
/// 用户明确砍掉的能力（画图 / 语音回复 / 资源库 / 动态 / 发红包 / 送礼物）这里不出现。
/// 2026-12-11 用户纠正三点（原话：「发言方式和模型这些都是可以调的，表情包也是可以……
/// 就是那个可用工具它是所有的……在我们主页就是单独做一个工具，这个东西它是所有全局的」）：
///   1. 「发言方式」不再是只弹说明的假入口 —— 点开真能选，选中 `POST /v1/qqbot/speak`；
///   2. 「表情包」不再只有一个总开关 —— 能挑具体哪几套，`POST /v1/qqbot/sticker {packs:[...]}`；
///   3. 「工具」是**全局**的，不在这里按机器人各存一份 —— 本行改成跳主页那个 `ToolsView()`，
///      原来的 `toolsetSheet` 与 `QQToolStore` 全部删掉。
/// 用户明确砍掉的能力（画图 / 语音回复 / 资源库 / 动态 / 发红包 / 送礼物）这里不出现。
struct QQBindView: View {
    @EnvironmentObject private var session: Session
    /// 自绘返回胶囊要用：本页藏掉了系统导航栏，返回只能自己发。
    @Environment(\.dismiss) private var dismiss

    // MARK: - 服务端状态

    @State private var enabled = true
    @State private var bound = false
    @State private var botUin = ""
    @State private var botName = ""
    @State private var appid = ""
    @State private var linkState = ""

    // MARK: - 未绑定：三态（未开始 / 出码中 / 等待验证码）

    /// `none` = 还没生成码；`qr` = 二维码已出等扫码；`code` = 已连上，等用户在 QQ 里发 6 位码。
    /// 第四态「已绑定」由 `bound` 单独判断（服务端只认 bound=active）。
    private enum BindStage: String {
        case none, qr, code
    }
    @State private var bindStage: BindStage = .none
    /// `bind/start` 给的 `task_id`：poll 用它，变了就重启整条流程
    @State private var taskID = ""
    /// 服务端渲染的二维码 PNG（不再自己用 CoreImage 画码）
    @State private var qrImageURL: URL?
    /// `qr_url`：只用于「在 QQ 里打开」按钮
    @State private var qrOpenURL: URL?
    /// 第 3 态的大字 6 位码
    @State private var verifyCode = ""
    /// 整条流程剩余秒数（`expire`，默认 600）
    @State private var remaining = 0
    /// 出码后过了几秒：满 180 秒还没扫就给「重新生成」
    @State private var qrAge = 0
    @State private var startingBind = false
    /// 连续 3 次 poll 失败才为 true（只显示一行淡色提示，不弹错）
    @State private var slowNet = false
    /// 二维码图重试计数：只用来改 `CachedRemoteImage` 的 scope 强制重拉
    @State private var qrRefresh = 0
    /// 验证码过期/超时的一句话提示（轮询里给，不当作请求错误）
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
                        .font(.ae(size: 12))
                        .foregroundStyle(LK.bad)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                }
                if !notice.isEmpty {
                    Text(notice)
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            // 底部安全区：最后一行要能滚到 home indicator 之上（40 会被吞掉一截）。
            .padding(.bottom, 48)
        }
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        // 2026-12-14：和设置里其它二级页同一套顶栏 —— 自绘磨砂返回胶囊。
        // 父页（设置）已经把导航栏藏了，这里再靠系统返回键就是「进得去、退不出来」。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                AEBackPill(title: "QQ 接入") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        // 系统导航栏整条藏掉：否则会和自绘胶囊叠成两条顶栏。
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("QQ 接入")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .toolbar(.hidden, for: .tabBar)
        .task { await loadStatus() }
        // task_id 一换（重新生成码）就重启倒计时 + 轮询；3 秒一次，别打死上游
        .task(id: taskID) { await runBindFlow() }
        .onDisappear {
            stateTask?.cancel()
        }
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

    // MARK: - A. 未绑定（未开始 / 出码中 / 等待验证码）

    private var scanContent: some View {
        VStack(alignment: .leading, spacing: AE.groupGap) {
            introCard

            switch bindStage {
            case .none: startCard
            case .qr:   qrCard
            case .code: verifyCodeCard
            }

            if !expiredTip.isEmpty {
                Text(expiredTip)
                    .font(.ae(size: 12))
                    .foregroundStyle(LK.warn)
                    .padding(.horizontal, 2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showRegenerate { regenerateButton }
        }
    }

    /// 副标题：「用自己的 QQ 机器人接入」+ 官方通道的三步（全程不填密钥）
    private var introCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("用自己的 QQ 机器人接入")
                .font(.ae(size: 15.5, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            stepLine("1", "扫下面的二维码，在 QQ 里勾选你自己的机器人")
            stepLine("2", "回到 QQ，给这个机器人随便发一句话")
            stepLine("3", "它问「请输入验证码」时，把 App 里显示的 6 位发过去")
            Text("不用填 AppID / AppSecret，也不用先加好友。")
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    /// 状态 1：还没生成码 —— 只要一个按钮，不摆假的二维码框
    private var startCard: some View {
        VStack(spacing: 12) {
            Button {
                Task { await startBind() }
            } label: {
                HStack(spacing: 6) {
                    if startingBind { ProgressView().controlSize(.small) }
                    Text(startingBind ? "正在生成…" : "生成绑定码")
                        .font(.ae(size: 14.5, weight: .medium))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(startingBind)

            hint("点一下会生成一张二维码，用手机 QQ 扫它。")
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private func stepLine(_ n: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text(n)
                .font(.ae(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(AE.accentDeep, in: Circle())
            Text(text)
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 状态 2：出码中 —— 只显示服务端 PNG 的二维码 + 明确的等待态（不能让用户以为卡死）
    private var qrCard: some View {
        VStack(spacing: 12) {
            if let url = qrImageURL {
                CachedRemoteImage(url: url, scope: "qqbind:\(taskID)#\(qrRefresh)") {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("二维码加载中…")
                            .font(.ae(size: 11.5))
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
                    .overlay { ProgressView() }
            }

            Text("用 QQ 扫码，勾选你的机器人")
                .font(.ae(size: 14, weight: .medium))
                .foregroundStyle(AE.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            // 等待态：扫码 → 确认这段时间界面必须有东西在动
            HStack(spacing: 6) {
                Circle()
                    .fill(LK.warn)
                    .frame(width: 5, height: 5)
                Text("等待你在 QQ 里确认…\(countdownText)")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .monospacedDigit()
            }

            if slowNet {
                Text("网络有点慢，仍在等待…")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary.opacity(0.8))
            }

            if let u = qrOpenURL {
                Button {
                    UIApplication.shared.open(u)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square").font(.ae(size: 12))
                        Text("在 QQ 里打开").font(.ae(size: 13, weight: .medium))
                    }
                    .foregroundStyle(AE.accent)
                }
                .buttonStyle(.plain)
            }

            if qrImageURL != nil {
                Button {
                    qrRefresh += 1
                } label: {
                    Text("二维码没出来？点这里重试")
                        .font(.ae(size: 12))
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

    /// 状态 3：已连上，等用户在 QQ 里把 6 位码发过去（二维码这时收起，只留大字码）
    private var verifyCodeCard: some View {
        VStack(spacing: 12) {
            Text("已连接，回到 QQ 里给这个机器人发一句话")
                .font(.ae(size: 13.5, weight: .medium))
                .foregroundStyle(AE.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            // 大字 + 等宽 + 拉开字距；点一下或长按都能复制
            Text(displayCode)
                .font(.ae(size: 30, weight: .semibold, design: .monospaced))
                .kerning(4)
                .foregroundStyle(AE.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { copyToPasteboard(verifyCode, "验证码已复制") }
                .contextMenu {
                    Button {
                        copyToPasteboard(verifyCode, "验证码已复制")
                    } label: {
                        Label("复制验证码", systemImage: "doc.on.doc")
                    }
                }

            Text("它会问你「请输入验证码」，把上面这 6 位发过去")
                .font(.ae(size: 12.5))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Circle()
                    .fill(LK.warn)
                    .frame(width: 5, height: 5)
                Text("发完自动绑定，不用回 App 点确认 · \(countdownText)")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .monospacedDigit()
            }

            if slowNet {
                Text("网络有点慢，仍在等待…")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private var displayCode: String {
        verifyCode.isEmpty ? "－－－－－－" : verifyCode.map { String($0) }.joined(separator: " ")
    }

    /// 还要不要给「重新生成」：出码后满 3 分钟还没扫 → 给；整条流程超时 → 给。
    private var showRegenerate: Bool {
        switch bindStage {
        case .none: return false
        case .qr:   return qrAge >= 180 || remaining <= 0
        case .code: return remaining <= 0
        }
    }

    private var countdownText: String {
        guard remaining > 0 else { return "已超时" }
        return "还剩 \(remaining / 60):\(String(format: "%02d", remaining % 60))"
    }

    private var regenerateButton: some View {
        Button {
            Task { await startBind() }
        } label: {
            HStack(spacing: 6) {
                if startingBind { ProgressView().controlSize(.small) }
                Text(startingBind ? "正在生成…" : "重新生成")
                    .font(.ae(size: 14, weight: .medium))
            }
            .foregroundStyle(AE.accent)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(startingBind)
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
                            .font(.ae(size: 14.5))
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
                    .font(.ae(size: 11.5))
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
                        .font(.ae(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(botDisplayName)
                    .font(.ae(size: 16.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(stateDotColor)
                        .frame(width: 6, height: 6)
                    Text(stateText)
                        .font(.ae(size: 11.5))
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
                    .font(.ae(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Text(value)
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 11.5, weight: .semibold))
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
            .font(.ae(size: 12.5, weight: .semibold))
            .foregroundStyle(AE.textSecondary)
            .padding(.leading, 4)
            .padding(.top, 2)
    }

    private func emptyCard(_ title: String, _ sub: String) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.ae(size: 14)).foregroundStyle(AE.textPrimary)
            Text(sub).font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11.5))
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
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    Text(note)
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if speakMode == id {
                    Image(systemName: "checkmark")
                        .font(.ae(size: 12, weight: .semibold))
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
                                .font(.ae(size: 12))
                                .foregroundStyle(AE.textSecondary)
                            Spacer(minLength: 8)
                            Button("全不选") { choosePacks([]) }
                                .font(.ae(size: 12))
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
                .font(.ae(size: 15))
                .foregroundStyle(AE.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text("发送表情包")
                    .font(.ae(size: 14, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                Text("关掉就是一套都不发")
                    .font(.ae(size: 11.5))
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
                                .font(.ae(size: 15))
                                .foregroundStyle(AE.accent.opacity(0.7))
                        )
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(opt.name)
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text("\(opt.count) 张")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.ae(size: 18))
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
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    if !note.isEmpty {
                        Text(note)
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if qqModel == id {
                    Image(systemName: "checkmark")
                        .font(.ae(size: 12, weight: .semibold))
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
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    if !p.tagline.isEmpty {
                        Text(p.tagline)
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if p.id == effectivePersonaID {
                    Image(systemName: "checkmark")
                        .font(.ae(size: 12, weight: .semibold))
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
        // 2026-12-13 修「扫码完直接显示接入成功，根本没有验证码」：
        // 服务端扫码完成后 `bound`（= user_bound）就已经是 true，但 `verified=0` ——
        // 这时**聊天通道通了、AI 还没接**，网关只受理 6 位验证码
        // （见 `aevis_qqbot.py:2631` 的 `need_verify` / `stage="verify"`）。
        // 原来这里直接把 `bound` 置 true，立刻命中下面那句 `if bound { return }` 提前返回，
        // 「等验证码」那张卡片永远显示不出来 —— 用户看到的就是「直接绑定成功」。
        // 现在：need_verify 时**不算已绑定**，让它走「等验证码」那一支。
        let needVerifyFlag = ((d["need_verify"] as? Bool)
            ?? ((d["need_verify"] as? NSNumber)?.boolValue ?? false))
            || ((d["stage"] as? String) == "verify")
        bound = (((d["bound"] as? Bool) ?? false) && !needVerifyFlag)
        botName = (d["bot_name"] as? String) ?? ""
        appid = (d["bot_appid"] as? String) ?? (d["appid"] as? String) ?? ""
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
            // 第四态：已绑定。把绑定流程的临时状态清干净（清 taskID 会顺带停掉轮询）
            expiredTip = ""
            slowNet = false
            verifyCode = ""
            bindStage = .none
            taskID = ""
            await loadModels()
            if linkState != "online" && linkState != "error" { startStatePolling() }
            return
        }

        // 未绑定：服务端 stage 决定是停在「等扫码」还是「等验证码」。
        //
        // 2026-12-12 修「扫码连上后不弹验证码，卡在验证码这一步」：
        // 服务端口径（`aevis_qqbot.py:2553`）只发 `verify / verified / cred / none`，
        // 另带布尔 `need_verify`。**原来这里认的 `code_pending` 服务端从来不发**，
        // 于是 need_verify=true 时一个分支都不进 → `bindStage = .none`，
        // 用户退出再进页面（taskID 被 @State 清空）就永远看不到那张 6 位码卡片。
        // 现在按服务端真实字段判断；`verified` 不在这里当「等验证码」——那是已绑定。
        let needVerify = (d["need_verify"] as? Bool)
            ?? ((d["need_verify"] as? NSNumber)?.boolValue ?? false)
        let stage = (d["stage"] as? String) ?? ""
        if needVerify || stage == "verify" {
            // 「机器人已连上、只差 6 位码」这个状态**不要**再走 bind/start ——
            // 服务端此时已经有 active 记录，会回 4004「已经绑定过」，
            // 反而把流程打回原点。这里只需要把那张已经存在的码取出来显示。
            if verifyCode.isEmpty { await fetchBindCode() }
            bindStage = .code
        } else if stage == "cred" {
            // L1 刚成、码还没发：正常走一遍 start + 取码
            if taskID.isEmpty && enabled { await startBind() }
            if bound { return }      // 补码时服务端说 4004（已经绑过了）→ 上面的 loadStatus 已切成已绑定
            if verifyCode.isEmpty { await fetchBindCode() }
            bindStage = .code
        } else if taskID.isEmpty {
            bindStage = .none
        }
    }

    /// `POST /v1/qqbot/bind/start`：拿 `task_id` + 二维码 PNG + `qr_url`。
    /// 已经绑过（4004）就直接切已绑定视图，不停在扫码页。
    private func startBind() async {
        guard let token = session.token, !token.isEmpty else {
            err = "未登录"
            return
        }
        if startingBind { return }
        startingBind = true
        err = ""
        expiredTip = ""
        defer { startingBind = false }

        var req: [String: Any] = [:]
        let pid = effectivePersonaID
        if !pid.isEmpty { req["persona"] = pid }

        let j = try? await APIClient.request("/v1/qqbot/bind/start", method: "POST",
                                            body: req, token: token)
        guard let j else {
            err = "网络不通，稍后重试"
            return
        }
        let codeNum = (j["code"] as? NSNumber)?.intValue ?? 0
        if codeNum == 4004 {
            await loadStatus()
            return
        }
        guard codeNum == 0 || codeNum == 200 else {
            err = (j["msg"] as? String) ?? "拿不到绑定码"
            return
        }
        guard let d = j["data"] as? [String: Any] else {
            err = "服务端没返回二维码数据"
            return
        }

        let tid = (d["task_id"] as? String) ?? ""
        let qr = (d["qr"] as? String) ?? ""
        let qru = (d["qr_url"] as? String) ?? ""
        guard !tid.isEmpty, !qr.isEmpty else {
            err = "服务端没返回二维码"
            return
        }

        qrImageURL = URL(string: qr)
        qrOpenURL = qru.isEmpty ? nil : URL(string: qru)
        remaining = (d["expire"] as? NSNumber)?.intValue ?? 600
        qrAge = 0
        verifyCode = ""
        slowNet = false
        qrRefresh += 1
        bindStage = .qr
        // task_id 一变，`.task(id: taskID)` 自动重启倒计时 + 轮询
        taskID = tid
        if let p = d["persona"] as? String, !p.isEmpty { persona = p }
    }

    /// 整条绑定流程：1 秒一跳的倒计时 + **每 3 秒**一次 poll。
    ///
    /// 3 秒是硬要求：腾讯 `q.qq.com` 上游 2 秒必被限频（retcode 30012），
    /// 后端就算加了缓存，客户端也别再打死。失败不弹错，连续 3 次才显示一行淡色提示。
    private func runBindFlow() async {
        guard !bound, !taskID.isEmpty else { return }
        let total = Double(remaining > 0 ? remaining : 600)
        let deadline = Date().addingTimeInterval(total)
        var failures = 0
        var tick = 0

        while !Task.isCancelled {
            if bound { return }
            remaining = max(0, Int(deadline.timeIntervalSinceNow.rounded()))
            qrAge = max(0, Int(total) - remaining)

            if remaining <= 0 {
                expiredTip = "这次等待超时了，点「重新生成」再来一次"
                return
            }

            if tick % 3 == 0, let token = session.token, !token.isEmpty {
                if let j = await pollOnce(taskID: taskID, token: token),
                   let d = j["data"] as? [String: Any] {
                    failures = 0
                    slowNet = false

                    let st = (d["status"] as? String) ?? ""
                    let stage = (d["stage"] as? String) ?? ""
                    let nm = (d["bot_name"] as? String) ?? ""
                    let ap = (d["bot_appid"] as? String) ?? ""
                    if !nm.isEmpty { botName = nm }
                    if !ap.isEmpty { appid = ap }

                    if st == "done" {
                        if stage == "cred" {
                            // 已连上：切第 3 态，显示 6 位码（二维码收起）
                            let c = (d["code"] as? String) ?? ""
                            if !c.isEmpty {
                                verifyCode = c
                            } else {
                                await fetchBindCode()
                            }
                            bindStage = .code
                        } else {
                            // linked（或老服务端没给 stage）：以 status 为准
                            await loadStatus()
                            if bound { return }
                            if stage == "linked" { return }
                        }
                    } else if st == "expired" {
                        expiredTip = "二维码过期了，点「重新生成」换一张"
                        return
                    } else if st == "pending", tick % 9 == 0 {
                        // 兜底（2026-12-12）：用户扫码并在 QQ 里确认的那一刻，上游不一定
                        // 立刻把 poll 翻成 done+cred，但 `status` 的 `need_verify` 会先亮。
                        // 每 9 秒对一次 status，「等验证码」卡片就能自己顶上来，不会卡死。
                        await loadStatus()
                        if bound { return }
                        if bindStage == .code { return }
                    }
                } else {
                    failures += 1
                    slowNet = failures >= 3
                }
            }

            tick += 1
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    /// poll 的返回壳：`[String: Any]` 不是 `Sendable`，过 task group 时套一层
    /// `@unchecked Sendable` 的盒子（真值只在这一处读写，没有并发别名）。
    private final class PollBox: @unchecked Sendable {
        let json: [String: Any]?
        init(_ json: [String: Any]?) { self.json = json }
    }

    /// 单次 poll 最多等 5 秒（后端最多 200ms 就回，网络抖动时别一直挂着）。
    /// 用「和 5 秒计时器竞速」实现 —— 不改 `APIClient.request`，它是全 App 唯一请求入口。
    private func pollOnce(taskID: String, token: String) async -> [String: Any]? {
        let box = await withTaskGroup(of: PollBox.self) { group -> PollBox in
            group.addTask {
                PollBox(try? await APIClient.request(
                    "/v1/qqbot/bind/poll?task_id=\(taskID)", token: token))
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return PollBox(nil)
            }
            let first = await group.next() ?? PollBox(nil)
            group.cancelAll()
            return first
        }
        return box.json
    }

    /// 兜底取码：`GET /v1/qqbot/bind/code`（同一个账号复用同一张 6 位码）。
    private func fetchBindCode() async {
        guard let token = session.token, !token.isEmpty else { return }
        guard let j = try? await APIClient.request("/v1/qqbot/bind/code", token: token),
              let d = j["data"] as? [String: Any] else { return }
        let c = (d["code"] as? String) ?? ""
        if !c.isEmpty { verifyCode = c }
        let ap = (d["bot_appid"] as? String) ?? ""
        if !ap.isEmpty { appid = ap }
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
        // 绑定流程的临时状态要一起清（否则会残留上一张码的 code / 倒计时）
        verifyCode = ""
        taskID = ""
        qrImageURL = nil
        qrOpenURL = nil
        bindStage = .none
        remaining = 0
        qrAge = 0
        slowNet = false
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
}

// 工具开关的本地存储已搬走：工具是**全局**的，不再是按机器人一份的
// `aevis.qq.tools.<account>`。现在统一在 `ToolsView.swift` 的 `GlobalToolsStore`
// （key `aevis.tools.global`）里，QQ 页只负责显示「全局 · N 项」。

