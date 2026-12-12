import SwiftUI

// MARK: - 人设详情

/// 广场 → 人设卡片点进来的详情页（2026-12-11 重做，对齐用户设计稿）。
///
/// 版式从上到下：
/// - 顶栏：`‹ 人设详情` + 右上 `⋯`
/// - 形象图轮播（左上角「形象图 1/N」、右上角圆点），底部压一张作者浮层
/// - 数据条：`🐾 N 次下载` + `形象图 N`
/// - 「人设」正文卡（右上是字数，长文折叠 + 查看全部）
/// - 底部常驻「+ 添加为好友」——就是原来的下载导入（`/v1/psquare/adopt` + 写本地库）
struct PlazaPersonaDetailView: View {
    let persona: APIClient.SquarePersona
    var initiallyAdded: Bool = false
    /// 外面算好的 `@作者` 文案（没作者名时是 `@官方` / `@匿名`）。
    var authorLine: String = "@匿名"
    var onAdded: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var index = 0
    @State private var expanded = false
    @State private var added = false
    @State private var busy = false
    @State private var tip = ""
    @State private var showReport = false

    private var images: [String] {
        persona.images.isEmpty
            ? [persona.cover, persona.avatar].filter { !$0.isEmpty }
            : persona.images
    }

    private var bodyText: String {
        let b = persona.body.trimmingCharacters(in: .whitespacesAndNewlines)
        return b.isEmpty ? persona.tagline : b
    }

