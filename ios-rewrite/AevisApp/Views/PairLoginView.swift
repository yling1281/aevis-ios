import SwiftUI
import UIKit

/// 双端配对码登录（App ↔ 微信小程序）。
///
/// 为什么要有这个页面：微信禁止小程序跳转到外部 App，所以「在小程序里点一下就登录 App」
/// 这条路走不通（以前靠 `weixin://dl/business/…` 唤起 + ticket 轮询，2.72 已下线）。
/// 现在改成两端各出一个 6 位码、互相核对，任何一端确认错都配不上：
///
///   1. App 点「用小程序登录」→ `POST /v1/pair/init` 拿到自己的码（`initCode`），
///      用户把这串码输进小程序；
///   2. 或者用户先在小程序里生成码，再把码输给 App → `POST /v1/pair/join`，
///      后端会再下发一个属于 App 的新码（`join` 态展示它）；
///   3. 两端都有码后进入 `waiting_confirm`：App 显示**小程序那边**生成的码（`peerCode`），
///      用户肉眼核对两边是否一致 → `POST /v1/pair/confirm`；
///   4. 两端都确认 → `approved`，后端下发 `token` / `uid`，写进现有登录态（`Session.applyLogin`）。
///
/// 轮询 2 秒一次 `GET /v1/pair/status?pairId=…&side=app`；
/// **`onDisappear` 一定会 `cancel()` 轮询 Task**，否则退出页面后还在后台一直打接口。
///
/// 接口契约（后端同步实现）：
///   - `POST /v1/pair/init`    `{role:"app", device, platform:"ios"}` → `{pairId, code, expireSeconds}`
///   - `POST /v1/pair/join`    `{code, role:"app", device, platform:"ios"}` → `{pairId, code, peerDevice, status}`
///   - `GET  /v1/pair/status`  `?pairId=&side=app` → `{status, peerCode, peerDevice, peerApproved,
///                              myApproved, expireSeconds, token?, uid?}`
///   - `POST /v1/pair/confirm` `{pairId, side:"app", approve}` 
///   - `POST /v1/pair/cancel`  `{pairId, side:"app"}`
///
/// 注意信封：`APIClient.request` 会把 `data` 的键**平铺**到顶层但不覆盖已有键，
/// 而顶层 `code` 永远是信封里的 200 —— 所以业务字段（尤其 `code`）必须从 `data` 里取，
/// 不能读 `json["code"]`（否则拿到的永远是 200）。`PairAPI` 内部已统一按这个规则解析。
struct PairLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    /// 页面状态。契约里的 `init` 在 Swift 是关键字，这里叫 `initCode`，语义一一对应。
    enum PairState: Equatable {
        /// 还没开始：两个入口按钮
        case home
        /// 契约 `init`：本端出码，等用户在小程序里输入
        case initCode
        /// 本端输小程序的码（提交后展示后端回给本端的新码）
        case join
        /// `waiting_confirm`：核对小程序那边的确认码
        case confirm
        /// `approved`：正在落登录态（短暂态）
        case approved
        /// `rejected`：对方拒绝 / 本端点了「不是我」/ 凭证无效
        case rejected(String)
        /// `expired`：码过期
        case expired
    }

    @State private var state: PairState = .home
    @State private var pairId = ""
    /// 本端要念给用户、让他在小程序里输入的 6 位码
    @State private var myCode = ""
    /// 小程序那边生成的 6 位码（`waiting_confirm` 时给用户核对）
    @State private var peerCode = ""
    @State private var peerDevice = ""
    /// `join` 态输入框
    @State private var inputCode = ""
    /// `join` 态是否已提交（提交后把输入框换成「本端的新码 + 对方设备」）
    @State private var joinSubmitted = false
    @State private var busy = false
    @State private var tip = ""
    /// 码的绝对到期时刻（各端时间以服务端 `expireSeconds` 为准，每次轮询刷新）
    @State private var expireAt: Date?
    /// 本端还有一个「进行中」的配对（用于 `onDisappear` 时决定要不要通知后端取消）
    @State private var pairActive = false
    /// 轮询 Task。**必须保存引用**：`onDisappear` 里要 `cancel()`。
    @State private var pollTask: Task<Void, Never>?
    @FocusState private var codeFocused: Bool

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                backBar
                Text(title)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .padding(.top, 6)
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                content
                    .padding(.top, 20)
                if !tip.isEmpty {
                    tipRow
                        .padding(.top, 12)
                }
                Spacer(minLength: 24)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.paper.ignoresSafeArea())
        // 退出页面：先停轮询，再（尽力）告诉后端这次配对作废，避免对面一直挂着 waiting_confirm。
        .onDisappear {
            stopPolling()
            if pairActive && !pairId.isEmpty {
                let id = pairId
                Task { try? await PairAPI.cancel(pairId: id) }
            }
        }
    }

    private var backBar: some View {
        // 与「找回账号」同一个返回样式：系统 chevron + 44x44 触控区，不自绘图标
        Button {
            stopPolling()
            dismiss()
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AE.brandInk)
                .frame(width: 44, height: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("返回")
    }

    private var title: String {
        switch state {
        case .home:      return "用小程序登录"
        case .initCode:  return "在小程序里输入这串码"
        case .join:      return joinSubmitted ? "在小程序里输入这串码" : "输入小程序的码"
        case .confirm:   return "核对确认码"
        case .approved:  return "配对成功"
        case .rejected:  return "配对未完成"
        case .expired:   return "配对码已过期"
        }
    }

    private var subtitle: String {
        switch state {
        case .home:
            return "微信不允许小程序直接打开 App，所以需要两边各出一个 6 位码互相核对。全程不需要密码。"
        case .initCode:
            return "打开 Aevis 小程序，在「配对登录」里输入下面这串码；输完两端各出一个确认码，核对一致才算成功。"
        case .join:
            return joinSubmitted
                ? "把下面这串码输进小程序，然后核对小程序显示的确认码。"
                : "把小程序里显示的 6 位码填到下面，App 会回一个属于本机的码。"
        case .confirm:
            return "这是小程序那边生成的确认码。和小程序屏幕上显示的完全一致才点「确认」。"
        case .approved:
            return "正在写入登录状态，请稍候。"
        case let .rejected(reason):
            return reason
        case .expired:
            return "配对码有效期到了，重新生成一次即可。"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .home:
            homeContent
        case .initCode:
            codeCard(hint: "在小程序里输入这串码", code: myCode, device: "")
        case .join:
            joinContent
        case .confirm:
            confirmContent
        case .approved:
            approvedContent
        case .rejected, .expired:
            restartContent
        }
    }

    // MARK: - 各状态内容

    private var homeContent: some View {
        VStack(spacing: 10) {
            primaryButton("用小程序登录", icon: "qrcode", enabled: !busy) {
                Task { await startInit() }
            }
            secondaryButton("我有小程序的码") {
                tip = ""
                inputCode = ""
                joinSubmitted = false
                state = .join
            }
        }
    }

    private var joinContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if joinSubmitted {
                codeCard(hint: "在小程序里输入这串码", code: myCode, device: peerDevice)
                    .padding(.top, 4)
            } else {
                Text("小程序里的 6 位码")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                HStack(spacing: 8) {
                    Image(systemName: "number")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary)
                        .frame(width: 18)
                    TextField("6 位数字", text: $inputCode)
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AE.brandInk)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($codeFocused)
                        .onChange(of: inputCode) { value in
                            // 只留数字、最多 6 位：手输 / 粘贴都收敛成同一个形状
                            let digits = value.filter { $0.isNumber }
                            let clipped = String(digits.prefix(6))
                            if clipped != value { inputCode = clipped }
                        }
                }
                .padding(.horizontal, 12)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LK.well)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(codeFocused ? LK.focusLine : LK.hairline, lineWidth: 1)
                )
                .padding(.top, 8)

                primaryButton("连接", icon: nil, enabled: !busy && inputCode.count == 6) {
                    Task { await submitJoin() }
                }
                .padding(.top, 14)

                secondaryButton("返回") {
                    reset()
                }
                .padding(.top, 8)
            }
        }
        .onAppear { codeFocused = !joinSubmitted }
    }

    private var confirmContent: some View {
        VStack(spacing: 0) {
            codeCard(hint: "小程序那边生成的确认码", code: peerCode, device: peerDevice)
            Text("两边码一致才点「确认」；不一致说明这次配对被人插了进来，点「不是我」。")
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            HStack(spacing: 10) {
                primaryButton("确认", icon: nil, enabled: !busy) {
                    Task { await sendConfirm(true) }
                }
                secondaryButton("不是我", enabled: !busy) {
                    Task { await sendConfirm(false) }
                }
            }
            .padding(.top, 16)
        }
    }

    private var approvedContent: some View {
        HStack(spacing: 10) {
            ProgressView()
                .scaleEffect(0.9)
            Text("正在登录…")
                .font(.system(size: 15))
                .foregroundStyle(AE.brandInk)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
    }

    private var restartContent: some View {
        VStack(spacing: 0) {
            Text(state == .expired
                 ? "配对码有效期到了，重新生成一次即可。"
                 : "这次配对没有完成，可以重新开始。")
                .font(.system(size: 15))
                .foregroundStyle(AE.brandInk)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            primaryButton("重新开始", icon: nil, enabled: true) {
                reset()
            }
            .padding(.top, 18)
        }
    }

    // MARK: - 通用块

    /// 大号等宽码 + 说明 + 对方设备。`kerning` 让 6 个数字不挤在一起，方便当面念。
    private func codeCard(hint: String, code: String, device: String) -> some View {
        VStack(spacing: 0) {
            Text(hint)
                .font(.system(size: 13))
                .foregroundStyle(AE.textSecondary)
                .frame(maxWidth: .infinity)
            Text(code.isEmpty ? "······" : code)
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .kerning(6)
                .foregroundStyle(AE.brandInk)
                .padding(.top, 14)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("配对码 \(code.map { String($0) }.joined(separator: " "))")
            if !device.isEmpty {
                Text("对方设备：\(device)")
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.top, 10)
                    .frame(maxWidth: .infinity)
            }
            if let left = countdownText {
                Text(left)
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity)
            }
            if pairActive {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.75)
                    Text(waitingHint)
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
                .padding(.top, 16)
            }
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AE.brandCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(LK.hairline, lineWidth: 1)
        )
    }

    private var waitingHint: String {
        switch state {
        case .confirm:  return "等待小程序也确认…"
        case .join:     return "等待小程序确认…"
        default:        return "等待小程序输入这串码…"
        }
    }

    /// 剩余秒数：由每次轮询刷新后的 `expireAt` 现算，不额外起一个计时 Task。
    private var countdownText: String? {
        guard let expireAt = expireAt else { return nil }
        let left = max(0, Int(expireAt.timeIntervalSinceNow.rounded(.up)))
        return left > 0 ? "还剩 \(left) 秒" : "已过期"
    }

    private var tipRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
            Text(tip)
                .font(.system(size: 13))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(LK.bad)
    }

    // MARK: - 按钮样式（与登录页同一个观感：12 圆角、无渐变、无发光）

    private func primaryButton(
        _ text: String, icon: String?, enabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon = icon {
                    Image(systemName: icon).font(.system(size: 15, weight: .medium))
                }
                Text(text).font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(enabled ? Color.white : AE.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(enabled ? LK.accent : AE.accentSoft)
            )
        }
        .disabled(!enabled)
        .buttonStyle(AevisPressStyle(scale: 0.99))
    }

    private func secondaryButton(
        _ text: String, enabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AE.brandInk)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AE.brandCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(LK.hairline, lineWidth: 1)
                )
        }
        .disabled(!enabled)
        .buttonStyle(AevisPressStyle(scale: 0.99))
    }

    // MARK: - 行为

    @MainActor
    private func startInit() async {
        guard !busy else { return }
        busy = true
        tip = ""
        do {
            let r = try await PairAPI.start()
            pairId = r.pairId
            myCode = r.code
            peerCode = ""
            peerDevice = ""
            joinSubmitted = false
            pairActive = true
            applyExpire(r.expireSeconds)
            state = .initCode
            startPolling()
        } catch {
            tip = "生成配对码失败：\(error.localizedDescription)"
        }
        busy = false
    }

    @MainActor
    private func submitJoin() async {
        let code = inputCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 6, !busy else { return }
        busy = true
        tip = ""
        codeFocused = false
        do {
            let r = try await PairAPI.join(code: code)
            pairId = r.pairId
            myCode = r.code
            peerDevice = r.peerDevice
            peerCode = ""
            joinSubmitted = true
            pairActive = true
            applyExpire(r.expireSeconds)
            state = .join
            startPolling()
        } catch {
            tip = "配对失败：\(error.localizedDescription)"
        }
        busy = false
    }

    @MainActor
    private func sendConfirm(_ approve: Bool) async {
        guard !busy else { return }
        busy = true
        tip = ""
        do {
            try await PairAPI.confirm(pairId: pairId, approve: approve)
            if approve {
                // 本端已确认：继续轮询，等对面确认后拿 token（pollTask 还在跑）
                tip = ""
            } else {
                stopPolling()
                pairActive = false
                state = .rejected("你标记了「不是我」，这次配对已作废。")
            }
        } catch {
            tip = "确认失败：\(error.localizedDescription)"
        }
        busy = false
    }

    /// 回到首页并清空所有本地状态（后端那边的 pairId 由 `onDisappear` 的 cancel 收尾）
    private func reset() {
        stopPolling()
        pairActive = false
        state = .home
        pairId = ""
        myCode = ""
        peerCode = ""
        peerDevice = ""
        inputCode = ""
        joinSubmitted = false
        expireAt = nil
        tip = ""
    }

    private func applyExpire(_ seconds: Int) {
        guard seconds > 0 else { return }
        expireAt = Date().addingTimeInterval(TimeInterval(seconds))
    }

    // MARK: - 轮询（2 秒一次，必须可取消）

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            await pollLoop()
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    @MainActor
    private func pollLoop() async {
        while !Task.isCancelled {
            if !pairId.isEmpty {
                do {
                    let s = try await PairAPI.status(pairId: pairId)
                    await handle(s)
                    if isTerminal { return }
                } catch {
                    // 网络抖动 / 换线中：不终止轮询，下一轮再试（真正的失败交给过期兜底）
                    NSLog("[PairLogin] status 失败：\(error.localizedDescription)")
                }
            }
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                return          // 被 cancel()：直接退出循环
            }
        }
    }

    private var isTerminal: Bool {
        switch state {
        case .approved, .rejected, .expired: return true
        default: return false
        }
    }

    @MainActor
    private func handle(_ s: PairAPI.Status) async {
        applyExpire(s.expireSeconds)
        if !s.peerDevice.isEmpty { peerDevice = s.peerDevice }
        if !s.peerCode.isEmpty { peerCode = s.peerCode }

        switch s.status {
        case "waiting_join":
            // 还没人加入：保持在「出码」界面，别把用户正在看的码换掉
            if state != .initCode && state != .join {
                state = .initCode
            }
        case "waiting_confirm":
            if !peerCode.isEmpty { state = .confirm }
        case "approved":
            if s.token.isEmpty {
                // 只确认了一半、凭证还没下发：继续等，不要在没 token 时假装登录成功
                tip = "配对已确认，正在等服务器下发登录凭证…"
            } else {
                stopPolling()
                pairActive = false
                state = .approved
                await finishLogin(s)
            }
        case "rejected":
            stopPolling()
            pairActive = false
            state = .rejected(s.reason.isEmpty ? "对方拒绝了这次配对。" : s.reason)
        case "expired":
            stopPolling()
            pairActive = false
            state = .expired
        default:
            break
        }
    }

    /// 落登录态：走全 App 唯一的 `Session.applyLogin`（先验 token 再写 Keychain）。
    @MainActor
    private func finishLogin(_ s: PairAPI.Status) async {
        let ok = await session.applyLogin(token: s.token, email: s.email, uid: s.uid)
        guard ok else {
            state = .rejected("服务器下发的登录凭证无效，请重新配对。")
            return
        }
        AppGate.shared.toast = "已通过小程序登录"
        // 根视图看到 `Session.token` 非空会自动切主界面，这里只是把半窗收掉
        dismiss()
    }
}

