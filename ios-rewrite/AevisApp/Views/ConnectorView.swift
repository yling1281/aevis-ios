import SwiftUI
import UIKit

/// 设置 → 连接器：服务端代理的小米生态绑定页（2027-01-02，规格见 docs/CONNECTOR-MI-SPEC.md §10）。
///
/// 两张卡，互相独立：
/// - **米家**：扫码绑定（零密码）。客户端只做「出示二维码 → 轮询 → 勾选 AI 白名单」，
///   小米账号凭据全部留在服务端；二维码用现成的 `PayQRCodeRenderer` 本地绘制。
/// - **Zepp Life（原小米运动）**：账密绑定（该云无任何免密/扫码通道，见规格 §4/§7）。
///   凭据加密存服务端，客户端只展示近 7 天步数/睡眠/静息心率。
///
/// AI 控制工具（mi_control / mi_read）由服务端在聊天 tools 里执行，本页只管理绑定与白名单。
struct ConnectorView: View {
    @ObservedObject private var session = Session.shared

    // 顶部状态（`GET /v1/connector/status` 决定两卡初始态）
    @State private var status = APIClient.ConnectorStatus()
    @State private var loadingStatus = false
    @State private var errorText = ""

    // MARK: 卡1 米家
    @State private var miPhase: MIPhase = .idle
    @State private var qrImage: UIImage?
    @State private var pollToken = ""
    @State private var secondsLeft = 0
    @State private var miDevices: [APIClient.MiConnectorDevice] = []
    @State private var miBusy = false
    @State private var miError = ""
    @State private var confirmMiUnbind = false

    // MARK: 卡2 Zepp Life
    @State private var zeppAccount = ""
    @State private var zeppPassword = ""
    @State private var zeppBusy = false
    @State private var zeppDays: [APIClient.ZeppDay] = []
    @State private var zeppError = ""
    @State private var confirmZeppUnbind = false

    enum MIPhase: Equatable {
        case idle          // 未在扫码（未绑定态展示 / 扫码失败复位）
        case starting      // 正在出码
        case waiting       // 码已出，等待扫码
        case scanned       // 已扫码，等手机确认
        case confirmed     // 绑定成功（展示设备多选）
        case expired       // 二维码过期
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("绑定小米生态账号，让 AI 能控制你的米家设备、读懂你的手环健康数据。凭据只保存在 Aevis 服务端，手机上不落地；可随时解绑。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if loadingStatus && !status.miBound && !status.zeppBound {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.8)
                        Text("正在读取绑定状态…").font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    }
                }
                if !errorText.isEmpty {
                    Text(errorText).font(.ae(size: 12)).foregroundStyle(Color.red.opacity(0.85))
                }