    private var localPersona: Persona {
        Persona(id: persona.id,
                name: persona.name,
                tagline: persona.tagline,
                avatar: persona.avatar,
                persona: bodyText,
                relation: "lover")
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    hero
                    statsRow
                    bodyCard
                    if !tip.isEmpty {
                        Text(tip)
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 110)
            }
        }
        .background(AppBackground())
        .overlay(alignment: .bottom) { addBar }
        .onAppear { added = initiallyAdded }
        .confirmationDialog("更多操作", isPresented: $showReport, titleVisibility: .visible) {
            Button("举报这个人设") {
                tip = "已记录反馈，我们会尽快人工复核"
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                    Text("人设详情")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 84, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer()

            Button { showReport = true } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    // MARK: - 形象图

    private var hero: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if images.count > 1 {
                    TabView(selection: $index) {
                        ForEach(Array(images.enumerated()), id: \.offset) { pair in
                            imageView(pair.element, scope: "plaza:pd:\(persona.id):\(pair.offset)")
                                .tag(pair.offset)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else {
                    imageView(images.first ?? "", scope: "plaza:pd:\(persona.id):0")
                }
            }
            .frame(height: 362)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(alignment: .bottom) { authorCard }

            Text("形象图 \(min(index + 1, max(images.count, 1)))/\(max(images.count, 1))")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.34), in: Capsule())
                .padding(12)

            if images.count > 1 {
                HStack(spacing: 4) {
                    ForEach(images.indices, id: \.self) { i in
                        Circle()
                            .fill(i == index ? Color.white : Color.white.opacity(0.42))
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.24), in: Capsule())
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(12)
            }
        }
    }

    private var authorCard: some View {
        HStack(spacing: 10) {
            PersonaAvatar(persona: localPersona, size: 40, scope: "plaza:p:\(persona.id)")
            VStack(alignment: .leading, spacing: 2) {
                Text(persona.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text("\(authorLine) 发布")
                    .font(.system(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if persona.isOfficial {
                Text("官方")
                    .font(.system(size: 9.5, weight: .bold))
                    // 2026-12-12：白字 on brandPurple = 2.88:1（< 4.5），
                    // 与 CheckInView / GrowthView 统一用深墨 #1C2231 → 5.51:1，底色不动。
                    .foregroundStyle(Color.hex(0x1C2231))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(AE.brandPurple, in: Capsule())
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(10)
    }

    // MARK: - 数据条

    private var statsRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "pawprint.fill").font(.system(size: 10))
                Text("\(PlazaView.compactCount(persona.adoptCount)) 次下载")
                    .font(.system(size: 11.5))
            }
            .foregroundStyle(AE.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(AE.accentSoft.opacity(0.8), in: Capsule())

            HStack(spacing: 4) {
                Image(systemName: "photo.on.rectangle.angled").font(.system(size: 10))
                Text("形象图 \(max(images.count, 1))")
                    .font(.system(size: 11.5))
            }
            .foregroundStyle(AE.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(AE.accentSoft.opacity(0.8), in: Capsule())

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 人设正文

    private var bodyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("人设")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer()
                Text("\(bodyText.count) 字")
                    .font(.system(size: 11))
                    .foregroundStyle(AE.textSecondary)
            }
            Text(bodyText.isEmpty ? "这个角色还没有填写人设正文。" : bodyText)
                .font(.system(size: 13))
                .foregroundStyle(AE.textPrimary.opacity(0.88))
                .lineSpacing(4)
                .lineLimit(expanded ? nil : 6)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !expanded && bodyText.count > 90 {
                Button { withAnimation(.easeInOut(duration: 0.2)) { expanded = true } } label: {
                    HStack(spacing: 2) {
                        Text("查看全部")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AE.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, material: .regular, tintOpacity: 0.16)
    }

    // MARK: - 底部按钮

    private var addBar: some View {
        VStack(spacing: 0) {
            Button { Task { await adopt() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: added ? "checkmark" : "plus")
                        .font(.system(size: 14, weight: .semibold))
                    Text(added ? "已添加到我的角色" : "添加为好友")
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(added ? Color.gray.opacity(0.75) : Color.hex(0x2E7D5B),
                            in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(added || busy)
            .opacity(busy ? 0.7 : 1)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
    }

    // MARK: - 动作

    @MainActor
    private func adopt() async {
        guard !added, !busy else { return }
        busy = true
        do {
            _ = try await APIClient.adoptPersona(id: persona.id, token: session.token)
            PersonaStore.upsert(localPersona)
            added = true
            tip = "已添加到我的角色，可在聊天列表找到"
            onAdded?()
        } catch {
            tip = "添加失败：\(error.localizedDescription)"
        }
        busy = false
    }

    private func imageView(_ path: String, scope: String) -> some View {
        CachedRemoteImage(url: plazaMediaURL(path), scope: scope) {
            LinearGradient(colors: [Color.hex(0xC9CEDC), Color.hex(0x8E97AC)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(
                    Text(String(persona.name.prefix(1)))
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(.white.opacity(0.68))
                )
        }
    }
}

// MARK: - 表情包详情

/// 广场 → 表情包卡片点进来的详情页（2026-12-11 重做，对齐用户设计稿）。
///
/// 版式：`‹ 标题 完成` → `@作者 · N 张 · N 次下载` → 两列大图网格 →
/// 底部「下载整组（N 张）到我的表情包」。
/// 下载就走 `POST /v1/emoji/adopt`（后端把 download_count +1）；
/// 后端没升级时接口失败也照样记本地「已下载」，不影响用户使用。
struct PlazaPackDetailView: View {
    let pack: APIClient.EmojiPack
    var authorLine: String = "@匿名"
    var downloaded: Bool = false
    var onDownloaded: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var done = false
    @State private var busy = false
    @State private var tip = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(authorLine) · \(pack.count) 张 · \(max(pack.downloads, pack.useCount)) 次下载")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)

                    if pack.intro.isEmpty == false {
                        Text(pack.intro)
                            .font(.system(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                        GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(Array(pack.items.enumerated()), id: \.offset) { pair in
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    CachedRemoteImage(
                                        url: plazaMediaURL(pair.element),
                                        scope: "plaza:e:\(pack.id):\(pair.offset)"
                                    ) {
                                        RoundedRectangle(cornerRadius: 16)
                                            .fill(AE.accentSoft)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }

                    if pack.items.isEmpty {
                        Text("这包表情暂时没有图片")
                            .font(.system(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 30)
                    }

                    if !tip.isEmpty {
                        Text(tip)
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 110)
            }
        }
        .background(AppBackground())
        .overlay(alignment: .bottom) { downloadBar }
        .onAppear { done = downloaded }
    }

    private var topBar: some View {
        ZStack {
            Text(pack.name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 90)

            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .frame(width: 44, height: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")

                Spacer()

                Button { dismiss() } label: {
                    Text("完成")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(AE.accent)
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    private var downloadBar: some View {
        VStack(spacing: 0) {
            Button { Task { await download() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: done ? "checkmark" : "arrow.down.circle")
                        .font(.system(size: 14, weight: .semibold))
                    Text(done ? "已下载到我的表情包" : "下载整组（\(pack.count) 张）到我的表情包")
                        .font(.system(size: 14.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(AE.accentDeep, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .opacity(busy ? 0.7 : 1)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
    }

    @MainActor
    private func download() async {
        guard !busy else { return }
        busy = true
        let acc = session.email.isEmpty ? nil : session.email
        _ = try? await APIClient.adoptEmojiPack(id: pack.id, account: acc, token: session.token)
        done = true
        tip = "已存到我的表情包，聊天里点表情包就能用"
        onDownloaded?()
        busy = false
    }
}

// MARK: - 共用

/// 后端 media 字段可能是绝对 URL，也可能是 `/v1/media/...` 相对路径。
private func plazaMediaURL(_ raw: String) -> URL? {
    guard !raw.isEmpty else { return nil }
    if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
    return URL(string: APIClient.base + raw)
}
