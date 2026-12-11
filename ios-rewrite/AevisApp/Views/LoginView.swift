import SwiftUI
import UIKit
import WebKit
import AuthenticationServices

// MARK: - 登录相关界面的视觉令牌（本文件专用）
//
// 收敛规则（改样式只改这里，别在 View 里撒魔法数）：
//   · 一个强调色 LK.accent（墨靛深 #2F3A56）+ 一种页面底 Color.paper + 白卡 + 1px 细描边；
//   · 不用渐变、不用发光、不用多层阴影；层次靠留白、描边、字重；
//   · 圆角只用 16（卡片）/ 12（输入框、按钮）/ 10（小按钮）；不用 Capsule 药丸；
//   · 字号只用 22 / 16 / 13 / 12 四档；不用 .rounded 设计，不用 27+ 的夸大头图字。
enum LK {
    /// 唯一强调色：主按钮实底、选中标记
    static let accent = AE.accentDeep
    /// 输入框内底（比卡片深一档，保证输入区有边界感）
    static let well = AE.brandWell
    /// 1px 细描边：浅色暖灰 / 深色低透明白
    static let hairline = Color.adaptive(dark: Color.white.opacity(0.14), light: Color.hex(0xE3DED4))
    /// 聚焦描边（比 hairline 深，浅色变深、深色变亮）
    static let focusLine = AE.brandInk.opacity(0.55)
    /// 状态色：只用于小圆点/一行文字，不铺整块背景
    static let ok = Color.adaptive(dark: Color.hex(0x6FCF97), light: Color.hex(0x1E7A4E))
    /// 延迟第二档（80–200ms 的黄绿）：介于绿和橙之间，绿色够深以免在浅底上发飘
    static let lime = Color.adaptive(dark: Color.hex(0xB7D06A), light: Color.hex(0x6B8F1B))
    static let warn = Color.adaptive(dark: Color.hex(0xF0B36B), light: Color.hex(0xB26A00))
    static let bad = Color.adaptive(dark: Color.hex(0xF08A84), light: Color.hex(0xC0392B))
}

/// 登录页（2026-11-22 改版 · 去 AI 味）。
///
/// 用户原话：「界面有些怪怪的，一股 AI 味」。旧版的问题被逐条拆掉：
///   ✗ 顶部两团柔紫/暖橙发光圆（`Circle().blur(40)`）
///   ✗ 柔紫 #9B8AF0 当主色（按钮/链接/图标到处都是）
///   ✗ logo 带紫色光晕投影、卡片带紫雾投影、按钮带发光阴影
///   ✗ 27pt rounded bold 大标语 + 76pt 贴纸感 logo
///   ✗ 52pt 彩色圆形「贴纸」第三方入口
///   ✗ 药丸胶囊主按钮（Capsule + 50pt 高）
///   ✗ 半透明柔紫胶囊提示条
///
/// 现在：中性浅灰底 `Color.paper` + 一张白卡（1px 暖灰描边、16 圆角）。
/// 唯一强调色是墨靛深 `AE.accentDeep`；层次靠留白和描边，不靠渐变与发光。
/// 字号只有四档：22 semibold（页标题）/ 16（输入框、主按钮）/ 13（说明、链接）/ 12（脚注）。
/// 登录内容仍然一屏放下（矮屏收紧），不引入 ScrollView。
///
/// 规矩（功能一点没动）：
///   · 未勾协议点按钮 → 提示「请先阅读并同意用户协议和隐私政策。」（真的拦住提交）；
///   · 微信 / QQ 需要真实授权，点了只给明确提示，**绝不假装登录成功**；
///   · QQ / 微信 / 微博 / 抖音都走 `ASWebAuthenticationSession` 跳系统浏览器（微信自 2.72 起
///     改由后端聚合中转 login.uz6.cn 下发地址），服务端 302 回 `aevis://login?…`；
///   · 扫码走 `/v1/auth/wx/qr/create` + `/poll`，二维码用 CoreImage 现画（不引第三方库）。
///   · 所有登录方式统一走 `session.applyLogin(token:email:)`：先 `/v1/me` 验 token，通过才落登录态。
struct LoginView: View {
    @EnvironmentObject private var session: Session

    enum Mode { case code, password }
    @State private var mode: Mode = .code

    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var agree = false
    @State private var busy = false
    @State private var tip = ""
    /// 验证码重发冷却剩余秒数（>0 时禁点，倒计时到 0 恢复可发）
    @State private var resendLeft = 0
    /// 冷却的绝对到期时刻：App 切后台被挂起后回到前台，用它重算剩余秒数，
    /// 避免逐秒递减的 Task 停摆导致本地冷却比服务端 60s 多挡好几分钟。
    @State private var resendUntil: Date? = nil

    @State private var showRecover = false
    /// 忘记密码（邮箱 + 验证码 + 新密码 → 重置即登录）。与「找回账号」是两个不同入口：
    /// 找回账号只发验证码验归属，不重置密码；这里走 `/v1/auth/password/reset`。
    @State private var showReset = false
    @State private var showLines = false
    @State private var showRegister = false
    @State private var showTerms = false
    @State private var showPrivacy = false
    @State private var qqSheet = false
    /// 双端配对码登录（App ↔ 小程序）。微信禁止小程序跳转外部 App，
    /// 所以「在小程序里点一下就登录」改成两端各出一个 6 位码互相核对，见 `PairLoginView`。
    @State private var showPair = false
    @State private var wxQR: APIClient.WXQR? = nil
    /// 聚合登录入口（`/v1/auth/social/providers` 下发，进页面拉一次；失败静默不显示）。
    /// **2.72 起只过滤 qq / wx / wechat**：上面那排已有真实「微信」「QQ」按钮，再放一个会重复；
    /// douyin / tiktok 已放开（后端对它们也统一 302 回 `aevis://login?…`，见 `loadSocialProviders`）。
    @State private var socialProviders: [APIClient.SocialProvider] = []
    /// 第三方账号没邮箱时，回跳中心扣住 token 并置这个 intent；本页据此 push 绑定页。
    @ObservedObject private var loginReturn = LoginReturnCenter.shared
    /// `ASWebAuthenticationSession` 必须强引用持有，否则 `start()` 回来就被释放、
    /// 授权页刚弹出就消失。和 QQ 的 `authSession` 同一个理由。
    @State private var socialAuth: SocialWebAuth?
    /// 顶部胶囊用的线路 id 镜像。`apiLineId` 存在 UserDefaults 里，**变化不会触发 SwiftUI 重绘**，
    /// 而线路半窗和「设置 → 服务器状态」页都能改它，所以这里留一份 @State，在关窗/回到前台时对齐。
    @State private var lineID: String = APIClient.activeLine.id
    @FocusState private var focused: Field?
    /// Hashable 是 `.focused($focused, equals:)` 的硬要求，也是 fieldBox 里 `focused == field` 比较的前提
    enum Field: Hashable { case email, password, code }

    private var canSubmit: Bool {
        guard agree, !busy else { return false }
        if mode == .code { return email.contains("@") && code.count == 6 }
        return email.contains("@") && password.count >= 8
    }

    private var buttonTitle: String {
        return mode == .code ? "验证并登录" : "登录"
    }

    /// 发送验证码按钮文案：倒计时中显示剩余秒数，禁用态与文案共用同一条件。
    private var sendCodeTitle: String {
        if busy { return "发送中" }
        if resendLeft > 0 { return "重新发送 \(resendLeft)s" }
        return "发送验证码"
    }