// MARK: - 配对接口（只在本页使用，不污染 APIClient）

/// `/v1/pair/*` 五个接口的薄封装。
///
/// 解析规则固定为：业务字段一律从 `data` 里取（`APIClient.request` 会把 data 平铺到顶层，
/// 但**不覆盖**已存在的键，顶层 `code` 永远是信封的 200）。字段名同时兼容 camelCase 与
/// snake_case，后端两种写法任一都能吃。
private enum PairAPI {
    /// 与安卓 / 小程序一致的设备名，给对面看「是哪台机器」
    static var deviceName: String { UIDevice.current.name }

    struct InitResult {
        let pairId: String
        let code: String
        let expireSeconds: Int
    }

    struct JoinResult {
        let pairId: String
        let code: String
        let peerDevice: String
        let status: String
        let expireSeconds: Int
    }

    struct Status {
        let status: String
        let peerCode: String
        let peerDevice: String
        let peerApproved: Bool
        let myApproved: Bool
        let expireSeconds: Int
        let token: String
        let uid: String
        let email: String
        let reason: String
    }

    // MARK: 字段取值小工具

    private static func envelope(_ json: [String: Any]) -> [String: Any] {
        (json["data"] as? [String: Any]) ?? json
    }

    private static func text(_ d: [String: Any], _ keys: [String]) -> String {
        for k in keys {
            if let s = d[k] as? String, !s.isEmpty { return s }
            if let n = d[k] as? NSNumber { return n.stringValue }
        }
        return ""
    }

