import PhotosUI
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// 群设置（2026-12，按参考截图做）。
///
/// 参考图的结构，从上到下：
///  1. 「‹ 群设置」磨砂胶囊 + 右上两颗圆按钮（这里只留一颗：换头像）；
///  2. 英雄卡：群头像 + 群名 + 「3 位成员 · 建于 2026 年 12 月 14 日」；
///  3. 「群成员（3/12）」横排头像 + 最后那个「加减」圆圈；
///  4. 「群资料」：群名 / 群头像 / 群公告（一行，带灰色说明）；
///  5. 「聊天记录」：已存消息 N 条 / 清空聊天记录；
///  6. 最底下红色「删除群聊」。
///
/// ⚠️ 这一页**只改本地数据**（`GroupStore` / `ChatStore`）。群聊的云端同步
///    还没有接口 —— 需要后端补什么，见 `docs/IOS_GROUP_CHAT_API.md`，
///    以及本文件末尾那段 `TODO(backend)` 清单。**不要在这里编造网络调用。**
struct GroupSettingsView: View {
    let groupID: UUID

    @ObservedObject private var store = GroupStore.shared
    @ObservedObject private var chat = ChatStore.shared
    @ObservedObject private var personaStore = PersonaStore.shared

    @Environment(\.dismiss) private var dismiss

    @State private var showAvatarMenu = false
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var editingName = false
    @State private var nameDraft = ""
    @State private var noticeDraft = ""
    /// ⚠️ 一个视图上**只挂一个 `.sheet`**（本项目实测：同视图多个 sheet
    ///    只认最后一个，其余的静默不弹）。所以两个面板（群公告 / 加成员）
    ///    用一个枚举分流，见下面那个 `.sheet(item:)`。
    @State private var sheet: ActiveSheet?
    @State private var confirmClear = false
    @State private var confirmDelete = false

    /// 群设置里会弹出来的那两页。
    private enum ActiveSheet: String, Identifiable {
        case announcement
        case members
        var id: String { rawValue }
    }

    private var group: ChatGroup? { store.group(for: groupID) }

