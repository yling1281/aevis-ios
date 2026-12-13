import SwiftUI

// MARK: - 公告模型（2026-12-12 新增）
//
// 用户原话：「公告接口没有对接。就是别人的 APP 的公告，然后就是人家的还可以在后台
// 限制要一定要强制看多少秒才能关闭」「人家这种磨砂玻璃你做不了吗？」
//
// 数据契约（后端 worker 正在上线，客户端按此写，不依赖 `/v1/app/bootstrap` 里的三件套）：
//   `GET /v1/app/notice?platform=ios&v=<上次看过的 version>`
//   → `{code:200,data:{ok:true,notModified:false,id,title,body,version,updatedAt,minReadSec}}`
// - `notModified:true` → 没有新公告（或与服务端记录的 version 相同）；
// - `minReadSec` → **强制阅读秒数**：0 = 立刻可点「确定」；>0 = 按钮要等这么久才可点。
//
// 兜底：接口还没上线 / 本轮请求失败时，用 `/v1/app/bootstrap` 已经下发的
// `notice_title` / `notice_body` / `notice_id`（`AppBootstrap.notice`）。这条兜底
// 没有 `minReadSec`（按 0 处理），也不影响「以 `/v1/app/notice` 为准」的口径。

/// 一条公告（视图与中心共用的最小模型）。
struct NoticeItem: Identifiable, Equatable {
    let id: String
    let title: String
    let body: String
    /// 服务端版本号。没给（老数据/兜底路径）时退回 `id`。
    let version: String
    /// 展示用的时间串（服务端原样下发，如 `2026-12-06 09:39:49`）。空则不显示这一行。
    let updatedAt: String
    /// 强制阅读秒数。0 = 立即可关。
    let minReadSec: Int

    /// 已读记录的键：有 version 用 version（新公告 version 一定变），没有就用 id。
    var seenKey: String { version.isEmpty ? id : version }

    /// 正文是否真的为空（纯空白也算空 —— 服务端没配公告时绝不能弹）。
    var hasBody: Bool {
        !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - 公告中心

/// 公告的唯一状态源：拉取 / 判断要不要弹 / 记住已读。
///
/// 三条硬约束：
/// 1. **正文为空绝不弹**（服务端没配的时候 `notice()` 只回 notModified）；
/// 2. 已读版本存在 `UserDefaults["aevisNoticeSeenVersion"]`，服务端 version 没变就不再弹；
///    换了公告（version 变）必须再弹；
/// 3. 展示期间不重入（否则每轮 bootstrap 变化都会把倒计时重置）。
@MainActor
final class NoticeCenter: ObservableObject {
    static let shared = NoticeCenter()

    /// 已读版本键（任务约定，别改名）。
    static let seenKey = "aevisNoticeSeenVersion"
    /// 最小检查间隔：回前台 / 配置变化都可能连续触发，别把接口打成轮询。
    static let minCheckGap: TimeInterval = 6

    /// 正在展示的公告（nil = 不展示）。`NoticeSheetHost` 直接观察它。
    @Published private(set) var current: NoticeItem?
    /// 是否处于展示态。关闭后先置 false 播完收起动画，再清 `current`。
    @Published private(set) var visible = false

    private var started = false
    private var checking = false
    private var lastCheckAt: Double = 0
    private var observer: NSObjectProtocol?

    private init() {}

    var seenVersion: String {
        UserDefaults.standard.string(forKey: Self.seenKey) ?? ""
    }

    /// 进前台后调用一次（幂等）：监听全量配置变化，配置一变就复查公告。
    func start() {
        guard !started else { return }
        started = true
        observer = NotificationCenter.default.addObserver(
            forName: BootstrapStore.didChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.check(force: true) }
        }
    }

    /// 进后台可以停（公告没有后台意义）。
    func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
        started = false
    }

    /// 复查公告。`force` = 跳过最小间隔（配置真的变了的时候用）。
    func check(force: Bool = false) async {
        guard !checking else { return }
        let now = Date().timeIntervalSince1970
        if !force, now - lastCheckAt < Self.minCheckGap { return }
        checking = true
        lastCheckAt = now
        defer { checking = false }

        switch await fetch() {
        case .item(let item):
            present(item)
        case .notModified:
            break                       // 服务端明确说没有新公告 → 不走兜底
        case .failed:
            if let fallback = fallbackItem() { present(fallback) }
        }
    }

    /// 用户点「确定」/ 滑关闭：记已读再收起。
    func dismiss() {
        guard let item = current else { return }
        UserDefaults.standard.set(item.seenKey, forKey: Self.seenKey)
        visible = false
        Task { @MainActor in
            // 等收起动画播完再清空，避免卡片内容在半路被抹掉
            try? await Task.sleep(nanoseconds: 320_000_000)
            if !visible { current = nil }
        }
    }

    // MARK: - 判定