    /// 启动 60 秒重发冷却。保存绝对到期时刻，主线程 Task 每秒用它**重算**剩余秒数：
    /// App 切后台 Task 被挂起，回来后 `timeIntervalSinceNow` 已反映真实流逝时间，
    /// 若服务端 60s 早已过期则立刻得到 0、按钮马上可点，不会多挡几分钟。
    @MainActor
    private func startResendCountdown() {
        let until = Date().addingTimeInterval(60)
        resendUntil = until
        resendLeft = 60
        Task { @MainActor in
            while true {
                let left = max(0, Int(until.timeIntervalSinceNow.rounded(.up)))
                resendLeft = left
                if left <= 0 {
                    resendUntil = nil       // 到期清空，标识冷却结束
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    var body: some View {
        // 一屏布局：GeometryReader 量可用高度，矮屏（iPhone SE）收紧留白，
        // 绝不用 ScrollView —— 登录页不允许上下滚动。
        GeometryReader { geo in
            let compact = geo.size.height < 700

            ZStack {
                // 统一浅色底：不再有柔紫/暖橙发光圆团
                Color.paper.ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { focused = nil }

                VStack(alignment: .leading, spacing: 0) {
                    topBar
                    // 被封禁 / 冻结 / 注销被踢回来时，先告诉用户真实原因（不是「登录已过期」）
                    if let code = session.signOutCode {
                        signOutBanner(code: code)
                    }
                    header(compact: compact)
                        .padding(.top, compact ? 16 : 26)
                    formCard
                        .padding(.top, compact ? 14 : 20)
                    if !tip.isEmpty { tipBanner.padding(.top, 10) }
                    submitButton
                        .padding(.top, compact ? 12 : 16)
                    agreementRow
                        .padding(.top, compact ? 6 : 8)
                    Spacer(minLength: 8)
                    sectionLabel("其他登录方式")
                    thirdPartyRow
                        .padding(.top, 10)
                    pairLoginEntry
                        .padding(.top, compact ? 6 : 8)
                    // 第三方聚合登录（微博 / 抖音…）：数据来自后端，拉不到就整排不出现
                    if !socialProviders.isEmpty {
                        socialRow
                            .padding(.top, 8)
                    }
                    recoverLink
                        .padding(.top, compact ? 8 : 10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, compact ? 20 : 24)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
        }
        .background(Color.paper.ignoresSafeArea())
        .sheet(isPresented: $showRecover) { RecoverView() }
        // 忘记密码：默认带上登录页已经填好的邮箱，省一次输入
        .sheet(isPresented: $showReset) { ResetPasswordView(email: email) }
        .sheet(isPresented: $showLines) { LineSheet() }
        .fullScreenCover(isPresented: $showRegister) { RegisterView() }
        .sheet(isPresented: $showTerms) { AgreementWebView(name: .terms) }
        .sheet(isPresented: $showPrivacy) { AgreementWebView(name: .privacy) }
        .sheet(isPresented: $qqSheet) {
            QQSheet(email: email) { token, boundEmail in
                qqSheet = false
                // 根视图的 `.onOpenURL` 也会收到同一个 token。谁先到谁登记，
                // 只有登记成功的一方 applyLogin，避免重复登录 / 覆盖邮箱。
                //
                // 2026-12-09：**这里是全 App 唯一的 token claim 点**。
                // QQSheet.completion 里原来也 claim 了一次，导致走到这里时
                // 第二次 claim 必然 false → 直接 return → session.applyLogin 永不执行
                // （现象：服务端 token 已换出、App 却停在登录页，且没有任何报错）。
                let claimed = LoginReturnCenter.shared.claim(token: token)
                NSLog("[QQLogin] LoginView.onToken tokenLen=\(token.count) claimed=\(claimed)")
                guard claimed else { return }
                // 用户可见的「凭据已收下」信号：真机上没 Xcode 也能靠这条 toast 判断
                // 「服务端 token 到了、接下来是 applyLogin 的事」。
                AppGate.shared.toast = "QQ 登录成功，正在同步账号…"
                Task {
                    let ok = await session.applyLogin(token: token, email: boundEmail)
                    if !ok { AppGate.shared.toast = "QQ 登录失败：账号无效或已失效，请重试" }
                }
            }
        }
        .sheet(item: Binding(
            get: { wxQR.map { WXItem(info: $0) } },
            set: { if $0 == nil { wxQR = nil } }
        )) { item in
            WxQRView(info: item.info) { token, needEmail in
                Task { await finishWeChat(token: token, needEmail: needEmail) }
            }
        }
        // 双端配对码登录（App ↔ 小程序）：和 QQ / 微信扫码一样用 sheet 半窗，
        // PairLoginView 内部自带返回栏，退出时 onDisappear 会停轮询并通知后端作废。
        .sheet(isPresented: $showPair) { PairLoginView() }
        // 线路可能被两处改掉：本页的半窗、以及「设置 → 服务器状态」。
        // apiLineId 在 UserDefaults 里，变了不会自动触发重绘，所以这两处手动对齐胶囊。
        .onAppear { syncLineID() }
        .onChange(of: showLines) { shown in
            if !shown { syncLineID() }
        }
        // 聚合登录入口：进页面拉一次。失败一概静默（见 loadSocialProviders）。
        .task { await loadSocialProviders() }
        .onDisappear { socialAuth?.cancel() }
        // need_email=1：push 完整二级页，绑定成功前 LoginReturnCenter 不会放行主界面。
        .navigationDestination(isPresented: Binding(
            get: { loginReturn.pendingEmailBind != nil },
            set: { if !$0 { loginReturn.pendingEmailBind = nil } }
        )) {
            if let intent = loginReturn.pendingEmailBind {
                BindEmailView(
                    token: intent.token,
                    initialEmail: "",
                    requireOldCode: false,
                    onBound: { bound in
                        LoginReturnCenter.shared.finishEmailBind(email: bound)
                    }
                )
            }
        }
    }

    // MARK: - 顶部：线路入口 + 帮助（不再有发光装饰层）

    /// 胶囊文案：`线路 · 直连 · 最快`（note 为空时退回 `线路 · 城市`）。
    /// name 是城市名（地址/base 一律不上屏）；带 note 是因为它本身有信息量（最快/默认/备用），
    /// 而且将来若出现同名城市，这一段也能帮忙区分。
    private var currentLineChipText: String {
        let line = APIClient.lines.first { $0.id == lineID } ?? APIClient.activeLine
        return line.note.isEmpty
            ? "线路 · \(line.name)"
            : "线路 · \(line.name) · \(line.note)"
    }

    /// 把 `apiLineId` 的最新值同步到胶囊（关窗后 / 回到登录页时调用）
    private func syncLineID() {
        lineID = APIClient.activeLine.id
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Spacer(minLength: 0)
            // 线路入口（未登录也能用）。城市名最长 2-3 字，这里的单行缩字只是兜底。
            Button { showLines = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "location")
                        .font(.system(size: 11, weight: .medium))
                    Text(currentLineChipText)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(AE.brandInk)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AE.brandCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(LK.hairline, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换线路，当前 \(currentLineChipText)")
            Button("帮助") { tip = "如需帮助，请联系 Aevis 客服。" }
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .buttonStyle(.plain)
        }
    }

    // MARK: - 账号状态横幅（封禁 4114 / 冻结 4115 / 注销 4113）

    /// 被服务端踢回来时，登录页顶部说清**真实原因**（以前一律「登录已过期」）。
    /// 文案来自 `APIError.userFacingMessage(code:)`，说明来自 `APIError.accountStatusHint(code:)`，
    /// 本文件不写死中文；「联系客服」只是把入口给出来，不再让用户猜。
    private func signOutBanner(code: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.system(size: 14, weight: .medium))
                Text(APIError.userFacingMessage(code: code))
                    .font(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { session.clearSignOutReason() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AE.textSecondary)
                .accessibilityLabel("关闭提示")
            }
            if let hint = APIError.accountStatusHint(code: code) {
                HStack(spacing: 6) {
                    // 单行 + 缩字：登录页不允许滚动（见文件头「一屏布局」），横幅不能撑高
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if APIError.isAccountStatusCode(code) {
                        Button {
                            tip = "请联系 Aevis 客服（客服 QQ 3951214172），提供注册邮箱即可申请复核。"
                        } label: {
                            Text("联系客服")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .underline()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AE.brandInk)
                        .layoutPriority(1)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .foregroundStyle(LK.bad)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LK.bad.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(LK.bad.opacity(0.35), lineWidth: 1)
        )
        .padding(.top, 14)
    }

    // MARK: - 标题区（22 semibold 标题 + 13 说明，logo 不再带光晕）

    private func header(compact: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AevisMascot(size: compact ? 36 : 40)
                .iconPlate(side: 52, radius: 12, inset: 6)
            VStack(alignment: .leading, spacing: 3) {
                Text("登录")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                Text("验证码会发送到你的邮箱，未注册的邮箱自动创建账号。")
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 表单卡（白卡 + 1px 描边，无阴影）

    private var formCard: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                emailField
                if mode == .password { passwordField }
                if mode == .code { codeRow }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            // 通栏细分割线：字段组与「切换方式 / 去注册」分层（左右顶到卡片边）
            Rectangle()
                .fill(LK.hairline)
                .frame(height: 1)
                .padding(.top, 14)

            switchRow
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 14)
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AE.brandCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(LK.hairline, lineWidth: 1)
        )
    }

    /// 统一的输入框外壳：1px 描边 + 12 圆角 + 内底 `LK.well`，聚焦时描边变深。
    /// 不用 `.textFieldStyle(.roundedBorder)`（系统圆角+阴影，风格不统一）。
    private func fieldBox<Content: View>(
        _ field: Field?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, 12)
            .frame(height: 46)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LK.well)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(focused == field ? LK.focusLine : LK.hairline, lineWidth: 1)
            )
    }

    private var emailField: some View {
        fieldBox(.email) {
            HStack(spacing: 8) {
                Image(systemName: "envelope")
                    .font(.system(size: 14))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 18)
                TextField("邮箱地址", text: $email)
                    .font(.system(size: 16))
                    .foregroundStyle(AE.brandInk)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .textContentType(.emailAddress)
                    .focused($focused, equals: .email)
            }
        }
    }

    private var passwordField: some View {
        fieldBox(.password) {
            HStack(spacing: 8) {
                Image(systemName: "lock")
                    .font(.system(size: 14))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 18)
                SecureField("密码（至少 8 位，含字母和数字）", text: $password)
                    .font(.system(size: 16))
                    .foregroundStyle(AE.brandInk)
                    .focused($focused, equals: .password)
            }
        }
    }

    /// 验证码行：输入框 + 次级描边按钮。倒计时/未填邮箱时按钮变灰（描边+次文字）但文字仍可读。
    private var codeRow: some View {
        let locked = busy || resendLeft > 0 || !email.contains("@")
        return HStack(spacing: 8) {
            fieldBox(.code) {
                HStack(spacing: 8) {
                    Image(systemName: "number")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary)
                        .frame(width: 18)
                    TextField("6 位验证码", text: $code)
                        .font(.system(size: 16))
                        .monospacedDigit()
                        .foregroundStyle(AE.brandInk)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focused, equals: .code)
                }
            }

            Button {
                // 同步置位再起 Task：disabled 到 action 之间有极小窗口，先占住 busy 防连点并发。
                guard !busy, resendLeft <= 0 else { return }
                busy = true
                Task { await sendCode() }
            } label: {
                Text(sendCodeTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(locked ? AE.textSecondary : AE.brandInk)
                    .frame(width: 100, height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(locked ? Color.clear : LK.well)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(LK.hairline, lineWidth: 1)
                    )
            }
            .disabled(locked)
            .buttonStyle(AevisPressStyle(scale: 0.97))
        }
    }

