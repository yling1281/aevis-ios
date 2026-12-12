import SwiftUI
import Combine
import UIKit
import PhotosUI

/// 表情包（主页「服务」宫格入口）—— **本机已下载的表情包**。
///
/// 2026-12-13 用户原话：「表情包它是本地下载，查看你本地下载的那个…不要什么热门最近，
/// 它是查看你本地下载多少」。所以这页只做一件事：**列出本机真正落盘的表情包**。
///
///   · 数据源 = `Documents/AevisStickers/<packId>/`（`pack.json` + `NN.img`，见 `EmojiLocalStore`）；
///   · 顶部只有标题 + 一行统计「本机已下载 N 套 · 共 M 张」——
///     原来的「热门 / 最新」排序胶囊、搜索框、云端三列广场列表**全部删掉**；
///   · 云端退成右上角一个入口「去广场找」（打开 `PlazaView(initialTab: 1)` 的表情包 tab）；
///   · 空状态 = 品牌猫头 +「还没有下载表情包」+「去广场找」按钮；
///   · 下载 / 删除后 `EmojiLocalLibrary.reload()` → `@Published` 触发重绘，统计数字立刻变。
///
/// 一个必须说清的边界：广场的「下载整组」（`PlazaDetailViews.swift` 的 `PlazaPackDetailView`）
/// **只在 UserDefaults `aevis.plaza.downloadedPacks` 里记了个 id，没有把图写到磁盘**。
/// 那条链路不在本页的改动范围里，但用户会以为「我明明下过」——所以只登记未落盘的包也列出来，
/// 卡片上标「未存本机」，点进去是云端详情页（`EmojiPackDetailPage`），下载一次才真落盘。
/// 统计里的「共 M 张」**只数本机 `.img` 文件**，绝不用云端条数冒充。
struct EmojiPackView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    /// 本机库：`ObservableObject` + `@Published packs`，下载 / 删除后统计自动刷新。
    @StateObject private var library = EmojiLocalLibrary.shared

    /// 本机包看本机图；只登记未落盘的包走云端详情（点一次就落盘）
    @State private var localDetail: LocalEmojiPack? = nil
    @State private var cloudDetail: APIClient.EmojiPack? = nil
    @State private var showPlaza = false
    @State private var showPublish = false
    @State private var toast = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        VStack(spacing: 0) {
            topBar
            statsLine
            content
        }
        // 2026-12-12：这页是 push 出来的二级页，NavigationStack 的 destination
        // 有不透明宿主，根层 AppBackgroundHost 那张图透不上来 → 自己垫一张
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .overlay(alignment: .bottom) { toastBar }
        .onAppear { library.reload() }
        .onChange(of: showPlaza) { shown in
            // 广场里可能刚下了一套：关掉就把本机目录重扫一遍
            if !shown { library.reload() }
        }
        // 2026-12-12 转场统一（进页面从右往左）：详情是「页面」不是「面板」，用 push。
        .navigationDestination(isPresented: Binding(
            get: { localDetail != nil },
            set: { if !$0 { localDetail = nil } }
        )) {
            if let pack = localDetail {
                LocalPackPage(pack: pack)
                    .environmentObject(session)
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { cloudDetail != nil },
            set: { if !$0 { cloudDetail = nil } }
        )) {
            if let pack = cloudDetail {
                EmojiPackDetailPage(pack: pack) {
                    // 下载成功：重扫本机 → 「本机已下载 N 套 · 共 M 张」立刻变
                    library.reload()
                    showToast("已存到本机")
                }
                .environmentObject(session)
            }
        }
        .sheet(isPresented: $showPlaza) {
            PlazaView(initialTab: 1)
                .environmentObject(session)
        }
        .sheet(isPresented: $showPublish) {
            EmojiPublishSheet { text in
                library.reload()
                showToast(text)
            }
            .environmentObject(session)
        }
    }

    // MARK: - 顶栏（只有标题 + 「去广场找」）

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

            // 云端广场的唯一入口：只留这一个按钮，彻底不做「热门 / 最新」列表
            Button { showPlaza = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 13, weight: .medium))
                    Text("去广场找")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(AE.accent)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("去广场找表情包")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    /// 一行统计：套数 = 本机目录里带 `pack.json` 的包，张数 = 本机 `.img` 文件总数。
    /// 「只登记未落盘」的那几套单独算，绝不并进「本机已下载」。
    private var statsLine: some View {
        HStack(spacing: 6) {
            Text(statsText)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 2)
    }

    private var statsText: String {
        let base = "本机已下载 \(library.localPackCount) 套 · 共 \(library.imageCount) 张"
        return library.pendingCount > 0 ? base + " · \(library.pendingCount) 套未存本机" : base
    }

    // MARK: - 本机列表

    @ViewBuilder
    private var content: some View {
        if library.packs.isEmpty {
            emptyState
        } else {
            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(library.packs) { pack in
                        packCard(pack)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                // 上传入口降级成页脚一行小字（顶栏只留「去广场找」）：
                // 这个能力在广场 tab 里也提示「请到创作者端」，端内保留一次入口，别把功能删掉。
                Button { showPublish = true } label: {
                    Text("上传一套到广场")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
                .padding(.bottom, 40)
            }
        }
    }

    /// 空状态：品牌猫头 + 一句人话 + 「去广场找」
    private var emptyState: some View {
        VStack(spacing: 14) {
            AevisMascotMark(pose: .sleep, size: 96)
                .opacity(0.92)
            Text("还没有下载表情包")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text("在广场挑一套，点「下载整组」就会真正存到本机，之后在这里直接看。")
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 40)
            Button { showPlaza = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 13, weight: .semibold))
                    Text("去广场找")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .frame(height: 44)
                .background(AE.accentDeep, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func packCard(_ pack: LocalEmojiPack) -> some View {
        Button {
            // 本机有图 → 本机浏览器；只登记未落盘 → 云端详情（下载后才算「本机已下载」）
            if pack.isLocal { localDetail = pack } else { cloudDetail = pack.cloud }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { thumb(pack) }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if !pack.isLocal {
                            Text("未存本机")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(AE.accentDeep.opacity(0.75), in: Capsule())
                                .padding(5)
                        }
                    }

                Text(pack.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)

                Text("\(pack.count) 张")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func thumb(_ pack: LocalEmojiPack) -> some View {
        if let file = pack.cover {
            // 本机文件：不解网络、离线也能看
            LocalEmojiImage(url: file)
        } else if let cloud = pack.cloud, !cloud.cover.isEmpty {
            CachedRemoteImage(url: APIClient.mediaURL(cloud.cover),
                              scope: "emoji:grid:\(pack.id)") {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AE.accentSoft)
            }
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AE.accentSoft)
                .overlay(
                    Text(String(pack.name.prefix(1)))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(AE.textSecondary)
                )
        }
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

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await MainActor.run { withAnimation { toast = "" } }
        }
    }
}

