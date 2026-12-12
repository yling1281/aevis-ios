import SwiftUI

/// 更新日志页（2026-12-01：内容**全部**来自 `GET /v1/app/changelog`）。
///
/// 之前这一页是想写死版本条目的 —— 那样每发一版都要改一次 Swift 再走一次审核，
/// 而"这次更新了什么"恰恰是最需要随手改的东西。现在客户端只负责排版：
/// 服务端加一条，用户下次进来就能看到，**不用发版**。
///
/// 兼容三种下发形态（见 `APIClient.parseChangelog`）：`data.items[]` / `data[]` / 裸数组。
/// 一条都没有时显示空态，不造假数据 —— 「空壳 App」的原则同样适用于这一页。
struct ChangelogView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var items: [APIClient.ChangelogItem] = []
    @State private var loading = false
    @State private var errorText = ""
    @State private var loadedOnce = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                if loading && items.isEmpty {
                    ProgressView()
                        .controlSize(.regular)
                        .padding(.top, 60)
                    Text("正在获取更新日志…")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                } else if items.isEmpty {
                    emptyState
                } else {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        // 只给首屏前几张做依次上跳（`StaggerIn` 的设计约束：滚动列表里
                        // 全量 stagger 会让"滚到才出现"变成"滚到才跳"，反而像卡顿）
                        card(item)
                            .staggerIn(min(idx, 5))
                    }
                    if !errorText.isEmpty {
                        Text("（当前显示的是上次缓存，刷新失败：\(errorText)）")
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        // 整页透明：背景由 AppBackground 提供
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .hidesCapsuleDock()
        // 下拉刷新（2026-12-03 用户要求「下拉刷新」）：内容全部来自 `/v1/app/changelog`，
        // 服务端加一条，用户下拉一次就能看到，不用等 App 发版。
        .refreshable { await load() }
        .navigationTitle("更新日志")
        .navigationBarTitleDisplayMode(.inline)
        // 从设置 tab push 进来时收起底部 TabBar（与其它二级页同一写法）
        .toolbar(.hidden, for: .tabBar)
        .task {
            // 首帧先用缓存铺上（用户点进来不该看到一片空白），再走网络刷新
            if !loadedOnce {
                loadedOnce = true
                let cached = APIClient.cachedChangelog()
                if !cached.isEmpty { items = cached }
            }
            await load()
        }
    }

    // MARK: - 组件

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(AE.textSecondary)
                .padding(.top, 60)
            Text(errorText.isEmpty ? "服务器还没有下发更新日志" : errorText)
                .font(.system(size: 13))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            Button {
                Task { await load() }
            } label: {
                Text("重试")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 9)
                    .background(AE.accentDeep, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
    }

    private func card(_ item: APIClient.ChangelogItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !item.version.isEmpty {
                    Text(item.version)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                }
                if !item.title.isEmpty {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if !item.date.isEmpty {
                    Text(item.date)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
            }

            if !item.notes.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(item.notes.enumerated()), id: \.offset) { _, note in
                        HStack(alignment: .top, spacing: 7) {
                            Circle()
                                .fill(AE.accent.opacity(0.55))
                                .frame(width: 4, height: 4)
                                .padding(.top, 6)
                            Text(note)
                                .font(.system(size: 13))
                                .foregroundStyle(AE.textSecondary)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin)
    }

    // MARK: - 数据

    @MainActor
    private func load() async {
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            let list = try await APIClient.changelog()
            // 服务端真的一条都没有时保留旧内容（多半是接口临时抽风），不要清屏
            if !list.isEmpty { items = list }
        } catch {
            errorText = error.localizedDescription
        }
    }
}