    private var switchRow: some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    mode = (mode == .code) ? .password : .code
                    tip = ""
                }
            } label: {
                Text(mode == .code ? "用密码登录" : "用验证码登录")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AE.brandInk)
            }
            .buttonStyle(.plain)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            // 忘记密码：紧跟在输入区下面（用户原话「登录表单区域，邮箱/密码输入下面」）
            Button {
                tip = ""
                showReset = true
            } label: {
                Text("忘记密码？")
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("忘记密码，用邮箱验证码重置")
            Button("没有账号，去注册") {
                showRegister = true
            }
            .font(.system(size: 13))
            .foregroundStyle(AE.textSecondary)
            .buttonStyle(.plain)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
    }

    // MARK: - 提交 / 协议

    private var submitButton: some View {
        Button {
            Task { await submit() }
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .scaleEffect(0.85)
                        .tint(canSubmit ? Color.white : AE.textSecondary)
                }
                Text(buttonTitle)
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(canSubmit ? Color.white : AE.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            // 12 圆角矩形（不是 Capsule），无阴影/发光
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(canSubmit ? LK.accent : AE.accentSoft)
            )
        }
        // 只按 busy 禁用：保留 submit() 里「未勾协议」的拦截提示
        .disabled(busy)
        .buttonStyle(AevisPressStyle(scale: 0.99))
    }

    /// 提示行：一行文字 + 状态图标，不再用半透明紫胶囊底
    private var tipBanner: some View {
        let isGood = tip.contains("已发送") || tip.contains("成功")
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: isGood ? "checkmark.circle" : "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
            Text(tip)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isGood ? LK.ok : LK.bad)
    }

    private var agreementRow: some View {
        // 「勾选框点不动」的修复保留：44x44 触控区 + contentShape(Rectangle())，
        // 未勾选态也必须画出东西（描边），否则 SwiftUI 的 hit-test 会落空。
        // spacing 取负值只为抵消 44pt 盒子里勾选框两侧的空白，触控区不受影响。
        HStack(alignment: .center, spacing: -6) {
            Button {
                withAnimation(.easeOut(duration: 0.12)) { agree.toggle() }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(agree ? LK.accent : Color.clear)
                        .frame(width: 18, height: 18)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(agree ? Color.clear : AE.brandInk.opacity(0.30), lineWidth: 1.5)
                        .frame(width: 18, height: 18)
                    if agree {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 44, height: 44)          // 满足 44pt 最小触控区
                .contentShape(Rectangle())             // 整块矩形都可点，不只认描边像素
            }
            .buttonStyle(.plain)
            .accessibilityLabel("同意用户协议和隐私政策")
            .accessibilityAddTraits(agree ? [.isSelected] : [])

            HStack(spacing: 0) {
                Text("已阅读并同意 ").foregroundStyle(AE.textSecondary)
                Button { showTerms = true } label: {
                    Text("用户协议").underline()
                }
                .foregroundStyle(AE.brandInk)
                Text(" 和 ").foregroundStyle(AE.textSecondary)
                Button { showPrivacy = true } label: {
                    Text("隐私政策").underline()
                }
                .foregroundStyle(AE.brandInk)
            }
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionLabel(_ text: String) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(LK.hairline).frame(height: 1)
            Text(text).font(.system(size: 12)).foregroundStyle(AE.textSecondary)
            Rectangle().fill(LK.hairline).frame(height: 1)
        }
    }

    // MARK: - 第三方登录（只放真实能跑通的入口，未实现的入口一律不出现）

    private var thirdPartyRow: some View {
        HStack(spacing: 8) {
            // 微信（2.72 起）：走聚合中转 login.uz6.cn —— `/v1/auth/social/start?type=wx`
            // → ASWebAuthenticationSession → 服务端 302 `aevis://login?src=wx&token=…`，
            // 与微博/抖音/QQ 完全同一条回跳链路（不再唤起自建小程序）。
            sideButton(icon: "message", label: "微信") {
                Task { await startSocial("wx") }
            }
            // QQ：ASWebAuthenticationSession 走系统浏览器，服务端 302 回 aevis://login
            sideButton(icon: "bubble.left", label: "QQ") {
                qqSheet = true
            }
        }
    }

    /// 双端配对码登录入口（App ↔ 小程序）。
    ///
    /// 只做一行「用小程序登录」的轻量入口，**不加 44pt 大按钮**：登录页一屏放下，
    /// 矮屏（iPhone SE，compact）已经没有多余高度，这里 30pt 的文字行刚好塞进留白里。
    private var pairLoginEntry: some View {
        Button { showPair = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "qrcode")
                    .font(.system(size: 13))
                Text("用小程序登录")
                    .font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(AE.brandInk)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("用小程序登录，两端各出一个配对码")
    }

    private var recoverLink: some View {
        HStack {
            Spacer(minLength: 0)
            Button { showRecover = true } label: {
                Text("找回账号")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                    .underline(true, color: AE.textSecondary.opacity(0.4))
            }
            .buttonStyle(.plain)
        }
    }

    private func sideButton(
        icon: String, label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                Text(label)
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(AE.brandInk)
            .frame(maxWidth: .infinity)
            .frame(height: 44)                     // 满足 44pt 触控高度
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AE.brandCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(LK.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(AevisPressStyle(scale: 0.98))
    }

    // MARK: - 行为

    /// 唤起小程序 + 轮询；唤起失败就退回二维码。两条路拿到 token 后都走同一个校验入口。
    ///
    /// 2.72 起「微信」按钮已改走聚合中转（`startSocial("wx")`），本方法**保留备用**：
    /// `APIClient.wxQRCreate` / `wxPollResult` 与自建小程序那条路都还在，别再删。
    private func startWeChat() async {
        do {
            let info = try await APIClient.wxQRCreate()
            // 优先唤起微信小程序（服务端给的 jump_url）
            var opened = false
            if let u = URL(string: info.jumpURL) {
                opened = await UIApplication.shared.open(u)
            }
            NSLog(opened ? "open weixin://dl/business/..." : "wechat open failed, fallback qr")
            if !opened { wxQR = info }
            // 无论哪种方式都轮询（小程序里确认后服务端会给 token）
            let deadline = Date().addingTimeInterval(180)
            while Date() < deadline {
                if let result = (try? await APIClient.wxPollResult(ticket: info.ticket)) ?? nil {
                    _ = await finishWeChat(token: result.token, needEmail: result.needEmail)
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            tip = opened ? "等待确认超时，请重试" : "二维码已过期，请重试"
        } catch {
            tip = "微信登录失败：\(error.localizedDescription)"
        }
    }

    /// 微信拿到 token 后的唯一入口：退回扫码页 → 判断是否需要绑邮箱 → token 先验再登录。
    /// 返回 true 表示已进主界面；false 表示停在绑定页或提示了失败。
    @MainActor
    private func finishWeChat(token: String, needEmail: Bool) async -> Bool {
        wxQR = nil
        let stageBind = {
            await LoginReturnCenter.shared.stageEmailBind(
                token: token, email: self.email, label: "微信") { msg in
                    self.tip = msg
                }
        }
        if needEmail {
            await stageBind()
            return false
        }
        // 后端没标 need_email 时再看 /v1/me：空邮箱 / 微信占位邮箱都要先绑定。
        guard let needsBind = await session.weChatNeedsEmailBind(token: token) else {
            tip = "微信登录失败：账号无效或已失效，请重试"
            return false
        }
        if needsBind {
            await stageBind()
            return false
        }
        let ok = await session.applyLogin(token: token, email: email)
        if !ok { tip = "微信登录失败：账号无效或已失效，请重试" }
        return ok
    }

    // MARK: - 第三方聚合登录（微博 / 抖音…；后端 providers 下发，wx/qq 由上面那排固定按钮负责）

    /// 一排按后端返回顺序渲染的小按钮。条数完全由接口决定，不在客户端写死。
    private var socialRow: some View {
        HStack(spacing: 8) {
            ForEach(socialProviders) { p in
                socialButton(p)
            }
        }
    }

    private func socialButton(_ p: APIClient.SocialProvider) -> some View {
        let label = p.name.isEmpty ? p.key : p.name
        return Button {
            Task { await startSocial(p, label: label) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: Self.socialIcon(p.key))
                    .font(.system(size: 13))
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(AE.brandInk)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AE.brandCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(LK.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(AevisPressStyle(scale: 0.98))
        .accessibilityLabel("\(label)登录")
    }

    /// 品牌图标：不新增图片资源（仓库里只有微信/QQ/支付宝的品牌图），用系统符号近似；
    /// 不认识的 key 一律给钥匙图标，**不冒充**任何品牌。
    static func socialIcon(_ key: String) -> String {
        switch key.lowercased() {
        case "sina", "weibo":    return "at"
        case "douyin", "tiktok": return "music.note"
        case "wx", "wechat":     return "message"
        case "qq":               return "bubble.left"
        default:                 return "key"
        }
    }

    /// 拉一次可用入口。失败**静默**：第三方登录是加分项，拉不到不该让用户觉得登录页坏了。
    private func loadSocialProviders() async {
        guard socialProviders.isEmpty else { return }
        do {
            let list = try await APIClient.socialProviders(os: "ios", manufacturer: "")
            // 去重与不可入口过滤：
            // · qq 是「自建入口」——上面那排已有真实 QQ 实现，再放一个就是两个 QQ；
            // · wx / wechat 同样有上面那排的真实「微信」按钮（2.72 已改聚合中转），再放一个会重复；
            // · douyin / tiktok 2.72 起放开：后端对它们也统一 302 回 `aevis://login?…`，
            //   原来「https 回跳 ASWebAuthenticationSession 接不到」的理由已不成立。
            socialProviders = list.filter { p in
                let k = p.key.lowercased()
                return k != "qq" && k != "wx" && k != "wechat"
            }
            NSLog("[SocialLogin] providers=\(list.map { $0.key }.joined(separator: ",")) 显示=\(socialProviders.map { $0.key }.joined(separator: ","))")
        } catch {
            NSLog("[SocialLogin] providers 拉取失败（静默不显示）：\(error.localizedDescription)")
            socialProviders = []
        }
    }

    /// 品牌文案：按钮 label 与报错前缀共用一套，别在两处各写一遍。
    static func socialLabel(_ key: String) -> String {
        switch key.lowercased() {
        case "wx", "wechat":     return "微信"
        case "qq":               return "QQ"
        case "sina", "weibo":    return "微博"
        case "douyin", "tiktok": return "抖音"
        default:                 return "第三方"
        }
    }

    /// 按 key 直接开某个入口（2.72：上面那排固定的「微信」按钮走 `startSocial("wx")`）。
    /// 与 `startSocial(_:label:)` 同一条链路，只是文案由 key 推出来。
    private func startSocial(_ type: String) async {
        await startSocial(type: type, label: Self.socialLabel(type))
    }

    /// 点某个入口 → `/v1/auth/social/start` → 系统浏览器打开授权页。
    /// 失败（`ok:false`）用全局 toast 显示后端原话，不吞。
    private func startSocial(_ p: APIClient.SocialProvider, label: String) async {
        await startSocial(type: p.key, label: label)
    }

    private func startSocial(type: String, label: String) async {
        do {
            let start = try await APIClient.socialStart(type: type)
            // `url` 是授权页；个别平台（微信/抖音）只给扫码地址，退而求其次也能打开
            let raw = start.url.isEmpty ? start.qrcode : start.url
            guard !raw.isEmpty, let url = URL(string: raw) else {
                NSLog("[SocialLogin] start \(type) 两个地址都为空")
                AppGate.shared.toast = "\(label)登录地址无效，请稍后重试"
                return
            }
            NSLog("[SocialLogin] start type=\(type) urlLen=\(start.url.count) qrLen=\(start.qrcode.count)")
            openSocialWeb(url, label: label)
        } catch {
            NSLog("[SocialLogin] start \(type) 失败：\(error.localizedDescription)")
            // 后端的 msg 已经由 APIError 带出来（HTTP 200 + ok:false 也是这条），原样给用户看
            AppGate.shared.toast = "\(label)登录失败：\(error.localizedDescription)"
        }
    }

    /// 用 `ASWebAuthenticationSession` 打开授权页；回调与 QQ 同一条路（`aevis://login?…`），
    /// 交给 `LoginReturnCenter.handle` 走现有 token / need_email 流程。
    private func openSocialWeb(_ url: URL, label: String) {
        let auth = socialAuth ?? SocialWebAuth()
        socialAuth = auth
        let started = auth.open(url: url) { cb, err in
            if let err {
                let ns = err as NSError
                // 用户自己点了「取消」：不提示错误（这是正常操作，不是失败）
                if ns.code == ASWebAuthenticationSessionError.canceledLogin.rawValue { return }
                NSLog("[SocialLogin] session error \(ns.domain)#\(ns.code) \(err.localizedDescription)")
                AppGate.shared.toast = "\(label)登录未完成：\(err.localizedDescription)"
                return
            }
            guard let cb else {
                NSLog("[SocialLogin] completion 无 callbackURL 也无 error")
                AppGate.shared.toast = "\(label)登录回调为空，请重试"
                return
            }
            let items = URLComponents(url: cb, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String {
                items.first(where: { $0.name == name })?.value ?? ""
            }
            NSLog("[SocialLogin] completion src=\(value("src")) tokenLen=\(value("token").count) needEmail=\(value("need_email"))")
            // token 去重 / applyLogin 全由 LoginReturnCenter 负责（与根视图 .onOpenURL 共用同一集合），
            // 这里不再自己 claim，避免「claim 两次导致永不登录」（QQ 踩过）。
            LoginReturnCenter.shared.handle(cb, email: email) { msg in
                // msg 已自带「<平台>登录失败：…」前缀（handle 内部按 src 生成），
                // 这里别再拼一次 label，否则会出现「微信登录失败：微信登录失败：…」。
                AppGate.shared.toast = msg
            }
            // need_email=1 已由 LoginReturnCenter 扣住 token 并置 pendingEmailBind，
            // 本页的 .navigationDestination 会 push BindEmailView；绑定完成才进主界面。
        }
        if !started {
            NSLog("[SocialLogin] session.start() = false")
            AppGate.shared.toast = "无法打开授权页面，请检查 aevis:// 回调地址是否已注册"
        }
    }

    private func sendCode() async {
        tip = ""
        busy = true
        defer { busy = false }
        do {
            try await APIClient.sendEmailCode(email: email)
            tip = "验证码已发送"
            await startResendCountdown()
        } catch {
            tip = friendly(error)
            // 服务端已在冷却中（例如刚在找回页发过）：同步本地 60 秒，避免用户狂点。
            let msg = error.localizedDescription
            if msg.contains("频繁") || msg.contains("60") {
                await startResendCountdown()
            }
        }
    }

    private func submit() async {
        guard agree else {
            tip = "请先阅读并同意用户协议和隐私政策。"
            return
        }
        tip = ""
        busy = true
        do {
            let r: APIClient.LoginResult
            if mode == .code {
                r = try await APIClient.loginByCode(email: email, code: code)
            } else {
                r = try await APIClient.login(email: email, password: password)
            }
            let ok = await session.applyLogin(token: r.token, email: email)
            if !ok { tip = "登录失败：账号无效或已失效，请重试" }
        } catch {
            tip = friendly(error)
        }
        busy = false
    }

    private func friendly(_ e: Error) -> String {
        let m = e.localizedDescription
        if m.contains("验证码") { return "验证码不正确" }
        if m.isEmpty { return "操作失败，请稍后再试" }
        return m
    }
}

// MARK: - 通用组件（本文件内两个文件共用，internal 供 SettingsView 复用）

/// 按压回弹：比系统默认高亮更克制，iOS 16 可用（不依赖新 API）。
/// 2026-11-23 统一 spring 手感（response 0.32 / damping 0.82）与商城、会员档位卡一致；
/// 各调用点的 scale 仍是「小控件越轻、大卡片越明显」，只调参数不改结构。
struct AevisPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

/// 只圆下方两角：iOS 16 没有 UnevenRoundedRectangle，用 UIBezierPath 画一个。
private struct BottomRoundedShape: Shape {
    var radius: CGFloat = 36
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                 tangent2End: CGPoint(x: rect.maxX - radius, y: rect.maxY),
                 radius: radius)
        p.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                 tangent2End: CGPoint(x: rect.minX, y: rect.maxY - radius),
                 radius: radius)
        p.closeSubpath()
        return p
    }
}

// MARK: - 找回账号

struct RecoverView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var tip = ""
    @State private var busy = false
    /// 与登录页一致的 60 秒重发冷却（限流按设备+邮箱，跨页共享同一维度）
    @State private var resendLeft = 0
    /// 绝对到期时刻：切后台回来后重算剩余秒数，避免本地冷却比服务端多挡
    @State private var resendUntil: Date? = nil
    @FocusState private var emailFocused: Bool

    private var sendCodeTitle: String {
        if busy { return "发送中" }
        if resendLeft > 0 { return "重新发送 \(resendLeft)s" }
        return "发送验证码"
    }

    /// 与登录页同一套禁用条件：发送中 / 冷却中 / 邮箱还没成形
    private var locked: Bool { busy || resendLeft > 0 || !email.contains("@") }

    private var isGoodTip: Bool { tip.contains("已发送") || tip.contains("成功") }

    @MainActor
    private func startResendCountdown() {
        let until = Date().addingTimeInterval(60)
        resendUntil = until
        resendLeft = 60
        Task { @MainActor in
            while true {
                let left = max(0, Int(until.timeIntervalSinceNow.rounded(.up)))
                resendLeft = left
                if left <= 0 {
                    resendUntil = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 返回：系统 chevron（不自绘图标），44x44 触控区
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .frame(width: 44, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Text("找回账号")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(AE.brandInk)
                .padding(.top, 6)
            Text("输入注册邮箱，我们会发送 6 位验证码，用来验证账号归属。")
                .font(.system(size: 13))
                .foregroundStyle(AE.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            Text("邮箱")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.top, 22)

            HStack(spacing: 8) {
                Image(systemName: "envelope")
                    .font(.system(size: 14))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 18)
                TextField("注册邮箱", text: $email)
                    .font(.system(size: 16))
                    .foregroundStyle(AE.brandInk)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .textContentType(.emailAddress)
                    .focused($emailFocused)
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LK.well)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(emailFocused ? LK.focusLine : LK.hairline, lineWidth: 1)
            )
            .padding(.top, 8)

            Button {
                // 同步置位再起 Task，堵住 disabled 到 action 之间的连点窗口
                guard !busy, resendLeft <= 0 else { return }
                busy = true
                Task {
                    do {
                        try await APIClient.sendEmailCode(email: email)
                        tip = "验证码已发送"
                        await startResendCountdown()
                    } catch {
                        tip = error.localizedDescription
                        let msg = error.localizedDescription
                        if msg.contains("频繁") || msg.contains("60") {
                            await startResendCountdown()
                        }
                    }
                    busy = false
                }
            } label: {
                Text(sendCodeTitle)
                    .font(.system(size: 16, weight: .semibold))
                    // 冷却中：底色退成柔和中性底、文字用次色，仍然清楚可读（不是整体压暗）
                    .foregroundStyle(locked ? AE.textSecondary : Color.white)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(locked ? AE.accentSoft : LK.accent)
                    )
            }
            .disabled(locked)
            .buttonStyle(AevisPressStyle(scale: 0.99))
            .padding(.top, 14)

            if !tip.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: isGoodTip ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.system(size: 13, weight: .medium))
                    Text(tip)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isGoodTip ? LK.ok : LK.bad)
                .padding(.top, 12)
            }

            Spacer(minLength: 12)

            Text("60 秒内只能发送一次。没收到请检查垃圾邮件，或稍后重试。")
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .background(Color.paper.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.hidden)
    }
}