    /// 深链 / 推送「打开公告」（2026-12-13）：**忽略已读**把最新公告再展示一次。
    ///
    /// 用户从 `aevis://notice` 或一条「公告更新」通知点进来，期望的是「现在就让我看到」，
    /// 不能再被 `seenVersion` 挡掉（那正是「点了没反应」）。拉不到 / 没有新公告时：
    /// 手上已经有公告就把它再弹一次，什么都没有就什么都不做（**绝不留空白遮罩**）。
    func reopen() async {
        guard !visible else { return }
        switch await fetch() {
        case .item(let item):
            present(item, ignoringSeen: true)
        case .notModified, .failed:
            if let current {
                guard current.hasBody else { return }
                visible = true
            } else if let fallback = fallbackItem() {
                present(fallback, ignoringSeen: true)
            }
        }
    }

    /// `ignoringSeen` 只给上面那个 `reopen` 用：深链/推送是用户主动点的，
    /// 不该因为「这版看过了」就静默不弹。普通路径（进前台自动检查）仍然严格按已读去重。
    private func present(_ item: NoticeItem, ignoringSeen: Bool = false) {
        guard item.hasBody else { return }              // 正文空 → 绝不弹
        guard !visible else { return }                  // 展示期间绝不重入（会重置倒计时）
        if !ignoringSeen {
            guard item.seenKey != seenVersion else { return } // 这版已经看过
            guard current?.seenKey != item.seenKey else { return }
        }
        current = item
        visible = true
    }

    /// `/v1/app/bootstrap` 的兜底（没有 minReadSec，按 0 处理）。
    private func fallbackItem() -> NoticeItem? {
        let n = AppBootstrap.shared.notice
        let body = n.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        return NoticeItem(
            id: n.id.isEmpty ? "bootstrap" : n.id,
            title: n.title,
            body: body,
            version: n.id,          // 兜底没有 version，用 id 当已读键
            updatedAt: "",
            minReadSec: 0
        )
    }

    // MARK: - 网络

    private enum FetchResult {
        case item(NoticeItem)
        case notModified
        case failed
    }

    private func fetch() async -> FetchResult {
        var path = "/v1/app/notice?platform=ios"
        let seen = seenVersion
        if !seen.isEmpty,
           let enc = seen.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += "&v=\(enc)"
        }
        for line in APIClient.bootstrapLines {
            guard let r = await APIClient.rawGet(path, line: line, timeout: 4),
                  (200..<400).contains(r.status),
                  let obj = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any]
            else { continue }
            if let code = AppBootstrap.intValue(obj["code"]), code != 200, code != 0 { continue }
            let d = AppJSON.unwrap(obj)

            // 明确的「没有新公告」：`notModified` 或 `ok == false`
            if AppBootstrap.boolValue(d["notModified"]) == true { return .notModified }
            if AppBootstrap.boolValue(d["not_modified"]) == true { return .notModified }
            if AppBootstrap.boolValue(d["ok"]) == false { return .notModified }

            let body = AppBootstrap.text(d["body"])
            let id = AppBootstrap.text(d["id"])
            if body.isEmpty && id.isEmpty { return .notModified }

            var version = AppBootstrap.text(d["version"])
            if version.isEmpty { version = AppBootstrap.text(d["notice_version"]) }
            var updated = AppBootstrap.text(d["updatedAt"])
            if updated.isEmpty { updated = AppBootstrap.text(d["updated_at"]) }
            var minRead = AppBootstrap.intValue(d["minReadSec"]) ?? 0
            if minRead == 0, let v = AppBootstrap.intValue(d["min_read_sec"]) { minRead = v }

            return .item(NoticeItem(
                id: id.isEmpty ? "notice" : id,
                title: AppBootstrap.text(d["title"]),
                body: body,
                version: version,
                updatedAt: updated,
                minReadSec: max(0, maxReadSeconds(minRead))
            ))
        }
        return .failed
    }

    /// 夹一次上限：后台填错（比如 9999）不能把用户锁在弹窗里。
    private func maxReadSeconds(_ sec: Int) -> Int { min(sec, 600) }
}

// MARK: - 宿主（挂在根视图的 overlay 上）
//
// 为什么不用 `.sheet`：截图里**整块背景都是模糊的**（不只是卡片区域），
// `.presentationBackground` 只作用于 sheet 自己的那块区域，上方 1/3 会露出清晰页面；
// 而且根视图已经挂了三个 `.sheet`（更新 / 支付成功 / 等待），再挂一个容易撞
// 「already presenting」。所以这里用自绘全屏磨砂层 + 底部卡片，磨砂材质直接压在
// 真实页面上 → 真模糊，不是黑罩。
struct NoticeSheetHost: View {
    @ObservedObject private var center = NoticeCenter.shared

    var body: some View {
        ZStack {
            if let item = center.current {
                NoticeSheet(item: item) { center.dismiss() }
                    // `visible` 先变 false 播淡出，再清 `current`（`dismiss()` 里 320ms）
                    .opacity(center.visible ? 1 : 0)
                    .allowsHitTesting(center.visible)
            }
        }
        .animation(.easeOut(duration: 0.2), value: center.visible)
    }
}