    /// 只认 6 位数字：防止把信封里的 `code: 200` 当成配对码
    private static func sixDigitCode(_ d: [String: Any], _ keys: [String]) -> String {
        let raw = text(d, keys)
        return raw.count == 6 && raw.allSatisfy({ $0.isNumber }) ? raw : ""
    }

    private static func intValue(_ d: [String: Any], _ keys: [String]) -> Int {
        for k in keys {
            if let n = d[k] as? NSNumber { return n.intValue }
            if let s = d[k] as? String, let v = Int(s) { return v }
        }
        return 0
    }

    private static func flag(_ d: [String: Any], _ keys: [String]) -> Bool {
        for k in keys {
            if let b = d[k] as? Bool { return b }
            if let n = d[k] as? NSNumber { return n.intValue != 0 }
            if let s = d[k] as? String {
                return s == "1" || s.lowercased() == "true"
            }
        }
        return false
    }

    private static var platformBody: [String: Any] {
        ["role": "app", "device": deviceName, "platform": "ios"]
    }

    // MARK: 五个接口

    static func start() async throws -> InitResult {
        let json = try await APIClient.request(
            "/v1/pair/init", method: "POST", body: platformBody)
        let d = envelope(json)
        let pairId = text(d, ["pairId", "pair_id", "id"])
        let code = sixDigitCode(d, ["code", "pairCode", "pair_code"])
        guard !pairId.isEmpty, !code.isEmpty else {
            throw APIError.decode("配对初始化返回不完整")
        }
        let expire = intValue(d, ["expireSeconds", "expire_seconds"])
        return InitResult(pairId: pairId, code: code, expireSeconds: expire > 0 ? expire : 120)
    }