// MARK: - 忘记密码（重置密码，成功后直接登录）

/// 忘记密码：邮箱 + 6 位验证码 + 新密码 → `POST /v1/auth/password/reset`。
///
/// 与上面 `RecoverView`（找回账号）的分工：找回账号只验证邮箱归属、不发新密码；
/// 这里会把密码改成新的，且服务端**成功时直接返回 token**（重置完即登录态），
/// 所以成功后必须 `session.applyLogin(token:email:)`，再把 sheet 关掉。
///
/// 视觉完全照搬 RecoverView：同一套 LK 令牌、12 圆角 46pt 输入框、AevisPressStyle，
/// 不新造设计语言。
struct ResetPasswordView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    @State private var email: String
    @State private var code = ""
    @State private var newPassword = ""
    @State private var tip = ""
    @State private var busy = false
    /// 发验证码单独一个 busy：它不该把「重置并登录」按钮一起按住
    @State private var sending = false
    @State private var resendLeft = 0
    /// 绝对到期时刻：切后台回来后重算剩余秒数（与登录页 / 找回页同一套做法）
    @State private var resendUntil: Date? = nil
    @FocusState private var focused: Field?

    enum Field: Hashable { case email, code, password }

    /// 登录页已经填好的邮箱直接带进来，省一次输入
    init(email: String) {
        _email = State(initialValue: email)
    }

    private var canSubmit: Bool {
        !busy && email.contains("@") && code.count == 6 && newPassword.count >= 8
    }

    private var sendCodeTitle: String {
        if sending { return "发送中" }
        if resendLeft > 0 { return "重新发送 \(resendLeft)s" }
        return "发送验证码"
    }

    /// 发送按钮的禁用条件：发送中 / 冷却中 / 邮箱还没成形
    private var sendLocked: Bool { sending || resendLeft > 0 || !email.contains("@") }

    private var isGoodTip: Bool { tip.contains("已发送") || tip.contains("成功") }

    @MainActor
    private func startResendCountdown() {
        let until = Date().addingTimeInterval(60)
        resendUntil = until
        resendLeft = 60
        Task { @MainActor in
            while true {
                let left = max(0, Int(until.timeIntervalSinceNow.rounded(.up)))
                resendLeft = left
                if left <= 0 {
                    resendUntil = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .frame(width: 44, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Text("忘记密码")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(AE.brandInk)
                .padding(.top, 6)
            Text("验证邮箱后会直接把密码改成新的，成功后自动登录。")
                .font(.system(size: 13))
                .foregroundStyle(AE.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            // 1) 邮箱
            Text("邮箱")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.top, 20)
            fieldBox(.email) {
                HStack(spacing: 8) {
                    Image(systemName: "envelope")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary)
                        .frame(width: 18)
                    TextField("注册邮箱", text: $email)
                        .font(.system(size: 16))
                        .foregroundStyle(AE.brandInk)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                        .textContentType(.emailAddress)
                        .focused($focused, equals: .email)
                }
            }
            .padding(.top, 8)

            // 2) 验证码 + 发送按钮
            Text("验证码")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.top, 16)
            HStack(spacing: 8) {
                fieldBox(.code) {
                    HStack(spacing: 8) {
                        Image(systemName: "number")
                            .font(.system(size: 14))
                            .foregroundStyle(AE.textSecondary)
                            .frame(width: 18)
                        TextField("6 位验证码", text: $code)
                            .font(.system(size: 16))
                            .monospacedDigit()
                            .foregroundStyle(AE.brandInk)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .focused($focused, equals: .code)
                    }
                }
                Button {
                    guard !sending, resendLeft <= 0 else { return }
                    sending = true
                    Task { await sendCode() }
                } label: {
                    Text(sendCodeTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(sendLocked ? AE.textSecondary : AE.brandInk)
                        .frame(width: 100, height: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(sendLocked ? Color.clear : LK.well)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(LK.hairline, lineWidth: 1)
                        )
                }
                .disabled(sendLocked)
                .buttonStyle(AevisPressStyle(scale: 0.97))
            }
            .padding(.top, 8)

            // 3) 新密码
            Text("新密码")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.top, 16)
            fieldBox(.password) {
                HStack(spacing: 8) {
                    Image(systemName: "lock")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary)
                        .frame(width: 18)
                    SecureField("至少 8 位", text: $newPassword)
                        .font(.system(size: 16))
                        .foregroundStyle(AE.brandInk)
                        .focused($focused, equals: .password)
                }
            }
            .padding(.top, 8)

            if !tip.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: isGoodTip ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.system(size: 13, weight: .medium))
                    Text(tip)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isGoodTip ? LK.ok : LK.bad)
                .padding(.top, 12)
            }

            Button {
                Task { await submit() }
            } label: {
                HStack(spacing: 8) {
                    if busy {
                        ProgressView()
                            .scaleEffect(0.85)
                            .tint(canSubmit ? Color.white : AE.textSecondary)
                    }
                    Text("重置并登录")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(canSubmit ? Color.white : AE.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(canSubmit ? LK.accent : AE.accentSoft)
                )
            }
            // 与登录页一致：只按 busy 禁用，本地条件在 submit() 里给明确提示
            .disabled(busy)
            .buttonStyle(AevisPressStyle(scale: 0.99))
            .padding(.top, 18)

            Spacer(minLength: 12)

            Text("验证码 60 秒内只能发送一次。重置成功后会用新密码直接登录。")
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .background(Color.paper.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    /// 与登录页同款输入框外壳（1px 描边 + 12 圆角 + LK.well 内底，聚焦描边变深）
    private func fieldBox<Content: View>(
        _ field: Field?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, 12)
            .frame(height: 46)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LK.well)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(focused == field ? LK.focusLine : LK.hairline, lineWidth: 1)
            )
    }

    // MARK: - 行为

    private func sendCode() async {
        tip = ""
        sending = true
        defer { sending = false }
        do {
            try await APIClient.sendEmailCode(email: email)
            tip = "验证码已发送"
            await startResendCountdown()
        } catch {
            tip = APIError.passwordMessage(error)
            // 服务端已在冷却中（刚在登录页发过）：同步本地 60 秒，别让用户以为坏了
            let msg = error.localizedDescription
            if msg.contains("频繁") || msg.contains("60") {
                await startResendCountdown()
            }
        }
    }

    private func submit() async {
        tip = ""
        guard email.contains("@") else {
            tip = "邮箱格式不对"
            return
        }
        guard code.count == 6 else {
            tip = "验证码必须是 6 位数字"
            return
        }
        guard newPassword.count >= 8 else {
            tip = "密码太短，至少 8 位"
            return
        }
        busy = true
        do {
            let r = try await APIClient.resetPassword(
                email: email, code: code, newPassword: newPassword)
            // 先收起 sheet，再落登录态：applyLogin 会让根视图直接切到主界面，
            // sheet 挂在上层不关会盖住 App。
            dismiss()
            busy = false
            let ok = await session.applyLogin(token: r.token, email: r.email)
            if !ok { tip = "登录失败：账号无效或已失效，请重试" }
        } catch {
            tip = APIError.passwordMessage(error)
            busy = false
        }
    }
}

