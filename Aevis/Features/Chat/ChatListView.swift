import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// 会话列表 —— 微信的第一个 tab。
///
/// 点一行就进那个人的聊天页。因为 `ChatView` 读的是「当前联系人」，
/// 所以在推页面之前先把人切过去。
///
/// 2026-12：顶栏换成自绘磨砂（`AevisTopBar`），跟聊天页/群设置页同一套。
struct ChatListView: View {
    @EnvironmentObject private var personaStore: PersonaStore
    @ObservedObject private var chat = ChatStore.shared
    /// 界面密度要生效，所以得订阅设置（改完回来立刻就能看到变化）
    @ObservedObject private var settings = AppSettings.shared

    @State private var path: [UUID] = []
    @State private var adding = false
    /// 加号菜单里的「扫一扫 · 配对电脑版」。
    @State private var pairing = false
    /// 统一扫一扫（新建的联系人/群聊/配对都从这里进）
    @State private var scanning = false
    /// ⭐ 群聊。观察它，新建 / 删群后列表立刻跟着变。
    @ObservedObject private var groups = GroupStore.shared
    /// 加号菜单里的「新建群聊」—— 用 overlay 呈现，不用第三个 `.sheet`。
    @State private var creatingGroup = false
    /// 长按群那一行 → 群设置。**全屏呈现而不是推页面**：
    /// 这里在 `NavigationStack` 里，推页面会把 `path` 搞乱（群 id 和联系人 id 同型）。
    @State private var groupSettingsID: UUID?

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                // 自绘顶栏：一级页是大标题 + 右边一颗加号；不在滚动区里，所以固定。
                AevisTopBar(title: "聊天", subtitle: "点一个人就进对话") {
                    addMenu
                }

