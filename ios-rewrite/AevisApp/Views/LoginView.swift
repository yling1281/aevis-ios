import SwiftUI
import UIKit
import WebKit
import AuthenticationServices

// MARK: - 登录相关界面的视觉令牌（本文件专用）
//
// 收敛规则（改样式只改这里，别在 View 里撒魔法数）：
//   · 一个强调色 LK.accent（墨靛深 #2F3A56）+ 层次靠玻璃卡 / 留白 / 字重；
//   · 不用渐变、不用发光、不用多层阴影；
//   · 圆角只用 24（大卡）/ 16（行卡、sheet 行）/ 14（输入条、按钮）；
//   · 字号只用 28 / 22 / 16 / 15 / 13 / 12 几档；不用 .rounded 设计。
enum LK {
    /// 唯一强调色：主按钮实底、选中标记
    static let accent = AE.accentDeep
    /// 输入条内底（比卡片深一档，保证输入区有边界感）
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

/// 登录页（2026-12-13 按用户截图重排）。
///
/// 版式（自上而下，全部居中）：
///   顶部居中品牌线稿 logo → 大字「欢迎回来」→ 一张浅色磨砂卡片
///   （① 账号：用户名 / 手机号 / 邮箱 ② 密码 + 右侧眼睛 + 右对齐「忘记密码?」 ③ 宽按钮「登录」）
///   → 卡片外「还没有账号? 注册」→ 次要入口（验证码登录 / 小程序登录）→ 第三方（只有 QQ）。
///   右上角圆形服务器图标 → 「切换服务器」半屏 sheet（`ServerSwitchSheet`）。
///
/// 背景：**不再铺 `Color.paper`**，改由 `AppBackground()` 铺同一张全 App 背景图透上来；
/// 卡片一律用工程里的 `glassCard`（`.ultraThinMaterial` + 极薄膜），不再是实色白块。
///
/// 规矩（功能一点没动、也不假造）：
///   · 账号栏 placeholder 保持截图原样，但**目前只认邮箱**（后端账号体系是邮箱 + 密码 / 邮箱验证码）；
///     输入里没有 `@` 时行内给「目前请用邮箱登录」，不发请求、不假装成功；
///   · QQ 走 `ASWebAuthenticationSession` 跳系统浏览器，服务端 302 回 `aevis://login?…`；
///   · 所有登录方式统一走 `session.applyLogin(token:email:)`：先 `/v1/me` 验 token，通过才落登录态；
///   · 「注册」「忘记密码」「用户隐私保护协议」都是 **push 进来的二级页**（从右往左滑入），不是弹窗。
struct LoginView: View {
    @EnvironmentObject private var session: Session

    enum Mode { case password, code }
    /// 截图里默认就是密码登录（账号 + 密码 + 登录）
    @State private var mode: Mode = .password

    /// 账号（placeholder 是「用户名 / 手机号 / 邮箱」，实际只按邮箱校验，见文件头说明）
    @State private var email = ""
    @State private var password = ""
    /// 明文/密文切换（截图里输入框右侧的眼睛）
    @State private var showPassword = false
    @State private var code = ""
    @State private var busy = false
    @State private var tip = ""
    /// 验证码重发冷却剩余秒数（>0 时禁点，倒计时到 0 恢复可发）
    @State private var resendLeft = 0
    /// 冷却的绝对到期时刻：App 切后台被挂起后回到前台，用它重算剩余秒数，
    /// 避免逐秒递减的 Task 停摆导致本地冷却比服务端 60s 多挡好几分钟。
    @State private var resendUntil: Date? = nil

    /// 二级页（都是 NavigationStack push，从右往左滑入）
    @State private var showRegister = false
    @State private var showForgot = false
    /// 切换服务器半屏 sheet
    @State private var showServers = false
    @State private var qqSheet = false
    /// 双端配对码登录（App ↔ 小程序）。微信禁止小程序跳转外部 App，
    /// 所以「在小程序里点一下就登录」改成两端各出一个 6 位码互相核对，见 `PairLoginView`。
    @State private var showPair = false
    /// 第三方账号没邮箱时，回跳中心扣住 token 并置这个 intent；本页据此 push 绑定页。
    @ObservedObject private var loginReturn = LoginReturnCenter.shared
    @FocusState private var focused: Field?
    /// Hashable 是 `.focused($focused, equals:)` 的硬要求
    enum Field: Hashable { case account, password, code }