// MARK: - 扫码登录（服务端给 image_url，微信唤不起时用它兜底）

/// SwiftUI 的 `.sheet(item:)` 需要一个 Identifiable 包装
struct WXItem: Identifiable {
    let id = UUID()
    let info: APIClient.WXQR
}

/// 微信扫码兜底半窗（只在「唤起微信失败」时出现，不是一个独立入口）。
/// 信息层级对齐网页版 `assets/qrlogin.js` 的 `.aql-card`：
/// 标题 + 说明（logo 在前）→ 208pt 二维码（1px 描边白框）→ 状态一行 → 主按钮 → 取消。
struct WxQRView: View {
    @Environment(\.dismiss) private var dismiss
    let info: APIClient.WXQR
    var onToken: (String, Bool) -> Void

    @State private var status = "等待微信里确认…（最长 180 秒）"
    @State private var expired = false
    @State private var cancelled = false

    private var imageURL: URL? {
        guard !info.imageURL.isEmpty else { return nil }
        if info.imageURL.hasPrefix("http") { return URL(string: info.imageURL) }
        return URL(string: APIClient.base + info.imageURL)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题区：logo 40 + 标题 17 semibold + 说明 12.5（网页版 aql-hd 的层级）
            HStack(spacing: 12) {
                AevisMascot(size: 40)
                    .iconPlate(side: 52, radius: 12, inset: 6)
                VStack(alignment: .leading, spacing: 3) {
                    Text("扫码登录")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(AE.brandInk)
                    Text("用微信扫一扫，在手机上确认后自动登录。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            // 二维码：208pt 白框 + 1px 描边 + 11pt 内衬（对齐网页版 .aql-qr）
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(AE.brandCard)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(LK.hairline, lineWidth: 1)
                if let u = imageURL {
                    AsyncImage(url: u) { img in
                        img.resizable().interpolation(.none).scaledToFit()
                    } placeholder: {
                        ProgressView().tint(AE.textSecondary)
                    }
                    .padding(11)
                } else {
                    Text("二维码暂不可用，请重试")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(16)
                }
            }
            .frame(width: 208, height: 208)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 20)

            Text(status)
                .font(.system(size: 13))
                .foregroundStyle(expired ? LK.bad : AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.top, 14)

            Button { openWeChat() } label: {
                Text("打开微信")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LK.accent)
                    )
            }
            .buttonStyle(AevisPressStyle(scale: 0.99))
            .padding(.top, 20)

