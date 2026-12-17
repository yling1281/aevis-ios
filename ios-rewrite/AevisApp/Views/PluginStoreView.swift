import SwiftUI

/// 插件专区：商店列表 + 详情（manifest 权限）+ 安装/更新/打开。
/// 进入与下拉刷新都调 `check-updates`；后端 404 时只显示本地已装版本。
struct PluginStoreView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var items: [PluginStoreItem] = []
    @State private var installed: [PluginInstalled] = []
    @State private var updates: [String: PluginUpdate] = [:]
    @State private var loading = true
    @State private var busyID = ""
    @State private var toast = ""
    @State private var detailItem: PluginStoreItem?
    @State private var activePlugin: PluginInstalled?
    @State private var showHost = false

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        AEBackPill(title: "插件") { dismiss() }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 4)

                    Text("从云端安装插件，扩展 Aevis 的能力")
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)

                    if !installed.isEmpty {
                        sectionTitle("已安装")
                        ForEach(installed) { p in
                            installedRow(p)
                        }
                    }

                    sectionTitle("插件商店")
                    if loading {
                        HStack {
                            Spacer()
                            ProgressView("正在加载插件…")
                            Spacer()
                        }
                        .padding(.vertical, 40)
                    } else if items.isEmpty {
                        Text("商店暂时没有插件，下拉可重试")
                            .font(.ae(size: 13))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    } else {
                        ForEach(items) { item in
                            storeRow(item)
                        }
                    }

                    if !toast.isEmpty {
                        Text(toast)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
            .refreshable { await reload() }
        }
        // 2026-12-17：这页是 push 出来的二级页，NavigationStack 的 destination 有不透明宿主，
        // 必须自己垫 AppBackground()（原来写的是 `.background(Color.paper).appBackground()`，
        // 不透明的 paper 垫在 AppBackground 前面把背景图整个盖掉，看起来就是一块纯色）。
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .onAppear { Task { await reload() } }
        .sheet(item: $detailItem) { item in
            PluginDetailSheet(
                item: item,
                installed: installedFor(item.id),
                update: updates[item.id],
                busy: busyID == item.id,
                onInstall: { Task { await install(item) } },
                onUpdate: { Task { await install(item, update: updates[item.id]) } },
                onOpen: {
                    if let p = installedFor(item.id) { detailItem = nil; open(p) }
                }
            )
        }
        .fullScreenCover(isPresented: $showHost) {
            if let p = activePlugin {
                PluginHostView(installed: p) { pid in
                    showHost = false
                    guard !pid.isEmpty,
                          let enc = pid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                          let u = URL(string: "aevis://chat?persona=\(enc)") else { return }
                    DeepLinkRouter.shared.handle(u)
                }
            }
        }
    }

    // MARK: 子视图

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 14, weight: .semibold))
            .foregroundStyle(AE.textPrimary)
            .padding(.top, 2)
    }

    private func storeRow(_ item: PluginStoreItem) -> some View {
        let ins = installedFor(item.id)
        let upd = updates[item.id]
        let hasUpdate = {
            guard let ins, let u = upd else { return false }
            return PluginStoreAPI.version(u.latest, isNewerThan: ins.version)
        }()
        return HStack(spacing: 12) {
            pluginIcon(item.icon, id: item.id)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(item.name.isEmpty ? item.id : item.name)
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    if item.official {
                        Text("官方").font(.ae(size: 9, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(AE.accent, in: Capsule())
                    }
                    if hasUpdate { Circle().fill(Color.red).frame(width: 7, height: 7) }
                }
                Text("by \(item.author.isEmpty ? "匿名" : item.author) · v\(item.version.isEmpty ? "-" : item.version)")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                Text("\(item.downloads) 次下载")
                    .font(.ae(size: 10))
                    .foregroundStyle(AE.textSecondary)
            }
            Spacer(minLength: 4)
            actionButton(item, installed: ins, update: upd)
        }
        .padding(12)
        .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
        .contentShape(Rectangle())
        .onTapGesture { detailItem = item }
    }

    private func installedRow(_ p: PluginInstalled) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(AE.accent.opacity(0.14))
                Image(systemName: "puzzlepiece.extension")
                    .font(.ae(size: 18))
                    .foregroundStyle(AE.accent)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.manifest.name.isEmpty ? p.id : p.manifest.name)
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("v\(p.version) · 已安装")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
            }
            Spacer(minLength: 4)
            Button {
                open(p)
            } label: {
                Text("打开").font(.ae(size: 12, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassSurface(in: Capsule(), tint: AE.accent, interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
    }

    @ViewBuilder
    private func actionButton(_ item: PluginStoreItem, installed ins: PluginInstalled?,
                              update: PluginUpdate?) -> some View {
        let hasUpdate = {
            guard let ins, let update else { return false }
            return PluginStoreAPI.version(update.latest, isNewerThan: ins.version)
        }()
        if busyID == item.id {
            ProgressView().frame(width: 24, height: 24)
        } else if let ins, !hasUpdate {
            Button {
                open(ins)
            } label: {
                Text("打开").font(.ae(size: 12, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassSurface(in: Capsule(), tint: AE.accent, interactive: true)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                if let update, hasUpdate {
                    Task { await install(item, update: update) }
                } else {
                    Task { await install(item) }
                }
            } label: {
                Text(hasUpdate ? "更新" : "安装")
                    .font(.ae(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(AE.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func pluginIcon(_ raw: String, id: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(AE.accent.opacity(0.14))
            if let url = APIClient.mediaURL(raw) {
                CachedRemoteImage(url: url, scope: "plugin:\(id)") {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.ae(size: 18)).foregroundStyle(AE.accent)
                }
                .padding(4)
            } else {
                Image(systemName: "puzzlepiece.extension")
                    .font(.ae(size: 18)).foregroundStyle(AE.accent)
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: 数据

    private func installedFor(_ id: String) -> PluginInstalled? {
        installed.first { $0.id == id }
    }

    private func reload() async {
        let store = try? await PluginStoreAPI.store()
        let list = PluginRegistry.installed()
        let updatesList = await PluginStoreAPI.checkUpdates(list)
        var map: [String: PluginUpdate] = [:]
        for u in updatesList { map[u.id] = u }
        await MainActor.run {
            items = store ?? []
            installed = list
            updates = map
            loading = false
        }
    }

    private func install(_ item: PluginStoreItem, update: PluginUpdate? = nil) async {
        guard busyID.isEmpty else { return }
        await MainActor.run { busyID = item.id }

        var target = item
        let version = update?.latest ?? item.version
        if let u = update {
            if !u.downloadUrl.isEmpty { target.downloadUrl = u.downloadUrl }
            if !u.sha256.isEmpty { target.sha256 = u.sha256 }
        }
        do {
            let zip = try await PluginStoreAPI.download(target, version: version)
            let record = try PluginRegistry.install(
                item: target, zip: zip, expectedSHA256: target.sha256)
            await MainActor.run {
                busyID = ""
                installed = PluginRegistry.installed()
                detailItem = nil
                showTip("已安装 \(record.manifest.name.isEmpty ? record.id : record.manifest.name) \(record.version)")
            }
        } catch {
            await MainActor.run {
                busyID = ""
                showTip(error.localizedDescription)
            }
        }
    }

    private func open(_ p: PluginInstalled) {
        guard PluginRegistry.entryURL(for: p) != nil else {
            showTip("插件入口文件缺失，请重装")
            return
        }
        activePlugin = p
        showHost = true
    }

    private func showTip(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            await MainActor.run { if toast == text { toast = "" } }
        }
    }
}

// MARK: - 详情（manifest 权限）

struct PluginDetailSheet: View {
    let item: PluginStoreItem
    let installed: PluginInstalled?
    let update: PluginUpdate?
    let busy: Bool
    let onInstall: () -> Void
    let onUpdate: () -> Void
    let onOpen: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var detail: PluginStoreItem?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12).fill(AE.accent.opacity(0.14))
                            Image(systemName: "puzzlepiece.extension")
                                .font(.ae(size: 22)).foregroundStyle(AE.accent)
                        }
                        .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(finalItem.name.isEmpty ? finalItem.id : finalItem.name)
                                .font(.ae(size: 17, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                            Text("by \(finalItem.author.isEmpty ? "匿名" : finalItem.author) · v\(finalItem.version)")
                                .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(finalItem.description.isEmpty ? "这个插件没有填写介绍。" : finalItem.description)
                        .font(.ae(size: 13)).foregroundStyle(AE.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("需要的权限").font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    let perms = manifest.permissions
                    if perms.isEmpty {
                        Text("不申请任何额外权限")
                            .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    } else {
                        ForEach(perms, id: \.self) { p in
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.shield")
                                    .font(.ae(size: 11)).foregroundStyle(AE.accent)
                                Text(p).font(.ae(size: 12)).foregroundStyle(AE.textPrimary)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    if !manifest.domains.isEmpty {
                        Text("可访问域名").font(.ae(size: 14, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        ForEach(manifest.domains, id: \.self) { d in
                            Text(d).font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                        }
                    }

                    if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .padding(18)
            }
            .background(Color.paper)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    if busy {
                        ProgressView()
                    } else if let installed, hasUpdate == false {
                        Button(action: onOpen) { footerButton("打开", filled: true) }
                    } else if hasUpdate {
                        Button(action: onUpdate) { footerButton("更新到 \(update?.latest ?? "")", filled: true) }
                    } else {
                        Button(action: onInstall) { footerButton("安装", filled: true) }
                    }
                }
                .padding(16)
                .background(.ultraThinMaterial)
            }
            .navigationTitle("插件详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onAppear { Task { await loadDetail() } }
    }

    private var finalItem: PluginStoreItem { detail ?? item }
    private var manifest: PluginManifest {
        finalItem.manifest ?? PluginManifest()
    }
    private var hasUpdate: Bool {
        guard let installed, let update else { return false }
        return PluginStoreAPI.version(update.latest, isNewerThan: installed.version)
    }

    private func footerButton(_ title: String, filled: Bool) -> some View {
        Text(title)
            .font(.ae(size: 14, weight: .semibold))
            .foregroundStyle(filled ? .white : AE.accent)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(filled ? AE.accent : AE.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func loadDetail() async {
        do {
            let found = try await PluginStoreAPI.detail(item.id)
            await MainActor.run { detail = found; loading = false }
        } catch {
            await MainActor.run { loading = false }
        }
    }
}