// MARK: - 本机某一套（只读本机文件）

private struct LocalPackPage: View {
    let pack: LocalEmojiPack

    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(headerLine)
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !pack.intro.isEmpty {
                        Text(pack.intro)
                            .font(.system(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(Array(pack.files.enumerated()), id: \.offset) { pair in
                            LocalEmojiImage(url: pair.element)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 60)
            }
        }
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .alert("删除这套表情？", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                // 只删本机文件；云端那套还在广场，随时能再下
                EmojiLocalLibrary.shared.remove(pack.id)
                dismiss()
            }
        } message: {
            Text("只删本机的 \(pack.files.count) 张图，广场里的原件不受影响。")
        }
    }

    private var headerLine: String {
        let when = Formatter.emojiSaved.string(from: pack.savedAt)
        if when.isEmpty { return "本机 \(pack.files.count) 张" }
        return "本机 \(pack.files.count) 张 · \(when) 保存"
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

                Button { confirmDelete = true } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(AE.warm)
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除本机这套表情")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }
}

/// 本机图片（`Documents/AevisStickers/<id>/NN.img`）：从磁盘读，带进程内缓存，不走网络。
private struct LocalEmojiImage: View {
    let url: URL

    @State private var image: UIImage? = nil

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(AE.accentSoft)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .task(id: url) {
                if image == nil { image = EmojiImageCache.load(url) }
            }
    }
}

/// 本机表情图缓存（表情图都很小，`NSCache` 按 URL 存解码后的 `UIImage`）。
private enum EmojiImageCache {
    private static let cache = NSCache<NSURL, UIImage>()

    static func load(_ url: URL) -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        guard let img = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(img, forKey: url as NSURL)
        return img
    }
}

private extension Formatter {
    /// 「2026-12-13」这种短日期，用来在详情页说明「什么时候存到本机的」。
    static let emojiSaved: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

// MARK: - 本机库（ObservableObject：下载 / 删除后统计立刻刷新）

/// 一套本机表情。
struct LocalEmojiPack: Identifiable {
    let id: String
    let name: String
    let intro: String
    let savedAt: Date
    /// 本机真实存在的 `NN.img`（按序号排好）
    let files: [URL]
    /// 广场「下载整组」只在 UserDefaults 里记了 id、本机没有文件
    let cloudOnly: Bool
    /// 只登记未落盘时，从硬缓存里补的封面 / 条数（文件为空时卡片靠它显示）
    let cloud: APIClient.EmojiPack?