            Button {
                cancelled = true
                dismiss()
            } label: {
                Text("取消")
                    .font(.system(size: 14))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 12)
        .background(Color.paper.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await poll(ticket: info.ticket) }
    }

    private func openWeChat() {
        guard let u = URL(string: "weixin://") else { return }
        if UIApplication.shared.canOpenURL(u) {
            UIApplication.shared.open(u)
        } else {
            status = "未安装微信，请用其它方式扫码"
        }
    }

    @MainActor
    private func poll(ticket: String) async {
        let deadline = Date().addingTimeInterval(180)
        while !cancelled && Date() < deadline {
            if let result = (try? await APIClient.wxPollResult(ticket: ticket)) ?? nil {
                // 扫码兜底与小程序唤起走同一条校验链；need_email 会 push 绑定页。
                status = result.needEmail ? "请先绑定邮箱" : "正在校验账号…"
                onToken(result.token, result.needEmail)
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        if !cancelled {
            expired = true
            status = "二维码已过期，请重新点「微信」"
        }
    }
}

// MARK: - QQ 登录：系统浏览器（ASWebAuthenticationSession）

/// 提供系统浏览器弹出所需的 window anchor。
private final class QQAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}

// MARK: - 第三方聚合登录：系统浏览器（微博 / 抖音…）

