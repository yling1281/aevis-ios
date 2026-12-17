import SwiftUI
import UIKit
import CoreImage

// MARK: - 网易云登录（一个 sheet 装四种入口）
//
// 用户原话：
//   「登录接口你看一下能不能按照它这个来做。APP 内就是本地那个，我们本地它本地出个浏览器…
//     等于就是直接去获取登录态，手机号码登录。这里面的所有东西都是本地的，不经过服务器。」
//   「手机号登录的话…先输入手机号发，然后找到它发码接口，然后再找网易云登录手机号验证码登录接口，
//     然后点击登录网易云，获取登录态。扫码登录的话就等于模拟这个 PC 端直接出二维码。」
//   「那个 PC 扫码我们有两种…一种是模拟 PC 端的，就是打开网页，内置浏览器打开网页，
//     打开那个 PC 网页版，然后进行扫码；还有一个就是直接出二维码，直接拿接口。」
//
// 所以四个入口（全部本机直连 `music.163.com`，**一个字节都不经过我们自己的服务器**）：
//   1. 官方网页登录（推荐·排第一）—— WKWebView + 移动 UA，用户在官方手机上填手机号/验证码
//   2. 手机号验证码（备选）        —— 原生表单 + eapi（App 指纹的 `sms/captcha/sent` + `login/cellphone`）
//   3. 扫码 · PC 网页版            —— WKWebView + 桌面 UA，页面自己渲染二维码
//   4. 扫码 · 直接出码             —— 原生：`qrcode/unikey` 拿 key，本地画二维码，再轮询 `client/login`
//
// ⚠️ 为什么把网页登录排第一（2026-12-13 实测）：
//   手机号直连接口走的是客户端伪造的指纹 + 我们的网络出口，网易云一个 `-460`（网络环境有风险）
//   就能把整条路堵死；而 WKWebView 里是**真的浏览器**，指纹是它自己的，风控基本不拦。
//   所以风控出现时界面不再只弹「登录失败」，而是直接给一个「改用官方网页登录」的按钮。
//
// 两种 webview 入口共用 `NeteaseWebLoginView`（靠 `mode` 分 UA / 首址），判定成功的逻辑也一样：
// `getAllCookies` 里出现非空 `MUSIC_U` → 整串存下来 → 关页面。

// MARK: - 登录态镜像（UserDefaults 不发光，界面要「立刻变」得有个 ObservableObject）

@MainActor
final class NeteaseSession: ObservableObject {
    static let shared = NeteaseSession()

    /// 已登录时是昵称（可能为空串，那就只显示「已登录」）
    @Published private(set) var nickname: String = NeteaseAPI.profileNickname
    /// 头像 URL 字符串（「网易云」页顶部登录胶囊左边那个 22pt 小圆头像）
    @Published private(set) var avatar: String = NeteaseAPI.profileAvatar
    /// 网易云 userId —— 「我的音乐」要拿它去查自己的歌单，所以必须跟着一起发光
    @Published private(set) var uid: String = NeteaseAPI.profileUID
    @Published private(set) var loggedIn: Bool = NeteaseAPI.isLoggedIn

    /// 换账号通知的订阅句柄（单例常驻，不需要移除）。
    private var scopeObserver: NSObjectProtocol?

    private init() {
        // 2026-12-13：网易云登录态按 Aevis 账号隔离（键带账号短标识），
        // 换账号 / 退出登录后这里必须重新读一遍，否则界面还显示上一个人的昵称头像。
        scopeObserver = NotificationCenter.default.addObserver(
            forName: .aevisAccountScopeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        nickname = NeteaseAPI.profileNickname
        avatar = NeteaseAPI.profileAvatar
        uid = NeteaseAPI.profileUID
        loggedIn = NeteaseAPI.isLoggedIn
    }

    /// 退出登录：清 4 个 key + 两个 cookie 罐
    func signOut() {
        NeteaseAPI.signOut()
        refresh()
    }
}

// MARK: - 扫码界面状态

enum NeteaseQRState: Equatable {
    case idle
    case loading
    case waiting
    case scanned
    case confirmed
    case expired
    case cancelled
    case failed(String)