    var body: some View {
        VStack(spacing: 0) {
            AevisTopBar(backTitle: "群设置", onBack: { dismiss() }) {
                if let group, group.memberCount < ChatGroup.memberLimit {
                    // 右上角那颗：直接加人（跟下面「加减」那个虚线圆一个作用，
                    // 但顶栏这颗在滚动时也固定得住，不用先滑到成员那一排）。
                    AevisCircleButton(label: "加成员", action: { sheet = .members }) {
                        IcPersonAdd(color: .primary, size: 18)
                    }
                }
            }

            if let group {
                ScrollView {
                    VStack(spacing: 14) {
                        hero(group).aevisStagger(0)
                        memberSection(group).aevisStagger(1)
                        infoSection(group).aevisStagger(2)
                        historySection(group).aevisStagger(3)
                        syncSection.aevisStagger(4)
                        deleteButton.aevisStagger(5)
                    }
                    .padding(.horizontal, V2.gutter)
                    .padding(.top, 4)
                    .padding(.bottom, 34)
                }
            } else {
                V2Empty("这个群已经不在了", hint: "可能是在别的页面删掉了。")
                    .padding(.top, 40)
            }
        }
        .v2Page()
        .toolbar(.hidden, for: .navigationBar)
        // 群头像：默认是「两个小人」图标，用户可以换成相册里的图。
        .confirmationDialog("群头像", isPresented: $showAvatarMenu, titleVisibility: .visible) {
            Button("从相册选一张") { showPhotoPicker = true }
            if group?.avatarData != nil {
                Button("恢复默认", role: .destructive) { store.setAvatar(nil, for: groupID) }
            }
            Button("取消", role: .cancel) {}
        }
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: $photoItem,
                      matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { @MainActor in
                defer { photoItem = nil }
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else { return }
                // 群头像存一份 **压过的** 图就行（512 长边、JPEG）。
                // 原图动辄 3~5MB，直接进 JSON 会让整个群列表的读写都变慢。
                store.setAvatar(GroupSettingsView.squareThumbnail(image), for: groupID)
            }
        }
        // 群名
        .alert("改群名", isPresented: $editingName) {
            TextField("群名", text: $nameDraft)
            Button("保存") {
                guard var next = group else { return }
                next.name = nameDraft
                store.update(next)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("留空的话，群里会显示成员名字拼起来的名字。")
        }
        // 群公告 / 加成员 —— **同一处 sheet，用枚举分流**
        .sheet(item: $sheet) { which in
            switch which {
            case .announcement:
                GroupAnnouncementEditor(group: group, initial: noticeDraft) { text in
                    store.setAnnouncement(text, for: groupID)
                }
            case .members:
                if let group {
                    GroupMemberPicker(existing: Set(group.memberIDs),
                                      remaining: ChatGroup.memberLimit - group.memberCount,
                                      onCancel: { sheet = nil }) { ids in
                        store.addMembers(ids, to: groupID)
                        sheet = nil
                    }
                }
            }
        }
        // 清空聊天记录
        .confirmationDialog("清空这个群的聊天记录？",
                            isPresented: $confirmClear,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) { chat.clear(for: groupID) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("群里所有消息都会消失，其它会话不受影响。这个操作不能撤销。")
        }
        // 删除群聊（红色按钮 + 二次确认）
        .confirmationDialog("删除「\(group?.displayName ?? "这个群")」？",
                            isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("删除群聊", role: .destructive) {
                chat.forget(groupID)
                store.remove(groupID)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("群和群里的聊天记录都会删掉。通讯录里的角色不受影响。")
        }
    }

    // MARK: - 英雄卡

    private func hero(_ group: ChatGroup) -> some View {
        HStack(spacing: 14) {
            Button {
                showAvatarMenu = true
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    GroupAvatarBadge(size: 62,
                                     memberCount: group.memberCount,
                                     image: avatarImage(group))
                    // 小圆角标里一个加号：提示"这儿能换头像"
                    ZStack {
                        Circle().fill(V2.card)
                        IcPlus(color: V2.accent, size: 10)
                    }
                    .frame(width: 20, height: 20)
                    .overlay(Circle().strokeBorder(V2.stroke, lineWidth: 0.5))
                    .offset(x: 2, y: 2)
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(group.displayName)
                    .font(.aevis(17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(group.memberCount) 位成员 · 建于 \(Self.dateLabel(group.createdAt))")
                    .font(.aevis(12))
                    .foregroundStyle(V2.dim(0.45))
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AevisRadius.hero, style: .continuous)
                .fill(V2.card)
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AevisRadius.hero, style: .continuous)
                .strokeBorder(V2.stroke, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - 成员

    private func memberSection(_ group: ChatGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("群成员")
                    .font(.aevis(13, weight: .medium))
                    .foregroundStyle(V2.dim(0.5))
                Text("（\(group.memberCount)/\(ChatGroup.memberLimit)）")
                    .font(.aevis(12))
                    .foregroundStyle(V2.dim(0.36))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(group.memberIDs, id: \.self) { id in
                        memberCell(id)
                    }
                    addMemberCell(group)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(
                RoundedRectangle(cornerRadius: AevisRadius.card, style: .continuous)
                    .fill(V2.card)
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AevisRadius.card, style: .continuous)
                    .strokeBorder(V2.stroke, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )

            Text("成员都是你自己的角色，点头像能看资料")
                .font(.aevis(11.5))
                .foregroundStyle(V2.dim(0.34))
                .padding(.horizontal, 4)
        }
    }

    private func memberCell(_ id: UUID) -> some View {
        let contact = personaStore.contacts.first { $0.id == id }
        return VStack(spacing: 6) {
            AevisAvatar(size: 46,
                        seed: contact?.persona.avatarSeed ?? 0,
                        image: personaStore.avatar(for: id))
            Text(contact?.displayName ?? "已删除")
                .font(.aevis(11.5))
                .foregroundStyle(contact == nil ? V2.dim(0.3) : V2.dim(0.6))
                .lineLimit(1)
                .frame(maxWidth: 54)
        }
    }

    private func addMemberCell(_ group: ChatGroup) -> some View {
        Button {
            guard group.memberCount < ChatGroup.memberLimit else { return }
            sheet = .members
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().strokeBorder(
                        V2.dim(group.memberCount < ChatGroup.memberLimit ? 0.25 : 0.12),
                        style: StrokeStyle(lineWidth: 1.2, dash: [3, 3])
                    )
                    IcPersonAdd(color: V2.dim(group.memberCount < ChatGroup.memberLimit ? 0.5 : 0.22),
                                size: 20)
                }
                .frame(width: 46, height: 46)
                Text(group.memberCount < ChatGroup.memberLimit ? "加减" : "已满")
                    .font(.aevis(11.5))
                    .foregroundStyle(V2.dim(0.4))
            }
        }
        .buttonStyle(.plain)
        .disabled(group.memberCount >= ChatGroup.memberLimit)
    }

    // MARK: - 群资料

    private func infoSection(_ group: ChatGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("群资料")
                .font(.aevis(13, weight: .medium))
                .foregroundStyle(V2.dim(0.5))
                .padding(.horizontal, 4)

            V2Card {
                Button {
                    nameDraft = group.name
                    editingName = true
                } label: {
                    infoRow(title: "群名",
                            detail: group.displayName,
                            hint: "点一下改名字")
                }
                .buttonStyle(.plain)

                AevisRule(leading: 16)

                Button {
                    showAvatarMenu = true
                } label: {
                    infoRow(title: "群头像",
                            detail: group.avatarData == nil ? "默认" : "自定义",
                            hint: "从相册选一张")
                }
                .buttonStyle(.plain)

                AevisRule(leading: 16)

                Button {
                    noticeDraft = group.announcement
                    sheet = .announcement
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("群公告")
                                .font(.aevis(15))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(V2.dim(0.22))
                        }
                        Text(group.announcement.isEmpty
                             ? "未设置。写在这里的话，群里的角色都看得到"
                             : group.announcement)
                            .font(.aevis(11.5))
                            .foregroundStyle(V2.dim(0.42))
                            .lineLimit(group.announcement.isEmpty ? 1 : 2)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func infoRow(title: String, detail: String, hint: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.aevis(15))
                    .foregroundStyle(.primary)
                Text(hint)
                    .font(.aevis(11))
                    .foregroundStyle(V2.dim(0.32))
            }
            Spacer(minLength: 8)
            Text(detail)
                .font(.aevis(13.5))
                .foregroundStyle(V2.dim(0.42))
                .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(V2.dim(0.22))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    // MARK: - 聊天记录

    private func historySection(_ group: ChatGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("聊天记录")
                .font(.aevis(13, weight: .medium))
                .foregroundStyle(V2.dim(0.5))
                .padding(.horizontal, 4)

            V2Card {
                HStack {
                    Text("已存消息")
                        .font(.aevis(15))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text("\(chat.messageCount(for: group.id)) 条")
                        .font(.aevis(13.5))
                        .monospacedDigit()
                        .foregroundStyle(V2.dim(0.42))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                AevisRule(leading: 16)

                Button {
                    confirmClear = true
                } label: {
                    HStack {
                        Text("清空聊天记录")
                            .font(.aevis(15))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(V2.dim(0.22))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 「群消息同步」—— 这一项由服务端说了算（多端同步的真相在服务端），
    /// UI 上必须**置灰、点不动、写明「服务器常开」**，别让用户以为关得掉。
    private var syncSection: some View {
        V2Card {
            AevisSwitchRow(
                title: "群消息多端同步",
                subtitle: nil,
                isOn: .constant(true),
                forcedByServer: true
            )
        }
    }

    // MARK: - 删除

    private var deleteButton: some View {
        Button {
            confirmDelete = true
        } label: {
            HStack(spacing: 7) {
                IcTrash(color: V2.alert, size: 15)
                Text("删除群聊")
                    .font(.aevis(15.5, weight: .medium))
                    .foregroundStyle(V2.alert)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: AevisRadius.row, style: .continuous)
                    .fill(V2.alert.opacity(0.10))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    // MARK: - 零件

    private func avatarImage(_ group: ChatGroup) -> UIImage? {
        guard let data = group.avatarData else { return nil }
        return ImageDecodeCache.image(for: data)
    }

    static func dateLabel(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy 年 M 月 d 日"
        return f.string(from: date)
    }

    /// 群头像压到 512×512 的方图（居中裁），JPEG 0.85。
    static func squareThumbnail(_ image: UIImage, side: CGFloat = 512) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = max(side / size.width, side / size.height)
        let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
        let origin = CGPoint(x: (side - drawSize.width) / 2, y: (side - drawSize.height) / 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let square = renderer.image { _ in
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
        return square.jpegData(compressionQuality: 0.85)
    }
}

// MARK: - 群公告编辑

/// 群公告编辑页（参考图：`取消` / `群公告` / `保存`，正文一片留白，右下角字数）。
///
/// 上限 300 字：超过就**不让再输**（不是保存时截断 —— 用户会以为存进去了）。
struct GroupAnnouncementEditor: View {
    let group: ChatGroup?
    var initial: String
    var onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @FocusState private var focused: Bool

    private var limit: Int { ChatGroup.announcementLimit }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button("取消") { dismiss() }
                    .font(.aevis(15.5))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 40)

                Spacer(minLength: 8)

                Text("群公告")
                    .font(.aevis(16.5, weight: .semibold))

                Spacer(minLength: 8)

                Button("保存") {
                    onSave(text)
                    dismiss()
                }
                .font(.aevis(15.5, weight: .semibold))
                .foregroundStyle(V2.accent)
                .padding(.horizontal, 14)
                .frame(height: 40)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 8)

            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("写点群规…（群里所有角色都看得到）")
                        .font(.aevis(15))
                        .foregroundStyle(V2.dim(0.3))
                        .padding(.horizontal, 18)
                        .padding(.top, 16)
                }
                TextEditor(text: $text)
                    .font(.aevis(15))
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .padding(.horizontal, 13)
                    .padding(.top, 8)
                    .onChange(of: text) { _, value in
                        if value.count > limit {
                            text = String(value.prefix(limit))
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                Spacer(minLength: 0)
                Text("\(text.count)/\(limit)")
                    .font(.aevis(11.5))
                    .monospacedDigit()
                    .foregroundStyle(text.count >= limit ? .orange : V2.dim(0.35))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .v2Page()
        .onAppear {
            text = initial
            focused = true
        }
    }
}

// MARK: - 需要后端补什么（客户端已经把口子留好了）
//
// 群聊现在**完全在本地**：`GroupStore` 存群、`ChatStore` 存群的消息、
// `GroupChatService` 让成员轮流说话。跨设备看不到群、群成员在别的手机上
// 改了这边也不会变 —— 这些都要后端。接口清单见 `docs/IOS_GROUP_CHAT_API.md`。
// 客户端接入点已经预留：
//   · 建群成功 → 调 `POST /v1/group/create`，拿云端 `group_id` 存进 `ChatGroup`；
//   · 群设置里的每一处修改 → `PATCH /v1/group/{id}`；
//   · 删群 → `DELETE /v1/group/{id}`；
//   · 消息 → 复用 `ChatSyncService` 那四个 `/v1/sync/*`（peer 换成 group_id）。