    var isLocal: Bool { !files.isEmpty }

    /// 卡片上显示的张数：本机文件优先，绝不拿云端条数冒充「本机」
    var count: Int { files.isEmpty ? (cloud?.count ?? 0) : files.count }

    /// 封面 = 本机第一张图
    var cover: URL? { files.first }
}

/// 本机已下载的表情包库。`reload()` 重扫磁盘 → `@Published` 变化 → 页面（含统计行）立刻重绘。
final class EmojiLocalLibrary: ObservableObject {
    static let shared = EmojiLocalLibrary()

    @Published private(set) var packs: [LocalEmojiPack] = []

    private init() {
        packs = Self.scan()
    }

    var packCount: Int { packs.count }

    /// 「本机已下载 N 套」只数**真的落了盘**的（`pack.json` + 至少一张 `.img`）
    var localPackCount: Int { packs.filter { $0.isLocal }.count }

    /// 广场登记过、本机还没落盘的套数（卡片上有「未存本机」角标）
    var pendingCount: Int { packs.count - localPackCount }

    /// 本机 `.img` 文件总数（统计行「共 M 张」的唯一口径）
    var imageCount: Int { packs.reduce(0) { $0 + $1.files.count } }

    func reload() {
        packs = Self.scan()
    }

    /// 删一套本机文件（只删 `AevisStickers/<id>/`，不动别的目录）
    func remove(_ packID: String) {
        EmojiLocalStore.remove(packID)
        reload()
    }

    /// 本机目录 ∪「只登记未落盘」的 adopt id。
    private static func scan() -> [LocalEmojiPack] {
        let local = EmojiLocalStore.diskPacks()
        let known = Set(local.map { $0.id })
        let adopted = EmojiLocalStore.adoptedIDs().filter { !known.contains($0) }
        guard !adopted.isEmpty else { return local }

        let cached = APIClient.cachedJSON(.emojiPacks).map(APIClient.parseEmojiPacks) ?? []
        let pending: [LocalEmojiPack] = adopted.map { id in
            let pack = cached.first { $0.id == id }
            return LocalEmojiPack(id: id,
                                  name: pack?.name ?? "表情包",
                                  intro: pack?.intro ?? "",
                                  savedAt: .distantPast,
                                  files: [],
                                  cloudOnly: true,
                                  cloud: pack)
        }
        return local + pending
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
        imageFiles(in: dir(packID))
    }

    /// 某个目录下的 `NN.img`（按文件名排序：`%02d.img` 走到 99 都是字典序正确）。
    /// 2026-12-13：改按 `lastPathComponent` 排 —— 排序结果不该受 Documents 根路径影响。
    static func imageFiles(in folder: URL) -> [URL] {
        guard let list = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil) else { return [] }
        return list.filter { $0.pathExtension.lowercased() == "img" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: 本机库扫描（2026-12-13：表情包页只认本机文件）

    /// 扫 `Documents/AevisStickers/*`：**有 `pack.json` 才算一套已下载**（可验证，不凭感觉）。
    /// 每套的图片从该目录里直接读，不回头走 `dir(packID)` —— 目录名是 packId 去掉 `/` 的版本。
    static func diskPacks() -> [LocalEmojiPack] {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }

        var out: [LocalEmojiPack] = []
        for folder in dirs {
            let metaURL = folder.appendingPathComponent("pack.json")
            guard let data = try? Data(contentsOf: metaURL),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { continue }

            let id = (obj["id"] as? String) ?? folder.lastPathComponent
            let name = (obj["name"] as? String) ?? folder.lastPathComponent
            let intro = (obj["intro"] as? String) ?? ""
            let stamp = (obj["savedAt"] as? NSNumber)?.doubleValue ?? 0
            out.append(LocalEmojiPack(id: id,
                                      name: name,
                                      intro: intro,
                                      savedAt: Date(timeIntervalSince1970: stamp),
                                      files: imageFiles(in: folder),
                                      cloudOnly: false,
                                      cloud: nil))
        }
        // 最近存的排前面（`savedAt` 缺失的老目录退到后面）
        return out.sorted { $0.savedAt > $1.savedAt }
    }

    /// 广场「下载整组」只把这个 id 记在 UserDefaults 里（`PlazaView.downloadedKey`），
    /// 图并没有落盘。读同一把 key，把这类包也列出来并标「未存本机」。
    static func adoptedIDs() -> [String] {
        UserDefaults.standard.stringArray(forKey: "aevis.plaza.downloadedPacks") ?? []
    }

    /// 删除一套本机表情（整个 `<id>/` 目录）。只删这一层，不动 `AevisStickers` 根和别的包。
    static func remove(_ packID: String) {
        try? FileManager.default.removeItem(at: dir(packID))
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