    private var canSubmit: Bool {
        guard !busy else { return false }
        if mode == .code { return email.contains("@") && code.count == 6 }
        return email.contains("@") && !password.isEmpty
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

    /// 行内提示：只认邮箱。没有 `@` 就不发请求，也不假装成功。
    private var accountHint: String? {
        let t = email.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains("@") else { return nil }
        return "目前请用邮箱登录"
    }

    /// 启动 60 秒重发冷却。保存绝对到期时刻，主线程 Task 每秒用它**重算**剩余秒数：
    /// App 切后台 Task 被挂起，回来后 `timeIntervalSinceNow` 已反映真实流逝时间。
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
        ZStack {
            // 全 App 同一张背景图（用户选的图 / 预设渐变），登录页不再压不透明底
            AppBackground()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    topBar
                    // 被封禁 / 冻结 / 注销被踢回来时，先告诉用户真实原因（不是「登录已过期」）
                    if let code = session.signOutCode {
                        signOutBanner(code: code).padding(.top, 12)
                    }
                    AevisMascotMark(pose: .front, size: 66, tint: AE.brandInk)
                        .padding(.top, 14)
                    Text("欢迎回来")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(AE.brandInk)
                        .padding(.top, 14)
                    formCard
                        .padding(.top, 24)
                    registerLine
                        .padding(.top, 18)
                    utilityRow
                        .padding(.top, 12)
                    thirdPartyBlock
                        .padding(.top, 26)
                    if !tip.isEmpty { tipBanner.padding(.top, 14) }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 36)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .toolbar(.hidden, for: .navigationBar)
        // 二级页：注册 / 忘记密码（push，从右往左滑入；不是 sheet / fullScreenCover）
        .navigationDestination(isPresented: $showRegister) { RegisterPage() }
        .navigationDestination(isPresented: $showForgot) { ForgotPasswordPage(email: email) }
        // 切换服务器（半屏 sheet，含拖拽条 + 重新测速）
        .sheet(isPresented: $showServers) { ServerSwitchSheet() }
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
        // 双端配对码登录（App ↔ 小程序）：和 QQ 一样用 sheet 半窗，
        // PairLoginView 内部自带返回栏，退出时 onDisappear 会停轮询并通知后端作废。
        .sheet(isPresented: $showPair) { PairLoginView() }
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

    // MARK: - 顶部：右上角圆形服务器入口

    private var topBar: some View {
        HStack {
            Spacer(minLength: 0)
            Button { showServers = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AE.brandInk)
                    .frame(width: 38, height: 38)
                    .glassSurface(
                        in: Circle(),
                        material: .ultraThinMaterial,
                        fillOpacity: 0.12,
                        strokeOpacity: 0.22
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换服务器")
        }
        .frame(height: 44)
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
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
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
    }

    // MARK: - 表单卡（浅色磨砂玻璃 + 24 圆角）

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            accountField
            if mode == .code { codeRow } else { passwordField }
            // 「忘记密码?」：输入框下方、右对齐（照截图）
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Button {
                    tip = ""
                    showForgot = true
                } label: {
                    Text("忘记密码?")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AE.textSecondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("忘记密码，用邮箱验证码重置")
            }
            if let hint = accountHint {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12, weight: .medium))
                    Text(hint)
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(LK.warn)
            }
            submitButton
                .padding(.top, 2)
        }
        .padding(16)
        .glassCard(
            cornerRadius: 24,
            material: .ultraThinMaterial,
            tintOpacity: 0.14,
            strokeOpacity: 0.22
        )
    }

    /// 统一的输入条：「图标 + 圆角浅色输入条」（截图里就是这种，不是描边盒子）
    private func inputBar<Content: View>(
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(AE.textSecondary)
                .frame(width: 20)
            content()
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LK.well.opacity(0.88))
        )
    }

    private var accountField: some View {
        inputBar(symbol: "person") {
            TextField("用户名 / 手机号 / 邮箱", text: $email)
                .font(.system(size: 16))
                .foregroundStyle(AE.brandInk)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                .autocorrectionDisabled()
                .textContentType(.username)
                .focused($focused, equals: .account)
                .submitLabel(.next)
                .onSubmit { focused = (mode == .code) ? Field.code : Field.password }
        }
    }

    /// 密码输入：明文/密文切换（文字颜色、焦点绑定两条分支完全一致）
    @ViewBuilder private var passwordInput: some View {
        if showPassword {
            TextField("密码", text: $password)
        } else {
            SecureField("密码", text: $password)
        }
    }

    private var passwordField: some View {
        inputBar(symbol: "lock") {
            HStack(spacing: 4) {
                passwordInput
                    .font(.system(size: 16))
                    .foregroundStyle(AE.brandInk)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.password)
                    .focused($focused, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { Task { await submit() } }
                // 眼睛：截图里在输入框右侧（明文切换）
                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .font(.system(size: 15))
                        .foregroundStyle(AE.textSecondary)
                        .frame(width: 32, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
            }
        }
    }

    /// 验证码行：输入条 + 次级按钮。倒计时/未填邮箱时按钮变灰但文字仍可读。
    private var codeRow: some View {
        let locked = busy || resendLeft > 0 || !email.contains("@")
        return HStack(spacing: 8) {
            inputBar(symbol: "number") {
                TextField("6 位验证码", text: $code)
                    .font(.system(size: 16))
                    .monospacedDigit()
                    .foregroundStyle(AE.brandInk)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focused, equals: .code)
            }
            Button {
                // 同步置位再起 Task：disabled 到 action 之间有极小窗口，先占住 busy 防连点并发。
                guard !busy, resendLeft <= 0 else { return }
                busy = true
                Task { await sendCode() }
            } label: {
                Text(sendCodeTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(locked ? AE.textSecondary : AE.brandInk)
                    .frame(width: 94, height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(locked ? Color.clear : LK.well.opacity(0.88))
                    )
            }
            .disabled(locked)
            .buttonStyle(AevisPressStyle(scale: 0.97))
        }
    }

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
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(canSubmit ? LK.accent : AE.accentSoft)
            )
        }
        // 账号 / 密码没成形时是禁用态（截图：内容为空时按钮变浅灰且不可点）
        .disabled(!canSubmit)
        .buttonStyle(AevisPressStyle(scale: 0.99))
    }

    /// 卡片外居中：还没有账号? 注册
    private var registerLine: some View {
        HStack(spacing: 4) {
            Text("还没有账号?")
                .font(.system(size: 13.5))
                .foregroundStyle(AE.textSecondary)
            Button { showRegister = true } label: {
                Text("注册")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("注册新账号")
        }
    }

    /// 次要入口：验证码登录（保留原有两种登录方式）+ 小程序配对码登录
    private var utilityRow: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    mode = (mode == .code) ? .password : .code
                    tip = ""
                }
            } label: {
                Text(mode == .code ? "用密码登录" : "用验证码登录")
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text("·")
            Button { showPair = true } label: {
                Text("用小程序登录").contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("用小程序登录，两端各出一个配对码")
        }
        .font(.system(size: 12.5))
        .foregroundStyle(AE.textSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    private func sectionLabel(_ text: String) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(LK.hairline).frame(height: 1)
            Text(text).font(.system(size: 12)).foregroundStyle(AE.textSecondary)
            Rectangle().fill(LK.hairline).frame(height: 1)
        }
    }

    // MARK: - 第三方登录（只留 QQ；微信 / 抖音 / 微博 / 苹果入口已全部移除）

    private var thirdPartyBlock: some View {
        VStack(spacing: 12) {
            sectionLabel("其他登录方式")
            Button { qqSheet = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bubble.left")
                        .font(.system(size: 14))
                    Text("QQ 登录")
                        .font(.system(size: 14, weight: .medium))
                }
                .foregroundStyle(AE.brandInk)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .glassSurface(
                    cornerRadius: 14,
                    material: .ultraThinMaterial,
                    fillOpacity: 0.12,
                    strokeOpacity: 0.22
                )
            }
            .buttonStyle(AevisPressStyle(scale: 0.98))
            .accessibilityLabel("QQ 登录")
        }
    }

    /// 提示行：一行文字 + 状态图标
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

    // MARK: - 品牌图标映射（AccountCenterView / AccountInfoView 仍在用，别删）

    /// 品牌图标：不新增图片资源，用系统符号近似；不认识的 key 一律给钥匙图标，**不冒充**品牌。
    static func socialIcon(_ key: String) -> String {
        switch key.lowercased() {
        case "sina", "weibo":    return "at"
        case "douyin", "tiktok": return "music.note"
        case "wx", "wechat":     return "message"
        case "qq":               return "bubble.left"
        default:                 return "key"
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

    // MARK: - 行为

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
            // 服务端已在冷却中（例如刚在忘记密码页发过）：同步本地 60 秒，避免用户狂点。
            let msg = error.localizedDescription
            if msg.contains("频繁") || msg.contains("60") {
                await startResendCountdown()
            }
        }
    }

    private func submit() async {
        // 只认邮箱：账号里没有 `@` 就停在本页给行内提示，不发请求、不假装成功。
        let account = email.trimmingCharacters(in: .whitespaces)
        guard account.contains("@") else {
            tip = "目前请用邮箱登录"
            focused = Field.account
            return
        }
        tip = ""
        busy = true
        do {
            let r: APIClient.LoginResult
            if mode == .code {
                r = try await APIClient.loginByCode(email: account, code: code)
            } else {
                r = try await APIClient.login(email: account, password: password)
            }
            let ok = await session.applyLogin(token: r.token, email: account)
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

// MARK: - 通用组件（本文件内多个页面共用，internal 供 SettingsView 复用）

/// 按压回弹：比系统默认高亮更克制，iOS 16 可用（不依赖新 API）。
/// 2026-11-23 统一 spring 手感（response 0.32 / damping 0.82）与商城、会员档位卡一致。
struct AevisPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

// MARK: - 忘记密码（右滑二级页：邮箱 + 验证码 + 新密码）

/// 忘记密码：邮箱 + 6 位验证码 + 新密码 → `POST /v1/auth/password/reset`。
///
/// 版式（照截图）：`‹ 登录` + 标题「找回密码」+ 说明「输入注册邮箱，我们会发验证码」
/// + 卡片（邮箱 / 发送验证码 / 验证码 / 新密码（带眼睛））+ 宽按钮「重置密码」。
///
/// **不假造成功**：服务端若没部署 `/v1/auth/password/reset`（返回 404），
/// 页面直接把「暂未开通，请联系客服」写在提示区，并禁用重置按钮，
/// 不会弹出假的「重置成功」。
struct ForgotPasswordPage: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    @State private var email: String
    @State private var code = ""
    @State private var newPassword = ""
    @State private var showPassword = false
    @State private var tip = ""
    @State private var busy = false
    /// 发验证码单独一个 busy：它不该把「重置密码」按钮一起按住
    @State private var sending = false
    @State private var resendLeft = 0
    @State private var resendUntil: Date? = nil
    /// 服务端没有重置接口（404）时置 true：页面如实提示，按钮不再可点
    @State private var unavailable = false
    @FocusState private var focused: Field?

    enum Field: Hashable { case email, code, password }

    /// 登录页已经填好的邮箱直接带进来，省一次输入
    init(email: String) {
        _email = State(initialValue: email)
    }

    private var canSubmit: Bool {
        guard !busy, !unavailable else { return false }
        return email.contains("@") && code.count == 6 && newPassword.count >= 8
    }

    private var sendCodeTitle: String {
        if sending { return "发送中" }
        if resendLeft > 0 { return "重新发送 \(resendLeft)s" }
        return "发送验证码"
    }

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
        ZStack {
            AppBackground()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    backBar
                    Text("找回密码")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(AE.brandInk)
                        .padding(.top, 2)
                    Text("输入注册邮箱，我们会发验证码")
                        .font(.system(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 8)

                    VStack(alignment: .leading, spacing: 12) {
                        inputBar(symbol: "envelope") {
                            TextField("注册邮箱", text: $email)
                                .font(.system(size: 16))
                                .foregroundStyle(AE.brandInk)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.emailAddress)
                                .autocorrectionDisabled()
                                .textContentType(.emailAddress)
                                .focused($focused, equals: .email)
                        }
                        HStack(spacing: 8) {
                            inputBar(symbol: "number") {
                                TextField("6 位验证码", text: $code)
                                    .font(.system(size: 16))
                                    .monospacedDigit()
                                    .foregroundStyle(AE.brandInk)
                                    .keyboardType(.numberPad)
                                    .textContentType(.oneTimeCode)
                                    .focused($focused, equals: .code)
                            }
                            Button {
                                guard !sending, resendLeft <= 0 else { return }
                                sending = true
                                Task { await sendCode() }
                            } label: {
                                Text(sendCodeTitle)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .foregroundStyle(sendLocked ? AE.textSecondary : AE.brandInk)
                                    .frame(width: 94, height: 50)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(sendLocked ? Color.clear : LK.well.opacity(0.88))
                                    )
                            }
                            .disabled(sendLocked)
                            .buttonStyle(AevisPressStyle(scale: 0.97))
                        }
                        inputBar(symbol: "lock") {
                            HStack(spacing: 4) {
                                passwordInput
                                    .font(.system(size: 16))
                                    .foregroundStyle(AE.brandInk)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .textContentType(.newPassword)
                                    .focused($focused, equals: .password)
                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                        .font(.system(size: 15))
                                        .foregroundStyle(AE.textSecondary)
                                        .frame(width: 32, height: 40)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                            }
                        }
                        if !tip.isEmpty { tipRow }
                        resetButton
                    }
                    .padding(16)
                    .padding(.top, 22)
                    .glassCard(
                        cornerRadius: 24,
                        material: .ultraThinMaterial,
                        tintOpacity: 0.14,
                        strokeOpacity: 0.22
                    )

                    Text("验证码 60 秒内只能发送一次；重置成功后会用新密码直接登录。")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 16)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 36)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
    }

    /// 左上角 `‹ 登录`
    private var backBar: some View {
        HStack {
            Button { dismiss() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                    Text("登录")
                        .font(.system(size: 15))
                }
                .foregroundStyle(AE.brandInk)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回登录")
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var passwordInput: some View {
        if showPassword {
            TextField("新密码（至少 8 位）", text: $newPassword)
        } else {
            SecureField("新密码（至少 8 位）", text: $newPassword)
        }
    }

    private func inputBar<Content: View>(
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(AE.textSecondary)
                .frame(width: 20)
            content()
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LK.well.opacity(0.88))
        )
    }

    private var tipRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: isGoodTip ? "checkmark.circle" : "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
            Text(tip)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isGoodTip ? LK.ok : LK.bad)
    }

    private var resetButton: some View {
        Button {
            Task { await submit() }
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .scaleEffect(0.85)
                        .tint(canSubmit ? Color.white : AE.textSecondary)
                }
                Text("重置密码")
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(canSubmit ? Color.white : AE.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(canSubmit ? LK.accent : AE.accentSoft)
            )
        }
        .disabled(busy || unavailable)
        .buttonStyle(AevisPressStyle(scale: 0.99))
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
            // 先收起页面，再落登录态：applyLogin 会让根视图直接切到主界面。
            dismiss()
            busy = false
            let ok = await session.applyLogin(token: r.token, email: r.email)
            if !ok { tip = "登录失败：账号无效或已失效，请重试" }
        } catch {
            handleSubmitError(error)
            busy = false
        }
    }

    /// 服务端没有这个接口时**如实说没有**，不弹假成功。
    private func handleSubmitError(_ e: Error) {
        if let api = e as? APIError, case let .http(code, _) = api,
           code == 404 || code == 4040 || code == 4004 {
            unavailable = true
            tip = "暂未开通，请联系客服"
            return
        }
        tip = APIError.passwordMessage(e)
    }
}

