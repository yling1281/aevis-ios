import SwiftUI
import UIKit
import PhotosUI

/// 表情包（主页「服务」宫格入口）。
///
/// 真实接口（`srv_edit/aevis_wxbot.py`）：
///   · `GET  /v1/emoji/list`                 → `data.rows[]`：id / name / intro / cover_url /
///                                             use_count / download_count / created_at / author /
///                                             is_official / items[]（URL 数组）
///                                             —— 后端**只回 published**，最多 100 条，
///                                             没有 sort/q/page 参数，所以「热门 / 最新 / 搜索」
///                                             都在客户端做（热门=use_count，最新=created_at）。
///   · `GET  /v1/emoji/pack/<id>`            → 整组明细（要登录）：name / intro / cover /
///                                             count / downloads / items[{url,name,animated}]
///   · `POST /v1/emoji/pack/<id>/download`   → 同上 + 24h 判重计数（要登录）
///   · `POST /v1/emoji/publish`              → 要登录；body `{name,intro,items:[URL…],cover_url}`
///                                             （items 是**已上传的图 URL**，不是 base64）
///   · `POST /v1/media`                      → 图片先 base64 传这里拿路径（`APIClient.uploadImage`）
///
/// 下载到本地：把整组图真正写进 `Documents/AevisStickers/<packId>/`（`pack.json` + `NN.img`），
/// 所以「已保存」是本机可验证的状态，不是一句假文案。
struct EmojiPackView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var packs: [APIClient.EmojiPack] = []
    @State private var loading = true
    @State private var errorText = ""
    @State private var query = ""
    @State private var sort = 0                 // 0 热门 / 1 最新
    @State private var detail: APIClient.EmojiPack? = nil
    @State private var showPublish = false
    @State private var toast = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar

            SegmentedTabs(tabs: ["热门", "最新"], selected: $sort, height: 40, fontSize: 13)
                .padding(.horizontal, 16)
                .padding(.top, 10)

            searchField
                .padding(.horizontal, 16)
                .padding(.top, 10)

            if !errorText.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.warm)
                    Text(errorText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { Task { await load() } } label: {
                        Text("重试").font(.system(size: 11, weight: .semibold)).foregroundStyle(AE.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            content
        }
        // 2026-12-12：这页是 push 出来的二级页，NavigationStack 的 destination
        // 有不透明宿主，根层 AppBackgroundHost 那张图透不上来 → 自己垫一张
        // （用户原话：「表情包那里你也没有做，背景表情包没有」）。
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .overlay(alignment: .bottom) { toastBar }
        .task { await load() }
        // 2026-12-12 转场统一（进页面从右往左）：表情包详情会停留、能整组下载，
        // 属于「页面」不是「面板」——原来从下往上全屏（fullScreenCover）改成 push（从右往左），
        // 和本页自身（HomeView push 进来）方向一致。
        .navigationDestination(isPresented: Binding(
            get: { detail != nil },
            set: { if !$0 { detail = nil } }
        )) {
            if let pack = detail {
                EmojiPackDetailPage(pack: pack) {
                    showToast("已保存到本机")
                }
                .environmentObject(session)
            }
        }
        .sheet(isPresented: $showPublish) {
            EmojiPublishSheet { text in
                showToast(text)
                Task { await load() }
            }
            .environmentObject(session)
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 2) {
            Button { dismiss() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                    Text("表情包")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer(minLength: 0)

            Button { showPublish = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 14, weight: .medium))
                    Text("上传")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(AE.accent)
                .frame(minWidth: 56, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上传表情包")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(AE.textSecondary)
            TextField("搜索表情包名称 / 简介 / 作者", text: $query)
                .font(.system(size: 13.5))
                .foregroundStyle(AE.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 列表

    @ViewBuilder
    private var content: some View {
        if loading {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在加载表情包…")
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if shown.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 26))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
                Text(emptyText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                          spacing: 14) {
                    ForEach(shown) { pack in
                        packCard(pack)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
        }
    }

    private var emptyText: String {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "没有搜到「\(query)」相关的表情包"
        }
        return "表情包广场还没有已上架的表情包"
    }

    private func packCard(_ pack: APIClient.EmojiPack) -> some View {
        Button { detail = pack } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        CachedRemoteImage(url: APIClient.mediaURL(coverPath(pack)),
                                          scope: "emoji:grid:\(pack.id)") {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(AE.accentSoft)
                                .overlay(
                                    Text(String(pack.name.prefix(1)))
                                        .font(.system(size: 22, weight: .bold))
                                        .foregroundStyle(AE.textSecondary)
                                )
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text(pack.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)

                Text("\(pack.count) 张 · \(authorText(pack))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    private func coverPath(_ pack: APIClient.EmojiPack) -> String {
        if !pack.cover.isEmpty { return pack.cover }
        return pack.items.first ?? ""
    }

    private func authorText(_ pack: APIClient.EmojiPack) -> String {
        let a = pack.author.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "@匿名" : "@" + a
    }

    private var toastBar: some View {
        Group {
            if !toast.isEmpty {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(AE.accentDeep.opacity(0.92), in: Capsule())
                    .padding(.bottom, 18)
            }
        }
    }

    private var shown: [APIClient.EmojiPack] {
        var list = packs
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.name.lowercased().contains(q)
                    || $0.intro.lowercased().contains(q)
                    || $0.author.lowercased().contains(q)
            }
        }
        if sort == 1 {
            list.sort { $0.createdAt > $1.createdAt }
        } else {
            list.sort { $0.useCount > $1.useCount }
        }
        return list
    }

    // MARK: - 数据

    @MainActor
    private func load() async {
        // 先上硬缓存，别让用户对着转圈
        if packs.isEmpty {
            packs = APIClient.cachedJSON(.emojiPacks).map(APIClient.parseEmojiPacks) ?? []
        }
        loading = packs.isEmpty
        errorText = ""
        do {
            // 直接打接口而不是 `emojiPacks()`：那个带 30 分钟硬缓存，刚上传完会看不到新包
            let json = try await APIClient.request("/v1/emoji/list", token: session.token)
            packs = APIClient.parseEmojiPacks(json)
            if packs.isEmpty { errorText = "服务端暂时没有已上架的表情包" }
        } catch {
            if packs.isEmpty {
                packs = APIClient.cachedJSON(.emojiPacks).map(APIClient.parseEmojiPacks) ?? []
            }
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            errorText = text.isEmpty ? "表情包加载失败，稍后再试" : text
        }
        loading = false
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await MainActor.run { withAnimation { toast = "" } }
        }
    }
}

// MARK: - 详情

private struct EmojiPackDetailPage: View {
    let pack: APIClient.EmojiPack
    var onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var name = ""
    @State private var intro = ""
    @State private var author = ""
    @State private var downloads = 0
    @State private var urls: [String] = []
    @State private var loadingList = false
    @State private var listError = ""
    @State private var saving = false
    @State private var saved = false
    @State private var localCount = 0
    @State private var tip = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(authorText) · \(urls.count) 张 · \(downloads) 次下载")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)

                    if !intro.isEmpty {
                        Text(intro)
                            .font(.system(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !listError.isEmpty {
                        Text(listError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.warm)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if loadingList && urls.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text("正在读取整组…")
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                    } else if urls.isEmpty {
                        Text("这包表情暂时没有图片")
                            .font(.system(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 30)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                            GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(Array(urls.enumerated()), id: \.offset) { pair in
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        CachedRemoteImage(url: APIClient.mediaURL(pair.element),
                                                          scope: "emoji:\(pack.id):\(pair.offset)") {
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .fill(AE.accentSoft)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                        }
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
                .padding(.bottom, 120)
            }
        }
        .background(AppBackground())
        // 2026-12-12：本页改成 push 进来的，自带顶部返回栏 —— 藏掉系统导航栏
        // （不然会和自带 topBar 叠成两条），并把胶囊 Dock 收起来。
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .overlay(alignment: .bottom) { downloadBar }
        .task { await prepare() }
    }

    private var authorText: String {
        let a = author.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "表情包" : "@" + a
    }

    private var topBar: some View {
        ZStack {
            Text(name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 80)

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

    private var saveTitle: String {
        if saving { return "正在保存到本机…" }
        if saved {
            return localCount > 0 ? "已保存（\(localCount) 张）" : "已保存"
        }
        return "下载到本地（\(urls.count) 张）"
    }

    private var downloadBar: some View {
        Button { Task { await saveToDevice() } } label: {
            HStack(spacing: 6) {
                if saving {
                    ProgressView().controlSize(.mini).tint(.white)
                } else {
                    Image(systemName: saved ? "checkmark" : "arrow.down.circle")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(saveTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(AE.accentDeep, in: Capsule())
            .opacity(saving ? 0.7 : 1)
        }
        .buttonStyle(.plain)
        .disabled(saving || urls.isEmpty)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
    }

    @MainActor
    private func prepare() async {
        name = pack.name
        intro = pack.intro
        author = pack.author
        downloads = max(pack.downloads, pack.useCount)
        urls = pack.items
        saved = EmojiLocalStore.isSaved(pack.id)
        localCount = EmojiLocalStore.localFiles(pack.id).count
        if urls.isEmpty { loadingList = true }

        guard let token = session.token, !token.isEmpty else {
            loadingList = false
            listError = "未登录：下面只显示列表里的封面，登录后才能看整组、下载到本机"
            return
        }
        do {
            let json = try await APIClient.request(
                "/v1/emoji/pack/\(pack.id)", token: token)
            apply(json)
        } catch {
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            listError = text.isEmpty ? "整组明细读取失败" : text
        }
        loadingList = false
    }

    @MainActor
    private func saveToDevice() async {
        guard !saving else { return }
        guard let token = session.token, !token.isEmpty else {
            tip = "登录后才能下载到本机"
            return
        }
        saving = true
        defer { saving = false }

        // 先登记下载（后端 24h 判重，重复点不会把计数刷爆），成功顺带拿到绝对 URL
        do {
            let json = try await APIClient.request(
                "/v1/emoji/pack/\(pack.id)/download", method: "POST",
                body: [:], token: token)
            apply(json)
        } catch {
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            tip = "登记下载失败：\(text.isEmpty ? "稍后再试" : text)"
            return
        }

        let result = await EmojiLocalStore.save(
            packID: pack.id, name: name, intro: intro, items: urls)
        if result.total == 0 {
            tip = "这包没有可保存的图"
            return
        }
        saved = true
        localCount = EmojiLocalStore.localFiles(pack.id).count
        if result.ok == result.total {
            tip = "已保存 \(result.ok) 张到本机（Documents/AevisStickers/\(pack.id)）"
        } else if result.ok == 0 {
            tip = "一张都没存下来，检查网络后重试"
        } else {
            tip = "\(result.total) 张里存下了 \(result.ok) 张，剩下的可以再点一次"
        }
        onSaved()
    }

    @MainActor
    private func apply(_ json: [String: Any]) {
        let d = (json["data"] as? [String: Any]) ?? json
        if let n = d["name"] as? String, !n.isEmpty { name = n }
        if let i = d["intro"] as? String { intro = i }
        if let a = d["author"] as? String { author = a }
        if let n = d["downloads"] as? NSNumber { downloads = n.intValue }
        if let rows = d["items"] as? [[String: Any]] {
            let list = rows.compactMap { $0["url"] as? String }.filter { !$0.isEmpty }
            if !list.isEmpty { urls = list }
        }
    }
}

// MARK: - 上传（本地导入）

private struct EmojiPublishSheet: View {
    var onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var name = ""
    @State private var intro = ""
    @State private var picked: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var loading = false
    @State private var sending = false
    @State private var errorText = ""
    @State private var statusText = ""

    private let maxPhotos = 20

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("选图后上传到服务器，提交后要人工审核，通过后别人才能在广场里看到。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    field("表情包名称", text: $name, placeholder: "例如：墨墨的日常")
                    field("简介（可选）", text: $intro, placeholder: "一句话介绍这包表情")

                    PhotosPicker(selection: $picked,
                                 maxSelectionCount: maxPhotos,
                                 matching: .images,
                                 photoLibrary: .shared()) {
                        HStack(spacing: 8) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 14, weight: .medium))
                            Text(images.isEmpty ? "选择图片（最多 \(maxPhotos) 张）" : "已选 \(images.count) 张，点此重选")
                                .font(.system(size: 13.5, weight: .medium))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(AE.accent)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if loading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text("正在读取图片…")
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                        }
                    }

                    if !images.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                                  spacing: 8) {
                            ForEach(Array(images.enumerated()), id: \.offset) { pair in
                                Image(uiImage: pair.element)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(height: 68)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }

                    if !statusText.isEmpty {
                        Text(statusText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !errorText.isEmpty {
                        Text(errorText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.warm)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button { Task { await publish() } } label: {
                        HStack(spacing: 6) {
                            if sending { ProgressView().controlSize(.mini).tint(.white) }
                            Text(sending ? "正在上传…" : "提交审核")
                                .font(.system(size: 14.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(AE.accentDeep, in: Capsule())
                        .opacity(canSend ? 1 : 0.45)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                }
                .padding(16)
            }
            .background(Color.clear)
            .navigationTitle("上传表情包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .glassSheetBackground()
        .onChange(of: picked) { _ in
            Task { await loadPicked() }
        }
    }

    private var canSend: Bool {
        !sending && !loading && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !images.isEmpty
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
            TextField(placeholder, text: text)
                .font(.system(size: 13.5))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    @MainActor
    private func loadPicked() async {
        guard !picked.isEmpty else {
            images = []
            return
        }
        loading = true
        errorText = ""
        var out: [UIImage] = []
        for item in picked.prefix(maxPhotos) {
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = UIImage(data: data) {
                out.append(img)
            }
        }
        images = out
        loading = false
        if out.isEmpty { errorText = "选中的图片都读不出来，换几张试试" }
    }

    @MainActor
    private func publish() async {
        guard let token = session.token, !token.isEmpty else {
            errorText = "请先登录再上传"
            return
        }
        let packName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !packName.isEmpty else {
            errorText = "请先填表情包名称"
            return
        }
        guard !images.isEmpty else {
            errorText = "至少选一张图片"
            return
        }
        sending = true
        errorText = ""
        defer { sending = false }

        var paths: [String] = []
        for (idx, img) in images.enumerated() {
            statusText = "正在上传第 \(idx + 1)/\(images.count) 张…"
            guard let jpg = EmojiPublishSheet.compressed(img) else { continue }
            do {
                let path = try await APIClient.uploadImage(
                    token: token, data: jpg, filename: "emoji.jpg")
                paths.append(path)
            } catch {
                let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                errorText = "第 \(idx + 1) 张上传失败：\(text.isEmpty ? "稍后再试" : text)"
            }
        }
        guard !paths.isEmpty else {
            statusText = ""
            if errorText.isEmpty { errorText = "图片都没传上去，检查网络后重试" }
            return
        }

        statusText = "正在提交审核…"
        var payload: [String: Any] = ["name": packName, "items": paths]
        let trimmedIntro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIntro.isEmpty { payload["intro"] = trimmedIntro }
        if let first = paths.first { payload["cover_url"] = first }

        do {
            let json = try await APIClient.request(
                "/v1/emoji/publish", method: "POST", body: payload, token: token)
            let d = (json["data"] as? [String: Any]) ?? json
            let packID = (d["id"] as? String) ?? "local-\(Int(Date().timeIntervalSince1970))"
            _ = EmojiLocalStore.saveLocalCopies(
                packID: packID, name: packName, intro: trimmedIntro, images: images)
            let msg = (json["msg"] as? String) ?? ""
            onDone(msg.isEmpty ? "已提交，审核通过后就能用" : msg)
            dismiss()
        } catch {
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            errorText = text.isEmpty ? "提交失败，稍后再试" : text
            statusText = ""
        }
    }

    /// 长边压到 720，再按质量降档直到 ≤ 2MB（后端单张上限口径）。
    private static func compressed(_ img: UIImage) -> Data? {
        let longest = max(img.size.width, img.size.height)
        var target = img
        if longest > 720, longest > 0 {
            let k = 720 / longest
            let size = CGSize(width: img.size.width * k, height: img.size.height * k)
            let fmt = UIGraphicsImageRendererFormat.default()
            fmt.scale = 1
            target = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
                img.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        for quality in [0.85, 0.7, 0.55, 0.4] as [CGFloat] {
            if let data = target.jpegData(compressionQuality: quality), data.count <= 2 * 1024 * 1024 {
                return data
            }
        }
        return target.jpegData(compressionQuality: 0.3)
    }
}

// MARK: - 本地存储（Documents/AevisStickers/<packId>/）

private enum EmojiLocalStore {
    static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("AevisStickers", isDirectory: true)
    }

    static func dir(_ packID: String) -> URL {
        let safe = packID.replacingOccurrences(of: "/", with: "_")
        return root.appendingPathComponent(safe, isDirectory: true)
    }

    /// 有 pack.json 才算「已保存」（可验证，不是凭感觉）。
    static func isSaved(_ packID: String) -> Bool {
        let meta = dir(packID).appendingPathComponent("pack.json")
        return FileManager.default.fileExists(atPath: meta.path)
    }

    /// 本机已保存的这套表情的图片文件（`NN.img`，按序号）。
    static func localFiles(_ packID: String) -> [URL] {
        guard let list = try? FileManager.default.contentsOfDirectory(
            at: dir(packID), includingPropertiesForKeys: nil) else { return [] }
        return list.filter { $0.pathExtension.lowercased() == "img" }.sorted { $0.path > $1.path }
    }

    @discardableResult
    static func save(packID: String, name: String, intro: String,
                     items: [String]) async -> (ok: Int, total: Int) {
        let folder = dir(packID)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var ok = 0
        var index: [[String: String]] = []
        for (idx, raw) in items.enumerated() {
            guard let url = APIClient.mediaURL(raw) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            guard let (data, _) = try? await APIClient.mediaSession(for: url).data(for: req),
                  !data.isEmpty else { continue }
            let file = String(format: "%02d.img", idx)
            let path = folder.appendingPathComponent(file)
            if (try? data.write(to: path, options: .atomic)) != nil {
                ok += 1
                index.append(["file": file, "url": raw])
            }
        }
        let meta: [String: Any] = [
            "id": packID,
            "name": name,
            "intro": intro,
            "savedAt": Date().timeIntervalSince1970,
            "items": index
        ]
        if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("pack.json"), options: .atomic)
        }
        return (ok, items.count)
    }

    /// 自己上传的那组：本机留一份原图副本（换网也能在本地看到自己传了什么）。
    @discardableResult
    static func saveLocalCopies(packID: String, name: String, intro: String,
                                images: [UIImage]) -> Int {
        let folder = dir(packID)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var index: [[String: String]] = []
        for (idx, img) in images.enumerated() {
            guard let data = img.jpegData(compressionQuality: 0.82) else { continue }
            let file = String(format: "%02d.img", idx)
            if (try? data.write(to: folder.appendingPathComponent(file), options: .atomic)) != nil {
                index.append(["file": file, "url": ""])
            }
        }
        let meta: [String: Any] = [
            "id": packID, "name": name, "intro": intro,
            "savedAt": Date().timeIntervalSince1970, "items": index, "mine": true
        ]
        if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("pack.json"), options: .atomic)
        }
        return index.count
    }
}
