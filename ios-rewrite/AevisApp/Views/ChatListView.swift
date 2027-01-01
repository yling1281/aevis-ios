import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 会话列表（2026-11-22 视觉重做）。
///
/// 大标题头图 + 卡片式角色行 + 有温度的空态。
///   · 顶部：「聊天」大标题 + 一句轻描述 + 角色数，不再只有一个小导航标题；
///   · 行：圆角卡片、内边距、头像柔底、名字/时间层级、最后一条消息预览；
///   · 角标：未读「TA 找你了」重做成精致小胶囊；
///   · 空态：叠放圆形轻插画 + 一句引导，并告知入口在哪。
///
/// 功能保持不变：demo 分支（CI 截图）、reload()、lastText/timeText/abs、点行进 ChatView 都不动。
struct ChatListView: View {
    @EnvironmentObject private var session: Session
    /// 点通知进来的目标角色（由 PushCenter 暂存）。
    @ObservedObject private var push = PushCenter.shared

    /// 140：CI 截图用（`-demo list`），Release 编不进去
    #if DEBUG
    var demo: Bool = false
    #endif

    @State private var personas: [Persona] = []
    @State private var loading = false
    @State private var error = ""
    /// 离线轻提示：拉接口失败但有本地缓存时显示一行字，**不清空列表/不弹错误页**。
    @State private var offlineHint = ""
    /// 长按菜单选中的「要打开角色设置」的角色。
    @State private var settingsPersona: Persona?
    /// 三点二级菜单当前针对的角色（2026-11-27）。
    @State private var menuPersona: Persona?
    /// 编辑人设（菜单入口）：单独一个 sheet，避免和角色设置混用。
    @State private var editPersona: Persona?
    /// 点行进入聊天：不再用 NavigationLink 包整行，否则行内三点会被链接吞掉点击。
    @State private var openPersona: Persona?
    /// 重命名备注。
    @State private var renameTarget: Persona?
    @State private var renameText = ""
    /// 导出：先写成本机归档文件（`Documents/exports/aevis-chat-*.zip`），再弹系统面板让用户自己决定放哪。
    ///
    /// 2026-12-14：服务端 `POST /v1/chat/share`、`GET /v1/chat/share/<code>`、`/s/<code>`
    /// 一律 410 `{localOnly:true, retired:true}` —— **分享链接已下线，不再生成任何 http 链接**。
    /// 所以这里的 URL 只指向刚写好的本机文件，绝不是分享短链；别再往回加 share 接口。
    @State private var shareURL: URL?
    /// 最近一次导出的文件名（关掉系统面板后回一句「已保存到本机」）。
    @State private var lastExportName = ""
    @State private var showImporter = false
    /// 新建人设（2.70：纯本地创建入口，广场改为下载导入目录，所以这里给一个明显入口）。
    @State private var showCreatePersona = false
    @State private var actionToast = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header