// MARK: - 注册（右滑二级页：五行 + 协议勾选 + 获取验证码）

/// 注册页：从登录页 **push** 进来的二级页（不是 sheet / fullScreenCover）。
///
/// 版式（照截图）：`‹ 登录` + 居中「创建账号」+ 副标题「我们会向你的手机发送验证码」
/// + 卡片五行（用户名 2–32 / 手机号（中国大陆）/ 密码 ≥8（带眼睛）/ 邀请码（选填）
/// / 圆形复选框 +《用户隐私保护协议》）+ 卡片底部宽按钮「获取验证码」+ 卡片外「已有账号? 登录」。
///
/// 真实链路（**不编接口**）：
/// - 验证码只走 `POST /v1/auth/email/code`（后端只有邮箱通道，没有短信通道），
///   所以「手机号」这一栏**也接受邮箱**：填邮箱 = 真发码、真注册；只填手机号时
///   如实提示「短信验证码暂未开通」，不发请求、不假装成功；
/// - 注册走 `POST /v1/auth/register`（服务端只认 email / phone / password）；
/// - 邀请码后端**没有** register 字段，改用现有的 `POST /v1/growth/invite/bind {code}`
///   在注册成功后立刻绑定（字段名就是后端已有的 `code`）。
struct RegisterPage: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    @State private var username = ""
    /// 「手机号（中国大陆）」一栏：也接受邮箱（见类型注释）
    @State private var account = ""
    @State private var password = ""
    @State private var invite = ""
    @State private var code = ""
    @State private var agree = false
    @State private var showPassword = false
    /// 验证码已发出 → 卡片里出现验证码行、按钮变成「完成注册」
    @State private var sent = false
    @State private var busy = false
    @State private var resendLeft = 0
    @State private var resendUntil: Date? = nil
    @State private var tip = ""
    @State private var showPrivacy = false
    @FocusState private var focused: Field?

    enum Field: Hashable { case username, account, password, invite, code }

    private var accountText: String { account.trimmingCharacters(in: .whitespaces) }
    private var usernameOK: Bool { (2...32).contains(username.trimmingCharacters(in: .whitespaces).count) }
    private var passwordOK: Bool { password.count >= 8 }
    private var accountIsEmail: Bool { accountText.contains("@") }
    private var accountIsPhone: Bool {
        accountText.range(of: "^1[3-9][0-9]{9}$", options: .regularExpression) != nil
    }
    private var accountOK: Bool { accountIsEmail || accountIsPhone }

    /// 复选框没勾 → 「获取验证码」禁用（用户明确要求）
    private var canSend: Bool {
        agree && usernameOK && passwordOK && accountOK && !busy && resendLeft == 0
    }

    private var canRegister: Bool { agree && sent && code.count == 6 && !busy }

    private var sendTitle: String {
        if busy { return "发送中" }
        if resendLeft > 0 { return "重新发送 \(resendLeft)s" }
        // 首屏按钮是「获取验证码」；已经发过一次之后同位置改成「重新发送」
        return sent ? "重新发送" : "获取验证码"
    }

    private var isGoodTip: Bool { tip.contains("已发送") || tip.contains("已绑定") }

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
        ZStack {
            AppBackground()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    backBar
                    Text("创建账号")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(AE.brandInk)
                        .padding(.top, 2)
                    Text("我们会向你的手机发送验证码")
                        .font(.system(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 8)
                    formCard
                        .padding(.top, 22)
                    HStack(spacing: 4) {
                        Text("已有账号?")
                            .font(.system(size: 13.5))
                            .foregroundStyle(AE.textSecondary)
                        Button { dismiss() } label: {
                            Text("登录")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(AE.brandInk)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 18)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 36)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .navigationDestination(isPresented: $showPrivacy) { PrivacyPolicyPage() }
    }

    private var backBar: some View {
        HStack {
            Button { dismiss() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                    Text("登录")
                        .font(.system(size: 15))
                }
                .foregroundStyle(AE.brandInk)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回登录")
            Spacer(minLength: 0)
        }
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1) 用户名（2–32 个字符）
            inputBar(symbol: "person") {
                TextField("用户名（2–32 个字符）", text: $username)
                    .font(.system(size: 16))
                    .foregroundStyle(AE.brandInk)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused, equals: .username)
            }
            // 2) 手机号（中国大陆）—— 也接受邮箱，见类型注释
            inputBar(symbol: "iphone") {
                TextField("手机号（中国大陆）", text: $account)
                    .font(.system(size: 16))
                    .foregroundStyle(AE.brandInk)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .focused($focused, equals: .account)
            }
            // 3) 密码（至少 8 位，带眼睛）
            inputBar(symbol: "lock") {
                HStack(spacing: 4) {
                    passwordInput
                        .font(.system(size: 16))
                        .foregroundStyle(AE.brandInk)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.newPassword)
                        .focused($focused, equals: .password)
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .font(.system(size: 15))
                            .foregroundStyle(AE.textSecondary)
                            .frame(width: 32, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                }
            }
            // 4) 邀请码（选填）
            inputBar(symbol: "gift") {
                TextField("邀请码（选填）", text: $invite)
                    .font(.system(size: 16))
                    .foregroundStyle(AE.brandInk)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focused, equals: .invite)
            }
            // 验证码行：点过「获取验证码」之后才出现（截图初始态没有这一行）
            if sent {
                HStack(spacing: 8) {
                    inputBar(symbol: "number") {
                        TextField("6 位验证码", text: $code)
                            .font(.system(size: 16))
                            .monospacedDigit()
                            .foregroundStyle(AE.brandInk)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .focused($focused, equals: .code)
                    }
                    // 没收到码可以原地重发（60s 冷却与服务端口径一致）
                    Button {
                        Task { await requestCode() }
                    } label: {
                        Text(sendTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(resendLeft > 0 ? AE.textSecondary : AE.brandInk)
                            .frame(width: 94, height: 50)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(resendLeft > 0 ? Color.clear : LK.well.opacity(0.88))
                            )
                    }
                    .disabled(!agree || resendLeft > 0 || busy)
                    .buttonStyle(AevisPressStyle(scale: 0.97))
                }
            }
            // 5) 圆形复选框 + 隐私协议
            agreementRow
            if !tip.isEmpty { tipRow }
            // 卡片底部宽按钮
            primaryButton
                .padding(.top, 2)
        }
        .padding(16)
        .glassCard(
            cornerRadius: 24,
            material: .ultraThinMaterial,
            tintOpacity: 0.14,
            strokeOpacity: 0.22
        )
    }

    private func inputBar<Content: View>(
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(AE.textSecondary)
                .frame(width: 20)
            content()
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LK.well.opacity(0.88))
        )
    }

    @ViewBuilder private var passwordInput: some View {
        if showPassword {
            TextField("密码（至少 8 位）", text: $password)
        } else {
            SecureField("密码（至少 8 位）", text: $password)
        }
    }

    /// 圆形复选框 + 《用户隐私保护协议》
    private var agreementRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.12)) { agree.toggle() }
            } label: {
                ZStack {
                    Circle()
                        .stroke(agree ? Color.clear : AE.brandInk.opacity(0.30), lineWidth: 1.4)
                        .frame(width: 20, height: 20)
                    Circle()
                        .fill(agree ? LK.accent : Color.clear)
                        .frame(width: 20, height: 20)
                    if agree {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 34, height: 34)          // 触控区不小于 34pt（行高 44 里可点）
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("同意用户隐私保护协议")
            .accessibilityAddTraits(agree ? [.isSelected] : [])

            HStack(spacing: 0) {
                Text("您已阅读并同意 ").foregroundStyle(AE.textSecondary)
                Button { showPrivacy = true } label: {
                    Text("《用户隐私保护协议》").underline()
                }
                .buttonStyle(.plain)
                .foregroundStyle(AE.brandInk)
            }
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tipRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: isGoodTip ? "checkmark.circle" : "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
            Text(tip)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isGoodTip ? LK.ok : LK.bad)
    }

    private var primaryButton: some View {
        let enabled = sent ? canRegister : canSend
        return Button {
            if sent {
                Task { await submit() }
            } else {
                Task { await requestCode() }
            }
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .scaleEffect(0.85)
                        .tint(enabled ? Color.white : AE.textSecondary)
                }
                Text(sent ? "完成注册" : sendTitle)
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(enabled ? Color.white : AE.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(enabled ? LK.accent : AE.accentSoft)
            )
        }
        // 复选框未勾选 / 表单未成形 → 禁用（用户明确要求「获取验证码」要禁用）
        .disabled(!enabled)
        .buttonStyle(AevisPressStyle(scale: 0.99))
    }

    // MARK: - 行为

    private func requestCode() async {
        tip = ""
        guard agree else {
            tip = "请先阅读并同意《用户隐私保护协议》"
            return
        }
        guard usernameOK else {
            tip = "用户名需要 2–32 个字符"
            return
        }
        guard accountOK else {
            tip = accountText.isEmpty ? "请填写手机号" : "手机号格式不对（需 11 位大陆号码）"
            return
        }
        guard passwordOK else {
            tip = "密码太短，至少 8 位"
            return
        }
        // 后端只有邮箱验证码通道（没有短信），所以只填手机号时如实说明，不假装已发码。
        guard accountIsEmail else {
            tip = "短信验证码暂未开通：这一栏请填写邮箱，验证码会发到邮箱（登录同样用邮箱）。"
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await APIClient.sendEmailCode(email: accountText, purpose: "register")
            sent = true
            tip = "验证码已发送到 \(accountText)"
            await startResendCountdown()
        } catch {
            tip = friendly(error)
            let msg = error.localizedDescription
            if msg.contains("频繁") || msg.contains("60") {
                await startResendCountdown()
            }
        }
    }

    private func submit() async {
        tip = ""
        guard agree else {
            tip = "请先阅读并同意《用户隐私保护协议》"
            return
        }
        guard accountIsEmail else {
            tip = "注册需要邮箱：这一栏请填写邮箱"
            return
        }
        guard code.count == 6 else {
            tip = "验证码必须是 6 位数字"
            return
        }
        busy = true
        do {
            let r = try await APIClient.register(
                email: accountText, password: password, code: code)
            let ok = await session.applyLogin(token: r.token, email: accountText)
            guard ok else {
                tip = "注册成功但登录校验失败，请用邮箱和密码登录"
                busy = false
                return
            }
            // 邀请码：`/v1/auth/register` 后端没有 invite 字段，用现有的 invite/bind 立刻绑定
            let codeText = invite.trimmingCharacters(in: .whitespaces)
            if !codeText.isEmpty {
                let bound = await GrowthAPI.bindInvite(code: codeText)
                AppGate.shared.toast = bound.ok
                    ? "邀请码已绑定"
                    : "邀请码未绑定：\(bound.message)"
            }
            busy = false
            dismiss()
        } catch {
            tip = friendly(error)
            busy = false
        }
    }

    private func friendly(_ e: Error) -> String {
        let m = e.localizedDescription
        if m.contains("验证码") { return "验证码不正确" }
        if m.isEmpty { return "操作失败，请稍后再试" }
        return m
    }
}

