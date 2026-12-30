import SwiftUI
import UIKit

// MARK: - 收银台（原生 SwiftUI 版）
//
// 2026-12-15 用户口径（覆盖 12-14 的内置 H5 模板）：
//   「是因为他的按钮好难看……不要那些虚的了，你直接拿苹果原生的那个小组件去搞」
// 所以这里**不再用 WKWebView + 离线 H5 模板**，整页用 SwiftUI 原生组件（List / Section /
// LabeledContent / Button(.borderedProminent) / sheet / alert）重做；视觉交给系统组件，
// 不自己写按钮样式。
//
// 数据仍是同一套接口（订单号即凭证，免登录）：
//   · 查单：GET  /v1/shop/paylink/<oid>/state        → 3 秒轮询 + 回前台立即补查
//   · 出码：GET  /v1/shop/paylink/<oid>/pay?type=wxpay|alipay → 客户端用 CIQRCodeGenerator 画
//   · 支付宝下单：POST /v1/shop/alipay/create {order_id, pc:false}
//     → 优先 `pay_url` 走 `APIClient.openAlipayApp`
//       （alipays://platformapi/startapp?appId=20000067&url=<编码>&fromAppUrlScheme=aevis，
//        支付宝 H5 容器，付完把 App 拉回前台）；
//       唤起失败退回 App 内支付宝二维码；`order_str` 仅在无 pay_url 时兜底。
//   · 到账：/state 返回 paid → 换算 PayVerifyResult → onPaid（宿主关页 + 弹成功卡）。
//
// iOS 16 兼容：不用双参 onChange / scrollTargetBehavior / ContentUnavailableView。

@MainActor
struct PayCashierView: View {
    @Environment(\.scenePhase) private var scenePhase

    /// 订单号（`/v1/shop/paylink/<单号>/pay|state` 用；订单号本身就是凭证）
    let orderID: String
    /// 当前登录 token（支付宝 `/v1/shop/alipay/create` 会带 Bearer）
    let token: String
    /// 传给 `/pay?type=`：`"wxpay"`（微信 / 易支付）或 `"alipay"`
    let payType: String
    /// 服务端真实通道（只用于日志 / 文案判断）
    let channel: String
    /// 下单接口返回的实付金额（`/state` 的 amount 回来之前先用它占位）
    let amountYuan: String
    /// 商品标题（「充值 100 墨点」「开通 AEVIS 会员 · 30 天」…）
    let itemTitle: String
    let userName: String
    let userEmail: String
    /// 出码失败 / 复制链接用的兜底链接（下单返回的聚合短链，没有就是收银台地址）
    let fallbackLink: String
    /// 到账回调：宿主关全屏 + 弹成功卡
    let onPaid: (APIClient.PayVerifyResult) -> Void
    /// 用户点「关闭」：宿主把全屏收起来（未支付也能回到下单页）
    let onClose: () -> Void

    /// H5 里 `picked = DEFAULT` 的同口径：服务端真实通道是 alipay 就落支付宝，否则微信。
    @State private var selected: PayBrand
    /// 「付款前请阅读」单号内只弹一次
    @State private var noticeDone = false
    @State private var busy = false
    @State private var paidFired = false

    /// 同时只展示一个 sheet（notice / qr），避免多个 `.sheet` 在同一层互相顶掉。
    private enum CashierSheet: String, Identifiable {
        case notice, qr
        var id: String { rawValue }
    }
    @State private var sheet: CashierSheet?

    @State private var qrTitle = "扫码支付"
    @State private var qrContent = ""
    /// 2026-12-30：小程序码/码图（`data:image/jpeg;base64,…` 或 http 图地址）。非空时直接显示图片。
    @State private var qrImage = ""
    @State private var qrTip = ""

    @State private var errorText = ""
    @State private var showError = false
    @State private var hintText: String?

    /// 账号资料兜底（2026-12-15 用户：「用户名、邮箱好像都没有」）。
    ///
    /// 收银台原来直接用宿主传进来的 `userName` / `userEmail`，这两个值来自
    /// `Session.email`；QQ / 微信这类第三方登录根本不写 email，于是整行显示「—」。
    /// 这里在页面出现时补拉一次 `/v1/me`（邮箱 / 手机 / 昵称任取其一），
    /// 拉到就填、拉不到保持宿主传的值 —— 不阻塞、不报错。
    @State private var accountName = ""
    @State private var accountEmail = ""

