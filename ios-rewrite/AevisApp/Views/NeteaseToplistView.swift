import SwiftUI
import UIKit

/// 网易云「排行榜」——从「网易云」音乐页点「排行榜」进来的**全屏二级页**。
///
/// 版式照网易云官方排行榜页截图做：三列渐变封面网格，格子里**只有封面 + 榜单名**，
/// 不显示「N 首 / N 次播放」——截图里就没有，塞进去版面会脏。
///
/// ⚠️ 两条老坑，别改回去：
/// 1. 背景**必须**写成 `.background { … }`，绝不能当 `ZStack` 的兄弟节点。
///    `AppBackground()` 自带 `.ignoresSafeArea()`，做兄弟节点参与布局时会把 ZStack
///    撑成「安全区高 + 顶部 59 + 底部 34」，里面内容整体被撑高约 90pt（2.97 的事故，
///    用户对这类回归极敏感）。
/// 2. 封面是**自适应宽度**的正方形（格子多宽它多宽），不能写死像素。
///    写法沿用 `EmojiPackView` 的三列网格：`Color.clear.aspectRatio(1, .fit)` 拿满列宽，
///    图片放 `overlay` 里——在 `LazyVGrid` 的「宽度确定 / 高度未定」提议下才稳定成正方形。
///
/// 本页**不实现曲目列表**：点某一格就把 `NeteasePlaylist` 交回调用方（`MusicCloudBrowser`），
/// 由那边统一打开曲目、统一处理播放队列，免得多出第二套不一致的行为。
struct NeteaseToplistView: View {
    @Environment(\.dismiss) private var dismiss

    /// 点某个榜单 → 交回调用方去打开曲目列表（本页只负责「选哪个榜」）。
    var onOpenPlaylist: (NeteasePlaylist) -> Void

    @State private var lists: [NeteasePlaylist] = []
    @State private var loading = true
    @State private var loadError = ""

    /// 三列等宽，列间距 12；行间距 18（截图里名字两行也不会挤到下一行封面）
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    private let coverRadius: CGFloat = 14

    // MARK: - 骨架

    var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // ⚠️ 必须是 `.background`：`AppBackground()` 自带 ignoresSafeArea，
        // 当 ZStack 兄弟节点会把布局撑高 ~90pt（2.97 修过的坑）
        .background { AppBackground().ignoresSafeArea() }
        .aeEdgeSwipeBack { dismiss() }
        .task { await load() }
    }

    // MARK: - 顶栏（返回圆钮 + 标题同一行）

    private var header: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(AE.textPrimary.opacity(0.06)))
                    .overlay(Circle().stroke(AE.textSecondary.opacity(0.14), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Text("排行榜")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(AE.textPrimary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    // MARK: - 内容（网格 / 载入 / 空 / 失败）

    private var content: some View {
        Group {
            if !lists.isEmpty {
                grid
            } else if loading {
                stateBox {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("正在拉排行榜…")
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                    }
                }
            } else {
                stateBox { failedBox }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var grid: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                ForEach(lists) { list in
                    cell(list)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .frame(maxWidth: .infinity)
    }

    /// 居中的载入 / 失败区（占满剩余高度，视觉上在页面中间）
    private func stateBox<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 24)
    }

    /// 失败：一行灰字 + 「重试」。**不假造数据**——拿不到就老实说没拿到。
    private var failedBox: some View {
        VStack(spacing: 10) {
            Text(loadError.isEmpty ? "这次没拿到排行榜" : loadError)
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)

            Button("重试") { Task { await load(force: true) } }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(AE.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(AE.accent.opacity(0.12)))
                .buttonStyle(.plain)
                .accessibilityLabel("重试")
        }
    }

    // MARK: - 单个格子

    private func cell(_ list: NeteasePlaylist) -> some View {
        Button {
            onOpenPlaylist(list)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ToplistCover(url: list.cover,
                             cacheKey: MusicArtworkCache.playlistKey(list.id),
                             radius: coverRadius)

                // 只放名字：截图里没有「N 首 / N 次播放」，多一行版面就脏了
                Text(list.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(AevisPressStyle(scale: 0.95))
        .accessibilityLabel("\(list.name)，\(list.trackCount) 首")
    }

    // MARK: - 数据

    /// `NeteaseAPI.toplists()` 内部有 15 分钟缓存（`NeteaseCache`），失败**不写缓存**，
    /// 所以点「重试」拿到的必然是真实网络结果；`force` 的作用是**跳过本页内存态**
    /// （`!force && !lists.isEmpty` 就直接返回，避免每次回到页面都闪一次 loading）。
    @MainActor
    private func load(force: Bool = false) async {
        if !force, !lists.isEmpty {
            loading = false
            return
        }

        loading = true
        loadError = ""

        do {
            let rows = try await NeteaseAPI.toplists()
            if Task.isCancelled { return }
            lists = rows
            if rows.isEmpty { loadError = "这次没拿到排行榜" }
        } catch {
            if Task.isCancelled { return }
            // 失败**不清空**已有数据：旧榜单还能点，比空白页友好
            loadError = message(error)
        }

        loading = false
    }

    /// 把 `NeteaseError` 的话原样给用户看（**不许糊成「网络错误」**）
    private func message(_ error: Error) -> String {
        if let e = error as? NeteaseError, let text = e.errorDescription { return text }
        if let text = (error as? LocalizedError)?.errorDescription, !text.isEmpty { return text }
        return "网易云接口变了，等更新后再试"
    }
}

// MARK: - 封面（自适应宽度，宽度撑满格子）

/// 排行榜封面：**宽度撑满格子**的正方形。
///
/// 为什么不直接用现成的 `CoverImage`：那个吃固定 `size`，三列网格里列宽要自己算；
/// 这里用 `Color.clear.aspectRatio(1, .fit)` 拿列宽，图片叠在 `overlay` 里。
///
/// 加载走 `MusicArtworkCache`（内存 → 磁盘 → 网络），key 用 `playlistKey`（`pl-<id>`）。
/// **不转圈**：没图就先显示占位底色，图到了自然替换——网格里一堆转圈比占位更乱。
private struct ToplistCover: View {
    let url: URL?
    let cacheKey: String
    var radius: CGFloat = 14

    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { artwork }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(AE.textSecondary.opacity(0.12), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .task(id: cacheKey) { await load() }
    }

    @ViewBuilder
    private var artwork: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            // 占位（**不是**背景层，别误当 ZStack 背景坑）：色块 + 一个音符列表图标
            AE.accentSoft
                .overlay {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(AE.textSecondary.opacity(0.6))
                }
        }
    }

    @MainActor
    private func load() async {
        guard !cacheKey.isEmpty, url != nil else {
            image = nil
            return
        }
        // 格子最大约 120pt，@3x 也就 360px —— 400 已够，别为小图解码 1400px 原图
        image = await MusicArtworkCache.shared.image(for: cacheKey, url: url, maxPixel: 400)
    }
}