// MARK: - 公告卡片

/// 底部升起的磨砂玻璃公告卡（照用户给的竞品截图还原）。
///
/// 结构（自上而下，严格照截图）：
/// 1. 顶部短横线（系统 sheet 手柄同款）；
/// 2. 左吉祥物线稿 `AevisMascotMark` + 右侧「重要公告」标题与时间小灰字；
/// 3. 正文（纯文本，多段保留空行；服务端带 `**` 标记时只去掉星号，不自己染色）；
/// 4. 通栏深色「确定」按钮（圆角 14，白字，左右 20pt 边距）。
///
/// 强制阅读：`minReadSec > 0` 时按钮禁用 + 文案 `确定（8s）` 每秒递减。
struct NoticeSheet: View {
    let item: NoticeItem
    var onClose: () -> Void

    /// 按钮还要等多少秒（0 = 可点）。
    @State private var remain: Int
    /// 入场动画开关（升起 + 淡入，只播一次）。
    @State private var entered = false

    init(item: NoticeItem, onClose: @escaping () -> Void) {
        self.item = item
        self.onClose = onClose
        _remain = State(initialValue: max(0, min(item.minReadSec, 600)))
    }

    /// 能不能关：倒计时没走完就不许关（这是「强制看多少秒」的唯一落点）。
    private var canClose: Bool { remain <= 0 }

    var body: some View {
        // 全屏铺满（不是底部卡片）：背景磨砂 → 头部 → 正文（占满剩余、自己滚）→ 底部按钮。
        ZStack {
            noticeBackdrop

            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, 8)

                // 正文占满剩余高度；全屏形态不再限高，长文自己滚。
                ScrollView(showsIndicators: false) {
                    Text(bodyText)
                        .font(.ae(size: 15))
                        .lineSpacing(8)
                        .foregroundStyle(AE.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                confirmButton
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .offset(y: entered ? 0 : 40)
            .opacity(entered ? 1 : 0)
        }
        // 全屏形态：宿主的 overlay 没给尺寸时也要铺满，不然磨砂底会缩成内容高度。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await runCountdown() }
        .onAppear {
            guard !entered else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { entered = true }
        }
    }

    // MARK: - 全屏三块（背景 / 头部 / 按钮）
    //
    // 2026-12-12 用户口径（这一天改了两次，以最新这条为准）：
    // 「公告文字可以展现，但是它必须得是全屏，不是像苹果那样子的弹窗」。
    // 所以底部卡片、圆角、拖拽短横线全部去掉，改成整屏铺满。

    /// 全屏磨砂底。**比 `GlassBackdrop` 薄一档**：
    /// 原来是 `.thin` + 白 0.34，浅色模式下整屏叠加后接近一片白，把用户选的背景图糊没了
    /// （用户原话「那个公告它直接就是全部都是白的」）。现在 `.ultraThin` + 白 0.10。
    private var noticeBackdrop: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color.adaptive(
                dark: Color.black.opacity(0.42),
                light: Color.white.opacity(0.10)
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// 头部：吉祥物 + 标题 + 时间。全屏形态不需要手柄线。
    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            AevisMascotMark(pose: .front, size: 44, tint: AE.brandInk)

            VStack(alignment: .leading, spacing: 4) {
                Text(titleText)
                    .font(.ae(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.9)

                if !item.updatedAt.isEmpty {
                    Text(item.updatedAt)
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 18)
    }

    /// 底部通栏「确定」。倒计时没走完时降到 0.30 透明度并禁用。
    private var confirmButton: some View {
        Button {
            if canClose { onClose() }
        } label: {
            Text(buttonTitle)
                .font(.ae(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .glassSurface(
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous),
                    tint: AE.accentDeep,
                    fillOpacity: canClose ? 0.88 : 0.30,
                    darkFillOpacity: canClose ? 0.86 : 0.30
                )
                .opacity(canClose ? 1 : 0.50)
        }
        .buttonStyle(.plain)
        .disabled(!canClose)
        .animation(.easeInOut(duration: 0.2), value: canClose)
    }

    // MARK: - 文案

    private var titleText: String {
        item.title.isEmpty ? "重要公告" : item.title
    }

    /// 正文按**纯文本**渲染：只把 markdown 的 `**` 标记去掉（不显示星号），
    /// 颜色一律不自作主张（红字强调由服务端正文自己决定，客户端不染色）。
    private var bodyText: String {
        item.body.replacingOccurrences(of: "**", with: "")
    }

    private var buttonTitle: String {
        canClose ? "确定" : "确定（\(remain)s）"
    }

    // MARK: - 倒计时

    /// 每秒递减。`.task` 在视图（sheet 关闭）销毁时自动取消，不会泄漏。
    private func runCountdown() async {
        while remain > 0 {
            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                return                       // 被取消
            }
            if Task.isCancelled { return }
            remain -= 1
        }
    }
}