    init(orderID: String, token: String, payType: String, channel: String,
         amountYuan: String, itemTitle: String, userName: String, userEmail: String,
         fallbackLink: String,
         onPaid: @escaping (APIClient.PayVerifyResult) -> Void,
         onClose: @escaping () -> Void) {
        self.orderID = orderID
        self.token = token
        self.payType = payType
        self.channel = channel
        self.amountYuan = amountYuan
        self.itemTitle = itemTitle
        self.userName = userName
        self.userEmail = userEmail
        self.fallbackLink = fallbackLink
        self.onPaid = onPaid
        self.onClose = onClose
        let isAli = payType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "alipay"
        _selected = State(initialValue: isAli ? .alipay : .wechat)
    }

    var body: some View {
        NavigationStack {
            List {
                // 背景图透上来之后，分组卡片自己撑一层磨砂玻璃，否则白底一撤、文字直接压在照片上。
                // ⚠️ `listRowBackground` 只吃 View，直接写 `.ultraThinMaterial` 会
                // `generic parameter 'V' could not be inferred`（CI run #241 就是这么炸的），
                // 必须包一层形状。
                amountSection.listRowBackground(glassRow)
                infoSection.listRowBackground(glassRow)
                methodSection.listRowBackground(glassRow)
                paySection
            }
            .listStyle(.insetGrouped)
            // 2026-12-15（用户）：「原本这个主题不是有背景吗？可以自定义背景吗？」
            // 收银台原来吃的是 List 的默认不透明底，把全局背景图整片盖掉了。
            // 现在：隐藏 List 底色 + 垫一份 `AppBackground`（跟主页/聊天页同一张图、同一个 blur/dim），
            // 分组的卡片靠 `.background(.ultraThinMaterial)` 自己撑起来。
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle("收银台")
            .navigationBarTitleDisplayMode(.inline)
            // 2026-12-15（用户）：「关闭键我们说是要单独做的，像其他那个一样单独做」
            // 系统导航栏两个文字按钮已去掉，改成全站统一的玻璃胶囊 + 玻璃圆钮（与「关于」同一套）。
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 10) {
                    AEBackPill(title: "收银台") { onClose() }
                    Spacer(minLength: 0)
                    AEGlassCircleButton(systemName: "arrow.clockwise") {
                        Task { await check() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
            .alert("提示", isPresented: $showError) {
                if !fallbackLink.isEmpty {
                    Button("复制支付链接") { UIPasteboard.general.string = fallbackLink }
                }
                Button("好", role: .cancel) {}
            } message: {
                Text(errorText)
            }
            .sheet(item: $sheet) { which in
                sheetContent(which)
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
                Task { await check() }
            }
            .task { await pollLoop() }
        }
        .tint(AE.accent)
    }

    // MARK: - Sections

    /// 分组卡片的玻璃底（`listRowBackground` 需要 View，不能直接给 `.ultraThinMaterial`）。
    private var glassRow: some View {
        Rectangle().fill(.ultraThinMaterial)
    }

    private var amountText: String {
        let a = amountYuan.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "—" : a
    }

    private var amountSection: some View {
        Section {
            VStack(spacing: 6) {
                Text("待支付总额")
                    .font(.subheadline)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("¥")
                        .font(.title2.weight(.semibold))
                    Text(amountText)
                        .font(.system(size: 46, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(Color(uiColor: .label))

                if !itemTitle.isEmpty {
                    Text(itemTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AE.accent)
                }

                Label("安全支付", systemImage: "checkmark.shield.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
    }

    private var infoSection: some View {
        Section("订单信息") {
            LabeledContent("用户名", value: displayName.isEmpty ? "—" : displayName)
            LabeledContent("邮箱", value: displayEmail.isEmpty ? "—" : displayEmail)
            LabeledContent("购买项目", value: itemTitle.isEmpty ? "—" : itemTitle)
            LabeledContent("订单号") {
                Text(orderID.isEmpty ? "—" : orderID)
                    .font(.footnote.monospaced())
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .task { await loadAccountIfNeeded() }
    }

    // MARK: - 账号资料（第三方登录兜底）

    private var displayName: String {
        let a = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? accountName : a
    }

    private var displayEmail: String {
        let a = userEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? accountEmail : a
    }

    /// 宿主没给到用户名 / 邮箱（典型：QQ、微信登录）时，补拉 `/v1/me`。
    /// 任何失败都静默 —— 收银台不能因为资料拉不到就报错或卡住。
    private func loadAccountIfNeeded() async {
        let hasName = !userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasMail = !userEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !(hasName && hasMail), !token.isEmpty else { return }
        guard let d = try? await APIClient.me(token: token) else { return }
        let sub = (d["account"] as? [String: Any]) ?? (d["user"] as? [String: Any]) ?? [:]
        func pick(_ keys: [String]) -> String {
            for k in keys {
                if let v = d[k] as? String, !v.isEmpty { return v }
                if let v = sub[k] as? String, !v.isEmpty { return v }
            }
            return ""
        }
        let mail = pick(["email", "phone", "mobile"])
        let nick = pick(["nickname", "displayName", "name", "account"])
        await MainActor.run {
            if accountEmail.isEmpty { accountEmail = mail }
            if accountName.isEmpty { accountName = nick.isEmpty ? mail : nick }
        }
    }

    private var methodSection: some View {
        Section {
            methodRow(.wechat, note: "App 内出码 · 截图扫码 / 另一台手机扫")
            methodRow(.alipay, note: "直接唤起支付宝 App 付款，付完自动回来")
        } header: {
            Text("支付方式")
        } footer: {
            Text("虚拟商品一经充值/开通即视为使用，不支持退款；付款前会再确认一次。")
        }
    }

    private func methodRow(_ brand: PayBrand, note: String) -> some View {
        Button {
            guard !busy else { return }
            selected = brand
        } label: {
            HStack(spacing: 12) {
                PayBrandMark(brand: brand, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(brand.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(uiColor: .label))
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Image(systemName: selected.rawValue == brand.rawValue ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.rawValue == brand.rawValue ? AE.accent : Color(uiColor: .tertiaryLabel))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var paySection: some View {
        Section {
            Button {
                continueTapped()
            } label: {
                HStack(spacing: 8) {
                    if busy { ProgressView().tint(.white) }
                    Text(busy ? "处理中…" : "继续支付")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            // 2026-12-15（用户）：「继续支付那个按钮也可以变圆一点吗？」
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(busy || paidFired || orderID.isEmpty)
            .listRowBackground(Color.clear)
            // 2026-12-15（用户）：「继续支付按钮和支付方式那里其实都挺挤的，可以分开一点做」
            // 上边距 6 → 24，和上面「支付方式」卡片拉开距离。
            .listRowInsets(EdgeInsets(top: 24, leading: 0, bottom: 6, trailing: 0))

            if let hint = hintText, !hint.isEmpty {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .listRowBackground(Color.clear)
            }
        }
    }

    // MARK: - Sheets

    @ViewBuilder
    private func sheetContent(_ which: CashierSheet) -> some View {
        switch which {
        case .notice:
            CashierNoticeSheet(itemTitle: itemTitle,
                               onCancel: { sheet = nil },
                               onConfirm: {
                                   sheet = nil
                                   noticeDone = true
                                   proceed()
                               })
        case .qr:
            CashierQRSheet(title: qrTitle, content: qrContent, imageURL: qrImage, tip: qrTip,
                           onDone: {
                               Task { await check(manual: true) }
                           },
                           onClose: { sheet = nil })
        }
    }

    // MARK: - Actions

    private func continueTapped() {
        guard !busy, !paidFired else { return }
        if noticeDone { proceed() } else { sheet = .notice }
    }

    private func proceed() {
        if selected == .alipay { goAlipay() } else { openWechat() }
    }

    private func fail(_ msg: String) {
        errorText = msg.isEmpty ? "操作失败，请重试" : msg
        showError = true
    }

    private func openWechat() {
        guard !busy else { return }
        busy = true
        hintText = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let r = try await APIClient.paylinkPay(orderID: orderID, type: "wxpay")
                guard r.ok else {
                    fail(r.msg.isEmpty ? "暂时无法生成付款码，请稍后重试" : r.msg)
                    return
                }
                // 2026-12-30：微信收款单小程序码（图片）——直接显示码图，不能让用户去"扫一个链接"。
                if r.isImageQr && !r.displayQr.isEmpty {
                    qrTitle = "微信扫码支付"
                    qrImage = r.displayQr.trimmingCharacters(in: .whitespacesAndNewlines)
                    qrContent = ""
                    qrTip = "这是微信收款小程序码：先点「保存到相册」，再点「打开微信」→ 扫一扫 → 相册选这张图付款"
                    sheet = .qr
                    return
                }
                qrImage = ""
                let content = r.qrcode.trimmingCharacters(in: .whitespacesAndNewlines)
                if content.lowercased().hasPrefix("weixin:") {
                    if let u = URL(string: content) { UIApplication.shared.open(u, options: [:], completionHandler: nil) }
                    qrTitle = "微信扫码支付"
                    qrContent = ""
                    qrTip = "已在微信里为你打开付款页，付完回到这里会自动确认到账"
                    sheet = .qr
                    return
                }
                if !content.isEmpty {
                    qrTitle = "微信扫码支付"
                    qrContent = content
                    qrTip = "截图后到微信「扫一扫 → 相册」识别，或用另一台手机扫这个码"
                    sheet = .qr
                    return
                }
                let sch = r.scheme.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sch.isEmpty, let u = URL(string: sch) {
                    UIApplication.shared.open(u, options: [:], completionHandler: nil)
                    hintText = "已在微信里为你打开付款页，付完回到这里会自动确认到账"
                    return
                }
                fail("付款码为空，请重试")
            } catch {
                fail("网络错误，请重试")
            }
        }
    }

    private func goAlipay() {
        guard !busy else { return }
        busy = true
        hintText = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let r = try await APIClient.alipayCreate(orderID: orderID, token: token)
                guard r.ok else {
                    fail(r.msg.isEmpty ? "支付宝通道暂不可用，可改用微信支付" : r.msg)
                    return
                }
                // 手机端额度用完 → 电脑端额度出码
                if r.fallback == "alipay_qr", !r.payUrl.isEmpty {
                    qrTitle = "支付宝扫码支付"
                    qrImage = ""
                    qrContent = r.payUrl
                    qrTip = r.msg.isEmpty ? "支付宝今日额度已用完，请扫码付款" : r.msg
                    sheet = .qr
                    return
                }
                if r.fallback == "copy_to_mobile", !r.mobileUrl.isEmpty {
                    UIPasteboard.general.string = r.mobileUrl
                    fail(r.msg.isEmpty ? "请复制链接到手机打开（链接已复制）" : r.msg)
                    return
                }
                if !r.payUrl.isEmpty {
                    if await openAlipay(r.payUrl) {
                        hintText = "已打开支付宝，完成付款后切回 App 会自动确认到账"
                        return
                    }
                } else if !r.orderStr.isEmpty {
                    if await openAlipayNative(r.orderStr) {
                        hintText = "已打开支付宝，完成付款后切回 App 会自动确认到账"
                        return
                    }
                }
                await fallbackAlipay(msg: "没能唤起支付宝，已改用扫码")
            } catch {
                fail("网络错误，请重试")
            }
        }
    }

    /// 唤起支付宝失败时的兜底：拿支付宝渠道的码在 App 内画出来。
    private func fallbackAlipay(msg: String) async {
        if let r = try? await APIClient.paylinkPay(orderID: orderID, type: "alipay"), r.ok {
            let content = r.qrcode.trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                qrTitle = "支付宝扫码支付"
                qrImage = ""
                qrContent = content
                qrTip = msg
                sheet = .qr
                return
            }
            let sch = r.scheme.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sch.isEmpty, let u = URL(string: sch) {
                UIApplication.shared.open(u, options: [:], completionHandler: nil)
                return
            }
        }
        fail(msg)
    }

    private func openAlipay(_ payUrl: String) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            APIClient.openAlipayApp(payUrl,
                                    onOpened: { cont.resume(returning: true) },
                                    onFail: { _ in cont.resume(returning: false) })
        }
    }

    private func openAlipayNative(_ orderStr: String) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            APIClient.openAlipayNativeOrder(orderStr,
                                            onOpened: { cont.resume(returning: true) },
                                            onFail: { _ in cont.resume(returning: false) })
        }
    }

    // MARK: - 查单 / 轮询

    private func pollLoop() async {
        while !Task.isCancelled && !paidFired {
            await check()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    private func check(manual: Bool = false) async {
        guard !paidFired, !orderID.isEmpty else { return }
        if let st = try? await APIClient.paylinkState(orderID: orderID), st.paid {
            paidFired = true
            sheet = nil
            let info = PayReturnInfo(orderID: orderID, state: st)
            onPaid(APIClient.PayVerifyResult(paid: true, amount: info.amount, unit: info.unit))
        } else if manual {
            hintText = "还没查到到账；付完会自动确认，也可以稍等几秒"
        }
    }
}

// MARK: - 付款前请阅读（原生 sheet）
//
// 2026-12-15 用户：「这个按钮可以重做一下，或者我们直接不要这个按钮了，直接让他支付过去。
// 但是用户协议那里要写好，说明不支持退款，退款的话也只支持退剩余按量的。」
// → 去掉强制 3 秒计时（原来要等 5 秒才能点，纯折磨），改成一次正常确认：
//    取消 / 同意并支付。退款口径写在正文里，同时同步到用户协议。

private struct CashierNoticeSheet: View {
    let itemTitle: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("付款前请确认")
                .font(.title3.weight(.semibold))

            Text("您正在购买「\(itemTitle.isEmpty ? "虚拟商品" : itemTitle)」。")
                .font(.subheadline)
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                bullet("虚拟商品一经充值 / 开通即视为已使用，**不支持无理由退款**。")
                bullet("充错、重复支付等情形，仅退**未使用的剩余按量**部分。")
                bullet("如需申请，请在「帮助与反馈」提交订单号。")
            }
            .font(.footnote)
            .foregroundStyle(Color(uiColor: .secondaryLabel))

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Button("取消", action: onCancel)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .tint(Color(uiColor: .secondaryLabel))

                Button("同意并支付") { onConfirm() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .presentationDetents([.height(360)])
        .presentationDragIndicator(.visible)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("·")
            Text(.init(text))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 二维码（原生 sheet）

private struct CashierQRSheet: View {
    let title: String
    let content: String
    var imageURL: String = ""
    let tip: String
    let onDone: () -> Void
    let onClose: () -> Void

    @State private var left = 300
    @State private var image: UIImage?
    @State private var actionHint = ""

    var body: some View {
        // 2026-12-15（用户）：「二维码上面那个似乎有点遮到了，可以做点安全区」
        // 原因：内容整体高度超过 `.medium` 弹层，标题行被 sheet 顶边和拖拽条压住。
        // 现在：套一层 ScrollView（不够高就滚，不会被裁），顶部再留 14pt 给拖拽指示条。
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                HStack {
                    Text(title)
                        .font(.headline)
                    Spacer(minLength: 0)
                    Button("关闭", action: onClose)
                        .font(.subheadline)
                }

                if let image {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                        .padding(12)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        // 2026-12-15：码面留白卡片内部保持纯白（扫得动），外面套一层玻璃托，
                        // 让这块牌子看起来是「浮在磨砂玻璃上」，而不是一张灰扑扑的贴纸。
                        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 26, style: .continuous)
                                .fill(.ultraThinMaterial)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.55), lineWidth: 1)
                                )
                        )
                } else if content.isEmpty && imageURL.isEmpty {
                    Image(systemName: "arrow.up.right.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.green)
                        .frame(width: 220, height: 220)
                } else {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemFill))
                        .frame(width: 220, height: 220)
                        .overlay { ProgressView() }
                }

                Text(tip.isEmpty ? "请使用微信扫一扫支付" : tip)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)

                // 2026-12-30：小程序码只能「用微信扫」→ 给「保存到相册」+「打开微信」两步，
                // 否则用户看着一张小程序码既存不下、也跳不进微信。
                if !imageURL.isEmpty {
                    HStack(spacing: 10) {
                        Button {
                            if let img = image {
                                UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                                actionHint = "已保存到相册；点「打开微信」→ 扫一扫 → 相册选这张图"
                            } else {
                                actionHint = "码图还没加载好，稍等一下"
                            }
                        } label: {
                            Text("保存到相册")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)

                        Button {
                            guard let u = URL(string: "weixin://") else { return }
                            UIApplication.shared.open(u, options: [:]) { ok in
                                DispatchQueue.main.async {
                                    actionHint = ok
                                        ? "已打开微信：扫一扫 → 相册选刚保存的码图"
                                        : "没能打开微信，请手动打开微信扫一扫"
                                }
                            }
                        } label: {
                            Text("打开微信")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                    }
                    if !actionHint.isEmpty {
                        Text(actionHint)
                            .font(.footnote)
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                            .multilineTextAlignment(.center)
                    }
                }

                Text(String(format: "%02d:%02d 后二维码失效", left / 60, left % 60))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(left <= 60 ? Color.red : Color(uiColor: .secondaryLabel))

                Button(action: onDone) {
                    Text(left <= 0 ? "二维码已失效，刷新" : "我已完成支付")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            if !imageURL.isEmpty {
                loadQRImage()
            } else if !content.isEmpty {
                image = PayQRCodeRenderer.make(content, side: 220)
            }
        }
        .task {
            while left > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                left -= 1
            }
        }
    }

    /// 2026-12-30：加载码图 —— `data:image/...;base64,` 本地解码，或 http(s) 图地址异步拉取。
    private func loadQRImage() {
        let raw = imageURL
        if raw.lowercased().hasPrefix("data:image/"), let mark = raw.range(of: "base64,") {
            let b64 = String(raw[mark.upperBound...])
            if let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                image = UIImage(data: data)
            }
            return
        }
        if raw.lowercased().hasPrefix("http"), let url = URL(string: raw) {
            URLSession.shared.dataTask(with: url) { data, _, _ in
                guard let data, let img = UIImage(data: data) else { return }
                DispatchQueue.main.async { image = img }
            }.resume()
        }
    }
}
