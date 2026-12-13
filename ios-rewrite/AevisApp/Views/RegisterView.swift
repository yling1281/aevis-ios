import SwiftUI

/// 注册页（独立全屏页，`QQAccountBindView` 里以 fullScreenCover 弹出）。
///
/// ## 设计要点
/// - 全屏页面（不是半窗），顶部有返回按钮
/// - 表单：邮箱 + 密码 + 验证码（三个字段必填）
/// - 2026-12-13：协议勾选整段删除（用户要求「用户协议那些直接砍了」），
///   不再有复选框、协议入口，也不会因为没勾选而拦注册
/// - 注册成功后自动登录并返回
///
/// ## 字段
/// - 邮箱：验证码和密码登录共用（后端只有邮箱通道）
/// - 密码：至少 8 位，含字母和数字
/// - 验证码：6 位数字，点按钮发送到邮箱
struct RegisterView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var busy = false
    @State private var tip = ""
    @State private var resendLeft = 0
    @State private var resendUntil: Date? = nil
    @FocusState private var focused: Field?
    
    enum Field: Hashable { case email, password, code }
    
    private var canSubmit: Bool {
        !busy && email.contains("@") && password.count >= 8 && code.count == 6
    }
    
    private var sendCodeTitle: String {
        if busy { return "发送中" }
        if resendLeft > 0 { return "重新发送 \(resendLeft)s" }
        return "发送验证码"
    }
    
    private var locked: Bool { busy || resendLeft > 0 || !email.contains("@") }
    
    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 700
            
            ZStack {
                // 2026-12-12：原来是 `Color.paper` 不透明浅底，会把全局背景整片盖住；
                // 换成透明 + 页面级背景，点空白收键盘的手势保留。
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { focused = nil }
                
                VStack(alignment: .leading, spacing: 0) {
                    // 返回按钮
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.ae(size: 17, weight: .semibold))
                            .foregroundStyle(AE.brandInk)
                            .frame(width: 44, height: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                    
                    // 标题
                    Text("创建账号")
                        .font(.ae(size: 22, weight: .semibold))
                        .foregroundStyle(AE.brandInk)
                        .padding(.top, 6)
                    
                    Text("设置密码后，用邮箱验证码完成注册。")
                        .font(.ae(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .lineSpacing(2)
                        .padding(.top, 6)
                    
                    // 表单卡
                    formCard
                        .padding(.top, compact ? 14 : 20)
                    
                    if !tip.isEmpty { tipBanner.padding(.top, 10) }
                    
                    submitButton
                        .padding(.top, compact ? 12 : 16)
                    
                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, compact ? 20 : 24)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
        }
        // 2026-12-12：原来是 `Color.paper` 整块不透明底，全屏 cover 里会把全局背景盖死；
        // 改成全局背景（没设自定义图时是奶油渐变，观感与 paper 接近）。
        .appBackground()
    }
    
    // MARK: - 表单卡
    
    private var formCard: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                emailField
                passwordField
                codeRow
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AE.brandCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(LK.hairline, lineWidth: 1)
        )
    }
    
    private func fieldBox(_ field: Field?, @ViewBuilder content: () -> some View) -> some View {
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
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 18)
                TextField("邮箱地址", text: $email)
                    .font(.ae(size: 16))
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
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 18)
                SecureField("密码（至少 8 位，含字母和数字）", text: $password)
                    .font(.ae(size: 16))
                    .foregroundStyle(AE.brandInk)
                    .focused($focused, equals: .password)
            }
        }
    }
    
    private var codeRow: some View {
        HStack(spacing: 8) {
            fieldBox(.code) {
                HStack(spacing: 8) {
                    Image(systemName: "number")
                        .font(.ae(size: 14))
                        .foregroundStyle(AE.textSecondary)
                        .frame(width: 18)
                    TextField("6 位验证码", text: $code)
                        .font(.ae(size: 16))
                        .monospacedDigit()
                        .foregroundStyle(AE.brandInk)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focused, equals: .code)
                }
            }
            
            Button {
                guard !busy, resendLeft <= 0 else { return }
                busy = true
                Task { await sendCode() }
            } label: {
                Text(sendCodeTitle)
                    .font(.ae(size: 13, weight: .semibold))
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
    
    // MARK: - 提交
    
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
                Text("注册并登录")
                    .font(.ae(size: 16, weight: .semibold))
            }
            .foregroundStyle(canSubmit ? Color.white : AE.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(canSubmit ? LK.accent : AE.accentSoft)
            )
        }
        .disabled(busy)
        .buttonStyle(AevisPressStyle(scale: 0.99))
    }
    
    private var tipBanner: some View {
        let isGood = tip.contains("已发送") || tip.contains("成功")
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: isGood ? "checkmark.circle" : "exclamationmark.circle")
                .font(.ae(size: 13, weight: .medium))
            Text(tip)
                .font(.ae(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isGood ? LK.ok : LK.bad)
    }
    
    // MARK: - 行为
    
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
            let msg = error.localizedDescription
            if msg.contains("频繁") || msg.contains("60") {
                await startResendCountdown()
            }
        }
    }
    
    private func submit() async {
        tip = ""
        busy = true
        do {
            let r = try await APIClient.register(email: email, password: password, code: code)
            let ok = await session.applyLogin(token: r.token, email: email)
            guard ok else {
                tip = "注册成功但登录校验失败，请重试"
                busy = false
                return
            }
            dismiss() // 注册成功返回登录页（已登录态会自动跳主页）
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

// MARK: - 协议正文（2026-12-13：结构化排版）

/// 用户协议 / 隐私政策 / 第三方 SDK 清单的阅读页。
///
/// 演进过程（别再退回去）：
/// 1. 最早用 WKWebView 直接渲染服务端 HTML —— 字体/配色/行高全归网页管，和 App 两张皮；
/// 2. 2026-12-11 改成「整篇 HTML 转纯文本 + `ScrollView + Text`」—— 排版全丢，
///    `<h2>` 跟正文一个样、`<li>` 的项目符号全没；
/// 3. 2026-12-13（现在）：原始 HTML 交给 `RichAgreementView` **按块排版**
///    （标题/段落/项目符号/分隔线各按各的样式），纯文本仅作兜底。
///
/// 内容来自 `AgreementContentStore`：先 `GET /v1/app/legal/<kind>`（运营后台编辑的那份），
/// 失败才退回静态 `terms.html` / `privacy.html` / `sdk.html`。
///
/// 声明签名（`init(name:)`）**不能改**：账号中心、设置页、登录页三处都在用。
struct AgreementWebView: View {
    @Environment(\.dismiss) private var dismiss
    let name: AgreementContentStore.Name

    @StateObject private var store = AgreementContentStore.shared
    /// 纯文本（兜底）
    @State private var text: String = ""
    /// 原始 HTML（结构化排版用，优先）
    @State private var html: String = ""
    @State private var isRefreshing = false

    var body: some View {
        NavigationView {
            Group {
                if !html.isEmpty {
                    RichAgreementView(html: html)
                } else if !text.isEmpty {
                    // 没有 HTML（老缓存 / 老版本落盘的纯文本）：退回整篇纯文本
                    ScrollView(showsIndicators: true) {
                        Text(text)
                            .font(.ae(size: 15))
                            // 行高 1.65：系统默认行高约 1.19em，补 0.45em ≈ 1.65
                            .lineSpacing(15 * 0.45)
                            .foregroundStyle(AE.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(.horizontal, 20)
                            .padding(.top, 18)
                            .padding(.bottom, 40)
                    }
                } else {
                    // 内容还没读出来（首帧或云端拉取中）：占位 + 明确提示，别白屏也别死转圈
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("内容准备中，点右上角可以刷新")
                            .font(.ae(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                }
            }
            .background(Color.paper)
            .navigationTitle(name.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(AE.brandInk)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Button {
                            Task { await refresh() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .foregroundStyle(AE.brandInk)
                    }
                }
            }
        }
        .onAppear { loadContent() }
    }

    private func loadContent() {
        // 两份一起读：HTML 给分块排版，纯文本留作兜底
        text = store.plainText(name)
        html = store.html(name)
    }

    private func refresh() async {
        isRefreshing = true
        await store.refresh(name)
        loadContent()
        isRefreshing = false
    }
}