    static func join(code: String) async throws -> JoinResult {
        var body = platformBody
        body["code"] = code
        let json = try await APIClient.request(
            "/v1/pair/join", method: "POST", body: body)
        let d = envelope(json)
        let pairId = text(d, ["pairId", "pair_id", "id"])
        let mine = sixDigitCode(d, ["code", "pairCode", "pair_code"])
        guard !pairId.isEmpty, !mine.isEmpty else {
            throw APIError.decode("配对返回不完整，请核对码是否正确")
        }
        let expire = intValue(d, ["expireSeconds", "expire_seconds"])
        return JoinResult(
            pairId: pairId,
            code: mine,
            peerDevice: text(d, ["peerDevice", "peer_device"]),
            status: text(d, ["status"]),
            expireSeconds: expire > 0 ? expire : 120
        )
    }

    static func status(pairId: String) async throws -> Status {
        let id = pairId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? pairId
        let json = try await APIClient.request("/v1/pair/status?pairId=\(id)&side=app")
        let d = envelope(json)
        return Status(
            status: text(d, ["status"]),
            peerCode: sixDigitCode(d, ["peerCode", "peer_code"]),
            peerDevice: text(d, ["peerDevice", "peer_device"]),
            peerApproved: flag(d, ["peerApproved", "peer_approved"]),
            myApproved: flag(d, ["myApproved", "my_approved"]),
            expireSeconds: intValue(d, ["expireSeconds", "expire_seconds"]),
            token: text(d, ["token"]),
            uid: text(d, ["uid"]),
            email: text(d, ["email", "account"]),
            reason: text(d, ["reason", "message", "detail"])
        )
    }

    static func confirm(pairId: String, approve: Bool) async throws {
        _ = try await APIClient.request(
            "/v1/pair/confirm", method: "POST",
            body: ["pairId": pairId, "side": "app", "approve": approve])
    }

    static func cancel(pairId: String) async throws {
        _ = try await APIClient.request(
            "/v1/pair/cancel", method: "POST",
            body: ["pairId": pairId, "side": "app"])
    }
}
