import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// 新建群聊（2026-12，按参考截图重做）。
///
/// 参考图的形态：
/// - 顶上一条：`取消` / `新建群聊`（居中）/ `建群`（右上，人数不够时是灰的）；
/// - 一块「群名」输入（**可以留空** —— 留空就用成员名字拼成「A、B、C」）；
/// - 下面一整块「选择角色（12 个以内）」，每行头像 + 名字 + 右边一个圆圈勾选。
///
/// 为什么是 `.overlay` 而不是 `.sheet`：`ChatListView` 上已经挂着两个 sheet，
/// 本项目实测「同一个视图叠多个 sheet 只认最后一个」，第三个会静默不弹。
/// 所以它自己是一整页（带自己的顶栏和关闭），由父视图用布尔值开关。
struct NewGroupView: View {
    @ObservedObject private var personaStore = PersonaStore.shared
    @ObservedObject private var settings = AppSettings.shared

    /// 关掉自己（由父视图切开关）。
    var onClose: () -> Void

    @State private var name = ""
    @State private var selected: Set<UUID> = []
    @State private var errorText: String?

    private var limit: Int { ChatGroup.memberLimit }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 建群按钮能不能点：至少 2 个人、最多 12 个。
    private var canCreate: Bool { selected.count >= 2 && selected.count <= limit }