// MARK: - 用户隐私保护协议（分块卡片）

/// 隐私协议阅读页：大标题居中 + 右上角「完成」+ **分块卡片**正文。
///
/// 内容来自 `AgreementContentStore`（`privacy-fallback.html` 内置兜底 / 服务端热更），
/// 这里只做排版拆分 —— **不编任何法律条文**。
/// 拆分规则：一行很短且不以句末标点结尾 → 当小标题；其余行累积成该块的正文。
struct PrivacyPolicyPage: View {
    @Environment(\.dismiss) private var dismiss

    @StateObject private var store = AgreementContentStore.shared
    @State private var blocks: [PrivacyBlock] = []

    struct PrivacyBlock: Identifiable {
        let id = UUID()
        let title: String
        let body: String
    }

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    Button { dismiss() } label: {
                        Text("完成")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(AE.brandInk)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("完成阅读")
                }
                .padding(.horizontal, 20)
                Text("用户隐私保护协议")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)

                ScrollView(showsIndicators: false) {
                    if blocks.isEmpty {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取协议内容…")
                                .font(.system(size: 12.5))
                                .foregroundStyle(AE.textSecondary)
                        }
                        .padding(.top, 60)
                    } else {
                        VStack(spacing: 12) {
                            ForEach(blocks) { block in
                                card(block)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 40)
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .onAppear { load() }
        .task {
            // 本地没有缓存时拉一次云端（失败保留空态提示，不编内容）
            if blocks.isEmpty {
                await store.refresh(.privacy)
                load()
            }
        }
    }

    private func card(_ block: PrivacyBlock) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !block.title.isEmpty {
                Text(block.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(block.body)
                .font(.system(size: 14))
                .lineSpacing(5)
                .foregroundStyle(AE.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(
            cornerRadius: 20,
            material: .ultraThinMaterial,
            tintOpacity: 0.14,
            strokeOpacity: 0.20
        )
    }

    private func load() {
        blocks = Self.splitBlocks(store.plainText(.privacy))
    }

    // MARK: - 纯文本 → 分块

    /// 一行「像小标题」：短（≤26 字）且不以句末/分句标点收尾。
    private static func looksLikeHeading(_ line: String) -> Bool {
        if line.count > 26 { return false }
        for tail in ["。", "，", "；", "、", ";", ",", ".", "：", ":"] where line.hasSuffix(tail) {
            return false
        }
        return true
    }

    static func splitBlocks(_ text: String) -> [PrivacyBlock] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var out: [PrivacyBlock] = []
        var title = ""
        var body = ""

        func flush() {
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty {
                out.append(PrivacyBlock(title: t, body: b))
            } else if !t.isEmpty {
                // 只有标题没有正文：当作一段纯文字，不丢内容
                out.append(PrivacyBlock(title: "", body: t))
            }
            title = ""
            body = ""
        }

        for raw in trimmed.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if looksLikeHeading(line) {
                flush()
                title = line
            } else {
                body += (body.isEmpty ? "" : "\n") + line
            }
        }
        flush()

        // 拆分失败（整篇都被判成标题那种极端情况）：至少不能白屏
        if out.isEmpty { out = [PrivacyBlock(title: "", body: trimmed)] }
        return out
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

// MARK: - 第三方聚合登录：系统浏览器（AccountCenterView / AccountInfoView 绑定用）

/// 聚合登录的 `ASWebAuthenticationSession` 持有者。
///
/// 与 QQ **同一条回跳链路**：授权完成后平台 302 回我们后端，后端再 302 到
/// `aevis://login?src=sina&token=…&uid=…&need_email=1`，解析 / 去重 / 登录统一交给
/// `LoginReturnCenter.handle` —— 本类只负责「把授权页打开、把回跳 URL 交出去」。
/// 登录页本身已不再展示微博/抖音入口（只留 QQ），但账号中心的「绑定第三方」仍在用它。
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
        // false = 复用系统 Safari 的 cookie（用户在浏览器里已登录过就不用重登），与 QQ 一致。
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
        .appBackground()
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

// MARK: - 切换服务器（半屏 sheet）
//
// 数据全部来自现有线路表与真实测速，**没有一条编出来的数字**：
//   · 行 = `APIClient.lines`（接口下发，条数不写死）；
//   · 延迟 / 负载 / 繁忙 = `APIClient.pingInfo(_:timeout:)`（与「服务器状态」页、
//     自动换线同一口径：3 次取最小 RTT，load5/cpus 折成负载百分比）；
//   · 测不到就是 `—`，不填假数字；
//   · 点一行 = `APIClient.setActiveLine(id)`（会同时关掉自动模式）→ 立即关窗。
struct ServerSwitchSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// 单条线路的探测结果。`done == false` = 还没测完（显示「测速中…」）。
    private struct Probe {
        var done = false
        var ms: Int?
        var loadPercent: Int?
        var busy = false
    }

    @State private var probes: [String: Probe] = [:]
    @State private var active = APIClient.activeLine.id
    @State private var measuring = false

    /// 选中态用的蓝（截图里的蓝色圆形勾）；与语义色分开，避免和「在线绿」混用。
    private static let selectBlue = Color.adaptive(dark: Color.hex(0x5AA0FF), light: Color.hex(0x1677FF))

    var body: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 0) {
                Text("切换服务器")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 6)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 10) {
                        ForEach(APIClient.lines) { line in
                            row(line)
                        }
                    }
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                }

                Button {
                    Task { await measureAll() }
                } label: {
                    HStack(spacing: 8) {
                        if measuring {
                            ProgressView()
                                .scaleEffect(0.85)
                                .tint(.white)
                        }
                        Text(measuring ? "测速中…" : "重新测速")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LK.accent)
                    )
                }
                .disabled(measuring)
                .buttonStyle(AevisPressStyle(scale: 0.99))
                .padding(.top, 12)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .glassSheetBackground()
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .task { await measureAll() }
        // 别处（设置 → 服务器状态）改了线路，这里的勾要跟上
        .onReceive(NotificationCenter.default.publisher(for: APIClient.lineDidChange)) { _ in
            active = APIClient.activeLine.id
        }
    }

    // MARK: - 单行

    private func row(_ line: APIClient.Line) -> some View {
        let probe = probes[line.id]
        let selected = line.id == active && !line.base.isEmpty
        let reachable = probe?.ms != nil
        return Button {
            // 地址为空 = 实测不可用（404 / 自签失败），不让选中，也不假装切换成功。
            guard !line.base.isEmpty else { return }
            APIClient.setActiveLine(line.id)
            active = line.id
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dismiss()               // 选中即切换，并关窗
        } label: {
            HStack(spacing: 10) {
                // 左侧状态点：在线绿 / 测不到灰
                Circle()
                    .fill(dotColor(probe, reachable: reachable))
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(line.name)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(AE.brandInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if !line.note.isEmpty {
                            tag(line.note, tint: AE.textSecondary)
                        }
                        if selected {
                            tag("使用中", tint: Self.selectBlue)
                        }
                    }
                    Text(subline(probe, line: line))
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                // 右侧延迟：等宽数字，按毫秒分档上色；没测到就是「—」
                Text(latencyText(probe))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(latencyColor(probe))
                    .lineLimit(1)
                    .layoutPriority(1)

                checkMark(selected)
            }
            .padding(.horizontal, 14)
            .frame(height: 62)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassCard(
            cornerRadius: 16,
            material: .ultraThinMaterial,
            tintOpacity: 0.16,
            strokeColor: selected ? Self.selectBlue : .white,
            strokeOpacity: selected ? 0.55 : 0.20
        )
        .opacity(line.base.isEmpty ? 0.6 : 1)
        .accessibilityLabel(accessibilityText(probe, line: line, selected: selected))
    }

    private func tag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .lineLimit(1)
    }

    private func checkMark(_ selected: Bool) -> some View {
        ZStack {
            Circle()
                .fill(selected ? Self.selectBlue : Color.clear)
                .frame(width: 22, height: 22)
            Circle()
                .stroke(selected ? Color.clear : AE.textSecondary.opacity(0.35), lineWidth: 1.4)
                .frame(width: 22, height: 22)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 24, height: 24)
    }

    // MARK: - 文案

    private func latencyText(_ probe: Probe?) -> String {
        guard let probe, probe.done else { return "—" }
        if let ms = probe.ms { return "\(ms) ms" }
        return "—"
    }

    /// 副行：「在线，负载 19%」；测不到写「连接失败」；地址为空写「暂不可用」。
    private func subline(_ probe: Probe?, line: APIClient.Line) -> String {
        guard let probe, probe.done else { return "测速中…" }
        if probe.ms == nil {
            return line.base.isEmpty ? "暂不可用" : "连接失败"
        }
        var parts: [String] = []
        parts.append(probe.busy ? "繁忙" : "在线")
        if let load = probe.loadPercent { parts.append("负载 \(load)%") }
        if !line.note.isEmpty { parts.append(line.note) }
        return parts.joined(separator: "，")
    }

    /// 延迟四档（与服务器状态页同一套阈值）：≤80 绿 / 80–200 黄绿 / 200–500 橙 / 其余红。
    private func latencyColor(_ probe: Probe?) -> Color {
        guard let probe, probe.done, let ms = probe.ms else { return AE.textSecondary }
        switch ms {
        case ...80:    return LK.ok
        case 81...200: return LK.lime
        case 201...500: return LK.warn
        default:       return LK.bad
        }
    }

    private func dotColor(_ probe: Probe?, reachable: Bool) -> Color {
        guard let probe, probe.done else { return AE.textSecondary.opacity(0.35) }
        return reachable ? LK.ok : AE.textSecondary.opacity(0.3)
    }

    private func accessibilityText(_ probe: Probe?, line: APIClient.Line, selected: Bool) -> String {
        var parts = [line.name, subline(probe, line: line), latencyText(probe)]
        if selected { parts.append("使用中") }
        return parts.joined(separator: "，")
    }

    // MARK: - 测速（与服务器状态页同口径，不阻塞展开）

    @MainActor
    private func measureAll() async {
        guard !measuring else { return }
        measuring = true
        probes = [:]
        let lines = APIClient.lines
        var result: [String: Probe] = [:]
        // 超时压到 1.2s：单条线最坏 3 次 ≈ 3.6s，半窗不会被一条废线按住
        await withTaskGroup(of: (String, APIClient.PingSample?).self) { group in
            for line in lines {
                group.addTask {
                    let sample = await APIClient.pingInfo(line, timeout: 1.2)
                    return (line.id, sample)
                }
            }
            for await (id, sample) in group {
                var probe = Probe()
                probe.done = true
                if let sample {
                    probe.ms = sample.rtt
                    probe.busy = sample.busy
                    probe.loadPercent = ServerStatusView.loadPercent(
                        load5: sample.load5, cpus: sample.cpus)
                    // 记进共享的 ping 状态：自动换线 / 状态页读的是同一份
                    AevisHosts.recordPing(
                        id, rtt: sample.rtt, busy: sample.busy,
                        handshake: sample.handshake,
                        load5: sample.load5, cpus: sample.cpus
                    )
                }
                result[id] = probe
            }
        }
        probes = result
        measuring = false
    }
}