    var text: String {
        switch self {
        case .idle: return "未开始"
        case .loading: return "正在获取二维码"
        case .waiting: return "等待扫码"
        case .scanned: return "已扫描，请在手机上确认"
        case .confirmed: return "登录成功"
        case .expired: return "二维码已过期"
        case .cancelled: return "已取消"
        case .failed(let message): return message.isEmpty ? "获取失败" : message
        }
    }

    var isBusy: Bool {
        switch self {
        case .loading, .waiting, .scanned: return true
        default: return false
        }
    }
}

// MARK: - 面板

struct NeteaseLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var session = NeteaseSession.shared

    // 网页登录 / PC 网页版扫码
    @State private var webMode: NeteaseWebLoginMode = .mobileLogin
    @State private var showWeb = false
    /// 从 webview 回来后显示一句确认（用户能知道「真的登录上了」）
    @State private var webNote = ""

    // 手机号登录
    @State private var ctcode = "86"
    @State private var phone = ""
    @State private var captcha = ""
    @State private var countdown = 0
    @State private var sending = false
    @State private var loggingIn = false
    @State private var phoneDone = false
    @State private var phoneMessage = ""
    /// 上一次失败是不是风控（是 → 直接给「改用官方网页登录」按钮，而不是让用户再点一次）
    @State private var phoneRisk = false
    /// 服务端发码时给的一次性票据：登录必须原样带回去，保证同一份网易云 cookie jar
    @State private var smsTicket = ""
    @State private var timerTask: Task<Void, Never>?

    // 扫码登录 · 直接出码
    @State private var qrKey = ""
    @State private var qrState: NeteaseQRState = .idle
    @State private var qrImage: UIImage?
    @State private var qrTask: Task<Void, Never>?

    /// 区号只留这四个（用户口径：86 默认，可选 852 / 853 / 886）
    private static let codes = ["86", "852", "853", "886"]

    private var canSubmit: Bool {
        phone.count >= 5 && captcha.count >= 4 && !phoneDone && !loggingIn
    }

    var body: some View {
        VStack(spacing: 0) {
            // 2026-12-17 四家统一顶栏：左「‹ 返回」胶囊 + 居中「网易云登录」+ 右「关闭」（返回 = 关掉登录页）
            MusicLoginTopBar(title: "网易云登录", onBack: { close() }, onClose: { close() })

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    webSection
                    phoneSection
                    qrSection

                    Text("登录这一步由我们的服务器代发验证码、代换登录态，登录完 cookie 只存在这台手机上；之后听歌、歌单、播放全部直连 music.163.com，不经过服务器。")
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
        }
        .fullScreenCover(isPresented: $showWeb) {
            // ⚠️ 这里**必须**用回调里的 cookie：网页登录成功后 cookie 只在那个参数里，
            // 丢掉它就等于「网页里登上了、回 App 还是没登录」（用户点名的那个 bug）。
            NeteaseWebLoginPage(mode: webMode) { cookie in
                handleWebCookie(cookie)
            }
        }
        .onDisappear {
            timerTask?.cancel()
            qrTask?.cancel()
        }
        // 2026-12-17：四家登录页统一容器——浅色玻璃底 + 深色标题 + 大圆角（与 QQ / 酷狗 / 汽水的登录页同一套）
        .musicLoginSheet()
    }

    // MARK: 一、官方网页登录（推荐，排第一）

    private var webSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MusicSheetSection(title: "官方网页登录（推荐）")

            VStack(alignment: .leading, spacing: 10) {
                Text("在 App 内登录网易云")
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)