                if personaStore.isEmpty {
                    ScrollView { emptyState }
                } else {
                    list
                }
            }
            .v2Page()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { _ in
                ChatView()
                    .aevisScreen("聊天")
            }
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                PersonaEditorView(adding: true)
                    .environmentObject(personaStore)
            }
        }
        .sheet(isPresented: $scanning) {
            // 统一扫码入口：配对码 / 人设码 / 链接都在这里分发
            UniversalScanView { payload in
                if payload.hasPrefix("aevis://pair") {
                    scanning = false
                    pairing = true
                    return true
                }
                return false
            }
        }
        .sheet(isPresented: $pairing) {
            // ⚠️ 用**同一个** `PairScanView` —— 授权的逻辑只此一份。
            //    这里再写一遍"扫到之后怎么办"，改口径时一定会漏一个入口。
            PairScanView()
        }
        // 群设置。⚠️ 用 `fullScreenCover`：这一页上已经挂着三个 `.sheet`
        //（新建联系人 / 扫码 / 配对），本项目实测「同视图多个 sheet 只认最后一个」。
        .fullScreenCover(item: Binding(
            get: { groupSettingsID.map(GroupIDBox.init) },
            set: { groupSettingsID = $0?.id }
        )) { box in
            GroupSettingsView(groupID: box.id)
        }
        // 新建群聊：**用 overlay、不加第三个 `.sheet`** ——
        // 本视图上已经挂着两个 `.sheet`（新建联系人 / 配对），本项目实测
        // 「同一个视图叠多个 `.sheet` 只认最后一个」，再叠第三个会静默失效。
        // `.overlay` 走普通视图合成、不碰 SwiftUI 的呈现系统（跟 `MainTabView` 里
        // 那几处同一个理由）。
        .overlay {
            if creatingGroup {
                NewGroupView(onClose: { creatingGroup = false })
                    .transition(.move(edge: .bottom))
                    .zIndex(50)
            }
        }
        // 截图自检：直接进第一个联系人的对话（否则截不到聊天页本身）
        .onAppear {
            #if DEBUG
            guard ProcessInfo.processInfo.arguments.contains("-aevisOpenChat"),
                  path.isEmpty,
                  let first = personaStore.contacts.first else { return }
            open(first)
            #endif
        }
    }

    /// 右上角那颗加号（2026-12：换成顶栏里的圆形磨砂按钮，图标照样自绘）。
    private var addMenu: some View {
        Menu {
            // ⚠️ 这里**只能有一个「扫一扫」**。
            //    2026-11-11 之前并排放了两个 Button、都叫「扫一扫」：
            //    一个进 `PairScanView`（配对电脑），一个进 `UniversalScanView`。
            //    用户看到的就是「加号里有两个扫一扫」。
            //    留通用那个 —— 它自己会认配对码并转给 `PairScanView`，能力是超集。
            Button {
                adding = true
            } label: {
                Label("新建联系人", systemImage: "person.badge.plus")
            }

            Button {
                creatingGroup = true
            } label: {
                Label("新建群聊", systemImage: "person.2.badge.plus")
            }

            Button {
                scanning = true
            } label: {
                Label("扫一扫", systemImage: "qrcode.viewfinder")
            }
            .disabled(!QRScannerView.isAvailable)
        } label: {
            IcPlus(color: V2.accent, size: 16)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
                .aevisGlassCircle()
        }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 14) {
                // ⭐ 群聊排在最上面（跟微信一致）。
                if !groups.groups.isEmpty {
                    V2Card {
                        ForEach(groups.groups.indices, id: \.self) { i in
                            let group = groups.groups[i]
                            Button {
                                open(group)
                            } label: {
                                groupRow(group)
                            }
                            .buttonStyle(.plain)
                            // 长按 → 群设置。删除群在群设置页里（二次确认也在那边），
                            // 列表上不放"一按就删"的入口。
                            .contextMenu {
                                Button {
                                    groupSettingsID = group.id
                                } label: {
                                    Label("群设置", systemImage: "person.2")
                                }
                            }
                            if i < groups.groups.count - 1 {
                                V2Divider(leading: 74)
                            }
                        }
                    }
                    .aevisStagger(0)
                }

                V2Card {
                    ForEach(personaStore.contacts.indices, id: \.self) { i in
                        let contact = personaStore.contacts[i]
                        Button {
                            open(contact)
                        } label: {
                            row(contact)
                        }
                        .buttonStyle(.plain)
                        if i < personaStore.contacts.count - 1 {
                            V2Divider(leading: 74)
                        }
                    }
                }
                .aevisStagger(groups.groups.isEmpty ? 0 : 1)
            }
            .padding(.horizontal, V2.gutter)
            .padding(.bottom, 18)
        }
    }

    private func open(_ contact: Contact) {
        personaStore.select(contact.id)
        path.append(contact.id)
    }

    /// 进一个群。
    ///
    /// 群和联系人**共用一套会话机制** —— 把当前会话切到群，再推聊天页即可。
    /// ⚠️ **不要**调 `personaStore.select`：群不是联系人，切过去会把当前联系人搞乱。
    private func open(_ group: ChatGroup) {
        ChatStore.shared.switchTo(group.id)
        path.append(group.id)
    }

    private func groupRow(_ group: ChatGroup) -> some View {
        HStack(spacing: 12) {
            GroupAvatarBadge(size: 46,
                             memberCount: group.memberCount,
                             image: groupImage(group))

            VStack(alignment: .leading, spacing: 3) {
                Text(group.displayName)
                    .font(.aevis(15.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(groupPreview(group))
                    .font(.aevis(13))
                    .foregroundStyle(V2.dim(0.45))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(groupStamp(group))
                .font(.aevis(11))
                .foregroundStyle(V2.dim(0.28))
        }
        .padding(.horizontal, V2.gutter)
        .padding(.vertical, 12 * CGFloat(settings.densityScale))
        .contentShape(Rectangle())
    }

    /// 群头像：存的是原始图片数据，这里解一次给 `GroupAvatarBadge`。
    private func groupImage(_ group: ChatGroup) -> UIImage? {
        guard let data = group.avatarData else { return nil }
        return ImageDecodeCache.image(for: data)
    }

    /// 群的预览行：有发言人就带上名字（「A：…」），跟微信一样。
    private func groupPreview(_ group: ChatGroup) -> String {
        let fallback = "\(group.memberCount) 个成员"
        guard let last = chat.lastMessage(for: group.id) else { return fallback }
        let text = last.previewText.replacingOccurrences(of: "\n", with: " ")
        guard !text.isEmpty else { return fallback }
        if let name = last.speakerName, !name.isEmpty, last.role != .user {
            return "\(name)：\(text)"
        }
        return last.role == .user ? "我：\(text)" : text
    }

    private func groupStamp(_ group: ChatGroup) -> String {
        guard let last = chat.lastMessage(for: group.id) else { return "" }
        return RelativeTime.label(for: last.date)
    }

    private func row(_ contact: Contact) -> some View {
        HStack(spacing: 12) {
            AevisAvatar(
                size: 46,
                seed: contact.persona.avatarSeed,
                image: personaStore.avatar(for: contact.id)
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(contact.displayName)
                    .font(.aevis(15.5, weight: .medium))
                    .foregroundStyle(.primary)
                Text(preview(contact))
                    .font(.aevis(13))
                    .foregroundStyle(V2.dim(0.45))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(stamp(contact))
                .font(.aevis(11))
                .foregroundStyle(V2.dim(0.28))
        }
        .padding(.horizontal, V2.gutter)
        // 行高跟着界面密度走（紧凑 / 标准 / 宽松）
        .padding(.vertical, 12 * CGFloat(settings.densityScale))
        .contentShape(Rectangle())
    }

    /// 最后一条说了什么。微信会在自己发的前面加「我：」。
    private func preview(_ contact: Contact) -> String {
        guard let last = chat.lastMessage(for: contact.id) else { return "还没聊过" }
        let text = last.previewText
            .replacingOccurrences(of: "\n", with: " ")
        guard !text.isEmpty else { return "还没聊过" }
        return last.role == .user ? "我：\(text)" : text
    }

    private func stamp(_ contact: Contact) -> String {
        guard let last = chat.lastMessage(for: contact.id) else { return "" }
        return RelativeTime.label(for: last.date)
    }

    private var emptyState: some View {
        V2Empty("还没有联系人", hint: "去「通讯录」加一个，再回来聊。")
            .padding(.top, 40)
    }
}

/// `sheet(item:)` 要一个 `Identifiable`，而 `UUID` 本身不是。
/// 单独包一层，免得为了"用 id 弹 sheet"把 `ChatGroup` 复制成状态（会读到旧的群名/群公告）。
private struct GroupIDBox: Identifiable {
    let id: UUID
}