/// 聚合登录的 `ASWebAuthenticationSession` 持有者。
///
/// 与 QQ **同一条回跳链路**：授权完成后平台 302 回我们后端，后端再 302 到
/// `aevis://login?src=sina&token=…&uid=…&need_email=1`，解析 / 去重 / 登录统一交给
/// `LoginReturnCenter.handle` —— 本类只负责「把授权页打开、把回跳 URL 交出去」。
final class SocialWebAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    /// 必须强引用，否则 `start()` 返回后 session 立刻被释放，授权页刚弹就消失。
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }

    /// 打开授权页；返回 `session.start()` 的结果（false 一般是 aevis scheme 没注册）。
    @discardableResult
    func open(url: URL, onFinish: @escaping @MainActor (URL?, Error?) -> Void) -> Bool {
        // 上一次的会话还在（用户点了取消 / 停在授权页）：先收掉，再开新的。
        // 否则对同一个 session 再调 start() 只会返回 false，用户看到「打不开授权页」的假错误。
        session?.cancel()
        session = nil
        let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "aevis") { cb, err in
            // completion 不在主线程，界面状态一律回主线程改
            Task { @MainActor in onFinish(cb, err) }
        }
        // false = 复用系统 Safari 的 cookie（用户在浏览器里已登录过微博/抖音就不用重登），
        // 与 QQ 一致；无痕会话会让第三方每次都要重新扫码登录。
        s.prefersEphemeralWebBrowserSession = false
        s.presentationContextProvider = self
        session = s
        return s.start()
    }

    func cancel() {
        session?.cancel()
        session = nil
    }
}

/// 用户实测 WKWebView 自动点「一键登录」不可行，回退到系统 Safari：
/// 系统浏览器完成授权 → 服务端 302 `aevis://login?token=…`（或 code / 错误）→ App。
/// completion 与根视图 `.onOpenURL` 可能都收到回调，由 LoginReturnCenter 统一去重。
struct QQSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var loginReturn = LoginReturnCenter.shared
    /// 登录页的邮箱：传给 Session 保住硬缓存 scope（root 深链兜底只能传空）
    var email: String = ""
    /// (Aevis token, 真实邮箱)：绑定邮箱成功后邮箱可能和登录页输入的不同。
    var onToken: (String, String) -> Void

    @State private var tip = "正在获取授权地址…"
    @State private var needBind: APIClient.QQNeedBind?
    /// 强引用持有 session，否则发起后立刻被释放
    @State private var authSession: ASWebAuthenticationSession?
    @State private var presenter = QQAuthPresenter()

    var body: some View {
        VStack(spacing: 0) {
            Text("QQ 登录")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AE.brandInk)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("将打开系统浏览器完成 QQ 授权，完成后自动回到 Aevis。")
                .font(.system(size: 13))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            if !tip.isEmpty {
                Text(tip)
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
            }
            Spacer(minLength: 4)
            Button("取消") { dismiss() }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AE.brandInk)
                .frame(maxWidth: .infinity).frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AE.brandCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(LK.hairline, lineWidth: 1)
                )
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 16)
        .background(Color.paper.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .task { await start() }
        .onDisappear {
            NSLog("[QQLogin] QQSheet onDisappear → cancel session")
            authSession?.cancel()
            authSession = nil
        }
        // 若根视图的 .onOpenURL 先拿到 token 完成登录，这里也自动收起。
        .onChange(of: loginReturn.loginTick) { _ in dismiss() }
        // QQ 授权成功但没绑过 Aevis 账号：弹绑定邮箱页，不把用户丢在空白页。
        .sheet(item: $needBind) { info in
            QQAccountBindView(info: info) { token, boundEmail in
                needBind = nil
                dismiss()
                onToken(token, boundEmail)
            }
        }
    }

    private func start() async {
        do {
            let auth = try await APIClient.qqAuthURL()
            NSLog("[QQLogin] qqAuthURL 返回 urlLen=\(auth.url.count) url=\(auth.url)")
            guard !auth.url.isEmpty, let url = URL(string: auth.url) else {
                NSLog("[QQLogin] 授权地址无效 raw=\(auth.url)")
                tip = "QQ 授权地址无效，请稍后重试"
                return
            }
            await MainActor.run {
                tip = "正在打开系统浏览器…"
                let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "aevis") { callbackURL, error in
                    // 链路第一现场：completion 到底有没有被调用。没有这行日志就说明
                    // 回跳没被系统交给 session（Safari 停在 302 页面 / scheme 不匹配）。
                    let errDesc: String
                    if let e = error {
                        let ns = e as NSError
                        errDesc = "\(e.localizedDescription) (domain \(ns.domain) code \(ns.code))"
                    } else {
                        errDesc = "<nil>"
                    }
                    NSLog("[QQLogin] ASWebAuthenticationSession.completion cb=\(callbackURL?.absoluteString ?? "<nil>") error=\(errDesc)")
                    if let error = error {
                        let msg = error.localizedDescription
                        Task { @MainActor in
                            tip = "QQ 授权未完成：\(msg)。若提示无法打开，请确认 App 已注册 aevis 回调地址。"
                        }
                        return
                    }
                    guard let cb = callbackURL else {
                        NSLog("[QQLogin] completion 既无 callbackURL 也无 error")
                        Task { @MainActor in tip = "QQ 登录回调为空，请重试" }
                        return
                    }
                    Task { @MainActor in
                        let comps = URLComponents(url: cb, resolvingAgainstBaseURL: false)
                        let items = comps?.queryItems ?? []
                        let keys = items.map { $0.name }.joined(separator: ",")
                        NSLog("[QQLogin] completion 解析 scheme=\(cb.scheme ?? "") host=\(cb.host ?? "") path=\(cb.path) queryKeys=\(keys)")
                        func value(_ name: String) -> String {
                            items.first(where: { $0.name == name })?.value ?? ""
                        }
                        // token / qq_token 已经是服务端换好的 Aevis token，直接登录。
                        let token = value("token").isEmpty ? value("qq_token") : value("token")
                        let codeVal = value("code")
                        NSLog("[QQLogin] completion 参数 tokenLen=\(token.count) codeLen=\(codeVal.count) qqError=\(value("qq_error")) msgLen=\(value("msg").count)")
                        if !token.isEmpty {
                            tip = "QQ 登录成功"
                            dismiss()
                            // 2026-12-09：这里**不再**自己 claim。
                            // 原来本类先 claim(token) 成功、再回调 onToken，而 LoginView 的
                            // onToken 闭包对同一个 token 又 claim 一次 → 第二次必然 false → return，
                            // 于是 session.applyLogin 从来没被执行：服务端把 token 交出来了，App 却没登录。
                            // 去重统一由 LoginReturnCenter 的同一个集合负责（onToken / 根视图 onOpenURL 共用）。
                            onToken(token, email)
                            return
                        }
                        // code / access_token 必须交给服务端换成 Aevis token，不能当登录态用。
                        if !codeVal.isEmpty || !value("access_token").isEmpty {
                            tip = "QQ 授权成功，正在登录…"
                            dismiss()
                        }
                        LoginReturnCenter.shared.handle(cb, email: email, onNeedBind: { info in
                            tip = "这个 QQ 还没有绑定 Aevis 账号"
                            needBind = info
                        }) { msg in tip = msg }
                    }
                }
                // false = 复用系统 Safari 的 cookie（真正的「官方浏览器」），不是无痕会话
                s.prefersEphemeralWebBrowserSession = false
                s.presentationContextProvider = presenter
                authSession = s
                let started = s.start()
                NSLog("[QQLogin] session.start() = \(started)（callbackURLScheme=aevis, ephemeral=false）")
                if !started {
                    tip = "无法打开系统浏览器，请检查 aevis:// 回调地址是否已注册。"
                }
            }
        } catch {
            NSLog("[QQLogin] qqAuthURL 失败：\(error.localizedDescription)")
            tip = "QQ 授权失败：\(error.localizedDescription)"
        }
    }
}