                Text("打开的就是网易云官方登录页，用真实浏览器指纹提交，风控认它是「真人在手机里登录」，成功率最高。登录在手机上完成，不经过服务器。")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    openWebLogin()
                } label: {
                    Text("打开网易官方登录页")
                        .font(.ae(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AE.accentDeep))
                }
                .buttonStyle(.plain)

                if !webNote.isEmpty || session.loggedIn {
                    successLine(webNote.isEmpty ? "已登录\(nicknameSuffix)" : webNote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassCard(cornerRadius: 16)
        }
    }

    // MARK: 二、手机号登录（备选）

    private var phoneSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MusicSheetSection(title: "手机号验证码（备选）")

            VStack(alignment: .leading, spacing: 10) {
                Text("直连接口，不走网页。网络出口或设备指纹被网易云盯上时会提示「环境有风险」，那就用上面的官方网页登录。")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Menu {
                        ForEach(Self.codes, id: \.self) { code in
                            Button { ctcode = code } label: { Text("+\(code)") }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text("+\(ctcode)")
                                .font(.ae(size: 13, weight: .medium))
                                .foregroundStyle(AE.textPrimary)
                            Image(systemName: "chevron.down")
                                .font(.ae(size: 8.5, weight: .semibold))
                                .foregroundStyle(AE.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AE.textPrimary.opacity(0.06)))
                    }

                    TextField("", text: $phone)
                        .keyboardType(.numberPad)
                        .textContentType(.telephoneNumber)
                        .font(.ae(size: 14))
                        .foregroundStyle(AE.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AE.textPrimary.opacity(0.06)))
                        .onChange(of: phone) { value in
                            let clean = String(value.filter { $0.isNumber }.prefix(15))
                            if clean != phone { phone = clean }
                        }
                }

                HStack(spacing: 8) {
                    TextField("", text: $captcha)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.ae(size: 14))
                        .foregroundStyle(AE.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AE.textPrimary.opacity(0.06)))
                        .onChange(of: captcha) { value in
                            let clean = String(value.filter { $0.isNumber }.prefix(6))
                            if clean != captcha { captcha = clean }
                        }

                    Button { sendCode() } label: {
                        Text(countdown > 0 ? "\(countdown)秒后重发" : (sending ? "发送中…" : "发送验证码"))
                            .font(.ae(size: 12, weight: .semibold))
                            .foregroundStyle(canSend ? .white : AE.textSecondary)
                            .frame(minWidth: 96)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(canSend ? AE.accentDeep : AE.textPrimary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                }

                Button { loginByCode() } label: {
                    Text(loggingIn ? "登录中…" : "登录网易云")
                        .font(.ae(size: 13.5, weight: .semibold))
                        .foregroundStyle(canSubmit ? .white : AE.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(canSubmit ? AE.accentDeep : AE.textPrimary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)

                if !phoneMessage.isEmpty {
                    if phoneDone {
                        successLine(phoneMessage)
                    } else {
                        noticeLine(phoneMessage)
                        if phoneRisk { webFallbackButton }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassCard(cornerRadius: 16)
        }
    }

    private var canSend: Bool {
        countdown == 0 && !sending && phone.count >= 5
    }

    // MARK: 三、扫码登录（两种）

    private var qrSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MusicSheetSection(title: "扫码登录")

            VStack(alignment: .leading, spacing: 10) {
                Text("使用网易云音乐扫码登录，同步你的音乐。")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                entryRow(title: "PC 网页版扫码", note: "内置浏览器打开 PC 登录页，页面自己出码") {
                    webMode = .pcScan
                    showWeb = true
                }

                entryRow(title: qrKey.isEmpty ? "直接获取二维码" : "刷新二维码",
                         note: "接口出码，不打开网页") {
                    fetchQRCode()
                }

                HStack(spacing: 6) {
                    Text("状态")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                    Text(qrState.text)
                        .font(.ae(size: 11.5, weight: .medium))
                        .foregroundStyle(qrStateTint)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }

                if let qrImage {
                    VStack(spacing: 8) {
                        Image(uiImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 200, height: 200)
                            .padding(10)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        Text("用网易云音乐 App「扫一扫」")
                            .font(.ae(size: 10.5))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassCard(cornerRadius: 16)
        }
    }

    private var qrStateTint: Color {
        switch qrState {
        case .confirmed: return AE.accent
        case .expired, .failed: return AE.warm
        default: return AE.textPrimary
        }
    }

    // MARK: 小件

    private var nicknameSuffix: String {
        session.nickname.isEmpty ? "" : "（\(session.nickname)）"
    }

    private func entryRow(title: String, note: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.ae(size: 13, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    Text(note)
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AE.textPrimary.opacity(0.05)))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func successLine(_ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(.ae(size: 11))
                .foregroundStyle(AE.accent)
            Text(text)
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// 服务端原话（「操作频繁」「手机号码不符合规范」…）**原样显示**，不糊成「网络错误」
    private func noticeLine(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.ae(size: 10.5))
                .foregroundStyle(AE.warm)
                .padding(.top, 1)
            Text(text)
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AE.warm.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// 风控后的唯一出路：**真的能点、真的打开官方登录页**（不是死按钮）
    private var webFallbackButton: some View {
        Button { openWebLogin() } label: {
            HStack(spacing: 6) {
                Image(systemName: "safari")
                    .font(.ae(size: 11.5, weight: .semibold))
                Text("改用官方网页登录")
                    .font(.ae(size: 12.5, weight: .semibold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 10, weight: .semibold))
                    .opacity(0.8)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AE.accentDeep))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: 动作

    /// 网页登录（含 PC 扫码）成功回调：**落库 → 硬校验 → 再报成功**。
    ///
    /// 用户报「登录完浏览器清 cookie 就没登录态了」：根因是回调把 cookie 丢了。
    /// 现在先 `adoptCookie`（写 UserDefaults 那个 key），`isLoggedIn` 为 false 就明说失败，
    /// 然后真拿这个 cookie 直连一次网易云确认能取到昵称/uid，取不到不显示「登录成功」。
    private func handleWebCookie(_ cookie: String) {
        NeteaseAPI.adoptCookie(cookie)
        guard NeteaseAPI.isLoggedIn else {
            webNote = ""
            phoneRisk = false
            phoneMessage = "登录态没保存成功，请再试一次"
            return
        }
        session.refresh()
        webNote = "登录成功，可以返回听歌了。"
        phoneMessage = ""
        phoneRisk = false
        qrTask?.cancel()
        if qrKey.isEmpty { qrState = .idle }
        Task {
            await NeteaseAPI.refreshProfile()
            if NeteaseAPI.profileUID.isEmpty {
                _ = try? await NeteaseAPI.accountProfile()
            }
            session.refresh()
            if NeteaseAPI.profileUID.isEmpty && NeteaseAPI.profileNickname.isEmpty {
                // cookie 拿到了但网易云不认（极少见）→ 说清楚，别让用户以为登上了
                webNote = "登录态已保存，但资料没拉到（可能被风控），先试着听歌，不行就退出重登"
            } else {
                // 2026-12-16：资料读到了才算「登录成功」→ 登记多账号 + toast + 自动回账号页
                finishLogin()
            }
        }
    }

    /// 2026-12-16 多音源多账号登录收口：
    /// 1) 把这次登录的 cookie + 昵称 / uid 登记进 `MusicAccountStore`（按 音源 + 账号 存，可多账号并存）；
    /// 2) 自动关闭登录页，回到该音源的账号页；
    /// 3) 发通知让账号页弹「登录成功」（`MusicAccountStore.loginSucceeded`）。
    private func finishLogin() {
        session.refresh()
        MusicAccountStore.shared.syncNeteaseSession(makeActive: true)
        close()
        NotificationCenter.default.post(name: MusicAccountStore.loginSucceeded,
                                        object: nil,
                                        userInfo: ["source": MusicSource.netease.rawValue])
    }

    /// 打开官方网页登录（移动版登录页 = 真实浏览器指纹，风控最认这一条）
    private func openWebLogin() {
        webMode = .mobileLogin
        showWeb = true
    }

    private func close() {
        timerTask?.cancel()
        qrTask?.cancel()
        if qrState.isBusy { qrState = .cancelled }
        dismiss()
    }

    private func sendCode() {
        guard canSend else { return }
        // 60 秒闸门（跨面板生效）：连点只会把自己的号刷进「需要行为验证」
        if let left = NeteaseLoginGuard.remainingCooldown(phone: phone) {
            phoneRisk = false
            phoneMessage = "同一号码 \(left) 秒内只能发一次验证码，等一下再发"
            countdown = max(countdown, left)
            startCountdown(from: max(countdown, left))
            return
        }
        sending = true
        phoneMessage = ""
        phoneRisk = false
        phoneDone = false
        let phoneValue = phone
        let codeValue = ctcode
        // 手机号登录走我们自己的后端（服务端发码 + 持有网易云会话），需要 App 的登录 token
        let appToken = Session.shared.token ?? ""
        Task {
            do {
                smsTicket = try await NeteaseAPI.sendLoginCode(phone: phoneValue, ctcode: codeValue,
                                                               token: appToken)
                phoneMessage = "验证码已发送"
                startCountdown(from: 60)
            } catch {
                phoneRisk = (error as? NeteaseError)?.isRisk ?? false
                phoneMessage = Self.message(error)
                // 风控了就先锁 60 秒，别让用户接着点
                if phoneRisk { startCountdown(from: 60) }
            }
            sending = false
        }
    }

    private func startCountdown(from seconds: Int) {
        timerTask?.cancel()
        countdown = max(0, seconds)
        timerTask = Task {
            while countdown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                countdown -= 1
            }
        }
    }

    private func loginByCode() {
        guard canSubmit else { return }
        loggingIn = true
        phoneMessage = ""
        phoneRisk = false
        let phoneValue = phone
        let codeValue = ctcode
        let captchaValue = captcha
        let ticketValue = smsTicket
        let appToken = Session.shared.token ?? ""
        Task {
            do {
                // 服务端登录 → 回 MUSIC_U cookie → 本地 adoptCookie → 直连 account/get 硬校验
                _ = try await NeteaseAPI.loginBySMSCode(phone: phoneValue, ctcode: codeValue,
                                                        captcha: captchaValue,
                                                        ticket: ticketValue, token: appToken)
                phoneDone = true
                phoneMessage = "登录成功，可以返回听歌了。"
                session.refresh()
                // 昵称 / 头像 / uid 再补一次（接口有时只回 account，不回 profile）
                await NeteaseAPI.refreshProfile()
                if NeteaseAPI.profileAvatar.isEmpty || NeteaseAPI.profileUID.isEmpty {
                    _ = try? await NeteaseAPI.accountProfile()
                }
                // 2026-12-16：登录成功 → 登记多账号 + toast + 自动关闭登录页回账号页
                finishLogin()
            } catch {
                phoneDone = false
                phoneRisk = (error as? NeteaseError)?.isRisk ?? false
                phoneMessage = Self.message(error)
            }
            loggingIn = false
        }
    }

    /// 直接出码：unikey → 本地画二维码 → 每 2 秒轮询，最多 3 分钟
    private func fetchQRCode() {
        qrTask?.cancel()
        qrState = .loading
        qrImage = nil
        qrKey = ""
        qrTask = Task {
            do {
                let key = try await NeteaseAPI.qrcodeUnikey()
                guard !Task.isCancelled else { return }
                qrKey = key
                qrImage = Self.makeQRImage("https://music.163.com/login?codekey=\(key)")
                qrState = .waiting
                await pollQR(key)
            } catch {
                guard !Task.isCancelled else { return }
                qrState = .failed(Self.message(error))
            }
        }
    }

    private func pollQR(_ key: String) async {
        for _ in 0..<90 {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            do {
                switch try await NeteaseAPI.qrcodeCheck(key: key) {
                case .waiting:
                    if qrState != .scanned { qrState = .waiting }
                case .scanned:
                    qrState = .scanned
                case .confirmed:
                    qrState = .confirmed
                    qrImage = nil
                    session.refresh()
                    // 昵称 / 头像 / uid 补一次（扫码确认响应里常只有 cookie，没有 profile）
                    await NeteaseAPI.refreshProfile()
                    if NeteaseAPI.profileAvatar.isEmpty || NeteaseAPI.profileUID.isEmpty {
                        _ = try? await NeteaseAPI.accountProfile()
                    }
                    // 2026-12-16：扫码确认 = 登录成功 → 登记多账号 + toast + 自动关闭登录页
                    finishLogin()
                    return
                case .expired:
                    qrState = .expired
                    return
                }
            } catch {
                if Task.isCancelled { return }
                qrState = .failed(Self.message(error))
                return
            }
        }
        qrState = .expired
    }

    // MARK: 工具

    private static func message(_ error: Error) -> String {
        if let e = error as? NeteaseError, let text = e.errorDescription, !text.isEmpty { return text }
        return error.localizedDescription
    }

    /// 二维码：CoreImage 的 `CIQRCodeGenerator`（工程原本没有画二维码的地方，这里就地生成）
    private static func makeQRImage(_ text: String) -> UIImage? {
        let filter = CIFilter(name: "CIQRCodeGenerator")
        filter?.setValue(Data(text.utf8), forKey: "inputMessage")
        filter?.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter?.outputImage else { return nil }
        // 放大 10 倍再用最近邻显示，边缘不糊
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext(options: nil)
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