                mijiaCard
                zeppCard
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 44)
        }
        .appBackground()
        .aetopBackPill(title: "连接器", subtitle: "米家 · 运动健康", accessibilityText: "返回设置")
        .hidesCapsuleDock()
        .onAppear { Task { await loadStatus() } }
        .confirmationDialog("解绑米家账号？", isPresented: $confirmMiUnbind, titleVisibility: .visible) {
            Button("解绑", role: .destructive) { Task { await unbindMi() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("服务端会删除保存的小米凭据与设备白名单，AI 将无法再控制米家设备。")
        }
        .confirmationDialog("解绑 Zepp Life 账号？", isPresented: $confirmZeppUnbind, titleVisibility: .visible) {
            Button("解绑", role: .destructive) { Task { await unbindZepp() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("服务端会删除保存的 Zepp 凭据，健康数据将不再同步。")
        }
    }

    // MARK: - 卡1 米家

    @ViewBuilder private var mijiaCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "house")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 26, height: 26)
                    .background(AE.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                Text("米家").font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                Spacer(minLength: 4)
                if status.miBound {
                    Text("已绑定").font(.ae(size: 11.5, weight: .medium)).foregroundStyle(AE.accent)
                }
            }

            switch miPhase {
            case .idle, .starting:
                if status.miBound && miPhase == .idle {
                    boundMiBody
                } else {
                    unboundMiBody
                }
            case .waiting, .scanned, .expired:
                qrBody
            case .confirmed:
                confirmedMiBody
            }

            if !miError.isEmpty {
                Text(miError).font(.ae(size: 12)).foregroundStyle(Color.red.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, tintOpacity: 0.10)
    }

    /// 未绑定（或主动退出扫码态）的默认形态。
    private var unboundMiBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("用米家 App / 小米手机相机 / 微信扫一扫，确认后自动绑定。全程不需要输入小米账号密码。")
                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await startMiQr() }
            } label: {
                HStack(spacing: 6) {
                    if miPhase == .starting { ProgressView().scaleEffect(0.7) }
                    Text(miPhase == .starting ? "正在出码…" : "扫码绑定米家")
                        .font(.ae(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
            }
            .buttonStyle(.plain).disabled(miPhase == .starting)
        }
    }

    /// 扫码态：大码 + 说明 + 倒计时 + 状态行。
    private var qrBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if miPhase == .expired {
                Text("二维码已过期").font(.ae(size: 13, weight: .medium)).foregroundStyle(AE.textPrimary)
                Button {
                    Task { await startMiQr() }
                } label: {
                    Text("重新出码").font(.ae(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
                }.buttonStyle(.plain)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(Color.white).frame(width: 230, height: 230)
                    if let img = qrImage {
                        Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                            .frame(width: 206, height: 206)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
                Text("用米家 App / 小米手机相机 / 微信扫一扫，确认后自动绑定")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                if miPhase == .scanned {
                    Text("已扫码，请在手机上确认").font(.ae(size: 13, weight: .semibold))
                        .foregroundStyle(AE.accent).frame(maxWidth: .infinity, alignment: .center)
                } else {
                    Text("二维码剩余 \(secondsLeft) 秒")
                        .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                Button {
                    miPhase = .idle
                    pollToken = ""
                } label: {
                    Text("取消").font(.ae(size: 13)).foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.plain)
            }
        }
    }

    /// 绑定成功后：设备多选勾选 AI 白名单。
    private var confirmedMiBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("绑定成功！勾选允许 AI 控制的设备：")
                .font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.textPrimary)
            if miDevices.isEmpty {
                Text("没有读到设备。如果设备在共享家庭里，可能是该家庭没有开放给第三方。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
            }
            ForEach(miDevices) { d in
                deviceRow(d)
            }
            Button {
                miPhase = .idle
                Task { await loadStatus() }
            } label: {
                Text("完成").font(.ae(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
            }.buttonStyle(.plain)
        }
    }

    /// 已绑定态：账号打码 + 设备白名单 + 解绑。
    private var boundMiBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("绑定账号：\(Self.maskId(status.miUserId))")
                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
            if miDevices.isEmpty {
                Text(miBusy ? "正在读取设备…" : "没有读到设备。如果设备在共享家庭里，可能是该家庭没有开放给第三方。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
            }
            ForEach(miDevices) { d in
                deviceRow(d)
            }
            HStack(spacing: 10) {
                Button {
                    Task { await loadMiDevices() }
                } label: {
                    Text(miBusy ? "同步中…" : "刷新设备").font(.ae(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(AE.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11)).foregroundStyle(AE.accent)
                }.buttonStyle(.plain).disabled(miBusy)
                Button { confirmMiUnbind = true } label: {
                    Text("解绑").font(.ae(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 11)).foregroundStyle(Color.red.opacity(0.85))
                }.buttonStyle(.plain)
            }
        }
    }

    /// 单行设备：名称 + 白名单勾选（勾选变化即整表 POST whitelist）。
    private func deviceRow(_ d: APIClient.MiConnectorDevice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: d.allowed ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17))
                .foregroundStyle(d.allowed ? AE.accent : AE.textSecondary.opacity(0.6))
            VStack(alignment: .leading, spacing: 1) {
                Text(d.name).font(.ae(size: 13.5, weight: .medium)).foregroundStyle(AE.textPrimary).lineLimit(1)
                if !d.model.isEmpty {
                    Text(d.model).font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { toggleWhitelist(d) }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(d.name)，允许 AI 控制")
    }

    private func toggleWhitelist(_ d: APIClient.MiConnectorDevice) {
        guard let idx = miDevices.firstIndex(where: { $0.did == d.did }) else { return }
        let flipped = APIClient.MiConnectorDevice(did: d.did, name: d.name, model: d.model, allowed: !d.allowed)
        miDevices[idx] = flipped
        let dids = miDevices.filter(\.allowed).map(\.did)
        let t = session.token
        Task {
            do {
                try await APIClient.miWhitelist(token: t, dids: dids)
            } catch {
                // 回滚勾选，别让 UI 和服务端说两套话
                if let back = miDevices.firstIndex(where: { $0.did == d.did }) {
                    miDevices[back] = APIClient.MiConnectorDevice(did: d.did, name: d.name, model: d.model, allowed: d.allowed)
                }
                miError = APIError.userFacingMessageSelf(error)
            }
        }
    }

    // MARK: - 卡2 Zepp Life

    @ViewBuilder private var zeppCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "figure.walk")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 26, height: 26)
                    .background(AE.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                Text("小米运动健康").font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                Spacer(minLength: 4)
                if status.zeppBound {
                    Text("已绑定").font(.ae(size: 11.5, weight: .medium)).foregroundStyle(AE.accent)
                }
            }

            if status.zeppBound {
                boundZeppBody
            } else {
                unboundZeppBody
            }

            if !zeppError.isEmpty {
                Text(zeppError).font(.ae(size: 12)).foregroundStyle(Color.red.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, tintOpacity: 0.10)
    }

    private var unboundZeppBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("需使用 Zepp Life（原小米运动）App 同步手环数据；账号密码将加密存储在服务端，仅用于连接 Zepp 云，可随时解绑。")
                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("手机号或邮箱（Zepp Life 账号）", text: $zeppAccount)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.ae(size: 14)).foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(AE.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            SecureField("Zepp Life 密码", text: $zeppPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.ae(size: 14)).foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(AE.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            Button {
                Task { await bindZepp() }
            } label: {
                HStack(spacing: 6) {
                    if zeppBusy { ProgressView().scaleEffect(0.7) }
                    Text(zeppBusy ? "绑定中…" : "绑定")
                        .font(.ae(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
            }
            .buttonStyle(.plain).disabled(zeppBusy || zeppAccount.isEmpty || zeppPassword.isEmpty)
        }
    }

    /// 已绑定：账号打码 + 近 7 天数据小卡 + 解绑。
    private var boundZeppBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("绑定账号：\(Self.maskId(status.zeppAccount))")
                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
            if zeppDays.isEmpty {
                Text("暂无健康数据。请确认手环已在 Zepp Life App 里同步。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(zeppDays) { day in
                        HStack {
                            Text(day.date).font(.ae(size: 12)).foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 6)
                            Text("\(day.steps) 步")
                                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                            Text(String(format: "睡眠 %.1fh", day.sleepHours))
                                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                            Text(day.restingHr > 0 ? "静息 \(day.restingHr)" : "—")
                                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                        }
                    }
                }
                .padding(10)
                .background(AE.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
            Button { confirmZeppUnbind = true } label: {
                Text("解绑").font(.ae(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 11)).foregroundStyle(Color.red.opacity(0.85))
            }.buttonStyle(.plain)
        }
    }

    // MARK: - 动作

    @MainActor
    private func loadStatus() async {
        loadingStatus = true
        errorText = ""
        do {
            status = try await APIClient.connectorStatus(token: session.token)
            if status.miBound { await loadMiDevices() }
            if status.zeppBound { await loadZeppHealth() }
        } catch {
            errorText = APIError.userFacingMessageSelf(error)
        }
        loadingStatus = false
    }

    @MainActor
    private func loadMiDevices() async {
        miBusy = true
        do {
            miDevices = try await APIClient.miDevices(token: session.token)
        } catch {
            miError = APIError.userFacingMessageSelf(error)
        }
        miBusy = false
    }

    @MainActor
    private func startMiQr() async {
        miError = ""
        miPhase = .starting
        do {
            let s = try await APIClient.miQrStart(token: session.token)
            qrImage = PayQRCodeRenderer.make(s.qrUrl, side: 206)
            pollToken = s.pollToken
            secondsLeft = max(30, s.expiresIn)
            miPhase = .waiting
            await pollMiQr()
        } catch {
            miPhase = .idle
            miError = APIError.userFacingMessageSelf(error)
        }
    }

    /// 每 2 秒轮询一次，直到 confirmed / expired / 用户取消（miPhase 被改回 idle）。
    @MainActor
    private func pollMiQr() async {
        while miPhase == .waiting || miPhase == .scanned {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard miPhase == .waiting || miPhase == .scanned else { return }
            do {
                let r = try await APIClient.miQrPoll(token: session.token, pollToken: pollToken)
                switch r.state {
                case .confirmed:
                    if !r.devices.isEmpty { miDevices = r.devices }
                    miPhase = .confirmed
                    await loadStatus()
                    return
                case .scanned:
                    miPhase = .scanned
                case .expired:
                    miPhase = .expired
                    return
                default:
                    break
                }
            } catch {
                // 单次轮询失败不终止流程（网络抖动常见），下一轮重试
            }
        }
    }

    @MainActor
    private func unbindMi() async {
        miError = ""
        do {
            try await APIClient.miUnbind(token: session.token)
            miDevices = []
            status.miBound = false
            miPhase = .idle
        } catch {
            miError = APIError.userFacingMessageSelf(error)
        }
    }

    @MainActor
    private func bindZepp() async {
        zeppError = ""
        zeppBusy = true
        defer { zeppBusy = false }
        do {
            _ = try await APIClient.zeppBind(token: session.token,
                                             account: zeppAccount.trimmingCharacters(in: .whitespaces),
                                             password: zeppPassword)
            zeppPassword = ""
            status.zeppBound = true
            await loadZeppHealth()
        } catch {
            zeppError = APIError.userFacingMessageSelf(error)
        }
    }

    @MainActor
    private func loadZeppHealth() async {
        do {
            zeppDays = try await APIClient.zeppHealth(token: session.token, days: 7)
        } catch {
            zeppError = APIError.userFacingMessageSelf(error)
        }
    }

    @MainActor
    private func unbindZepp() async {
        zeppError = ""
        do {
            try await APIClient.zeppUnbind(token: session.token)
            zeppDays = []
            status.zeppBound = false
        } catch {
            zeppError = APIError.userFacingMessageSelf(error)
        }
    }

    // MARK: - 工具

    /// 账号 / userId 打码：保留首尾各 2 位，中间换 *（短的整串打码）。
    static func maskId(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "—" }
        guard s.count > 4 else { return String(repeating: "*", count: s.count) }
        let head = String(s.prefix(2)), tail = String(s.suffix(2))
        return head + String(repeating: "*", count: s.count - 4) + tail
    }
}

extension APIError {
    /// View 层统一入口：转成用户能看懂的一句话（线路/业务码文案全走 `userFacingMessage`）。
    static func userFacingMessageSelf(_ error: Error) -> String {
        if let api = error as? APIError {
            switch api {
            case let .http(code, msg): return userFacingMessage(code: code, serverMessage: msg)
            case let .decode(m): return m
            case .offline: return api.localizedDescription
            }
        }
        let m = error.localizedDescription
        return m.isEmpty ? "操作失败，请稍后再试" : m
    }
}