/// 历史遗留：旧版内嵌 WKWebView 授权（已被 `ASWebAuthenticationSession` 取代，
/// 保留定义只为兼容可能的外部引用，登录入口不再使用它）。
struct QQWebView: UIViewRepresentable {
    let urlString: String
    let callbackPrefix: String
    var onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.navigationDelegate = context.coordinator
        if let u = URL(string: urlString) {
            wv.load(URLRequest(url: u))
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: QQWebView
        private var fired = false
        init(_ p: QQWebView) { parent = p }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if let url = navigationAction.request.url,
               url.absoluteString.hasPrefix(parent.callbackPrefix) {
                NSLog("decidePolicy callback: \(url.absoluteString)")
                if !fired,
                   let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let code = comps.queryItems?.first(where: { $0.name == "code" })?.value,
                   !code.isEmpty {
                    fired = true
                    parent.onCode(code)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

// MARK: - 线路选择
//
// 行内容：名称 + 当前延迟 + 选中标记。name 是城市名（直连/北京，地址/base 一律不上屏），
// 名字下面那行小字是 note（最快/默认/备用），作为补充信息（同名城市时也靠它区分）。
// 行数与名字全部来自 `APIClient.lines`，这里不硬编码条数。
// 点一行立即切换并关窗；当前生效线路用「对勾 + 深描边」双标记，不只靠颜色区分。
//
// 延迟：每行自己 `.task { await APIClient.lineLatency(line) }`，
// 各条并发、谁先回来谁先替换「测速中…」，不阻塞 sheet 展开。
// 失败行会带上本地实测耗时：真超时「超时 · 3000 ms」，几百毫秒就失败「连接失败 · 180 ms」。
// 上色按毫秒值分四档（`latencyColor(_:)`，数字与圆点共用）：
//   ≤80 绿 / 80–200 黄绿 / 200–500 橙 / >500 红；超时、连接失败整段红。

struct LineSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var active: String = APIClient.activeLine.id
    @State private var lineTip = ""

    var body: some View {
        ZStack {
            GlassBackdrop()
            // 小屏（SE，medium 高度约 333pt）放不下 4 行时允许滚动，内容够高就不滚
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("线路")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(AE.brandInk)
                    Text("点一下切换；行尾是这个线路的当前延迟。")
                        .font(.system(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 5)

                    VStack(spacing: 8) {
                        ForEach(APIClient.lines) { line in
                            lineRow(line)
                        }
                    }
                    .padding(.top, 16)

                    if !lineTip.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.circle")
                                .font(.system(size: 12, weight: .medium))
                            Text(lineTip)
                                .font(.system(size: 12.5))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(LK.bad)
                        .padding(.top, 10)
                    }

                    Text("连不上会自动重试其它线路。")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 14)
                }
                .padding(.horizontal, 20)
                .padding(.top, 22)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
        // `.presentationBackground` 是 16.4+，走工程里的兼容包装，禁止裸调用
        .glassSheetBackground()
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 单行

    private func lineRow(_ line: APIClient.Line) -> some View {
        LineRowView(
            line: line,
            selected: active == line.id && !line.base.isEmpty
        ) {
            // 坏线路（base 空 = 实测 404 / 自签 SSL 失败）不让选中，给明确提示。
            // 不再拼 line.note：note 现在是「最快 / 默认」这类短词，接在「暂不可用：」后面不通顺。
            guard !line.base.isEmpty else {
                lineTip = "「\(line.name)」暂时连不上，请换一条。"
                return
            }
            lineTip = ""
            APIClient.setActiveLine(line.id)
            active = line.id
            dismiss()            // 点一行即生效并关窗
        }
    }
}

/// 单条线路行。
///
/// 测速放在行内 `.task` 里：各条线各自并发，谁先回来谁先替换「测速中…」，
/// sheet 展开不等网络；行消失（关窗）时 task 自动取消，不会泄漏请求。
/// 名称是城市名，地址（base/IP）一律不上屏。
private struct LineRowView: View {
    let line: APIClient.Line
    let selected: Bool
    let onTap: () -> Void

    /// 接口返回的毫秒；nil 可能是「还没测完」也可能是「超时/不可用」，用 `finished` 区分
    @State private var ms: Int?
    /// 本地实测耗时（毫秒）。超时时接口只给 nil，用它把「等了多久」显示出来
    @State private var elapsed = 0
    @State private var finished = false

    private var unavailable: Bool { line.base.isEmpty }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                // 质量小圆点：与右侧毫秒文字同色（四档：绿/黄绿/橙/红），
                // 测速中与不可用为灰（见 dotColor / latencyColor）
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 2) {
                    // 城市名很短，单行缩字只是兜底（将来名字变长也不会撑破行）
                    Text(line.name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(AE.brandInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if !line.note.isEmpty {
                        Text(line.note)
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                // 延迟：等宽数字，避免逐行跳动时宽度乱颤。
                // 「32 ms」这几个字本身按毫秒分档上色（不是只有圆点变色），
                // 超时/连接失败态是红字，比「32 ms」长，单行 + 高优先级保证不被名字挤掉。
                Text(latencyText)
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(currentLatencyColor)
                    .lineLimit(1)
                    .layoutPriority(1)

                // 选中标记：对勾（不只靠颜色）
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 16)
            }
            .padding(.horizontal, 14)
            .frame(height: 54)                       // 52-56pt 行高
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .glassCard(
            cornerRadius: 14,
            material: .thin,
            strokeColor: selected ? AE.brandInk : .white,
            strokeOpacity: selected ? 0.55 : 0.22
        )
        .opacity(unavailable ? 0.6 : 1)
        .task { await measure() }
        .accessibilityLabel(accessibilityText)
    }

    // MARK: - 文案

    private var latencyText: String {
        if unavailable && finished { return "不可用" }
        guard finished else { return "测速中…" }
        if let value = ms { return "\(value) ms" }
        // nil 有两种成因，分开说，别让用户看到「超时 · 180 ms」这种自相矛盾的文案：
        //   elapsed 接近接口 3s 超时 → 真超时；几百毫秒就失败 → 证书/TLS 之类直接失败。
        return elapsed >= 2500 ? "超时 · \(elapsed) ms" : "连接失败 · \(elapsed) ms"
    }

    /// 延迟分档配色（用户要求「按 ms 加颜色」）：数字文字与左侧小圆点**共用这一套**，
    /// 阈值只在这里出现一次，别在别处再写判断。
    ///   ≤80ms 绿 / 80–200ms 黄绿 / 200–500ms 橙 / >500ms 红 —— 四档，不做彩虹渐变。
    private func latencyColor(_ ms: Int) -> Color {
        switch ms {
        case ...80:    return LK.ok
        case 81...200: return LK.lime
        case 201...500: return LK.warn
        default:       return LK.bad
        }
    }

    /// 「32 ms」这段文字本身的颜色（不是只有圆点变色）
    private var currentLatencyColor: Color {
        // 测速中 / 不可用：次色，不参与分档
        guard finished, !unavailable else { return AE.textSecondary }
        if let value = ms { return latencyColor(value) }
        // 超时 / 连接失败：整段红字（与 >500ms 同档）
        return LK.bad
    }

    /// 左侧小圆点：有毫秒值时和文字同色，剩下两种灰（测速中略淡）
    private var dotColor: Color {
        guard finished else { return AE.textSecondary.opacity(0.35) }
        if unavailable { return AE.textSecondary.opacity(0.3) }
        if let value = ms { return latencyColor(value) }
        return LK.bad
    }

    private var accessibilityText: String {
        var parts = [line.name, latencyText]
        if selected { parts.append("当前线路") }
        return parts.joined(separator: "，")
    }

    // MARK: - 测速

    /// 本地也计一次时：接口超时只会返回 nil，光写「超时」看不出等了多久，
    /// 所以把 `Date()` 差值一起存下来，超时行显示「超时 · 3000 ms」。
    @MainActor
    private func measure() async {
        let start = Date()
        let value = await APIClient.lineLatency(line)
        let cost = Int(Date().timeIntervalSince(start) * 1000)
        ms = value
        elapsed = cost
        finished = true
    }
}