                    if personas.isEmpty && !loading {
                        emptyState
                    } else {
                        list
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
                // iPad 自适应：宽屏下会话列表封顶 860pt 居中；iPhone 不受影响。
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(Color.clear)   // 背景统一由 MainTabView 最底层提供
            // 2026-12-12：NavigationStack 的宿主底色会挡住根层那张图，这里自己再垫一份
            .appBackground()
            // 系统边缘右滑返回（2026-12-14）：挂在 `NavigationStack` 内部，靠 parent 链拿
            // UINavigationController；1×1 零尺寸宿主，不参与布局、不吃点击。
.onAppear { AEPopGestureGate.install() }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showCreatePersona = true } label: {
                        Image(systemName: "plus")
                            .font(.ae(size: 16, weight: .medium))
                            .foregroundStyle(AE.accent)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("新建人设")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            Task { await reload() }
                        } label: {
                            Label("刷新", systemImage: "arrow.triangle.2.circlepath")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.ae(size: 16, weight: .medium))
                            .foregroundStyle(AE.accent)
                    }
                }
            }
            .task { await reload() }
            .refreshable { await reload() }
            // 新建人设：纯本地创建（2.70），保存后由 PersonaStore 通知刷新列表。
            .sheet(isPresented: $showCreatePersona) {
                NavigationStack {
                    PersonaCreateView { _ in
                        Task { await reload() }
                    }
                    .environmentObject(session)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: PersonaStore.changed)) { _ in
                Task { await reload() }
            }
            // 2026-12-13：换账号（登录 / 退出）—— 聊天记录和人设都在 `AccountScope` 的
            // 账号目录里，重读一次就是新账号的列表；顺手把上一个人的二级面板全关掉。
            .onReceive(NotificationCenter.default.publisher(for: .aevisAccountScopeChanged)) { _ in
                openPersona = nil
                settingsPersona = nil
                menuPersona = nil
                editPersona = nil
                renameTarget = nil
                actionToast = ""
                Task { await reload() }
            }
            // 点通知：打开对应角色；冷启动时 onAppear/onChange 都能兜到。
            .onAppear { consumePendingPush() }
            .onChange(of: push.pendingPersonaID) { _ in consumePendingPush() }
            .onReceive(NotificationCenter.default.publisher(for: .aevisOpenPersonaChat)) { _ in
                consumePendingPush()
            }
            // 2.71：聊天记录不再从云端回灌，恢复确认框 / 手动恢复入口已全部移除。
        }
    }

    // MARK: - 头图

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("聊天")
                .font(.ae(size: AE.heroTitle, weight: .bold, design: .rounded))
                .foregroundStyle(AE.textPrimary)
            Text("和你在意的人，说说话。")
                .font(.ae(size: 14))
                .foregroundStyle(AE.textSecondary)
            HStack(spacing: 6) {
                Image(systemName: "person.2.fill").font(.ae(size: 10))
                Text("\(personas.count) 个角色")
                Text("·")
                Text(loading ? "正在同步…" : (offlineHint.isEmpty ? "下拉可刷新" : offlineHint))
            }
            .font(.ae(size: 11.5))
            .foregroundStyle(AE.textSecondary.opacity(0.85))
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
        .padding(.bottom, 20)
    }

    // MARK: - 列表

    /// 置顶的排最前；同组内按「最近聊天时间」倒序（最新说过话的在最上）。
    ///
    /// 2026-12-12：原来这里是「保持服务端给的顺序」，等于按人设数组顺序（= 创建顺序）固定不动，
    /// 用户反馈「聊天列表是固定排序，应该按最近聊天时间排」。时间来源用 `LocalStore.lastAt(id)`
    /// （每次发消息写盘时都会补 `convAt_<pid>`，安卓那边叫 convAt，同一个口径）。
    /// 从没聊过的会话 `lastAt == nil` → 0，统一垫底；时间完全相同时按 id 兜底，保证顺序稳定不抖。
    private var orderedPersonas: [Persona] {
        func at(_ p: Persona) -> Double {
            LocalStore.lastAt(p.id)?.timeIntervalSince1970 ?? 0
        }
        func recentFirst(_ a: Persona, _ b: Persona) -> Bool {
            let x = at(a), y = at(b)
            if x != y { return x > y }
            return a.id < b.id
        }
        let pinned = personas.filter { LocalStore.isPinned($0.id) }.sorted(by: recentFirst)
        let rest = personas.filter { !LocalStore.isPinned($0.id) }.sorted(by: recentFirst)
        return pinned + rest
    }

    private var list: some View {
        LazyVStack(spacing: 12) {
            ForEach(orderedPersonas) { p in
                Button {
                    openPersona = p
                } label: {
                    row(p)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottomTrailing) {
                    // 三点点位在行按钮之上，独立响应；不会被「进聊天」吞掉。
                    Button {
                        menuPersona = p
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textSecondary.opacity(0.55))
                            .frame(width: 40, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 2)
                    .padding(.bottom, 4)
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { openPersona != nil },
            set: { if !$0 { openPersona = nil } }
        )) {
            if let p = openPersona { ChatView(persona: p) }
        }
        // 角色设置（长按/菜单共用同一个 sheet）
        .sheet(item: $settingsPersona) { p in
            NavigationStack {
                CharacterSettingsView(persona: p)
            }
        }
        // 编辑人设（菜单入口）
        .sheet(item: $editPersona) { p in
            NavigationStack {
                CharacterSettingsView(persona: p, startInProfileEdit: true)
            }
        }
        // 三点二级菜单：自绘面板（不用系统 Menu）
        .sheet(item: $menuPersona) { p in
            ConvMenuSheet(
                persona: p,
                pinned: LocalStore.isPinned(p.id),
                hasMessages: !LocalStore.load(pid: p.id).isEmpty,
                onSettings: { settingsPersona = p },
                onEditProfile: { editPersona = p },
                onTogglePin: {
                    let on = LocalStore.togglePinned(p.id)
                    actionToast = on ? "已置顶" : "已取消置顶"
                },
                onRename: {
                    renameText = LocalStore.alias(p.id)
                    renameTarget = p
                },
                onExport: exportChats,
                onImport: { showImporter = true },
                onClear: {
                    LocalStore.clearConv(p.id)
                    actionToast = "已清空本会话"
                },
                onDelete: {
                    // 2026-12-12 修「删了会话切个 tab 又回来」：
                    // 原来只 deleteConv（消息）+ 从内存数组里 removeAll，人设还在
                    // `aevis-personas.json` 里 —— 列表是 `PersonaStore.all()` 重画的，
                    // 离开再回来 reload() 就把这一行又种回来了。
                    // 会话列表就是角色列表，所以删会话必须连角色一起删（和安卓
                    // 「删除这个角色」同一口径），云端那份由 deleteConv 里的 push 覆盖掉。
                    LocalStore.deleteConv(p.id)
                    PersonaStore.remove(id: p.id)
                    personas.removeAll { $0.id == p.id }
                    actionToast = "已删除会话"
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { shareURL != nil },
            set: { newValue in
                guard !newValue else { return }
                shareURL = nil
                // 文件早就写进本机了（导出成功那一刻），这里只是告知用户放哪、并说明没有分享链接。
                if !lastExportName.isEmpty {
                    actionToast = "已保存到本机：exports/\(lastExportName)（分享链接已下线）"
                    lastExportName = ""
                }
            }
        )) {
            if let url = shareURL { ActivityView(items: [url]) }
        }
        // 导入：ZIP（文本 + 图片 + 人设 + 设置）和老 .json 包都认
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.zip, .json],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    let r = try LocalStore.importChatArchiveDetailed(from: url)
                    actionToast = r.text
                    Task { await reload() }
                } catch {
                    actionToast = "导入失败：\(error.localizedDescription)"
                }
            case .failure(let e):
                actionToast = "导入失败：\(e.localizedDescription)"
            }
        }
        .alert("重命名备注", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("给她起个名字", text: $renameText)
            Button("保存") {
                if let p = renameTarget { LocalStore.setAlias(p.id, renameText) }
                renameTarget = nil
                actionToast = "已保存备注"
            }
            Button("取消", role: .cancel) { renameTarget = nil }
        } message: {
            Text("只改本机显示名，不影响角色本身。")
        }
        .overlay(alignment: .bottom) {
            if !actionToast.isEmpty {
                Text(actionToast)
                    .font(.ae(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(AE.accentDeep.opacity(0.92)))
                    .padding(.bottom, 18)
                    .transition(.opacity)
                    .task {
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        actionToast = ""
                    }
            }
        }
    }

    /// 导出：打包（含图片，几十 MB 都可能）放到后台线程，别把列表卡死。
    ///
    /// **只写本机**：`LocalStore.exportChatArchive()` 落在 `Documents/exports/`，
    /// 不调任何上传 / 分享接口（服务端 share 已 410 下线）。
    private func exportChats() {
        actionToast = "正在打包（含图片）…"
        Task {
            let url = await Task.detached(priority: .userInitiated) {
                LocalStore.exportChatArchive()
            }.value
            await MainActor.run {
                if let url {
                    lastExportName = url.lastPathComponent
                    shareURL = url
                    actionToast = ""
                } else {
                    actionToast = "导出失败，请重试"
                }
            }
        }
    }

    private func row(_ p: Persona) -> some View {
        HStack(spacing: 14) {
            PersonaAvatar(persona: p, size: 52, scope: "persona:\(p.id)")
                .shadow(color: AE.shadowColor, radius: 4, y: 2)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    // 备注名优先：用户自己起的名字盖过角色原名（本地生效，不写服务端）
                    Text(LocalStore.displayName(p.id, fallback: p.name))
                        .font(.ae(size: 16, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    if LocalStore.isPinned(p.id) {
                        Image(systemName: "pin.fill")
                            .font(.ae(size: 9, weight: .bold))
                            .foregroundStyle(AE.accent.opacity(0.75))
                    }
                    if LocalStore.unread(p.id) > 0 { unreadBadge }
                    Spacer(minLength: 0)
                }
                Text(lastText(p))
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 10) {
                Text(timeText(p.id))
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary.opacity(0.8))
                // 右下角留给三点按钮（overlay 定位到同一位置）
                Color.clear.frame(width: 20, height: 18)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(height: AE.rowHeight)
        // 磨砂玻璃行卡：**轻量版**（`glassRow`，半透填充 + 1px 描边 + 内高光，不带系统材质）。
        //
        // 2026-12-12：这里原来是 `.glassCard(material: .regular)` —— 每一行都是一份
        // `UIVisualEffectView`，而这个列表是 `LazyVStack` 里一屏十几二十行，滑动时离屏模糊
        // 逐个重算，是首屏/滚动掉帧的主要来源；而且 `.regular` 在浅色下本身就是一块灰白实板，
        // 背景图透不出来。行卡改用 `glassRow`：模糊交给页面背后那唯一一张背景图，
        // 每行只剩一次纯色/渐变绘制。圆角（`AE.cardRadius`）、行高、内边距、阴影、点击热区全部未动。
        .glassRow(cornerRadius: AE.cardRadius)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
        .contentShape(Rectangle())
    }

    private var unreadBadge: some View {
        HStack(spacing: 4) {
            Circle().fill(AE.warm).frame(width: 5, height: 5)
            Text("TA 找你了")
                .font(.ae(size: 9.5, weight: .semibold))
        }
        .foregroundStyle(AE.accent)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(AE.accentSoft)
        .clipShape(Capsule())
    }

    // MARK: - 空态

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(AE.accentSoft).frame(width: 112, height: 112)
                Circle().fill(AE.accent.opacity(0.10))
                    .frame(width: 78, height: 78).offset(x: 26, y: -10)
                Circle().fill(AE.warm.opacity(0.14))
                    .frame(width: 44, height: 44).offset(x: -30, y: 24)
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.ae(size: 34, weight: .light))
                    .foregroundStyle(AE.accent)
            }
            .frame(height: 140)

            Text(error.isEmpty ? "这里还空着" : error)
                .font(.ae(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(AE.textPrimary)
                .multilineTextAlignment(.center)

            Text("点右上角「+」新建一个属于你的人吧，\nTa 就会在这里等你。")
                .font(.ae(size: 13.5))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(5)

            Button { showCreatePersona = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle.fill")
                    Text("新建人设")
                }
                .font(.ae(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18).frame(height: 40)
                .background(AE.accentDeep, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
        .padding(.horizontal, 24)
    }

    // MARK: - 数据

    private func lastText(_ p: Persona) -> String {
        let msgs = LocalStore.load(pid: p.id)
        guard let last = msgs.last else { return "还没有聊过" }
        // 2026-12-14：AI 一起听邀请卡（载荷非空）→ 列表显示「[一起听] 歌名 - 歌手」，
        // 别让纯卡片消息（正文为空）在列表里显示成「还没有聊过」。
        if let invite = ListenInviteInfo.decode(last.invite) { return "[一起听] \(invite.caption)" }
        // 2026-12-31：通话记录气泡进模型上下文后，`content` 存的是完整通话原文（标题 + 逐句），
        // 列表预览不能把它整段吐出来，只显示「[通话] 通话时长 mm:ss / 已取消」。
        if !last.call.isEmpty, let rec = CallRecordInfo.decode(last.call) {
            return "[通话] \(rec.status)"
        }
        if !last.img.isEmpty { return "[图片]" }
        return last.content.isEmpty ? "还没有聊过" : last.content
    }

    private func timeText(_ pid: String) -> String {
        guard let d = LocalStore.lastAt(pid) else { return "" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "MM-dd"
        return f.string(from: d)
    }

    /// 消费「点通知打开角色」的路由。用现有 openPersona → ChatView 链路，不另造页面。
    private func consumePendingPush() {
        guard let pid = push.pendingPersonaID, !pid.isEmpty else { return }
        let name = (push.pendingPersonaName ?? "").isEmpty ? "角色" : push.pendingPersonaName!
        push.clearPending()
        openPersona = Persona(id: pid, name: name, tagline: "", avatar: "")
    }

    private func reload() async {
        #if DEBUG
        if demo {
            // 截图用的样例：三条角色、一条带未读、两条有最后消息 → 行高/时间/角标都能被拍到
            LocalStore.save(pid: "demo_persona", msgs: [
                Msg(role: "assistant", content: "（把茶推到你手边）先喝口水。")
            ])
            LocalStore.save(pid: "demo_2", msgs: [
                Msg(role: "assistant", content: "今晚早点睡，别又熬到三点。")
            ])
            LocalStore.setUnread("demo_persona", 2)
            personas = [
                Persona(id: "demo_persona", name: "季焚时", tagline: "", avatar: ""),
                Persona(id: "demo_2", name: "沈砚之", tagline: "", avatar: ""),
                Persona(id: "demo_3", name: "零砚", tagline: "", avatar: "")
            ]
            return
        }
        #endif

        // 2.70：人设纯本地 —— 直接把 PersonaStore 里的列表种进 state，不再打云端接口。
        // 列表为空但本地 convs.json 里已有会话时，用 fallbackPersonas 兜底，保证还能点进去看历史。
        let stored = PersonaStore.all()
        let local = stored.isEmpty ? LocalStore.fallbackPersonas() : stored
        personas = local
        offlineHint = ""
        error = ""
        loading = false
    }
}

// MARK: - 会话二级菜单（2026-11-27）
//
// 用户要求「点人物三点，自己做二级菜单」，所以这里不用系统 Menu / contextMenu，
// 统一一张自绘卡片：角色操作 + 数据操作 + 危险操作三段，视觉与 App 其它面板一致。

struct ConvMenuSheet: View {
    let persona: Persona
    let pinned: Bool
    let hasMessages: Bool
    /// 会话页里不需要「导入整包」（那是列表页的事），传 false 隐藏这一行。
    var showsImport: Bool = true

    var onSettings: () -> Void = {}
    var onEditProfile: () -> Void = {}
    var onTogglePin: () -> Void = {}
    var onRename: () -> Void = {}
    var onExport: () -> Void = {}
    var onImport: () -> Void = {}
    var onClear: () -> Void = {}
    var onDelete: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    private var displayName: String {
        LocalStore.displayName(persona.id, fallback: persona.name)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                header
                group {
                    item("slider.horizontal.3", "角色设置") { fire(onSettings) }
                    sep
                    item("person.crop.circle", "编辑人设") { fire(onEditProfile) }
                    sep
                    item("pin", pinned ? "取消置顶" : "置顶会话") { fire(onTogglePin) }
                    sep
                    item("pencil", "重命名备注") { fire(onRename) }
                }
                group {
                    item("square.and.arrow.up", "导出聊天记录") { fire(onExport) }
                    if showsImport {
                        sep
                        item("square.and.arrow.down", "导入聊天记录") { fire(onImport) }
                    }
                    sep
                    item("eraser", "清空本会话") { fire(onClear) }
                        .disabled(!hasMessages)
                        .opacity(hasMessages ? 1 : 0.4)
                }
                // 2026-12-14：服务端分享接口已 410 下线 —— 把这件事写在按钮下面，
                // 用户就不会再找「分享链接 / 复制链接」，也知道导出只是一份本机文件。
                Text("分享链接已下线：导出只把归档写进本机（Documents/exports/），不生成任何 http 链接。")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                group {
                    item("trash", "删除会话", danger: true) { fire(onDelete) }
                }
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.ae(size: 15, weight: .medium))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.08)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 26)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(spacing: 12) {
            PersonaAvatar(persona: persona, size: 42, scope: "persona-menu:\(persona.id)")

            VStack(alignment: .leading, spacing: 3) {
                Text(displayName)
                    .font(.ae(size: 16, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(pinned ? "已置顶 · 记录存本机" : "记录存本机 · 不上传")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private func group<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .glassCard(cornerRadius: 16, material: .regular, tintOpacity: 0.08)
    }

    private var sep: some View {
        Rectangle().fill(AE.cardStroke.opacity(0.16))
            .frame(height: 0.5).padding(.leading, 46)
    }

    private func item(_ icon: String, _ title: String,
                      danger: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.ae(size: 15, weight: .medium))
                    .frame(width: 22)
                    .foregroundStyle(danger ? Color.red : AE.accent)
                Text(title)
                    .font(.ae(size: 15))
                    .foregroundStyle(danger ? Color.red : AE.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func fire(_ action: @escaping () -> Void) {
        dismiss()
        // sheet 收起动画期间改父状态容易被吞，挪到下一轮 runloop。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { action() }
    }
}

/// 系统分享面板（导出聊天记录用）。
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
