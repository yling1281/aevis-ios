import SwiftUI
import UIKit
import PhotosUI

/// 自己搓一个人设（2026-11-24；2.70 改为纯本地创建）。
///
/// 2.70：自家角色卡**纯本地创建**，这里**不投稿、不审核** —— 保存后只存在这台设备
/// （`PersonaStore` → `Documents/aevis-personas.json`）。云端广场仍保留，但只是可下载目录。
/// 2.71：本地人设只要三样 —— 名字、人设正文、本地头像；正文不限字数。
///
/// 2.80（2026-12-12 用户给截图重排）：主路径改回**朴素表单** ——
/// `取消 / 添加人设 / 添加` 顶栏 + 大圆头像（奶油底 + 品牌狗头 + 相机角标）+
/// `名字` + `人设`（无字数上限）+ `模型`（只读展示）+ `形象图`（三格虚线，本地存）。
/// 原来的「一整段话生成」降级成折叠项 `从一段话生成`，默认收起，不再挡在主路径前面。
struct PersonaCreateView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    /// 创建成功后回调（调用方据此刷新本地列表）。
    var onCreated: ((Persona) -> Void)? = nil

    @State private var name = ""
    /// 人设正文：**不限字数**，不截断、不显示 xx/N 计数器。
    @State private var personality = ""
    /// 本地头像：选完在 submit() 里存到 `Documents/Personas/<id>.jpg`，marker 写 local://。
    @State private var pickedAvatar: PhotosPickerItem?
    /// 已选头像的预览图（不选就显示品牌狗头）
    @State private var avatarPreview: UIImage?
    /// 形象图（最多 3 张，只落本机沙盒，不上传）
    @State private var shotItems: [PhotosPickerItem] = []
    @State private var shots: [UIImage] = []
    @State private var sending = false
    @State private var tip = ""
    /// 创作者客服链接：来自 `/v1/growth/config`，不写死；没下发就不显示按钮。
    @State private var creatorSupportURL = ""
    /// 当前默认模型展示名（只读；拿不到就退回「服务端默认模型」）
    @State private var modelLabel = ""

    // 2026-12-04：一整段话描述 → 后端解析。现在收进折叠区，默认收起。
    @State private var rawText = ""
    /// 解析模式：raw = 逐字保存原文，ai = 模型整理
    @State private var mode = "ai"
    @State private var parsing = false
    /// 解析出来的预览（nil = 还没解析成功）
    @State private var parsed: ParsedPersona? = nil
    /// 折叠区开关（默认收起）
    @State private var showCompose = false

    struct ParsedPersona: Equatable {
        var name: String
        var persona: String
    }

    /// 「添加」按钮可点条件：名字非空、不在保存中。
    private var canAdd: Bool {
        !sending && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 0) {
                topBar
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        avatarBlock
                        nameRow
                        personaField
                        modelRow
                        shotsBlock
                        composeSection
                        footerBlock
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .padding(.bottom, 30)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .glassSheetBackground()
        .onChange(of: pickedAvatar) { item in
            guard let item else { return }
            Task { await loadAvatar(item) }
        }
        .onChange(of: shotItems) { items in
            guard !items.isEmpty else { return }
            Task { await appendShots(items) }
        }
        .task {
            // 默认模型只读展示：优先吃本地缓存（同步、不卡首帧），没有就先写占位。
            if let list = ModelStatusCache.staleModels() {
                let label = list.models.first { $0.id == list.defaultID }?.label
                    ?? list.models.first?.label ?? ""
                modelLabel = label.isEmpty ? "服务端默认模型" : label
            } else {
                modelLabel = "服务端默认模型"
            }
            let cfg = await GrowthAPI.config(force: false)
            await MainActor.run { creatorSupportURL = cfg?.wechatWorkUrl ?? "" }
        }
    }

    // MARK: - 顶栏：取消 / 添加人设 / 添加

    private var topBar: some View {
        ZStack {
            Text("添加人设")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(AE.textPrimary)

            HStack {
                Button { dismiss() } label: {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundStyle(AE.textSecondary)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Button { Task { await submit() } } label: {
                    Text("添加")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(canAdd ? AE.accent : AE.textSecondary.opacity(0.45))
                        .frame(height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canAdd)
                .accessibilityLabel("添加人设")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
    }

    // MARK: - 头像（奶油底 + 品牌狗头 + 相机角标）

    private var avatarBlock: some View {
        VStack(spacing: 9) {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    Circle().fill(Color.hex(0xFFF6E0))
                    if let img = avatarPreview {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 104, height: 104)
                            .clipShape(Circle())
                    } else {
                        // 复用品牌狗头（官网 logo 重绘的矢量图），不另画一套
                        AevisMascotMark(size: 78)
                    }
                }
                .frame(width: 104, height: 104)
                .overlay(
                    Circle().strokeBorder(AE.textSecondary.opacity(0.10), lineWidth: 1)
                )

                PhotosPicker(selection: $pickedAvatar, matching: .images, photoLibrary: .shared()) {
                    ZStack {
                        Circle().fill(AE.accentDeep)
                        Image(systemName: "camera.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 28, height: 28)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择头像")
                .offset(x: -2, y: -2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    // MARK: - 名字

    private var nameRow: some View {
        HStack(spacing: 10) {
            AevisMascotMark(size: 20, tint: AE.textSecondary)
                .frame(width: 22)
            TextField("给他起个名字", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(AE.textPrimary)
                .submitLabel(.done)
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(stroke16)
    }

    // MARK: - 人设（不限字数）

    private var personaField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("人设")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.horizontal, 4)

            ZStack(alignment: .topLeading) {
                TextEditor(text: $personality)
                    .font(.system(size: 14))
                    .foregroundStyle(AE.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(minHeight: 170)
                    .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(stroke16)

                if personality.isEmpty {
                    // 中性引导：写的是「你」自己，不是别人的私密设定
                    Text("介绍一下你自己：称呼、性别、作息、喜欢什么、不喜欢什么……")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary.opacity(0.5))
                        .lineSpacing(3)
                        .padding(.horizontal, 15)
                        .padding(.top, 16)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: - 模型（只读）

    private var modelRow: some View {
        Button {
            tip = "模型先跟着账号默认走；建好后可以在聊天页右上角单独换。"
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "cpu")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 22, alignment: .center)
                Text("模型")
                    .font(.system(size: 15))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Text(modelLabel.isEmpty ? "服务端默认模型" : modelLabel)
                    .font(.system(size: 13.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(stroke16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("模型，当前\(modelLabel)")
    }

    // MARK: - 形象图（三格虚线，本地存）

    private var shotsBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("形象图")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 8)
                Text("最多 3 张，只存本机")
                    .font(.system(size: 11))
                    .foregroundStyle(AE.textSecondary.opacity(0.8))
            }
            .padding(.horizontal, 4)

            HStack(spacing: 12) {
                ForEach(shots.indices, id: \.self) { idx in
                    shotThumb(shots[idx], index: idx)
                }
                if shots.count < 3 {
                    addShotCell
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func shotThumb(_ img: UIImage, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button {
                guard shots.indices.contains(index) else { return }
                shots.remove(at: index)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white, Color.black.opacity(0.45))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除这张形象图")
            .offset(x: 6, y: -6)
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
    }

    private var addShotCell: some View {
        PhotosPicker(selection: $shotItems, maxSelectionCount: 3,
                     matching: .images, photoLibrary: .shared()) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        AE.textSecondary.opacity(0.42),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
                VStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                    Text("添加")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(AE.textSecondary)
            }
            .frame(width: 96, height: 96)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加形象图")
    }

    // MARK: - 从一段话生成（折叠，默认收起）

    private var composeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showCompose.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.accent)
                    Text("从一段话生成")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(AE.textSecondary)
                    Image(systemName: showCompose ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AE.textSecondary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showCompose {
                composeBlock
            }
        }
        .padding(.top, 4)
    }

    // MARK: - 底部说明

    private var footerBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("只保存到这台设备，不会上传服务器，也不会出现在任何广场。")
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !creatorSupportURL.isEmpty {
                Button {
                    guard let u = URL(string: creatorSupportURL),
                          UIApplication.shared.canOpenURL(u) else { return }
                    UIApplication.shared.open(u, options: [:], completionHandler: nil)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.square.fill.and.at.rectangle")
                            .font(.system(size: 13))
                        Text("创作者客服（企业微信）")
                            .font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(AE.accent)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(AE.accentSoft,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if !tip.isEmpty {
                Text(tip)
                    .font(.system(size: 12))
                    .foregroundStyle(AE.brandPurple)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 16 圆角细描边（名字 / 人设 / 模型 / 形象图统一）
    private var stroke16: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(AE.textSecondary.opacity(0.10), lineWidth: 0.6)
    }

    // MARK: - 本地图片读写

    @MainActor
    private func loadAvatar(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let img = UIImage(data: data) else { return }
        avatarPreview = img
    }

    @MainActor
    private func appendShots(_ items: [PhotosPickerItem]) async {
        var loaded: [UIImage] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let img = UIImage(data: data) else { continue }
            loaded.append(img)
        }
        shots = Array((shots + loaded).prefix(3))
        shotItems = []
    }

    /// 形象图落盘：`Documents/PersonaShots/<personaID>/shot1.jpg…`（App 沙盒内，卸载即清）。
    /// 文件名登记在 `UserDefaults["aevisPersonaShots"]`（pid → [文件名]），
    /// 之后任何页面（聊天页 / 角色设置）都能按 pid 取回，不必改 `Persona` 模型。
    private func saveShots(_ images: [UIImage], personaID: String) {
        guard !images.isEmpty else { return }
        let dir = Self.shotsDir(personaID: personaID)
        var names: [String] = []
        for (i, img) in images.prefix(3).enumerated() {
            guard let jpg = Self.downscaled(img, maxSide: 1280)
                .jpegData(compressionQuality: 0.85) else { continue }
            let file = "shot\(i + 1).jpg"
            do {
                try jpg.write(to: dir.appendingPathComponent(file), options: .atomic)
                names.append(file)
            } catch {
                NSLog("[PersonaCreateView] shot save failed: \(error)")
            }
        }
        guard !names.isEmpty else { return }
        var registry = Self.shotRegistry()
        registry[personaID] = names
        if let data = try? JSONSerialization.data(withJSONObject: registry),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: "aevisPersonaShots")
        }
    }

    static func shotsDir(personaID: String) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PersonaShots", isDirectory: true)
            .appendingPathComponent(personaID, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func shotRegistry() -> [String: [String]] {
        guard let raw = UserDefaults.standard.string(forKey: "aevisPersonaShots"),
              let data = raw.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return dict
    }

    /// 长边压到 maxSide 以内（头像 640 / 形象图 1280），避免原图几十 MB 塞沙盒。
    private static func downscaled(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let w = img.size.width, h = img.size.height
        guard w > 0, h > 0 else { return img }
        let scale = min(1, maxSide / max(w, h))
        guard scale < 1 else { return img }
        let size = CGSize(width: floor(w * scale), height: floor(h * scale))
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // MARK: - 保存

    @MainActor
    private func submit() async {
        guard !sending else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { tip = "先给他起个名字"; return }
        sending = true
        tip = ""
        // 2.70/2.71：纯本地创建，不发任何网络请求。
        let pid = PersonaStore.newID()
        // 头像只存本机（已压到 640），字符串 marker 是 local://<pid>，不会当远程 URL 请求。
        var avatarPath = ""
        if let img = avatarPreview {
            avatarPath = LocalAvatarStore.save(Self.downscaled(img, maxSide: 640),
                                               personaID: pid) ?? ""
        }
        // 形象图同样只落本机，不上传。
        saveShots(shots, personaID: pid)
        let p = Persona(
            id: pid,
            name: n,
            avatar: avatarPath,
            persona: personality,   // 正文原样保存，不截断、不设字数上限
            relation: "lover"
        )
        PersonaStore.add(p)
        sending = false
        onCreated?(p)
        tip = "已保存到本机，回到聊天列表就能看到她"
        try? await Task.sleep(nanoseconds: 400_000_000)
        dismiss()
    }
}

// MARK: - 一整段话生成人设（2026-12-04，2.80 收进折叠区）

extension PersonaCreateView {

    /// 折叠区内容：一个大文本框 + 一个「生成人设」按钮。
    @ViewBuilder
    var composeBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("用你自己的话，把她写成一个人")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text("她叫什么、多大、做什么、性格怎么样、怎么说话…想到什么写什么")
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            // 模式开关：我自己写好了（原文保存） / 帮我整理一下（默认）
            HStack(spacing: 8) {
                modeChip("ai", "帮我整理一下")
                modeChip("raw", "我自己写好了")
                Spacer(minLength: 0)
            }

            ZStack(alignment: .topLeading) {
                if rawText.isEmpty {
                    Text("她叫什么、多大、做什么、性格怎么样、怎么说话…想到什么写什么")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary.opacity(0.6))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $rawText)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 168)          // ≈ 8 行
                    .padding(4)
            }
            .background(AE.textSecondary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            // 2.71：正文不再显示字数上限，也不做截断；写多长都照存。

            Button { Task { await parse() } } label: {
                HStack(spacing: 8) {
                    if parsing { LoadingDots() }
                    Text(parsing ? "正在读你写的话…" : "生成人设")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? AE.accent.opacity(0.35) : AE.accentDeep,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(parsing || rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let p = parsed { previewCard(p) }
        }
    }

    /// 预览卡：头像占位 + 名字 + 前两行人设，底下两个按钮。
    @ViewBuilder
    func previewCard(_ p: ParsedPersona) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Circle()
                    .fill(AE.accent.opacity(0.15))
                    .frame(width: 44, height: 44)
                    .overlay(
                        Text(String(p.name.prefix(1)))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(AE.accent)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name.isEmpty ? "（没读到名字）" : p.name)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                }
                Spacer(minLength: 0)
            }
            if !p.persona.isEmpty {
                Text(p.persona)
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(2)          // 只看前两行，细节在主表单里改
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    // 「再改改」= 回到文本框，保留原文
                    withAnimation(.easeInOut(duration: 0.18)) { parsed = nil }
                } label: {
                    Text("再改改")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(AE.textSecondary.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    // 「就按这个填」= 把解析结果灌进主表单（名字 / 人设），收起折叠区
                    name = p.name
                    personality = p.persona
                    parsed = nil
                    withAnimation(.easeInOut(duration: 0.18)) { showCompose = false }
                } label: {
                    Text("就按这个填")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(AE.accentDeep,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 两个模式切换片
    @ViewBuilder
    func modeChip(_ value: String, _ label: String) -> some View {
        let on = mode == value
        Button { mode = value } label: {
            Text(label)
                .font(.system(size: 12, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? .white : AE.textSecondary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(on ? AE.accent : AE.textSecondary.opacity(0.10),
                            in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 调 `POST /v1/persona/parse`。
    ///
    /// 失败（含 422「没读懂」）**不清空输入**，只把服务端 msg 显示出来 —— 用户写了一百字
    /// 被清空是最糟的体验。
    func parse() async {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !parsing else { return }
        parsing = true
        defer { parsing = false }
        do {
            parsed = try await APIClient.personaParse(token: session.token, text: text, mode: mode)
        } catch {
            tip = error.localizedDescription
        }
    }
}

/// 自绘的三点加载态（用户明确不要系统菊花）。
struct LoadingDots: View {
    @State private var phase = 0

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Color.white.opacity(phase == i ? 1 : 0.45))
                    .frame(width: 5, height: 5)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}

extension APIClient {

    /// 一整段话 → 结构化人设（`POST /v1/persona/parse`，body `{"text": "…"}`）。
    ///
    /// 响应字段容错解析：`data` 里取 `name` 和 `persona`（也接受 `personality`、
    /// `description`）；后端若回一句话标签直接忽略，本地人设不存这个字段。
    /// 拿不到名字就抛错让界面提示「没读懂」，绝不自己编一个人名出来。
    static func personaParse(
        token: String?, text: String, mode: String = "ai"
    ) async throws -> PersonaCreateView.ParsedPersona {
        let json = try await request(
            "/v1/persona/parse", method: "POST",
            body: ["text": text, "mode": mode], token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        let name = ((d["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 2026-12-04 后端实测：`persona` 是正文；简介字段忽略，本地不用。
        // 保留 `summary`/`personality` 回退只是防后端改名，不是主路径。
        let persona = (d["persona"] as? String) ?? (d["personality"] as? String) ?? ""
        guard !name.isEmpty else {
            throw APIError.decode("没读懂，再具体一点或多写两句")
        }
        return PersonaCreateView.ParsedPersona(name: name, persona: persona)
    }
}