    /// 群名留空时，会变成什么名字（输入框下面实时提示，别让人建完才知道）。
    private var autoName: String {
        let names = personaStore.contacts
            .filter { selected.contains($0.id) }
            .map { $0.displayName }
        return ChatGroup.joinedName(names)
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView {
                VStack(spacing: 16) {
                    nameCard.aevisStagger(0)
                    memberCard.aevisStagger(1)
                    if let errorText {
                        Text(errorText)
                            .font(.aevis(12.5))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .aevisStagger(2)
                    }
                }
                .padding(.horizontal, V2.gutter)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
        }
        .v2Page()
        .transition(.move(edge: .bottom))
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                onClose()
            } label: {
                Text("取消")
                    .font(.aevis(15.5))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            Text("新建群聊")
                .font(.aevis(16.5, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            Button {
                create()
            } label: {
                Text("建群")
                    .font(.aevis(15.5, weight: .semibold))
                    .foregroundStyle(canCreate ? V2.accent : V2.dim(0.3))
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canCreate)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    // MARK: - 群名

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("群名（可以不填）", text: $name)
                .font(.aevis(15.5))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 16)
                .frame(height: 50)

            if trimmedName.isEmpty {
                Text(selected.count >= 2
                     ? "留空就叫「\(autoName)」"
                     : "留空的话，会用选中的成员名字拼一个群名")
                    .font(.aevis(11.5))
                    .foregroundStyle(V2.dim(0.4))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        .padding(.top, trimmedName.isEmpty ? 0 : 4)
    }

    // MARK: - 选人

    private var memberCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("选择角色")
                    .font(.aevis(15, weight: .medium))
                    .foregroundStyle(.primary)
                Text("（\(limit) 个以内）")
                    .font(.aevis(12))
                    .foregroundStyle(V2.dim(0.4))
                Spacer(minLength: 8)
                Text("已选 \(selected.count)/\(limit)")
                    .font(.aevis(12))
                    .monospacedDigit()
                    .foregroundStyle(selected.count > limit ? .red : V2.dim(0.42))
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            AevisRule(leading: 16)

            if personaStore.contacts.isEmpty {
                Text("通讯录里还没有角色。先去「通讯录」加一个，再回来建群。")
                    .font(.aevis(13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
            } else {
                ForEach(Array(personaStore.contacts.enumerated()), id: \.element.id) { i, contact in
                    Button {
                        toggle(contact.id)
                    } label: {
                        memberRow(contact)
                    }
                    .buttonStyle(.plain)

                    if i < personaStore.contacts.count - 1 {
                        AevisRule(leading: 66)
                    }
                }
            }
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
    }

    private func memberRow(_ contact: Contact) -> some View {
        let picked = selected.contains(contact.id)
        // 选满 12 个之后：没被选中的行**变灰仍然可点**（点了会提示已满），
        // 不是直接禁用 —— 禁用的话用户只会觉得"点不动"，不知道是为什么。
        let full = selected.count >= limit && !picked

        return HStack(spacing: 12) {
            AevisAvatar(size: 38,
                        seed: contact.persona.avatarSeed,
                        image: personaStore.avatar(for: contact.id))

            Text(contact.displayName)
                .font(.aevis(15))
                .foregroundStyle(full ? V2.dim(0.4) : Color.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            ZStack {
                Circle()
                    .fill(picked ? V2.accent : Color.clear)
                Circle()
                    .strokeBorder(picked ? Color.clear : V2.dim(0.22), lineWidth: 1.4)
                if picked {
                    Image(systemName: "checkmark")
                        .font(.aevis(11, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 22, height: 22)
            .opacity(full ? 0.45 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    // MARK: - 动作

    private func toggle(_ id: UUID) {
        if selected.contains(id) {
            selected.remove(id)
            errorText = nil
            return
        }
        guard selected.count < limit else {
            errorText = "一个群最多 \(limit) 个人。"
            return
        }
        errorText = nil
        selected.insert(id)
    }

    private func create() {
        // 按通讯录顺序取，保证发言顺序稳定（不是 Set 的随机序）。
        let picked = personaStore.contacts.filter { selected.contains($0.id) }
        guard picked.count >= 2 else {
            errorText = "至少要选 2 个角色。"
            return
        }
        guard GroupStore.shared.create(
            name: name,
            memberIDs: picked.map { $0.id },
            fallbackName: picked.map { $0.displayName }
        ) != nil else {
            errorText = "建群失败：选的人太多了（最多 \(limit) 个）或者一个都没选。"
            return
        }
        onClose()
    }
}

// MARK: - 选人面板（群设置里的「加成员」也用它）

/// 多选角色的一页（带自己的顶栏）。新建群和「群设置 → 加成员」共用，
/// 免得两处各写一套勾选逻辑 —— 尤其是"最多 12 个"这条，写两遍必漏一处。
struct GroupMemberPicker: View {
    @ObservedObject private var personaStore = PersonaStore.shared

    var title: String = "加成员"
    /// 已经在群里的（这些行显示「已在群里」，不可再选）。
    var existing: Set<UUID> = []
    /// 还能再加几个。
    var remaining: Int
    var onCancel: () -> Void
    var onDone: ([UUID]) -> Void

    @State private var picked: Set<UUID> = []
    @State private var note: String?

    var body: some View {
        VStack(spacing: 0) {
            AevisTopBar(backTitle: title, onBack: onCancel) {
                Button {
                    guard !picked.isEmpty else { onCancel(); return }
                    onDone(personaStore.contacts.map { $0.id }.filter { picked.contains($0) })
                } label: {
                    Text("完成")
                        .font(.aevis(15, weight: .semibold))
                        .foregroundStyle(picked.isEmpty ? V2.dim(0.3) : V2.accent)
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                }
                .buttonStyle(.plain)
                .disabled(picked.isEmpty)
            }

            ScrollView {
                VStack(spacing: 12) {
                    Text(remaining <= 0
                         ? "这个群已经满员（\(ChatGroup.memberLimit) 个）。"
                         : "还能再加 \(remaining) 个角色。")
                        .font(.aevis(12.5))
                        .foregroundStyle(V2.dim(0.45))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .aevisStagger(0)

                    V2Card {
                        ForEach(Array(personaStore.contacts.enumerated()), id: \.element.id) { i, contact in
                            row(contact)
                            if i < personaStore.contacts.count - 1 {
                                AevisRule(leading: 62)
                            }
                        }
                    }
                    .aevisStagger(1)

                    if let note {
                        Text(note)
                            .font(.aevis(12))
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, V2.gutter)
                .padding(.bottom, 30)
            }
        }
        .v2Page()
    }

    private func row(_ contact: Contact) -> some View {
        let already = existing.contains(contact.id)
        let checked = picked.contains(contact.id)
        return Button {
            guard !already else { return }
            if checked {
                picked.remove(contact.id)
                note = nil
            } else {
                guard picked.count < remaining else {
                    note = "最多还能再加 \(remaining) 个。"
                    return
                }
                note = nil
                picked.insert(contact.id)
            }
        } label: {
            HStack(spacing: 12) {
                AevisAvatar(size: 36,
                            seed: contact.persona.avatarSeed,
                            image: personaStore.avatar(for: contact.id))
                Text(contact.displayName)
                    .font(.aevis(15))
                    .foregroundStyle(already ? V2.dim(0.4) : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if already {
                    Text("已在群里")
                        .font(.aevis(11.5))
                        .foregroundStyle(V2.dim(0.35))
                } else {
                    ZStack {
                        Circle().fill(checked ? V2.accent : Color.clear)
                        Circle().strokeBorder(checked ? Color.clear : V2.dim(0.22), lineWidth: 1.4)
                        if checked {
                            Image(systemName: "checkmark")
                                .font(.aevis(10, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 21, height: 21)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
