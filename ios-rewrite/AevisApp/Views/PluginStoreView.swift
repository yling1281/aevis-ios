import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers

/// 插件入口页（2026-12-17 按参考图重做）：**我的插件** 宫格 + 插件市场 + 创作插件 + 本地安装。
///
/// 页面结构（全部在本文件内，不新增 Swift 文件、不动 project.pbxproj）：
///   · `PluginStoreView`   我的插件：已装插件 4 列宫格 + 固定 tile「插件市场 / 创作插件 / 本地安装」
///   · `PluginMarketView`  插件市场：商店列表（安装/更新/打开 + 详情弹窗）+「发现」已装插件
///   · `PluginCreatorView` 创作插件：开发资料 / 上传到市场 / 我的投稿 / 调试
///   · `PluginDetailSheet` 详情（manifest 权限）—— 原有实现保留
///
/// 真实接口（契约见服务端 `srv_edit/aevis_plugin.py`）：
///   GET  /v1/plugin/store | /v1/plugin/<pid>/detail | /v1/plugin/<pid>/download | /v1/plugin/check-updates
///   GET  /v1/plugin/devkit   → sdkZip / sdkJs / docMd / preview / apiVersion（相对路径，默认 /plugin-dev/...）
///   GET  /v1/plugin/mine     → items[]（含 status 与 versions[{version,status,note,created_at}]）
///   POST /v1/plugin/publish  → body { zip: base64 }，Bearer 登录；返回 id / version / status / files ...
/// 本地安装：`.fileImporter` 选 zip → security scope 读字节 → 现有 `PluginRegistry.install`（不跳过任何安全闸门）。
struct PluginStoreView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var installed: [PluginInstalled] = []
    @State private var storeItems: [PluginStoreItem] = []
    @State private var updates: [String: PluginUpdate] = [:]
    @State private var busyID = ""
    @State private var toast = ""
    @State private var detailItem: PluginStoreItem?
    @State private var activePlugin: PluginInstalled?
    @State private var showHost = false
    @State private var showMarket = false
    @State private var showCreator = false
    @State private var showImporter = false

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        AEBackPill(title: "插件") { dismiss() }
                        Spacer(minLength: 0)
                        Button {
                            showMarket = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "bag")
                                    .font(.ae(size: 12, weight: .medium))
                                Text("插件市场")
                                    .font(.ae(size: 13, weight: .medium))
                            }
                            .foregroundStyle(AE.textPrimary)
                            .padding(.horizontal, 13)
                            .frame(height: 38)
                            .glassSurface(in: Capsule(), interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)

                    Text("已安装 \(installed.count) 个插件")
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)

                    grid

                    if installed.isEmpty {
                        VStack(spacing: 6) {
                            Text("还没有安装插件")
                                .font(.ae(size: 14, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                            Text("去「插件市场」挑一个装上，或者点「本地安装」选一个插件 zip 包。")
                                .font(.ae(size: 12))
                                .foregroundStyle(AE.textSecondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .padding(.horizontal, 14)
                        .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
                    }

                    if !toast.isEmpty {
                        Text(toast)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .multilineTextAlignment(.center)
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
        // 必须自己垫 AppBackground()（背景图透出来）。
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .onAppear { Task { await reload() } }
        .onChange(of: showMarket) { shown in
            if !shown { Task { await reload() } }
        }
        .onChange(of: showCreator) { shown in
            if !shown { Task { await reload() } }
        }
        .navigationDestination(isPresented: $showMarket) {
            PluginMarketView()
        }
        .navigationDestination(isPresented: $showCreator) {
            PluginCreatorView()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.zip, .data],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .sheet(item: $detailItem) { item in
            PluginDetailSheet(
                item: item,
                installed: installed.first(where: { $0.id == item.id }),
                update: updates[item.id],
                busy: busyID == item.id,
                onInstall: { Task { await install(item) } },
                onUpdate: { Task { await install(item, update: updates[item.id]) } },
                onOpen: {
                    if let p = installed.first(where: { $0.id == item.id }) {
                        detailItem = nil
                        open(p)
                    }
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

    private var grid: some View {
        LazyVGrid(columns: gridColumns, spacing: 16) {
            ForEach(installed) { p in
                installedTile(p)
            }
            fixedTile(title: "插件市场", systemName: "bag") { showMarket = true }
            fixedTile(title: "创作插件", systemName: "hammer") { showCreator = true }
            fixedTile(title: "本地安装", systemName: "square.and.arrow.down") { showImporter = true }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }

    private func installedTile(_ p: PluginInstalled) -> some View {
        let name = p.manifest.name.isEmpty ? p.id : p.manifest.name
        let update = updates[p.id]
        let hasUpdate: Bool = {
            guard let update else { return false }
            return PluginStoreAPI.version(update.latest, isNewerThan: p.version)
        }()
        let localImage = PluginInstalledIcon.image(for: p)
        let remoteIcon = storeItems.first(where: { $0.id == p.id })?.icon ?? ""
        return Button {
            open(p)
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    PluginIconTile(localImage: localImage, remoteIcon: remoteIcon, id: p.id, size: 42, corner: 11)
                }
                .frame(width: 64, height: 64)
                .glassSurface(
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                    fillOpacity: 0.18,
                    interactive: true)
                .overlay(alignment: .topTrailing) {
                    if hasUpdate {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                            .padding(7)
                    }
                }
                if busyID == p.id {
                    ProgressView()
                        .frame(height: 14)
                } else {
                    Text(name)
                        .font(.ae(size: 11.5, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(height: 14)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                detailItem = storeItem(for: p)
            } label: {
                Label("插件详情", systemImage: "info.circle")
            }
            if let update, hasUpdate {
                Button {
                    Task { await updateInstalled(p, update: update) }
                } label: {
                    Label("更新到 v\(update.latest)", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    private func fixedTile(title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    Image(systemName: systemName)
                        .font(.ae(size: 22, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
                .frame(width: 64, height: 64)
                .glassSurface(
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                    fillOpacity: 0.18,
                    interactive: true)
                Text(title)
                    .font(.ae(size: 11.5, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(height: 14)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 数据

    /// 已装插件 → 详情弹窗要的商店条目（商店里有同 id 就合并商店信息，本地包没有就按 manifest 拼）。
    private func storeItem(for p: PluginInstalled) -> PluginStoreItem {
        if var s = storeItems.first(where: { $0.id == p.id }) {
            s.version = p.version
            s.manifest = p.manifest
            if s.name.isEmpty { s.name = p.manifest.name.isEmpty ? p.id : p.manifest.name }
            if s.description.isEmpty { s.description = p.manifest.summary }
            if s.author.isEmpty { s.author = p.manifest.author }
            if s.downloadUrl.isEmpty { s.downloadUrl = "/v1/plugin/\(p.id)/download" }
            return s
        }
        return PluginStoreItem(
            id: p.id,
            name: p.manifest.name.isEmpty ? p.id : p.manifest.name,
            icon: "",
            description: p.manifest.summary,
            author: p.manifest.author,
            version: p.version,
            downloads: 0,
            downloadUrl: "/v1/plugin/\(p.id)/download",
            detailUrl: "/v1/plugin/\(p.id)/detail",
            sha256: "",
            official: false,
            manifest: p.manifest)
    }

    private func reload() async {
        let list = PluginRegistry.installed()
        let store = try? await PluginStoreAPI.store()
        let updatesList = await PluginStoreAPI.checkUpdates(list)
        var map: [String: PluginUpdate] = [:]
        for u in updatesList { map[u.id] = u }
        await MainActor.run {
            installed = list
            if let store { storeItems = store }
            updates = map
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
            let display = record.manifest.name.isEmpty ? record.id : record.manifest.name
            await MainActor.run {
                busyID = ""
                installed = PluginRegistry.installed()
                detailItem = nil
                showTip("已安装 \(display) \(record.version)")
            }
        } catch {
            await MainActor.run {
                busyID = ""
                showTip(error.localizedDescription)
            }
        }
    }

    /// 宫格长按「更新」：与商店 install 同一条下载 + `PluginRegistry.install` 路径。
    private func updateInstalled(_ p: PluginInstalled, update: PluginUpdate) async {
        guard busyID.isEmpty else { return }
        await MainActor.run { busyID = p.id }
        var target = storeItem(for: p)
        target.version = update.latest
        if !update.downloadUrl.isEmpty { target.downloadUrl = update.downloadUrl }
        if !update.sha256.isEmpty { target.sha256 = update.sha256 }
        do {
            let zip = try await PluginStoreAPI.download(target, version: update.latest)
            let record = try PluginRegistry.install(
                item: target, zip: zip, expectedSHA256: target.sha256)
            let display = record.manifest.name.isEmpty ? record.id : record.manifest.name
            await MainActor.run {
                busyID = ""
                installed = PluginRegistry.installed()
                showTip("已更新 \(display) \(record.version)")
            }
            await reload()
        } catch {
            await MainActor.run {
                busyID = ""
                showTip(error.localizedDescription)
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            localInstall(from: url)
        case .failure(let error):
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return }
            showTip(error.localizedDescription)
        }
    }

    private func localInstall(from url: URL) {
        do {
            let record = try PluginLocalInstaller.install(url)
            let display = record.manifest.name.isEmpty ? record.id : record.manifest.name
            installed = PluginRegistry.installed()
            showTip("已安装 \(display) \(record.version)")
            Task { await reload() }
        } catch {
            showTip(error.localizedDescription)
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

// MARK: - 插件市场（列表 + 发现）

/// 插件市场（参考图 2）：顶部返回胶囊「插件市场」+ 右上「本地安装」；
/// 上半部分是 `GET /v1/plugin/store` 的列表（点行看 `PluginDetailSheet`，行尾可直接安装/更新/打开）；
/// 下半部分「发现」列出本机已装插件（图标 + 名字 + 简介 + 「打开」）。
struct PluginMarketView: View {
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
    @State private var showImporter = false

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        AEBackPill(title: "插件市场") { dismiss() }
                        Spacer(minLength: 0)
                        Button {
                            showImporter = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.ae(size: 12, weight: .medium))
                                Text("本地安装")
                                    .font(.ae(size: 13, weight: .medium))
                            }
                            .foregroundStyle(AE.textPrimary)
                            .padding(.horizontal, 13)
                            .frame(height: 38)
                            .glassSurface(in: Capsule(), interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)

                    marketList

                    if !installed.isEmpty {
                        sectionTitle("发现")
                        discoverCard
                    }

                    if !toast.isEmpty {
                        Text(toast)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
            .refreshable { await reload() }
        }
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .onAppear { Task { await reload() } }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.zip, .data],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .sheet(item: $detailItem) { item in
            PluginDetailSheet(
                item: item,
                installed: installed.first(where: { $0.id == item.id }),
                update: updates[item.id],
                busy: busyID == item.id,
                onInstall: { Task { await install(item) } },
                onUpdate: { Task { await install(item, update: updates[item.id]) } },
                onOpen: {
                    if let p = installed.first(where: { $0.id == item.id }) {
                        detailItem = nil
                        open(p)
                    }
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

    @ViewBuilder
    private var marketList: some View {
        if loading {
            HStack {
                Spacer()
                ProgressView("正在加载插件…")
                Spacer()
            }
            .padding(.vertical, 40)
        } else if items.isEmpty {
            Text("插件市场暂时没有插件，下拉可重试")
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
        } else {
            VStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { i in
                    marketRow(items[i])
                    if i != items.count - 1 {
                        Divider().opacity(0.35).padding(.leading, 72)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
        }
    }

    private func marketRow(_ item: PluginStoreItem) -> some View {
        let ins = installed.first(where: { $0.id == item.id })
        let upd = updates[item.id]
        let hasUpdate: Bool = {
            guard let ins, let upd else { return false }
            return PluginStoreAPI.version(upd.latest, isNewerThan: ins.version)
        }()
        let localImage = ins.flatMap { PluginInstalledIcon.image(for: $0) }
        let versionText = item.version.isEmpty ? "-" : item.version
        return HStack(spacing: 12) {
            PluginIconTile(localImage: localImage, remoteIcon: item.icon, id: item.id, size: 48, corner: 13)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(item.name.isEmpty ? item.id : item.name)
                        .font(.ae(size: 15, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    if item.official {
                        Text("官方")
                            .font(.ae(size: 9, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(AE.accentDeep, in: Capsule())
                    }
                }
                Text("版本 \(versionText) · 插件市场")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            actionButton(item, installed: ins, update: upd, hasUpdate: hasUpdate)
            Image(systemName: "chevron.right")
                .font(.ae(size: 12, weight: .semibold))
                .foregroundStyle(AE.textSecondary.opacity(0.6))
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onTapGesture { detailItem = item }
    }

    @ViewBuilder
    private func actionButton(_ item: PluginStoreItem, installed ins: PluginInstalled?,
                              update upd: PluginUpdate?, hasUpdate: Bool) -> some View {
        if busyID == item.id {
            ProgressView().frame(width: 28, height: 28)
        } else if let ins, !hasUpdate {
            Button {
                open(ins)
            } label: {
                pluginPillLabel("打开", filled: false)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                if let upd, hasUpdate {
                    Task { await install(item, update: upd) }
                } else {
                    Task { await install(item) }
                }
            } label: {
                pluginPillLabel(hasUpdate ? "更新" : "安装", filled: true)
            }
            .buttonStyle(.plain)
        }
    }

    private var discoverCard: some View {
        VStack(spacing: 0) {
            ForEach(installed.indices, id: \.self) { i in
                discoverRow(installed[i])
                if i != installed.count - 1 {
                    Divider().opacity(0.35).padding(.leading, 48)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
    }

    private func discoverRow(_ p: PluginInstalled) -> some View {
        let name = p.manifest.name.isEmpty ? p.id : p.manifest.name
        let store = items.first(where: { $0.id == p.id })
        let desc = p.manifest.summary.isEmpty ? (store?.description ?? "") : p.manifest.summary
        return HStack(alignment: .center, spacing: 12) {
            PluginIconTile(
                localImage: PluginInstalledIcon.image(for: p),
                remoteIcon: store?.icon ?? "",
                id: p.id, size: 36, corner: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(desc.isEmpty ? "这个插件没有填写介绍。" : desc)
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button {
                open(p)
            } label: {
                pluginPillLabel("打开", filled: false)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 10)
    }

    // MARK: 数据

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
            let display = record.manifest.name.isEmpty ? record.id : record.manifest.name
            await MainActor.run {
                busyID = ""
                installed = PluginRegistry.installed()
                detailItem = nil
                showTip("已安装 \(display) \(record.version)")
            }
        } catch {
            await MainActor.run {
                busyID = ""
                showTip(error.localizedDescription)
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            localInstall(from: url)
        case .failure(let error):
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return }
            showTip(error.localizedDescription)
        }
    }

    private func localInstall(from url: URL) {
        do {
            let record = try PluginLocalInstaller.install(url)
            let display = record.manifest.name.isEmpty ? record.id : record.manifest.name
            installed = PluginRegistry.installed()
            showTip("已安装 \(display) \(record.version)")
        } catch {
            showTip(error.localizedDescription)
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

// MARK: - 创作插件（开发资料 / 上传到市场 / 我的投稿 / 调试）

/// 创作插件（参考图 1）：开发资料（阅读/下载走 `GET /v1/plugin/devkit` 的 docMd / sdkZip）、
/// 上传到市场（`POST /v1/plugin/publish`，zip 走 base64）、我的投稿（`GET /v1/plugin/mine`）、
/// 调试（本地安装调试包 + 记录接口调用开关）。
struct PluginCreatorView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var devkit: PluginDevKit?
    @State private var devkitError = ""
    @State private var loadingDevkit = false
    @State private var downloading = ""
    @State private var submissions: [PluginSubmission] = []
    @State private var mineLoading = true
    @State private var mineError = ""
    @State private var mineNeedsLogin = false
    @State private var expandedID = ""
    @State private var uploading = false
    @State private var toast = ""
    @State private var showPicker = false
    @State private var pickerPurpose = ""
    @State private var showDoc = false
    @State private var docURL: URL?
    @AppStorage(PluginDebugFlags.logCallsKey) private var debugLogCalls = false

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        AEBackPill(title: "创作插件") { dismiss() }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 4)

                    sectionTitle("开发资料")
                    devkitCard

                    sectionTitle("上传到市场")
                    publishCard

                    sectionTitle("我的投稿")
                    submissionsCard

                    sectionTitle("调试")
                    debugCard

                    if !toast.isEmpty {
                        Text(toast)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
            .refreshable { await refreshAll() }
        }
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .onAppear { Task { await refreshAll() } }
        .navigationDestination(isPresented: $showDoc) {
            if let docURL {
                PluginDocReaderView(url: docURL)
            }
        }
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.zip, .data],
            allowsMultipleSelection: false
        ) { result in
            handlePick(result, purpose: pickerPurpose)
        }
    }

    // MARK: 小部件

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 14, weight: .semibold))
            .foregroundStyle(AE.textPrimary)
            .padding(.top, 2)
    }

    private func rowIcon(_ name: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AE.accent.opacity(0.14))
            Image(systemName: name)
                .font(.ae(size: 15, weight: .medium))
                .foregroundStyle(AE.accent)
        }
        .frame(width: 36, height: 36)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.ae(size: 12, weight: .semibold))
            .foregroundStyle(AE.textSecondary.opacity(0.6))
    }

    // MARK: 开发资料

    private var docSubtitle: String {
        if loadingDevkit && devkit == nil { return "正在获取开发资料…" }
        if let k = devkit, k.apiVersion > 0 { return "Aevis 插件接口 v\(k.apiVersion)、权限与 manifest 说明" }
        if !devkitError.isEmpty { return "开发资料获取失败：\(devkitError)" }
        return "Aevis 插件接口、权限与 manifest 说明"
    }

    private var sdkSubtitle: String {
        if loadingDevkit && devkit == nil { return "正在获取 SDK 地址…" }
        if let k = devkit, k.apiVersion > 0 { return "接口版本 \(k.apiVersion)：aevis-sdk.js 与示例插件包" }
        if !devkitError.isEmpty { return "SDK 地址获取失败，点「下载」会重试" }
        return "aevis-sdk.js 与示例插件包"
    }

    private var devkitCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                rowIcon("doc.text")
                VStack(alignment: .leading, spacing: 2) {
                    Text("开发文档")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Text(docSubtitle)
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if downloading == "doc" {
                    ProgressView().frame(width: 26, height: 26)
                } else {
                    Button {
                        readDoc()
                    } label: {
                        pluginPillLabel("阅读", filled: true)
                    }
                    .buttonStyle(.plain)
                    Button {
                        downloadDoc()
                    } label: {
                        pluginPillLabel("下载", filled: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 12)

            Divider().opacity(0.35).padding(.leading, 48)

            HStack(spacing: 12) {
                rowIcon("shippingbox")
                VStack(alignment: .leading, spacing: 2) {
                    Text("插件 SDK")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Text(sdkSubtitle)
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if downloading == "sdk" {
                    ProgressView().frame(width: 26, height: 26)
                } else {
                    Button {
                        downloadSDK()
                    } label: {
                        pluginPillLabel("下载", filled: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 14)
        .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
    }

    private func readDoc() {
        if let k = devkit, let u = PluginCreatorAPI.absoluteURL(k.docMd) {
            docURL = u
            showDoc = true
            return
        }
        if loadingDevkit { return }
        Task {
            await loadDevkit()
            await MainActor.run {
                if let k = devkit, let u = PluginCreatorAPI.absoluteURL(k.docMd) {
                    docURL = u
                    showDoc = true
                } else {
                    let why = devkitError.isEmpty ? "后端 devkit 没有返回 docMd（开发文档地址）" : devkitError
                    showTip(why)
                }
            }
        }
    }

    private func downloadDoc() {
        Task { await downloadResource(kind: "doc") }
    }

    private func downloadSDK() {
        Task { await downloadResource(kind: "sdk") }
    }

    private func downloadResource(kind: String) async {
        if !downloading.isEmpty { return }
        if devkit == nil { await loadDevkit() }
        guard let k = devkit else {
            let why = devkitError.isEmpty ? "开发资料还没就绪，稍后再试" : devkitError
            await MainActor.run { showTip(why) }
            return
        }
        let raw = kind == "doc" ? k.docMd : k.sdkZip
        guard let url = PluginCreatorAPI.absoluteURL(raw) else {
            let why = kind == "doc"
                ? "后端 devkit 没有返回 docMd（开发文档地址）"
                : "后端 devkit 没有返回 sdkZip（SDK 下载地址）"
            await MainActor.run { showTip(why) }
            return
        }
        await MainActor.run { downloading = kind }
        do {
            let data = try await PluginDevKitFile.fetch(url)
            let fallbackName = kind == "doc" ? "aevis-plugin-doc.md" : "aevis-plugin-devkit.zip"
            let pathName = url.lastPathComponent
            let name = pathName.isEmpty ? fallbackName : pathName
            let saved = try PluginDevKitFile.save(data, filename: name)
            await MainActor.run {
                downloading = ""
                // 2026-12-17 用户口径：下载完弹系统分享面板，让用户自己「存储到文件」。
                // App 自己的 Documents 目录在「文件」App 里不保证可见，走分享最稳。
                FileShareSheet.present(saved)
                showTip("已下载 \(name)，点「存储到文件」保存")
            }
        } catch {
            await MainActor.run {
                downloading = ""
                showTip(error.localizedDescription)
            }
        }
    }

    // MARK: 上传到市场

    private var publishCard: some View {
        Button {
            startPublish()
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(AE.accent.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: "arrow.up.doc")
                        .font(.ae(size: 15, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("上传到市场")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Text(uploading ? "正在上传，请不要退出…" : "选择插件 zip 包，审核通过后上架到插件市场")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if uploading {
                    ProgressView().frame(width: 24, height: 24)
                } else {
                    chevron
                }
            }
            .padding(14)
            .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(uploading)
    }

    private func startPublish() {
        guard !uploading else { return }
        guard let token = Session.shared.token, !token.isEmpty else {
            showTip("请先登录再投稿")
            return
        }
        openPicker("publish")
    }

    private func publish(_ url: URL) async {
        await MainActor.run { uploading = true }
        do {
            let zip = try PluginLocalInstaller.readZip(url)
            let res = try await PluginCreatorAPI.publish(zip: zip)
            let label = res.version.isEmpty ? res.id : "\(res.id) \(res.version)"
            await MainActor.run {
                uploading = false
                showTip("已提交审核：\(label)，审核通过后会在插件市场上架")
            }
            await loadMine()
        } catch {
            await MainActor.run {
                uploading = false
                showTip(error.localizedDescription)
            }
        }
    }

    // MARK: 我的投稿

    @ViewBuilder
    private var submissionsCard: some View {
        if mineLoading && submissions.isEmpty {
            HStack {
                Spacer()
                ProgressView("正在加载投稿…")
                Spacer()
            }
            .padding(.vertical, 24)
            .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
        } else if mineNeedsLogin && submissions.isEmpty {
            Text("登录后可以查看自己的投稿进度")
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
                .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
        } else if submissions.isEmpty {
            VStack(spacing: 4) {
                Text("还没有通过审核的版本")
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text(mineError.isEmpty
                     ? "把插件打成 zip（根目录要有 manifest.json），点上面「上传到市场」提交审核。"
                     : "投稿列表加载失败：\(mineError)")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .padding(.horizontal, 14)
            .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
        } else {
            VStack(spacing: 0) {
                ForEach(submissions.indices, id: \.self) { i in
                    submissionRow(submissions[i])
                    if i != submissions.count - 1 {
                        Divider().opacity(0.35).padding(.leading, 48)
                    }
                }
                if !mineError.isEmpty {
                    Text("刷新失败：\(mineError)")
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
        }
    }

    private func submissionRow(_ s: PluginSubmission) -> some View {
        let expanded = expandedID == s.id
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                expandedID = expanded ? "" : s.id
            } label: {
                HStack(spacing: 12) {
                    PluginIconTile(localImage: nil, remoteIcon: s.icon, id: s.id, size: 30, corner: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name.isEmpty ? s.id : s.name)
                            .font(.ae(size: 14, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        Text(statusLine(s))
                            .font(.ae(size: 11.5))
                            .foregroundStyle(statusColor(s))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.ae(size: 12, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.6))
                }
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if s.versions.isEmpty {
                        Text("还没有提交过版本")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                    } else {
                        ForEach(s.versions) { v in
                            HStack(alignment: .top, spacing: 8) {
                                Text("v\(v.version)")
                                    .font(.ae(size: 11.5, weight: .medium))
                                    .foregroundStyle(AE.textPrimary)
                                Text(versionStatusText(v))
                                    .font(.ae(size: 11.5))
                                    .foregroundStyle(versionStatusColor(v))
                                Spacer(minLength: 0)
                                if !v.createdAt.isEmpty {
                                    Text(String(v.createdAt.prefix(10)))
                                        .font(.ae(size: 10.5))
                                        .foregroundStyle(AE.textSecondary)
                                }
                            }
                            if !v.note.isEmpty {
                                Text("备注：\(v.note)")
                                    .font(.ae(size: 11))
                                    .foregroundStyle(AE.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.leading, 42)
                .padding(.bottom, 12)
                .padding(.trailing, 4)
            }
        }
    }

    /// 投稿状态副行（真实取自 `/v1/plugin/mine` 的 plugin.status + versions[].status/note）。
    private func statusLine(_ s: PluginSubmission) -> String {
        let onlineVers = s.versions.filter { $0.status == "online" }
        let newest = s.versions.first
        if s.status == "offline" {
            return s.version.isEmpty ? "已下架" : "已下架 · \(s.version)"
        }
        if let on = onlineVers.first {
            let listed = s.version.isEmpty ? on.version : s.version
            if let n = newest, n.status == "pending", n.version != listed {
                return "已上架 · \(listed) · 新版本 \(n.version) 审核中"
            }
            if let n = newest, n.status == "rejected", n.version != listed {
                return "已上架 · \(listed) · v\(n.version) 未通过"
            }
            return "已上架 · \(listed)"
        }
        if let n = newest {
            if n.status == "pending" { return "审核中 · v\(n.version)" }
            if n.status == "rejected" {
                return n.note.isEmpty ? "未通过 · v\(n.version)" : "未通过 · \(n.note)"
            }
            if n.status == "online" { return "已上架 · \(n.version)" }
        }
        return "还没有通过审核的版本"
    }

    private func statusColor(_ s: PluginSubmission) -> Color {
        let onlineVers = s.versions.filter { $0.status == "online" }
        if s.status == "offline" { return AE.textSecondary }
        if !onlineVers.isEmpty { return AE.textSecondary }
        if let n = s.versions.first, n.status == "rejected" { return AE.warm }
        return AE.textSecondary
    }

    private func versionStatusText(_ v: PluginSubmissionVersion) -> String {
        switch v.status {
        case "online": return "已上架"
        case "pending": return "审核中"
        case "rejected": return "未通过"
        default: return v.status.isEmpty ? "未知状态" : v.status
        }
    }

    private func versionStatusColor(_ v: PluginSubmissionVersion) -> Color {
        switch v.status {
        case "online": return AE.accent
        case "rejected": return AE.warm
        default: return AE.textSecondary
        }
    }

    // MARK: 调试

    private var debugCard: some View {
        VStack(spacing: 0) {
            Button {
                openPicker("debug")
            } label: {
                HStack(spacing: 12) {
                    rowIcon("wrench.and.screwdriver")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("安装调试包")
                            .font(.ae(size: 14, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Text("从「文件」选一个 zip 直接装到本机（不上传）")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    chevron
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().opacity(0.35).padding(.leading, 48)

            HStack(spacing: 12) {
                rowIcon("text.append")
                VStack(alignment: .leading, spacing: 2) {
                    Text("记录接口调用")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Text("打开后，插件调用宿主接口会写入系统日志（插件 id、方法名、参数键）")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: $debugLogCalls)
                    .labelsHidden()
                    .tint(AE.accent)
            }
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 14)
        .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
    }

    // MARK: 行为

    private func openPicker(_ purpose: String) {
        pickerPurpose = purpose
        showPicker = true
    }

    private func handlePick(_ result: Result<[URL], Error>, purpose: String) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            if purpose == "publish" {
                Task { await publish(url) }
            } else {
                installDebug(from: url)
            }
        case .failure(let error):
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return }
            showTip(error.localizedDescription)
        }
    }

    private func installDebug(from url: URL) {
        do {
            let record = try PluginLocalInstaller.install(url)
            let display = record.manifest.name.isEmpty ? record.id : record.manifest.name
            showTip("调试包已安装：\(display) \(record.version)，回「我的插件」就能打开")
        } catch {
            showTip(error.localizedDescription)
        }
    }

    // MARK: 数据

    private func refreshAll() async {
        await loadDevkit()
        await loadMine()
    }

    private func loadDevkit() async {
        await MainActor.run {
            loadingDevkit = true
            devkitError = ""
        }
        do {
            let k = try await PluginCreatorAPI.devkit()
            await MainActor.run {
                devkit = k
                loadingDevkit = false
            }
        } catch {
            await MainActor.run {
                loadingDevkit = false
                devkitError = error.localizedDescription
            }
        }
    }

    private func loadMine() async {
        let token = Session.shared.token ?? ""
        if token.isEmpty {
            await MainActor.run {
                submissions = []
                mineLoading = false
                mineNeedsLogin = true
                mineError = ""
            }
            return
        }
        do {
            let list = try await PluginCreatorAPI.mine()
            await MainActor.run {
                submissions = list
                mineLoading = false
                mineNeedsLogin = false
                mineError = ""
            }
        } catch {
            await MainActor.run {
                mineLoading = false
                if let api = error as? APIError, case let .http(code, _) = api,
                   code == 401 || code == 4401 {
                    submissions = []
                    mineNeedsLogin = true
                    mineError = ""
                } else {
                    mineError = error.localizedDescription
                }
            }
        }
    }

    private func showTip(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await MainActor.run { if toast == text { toast = "" } }
        }
    }
}

// MARK: - 开发文档阅读器（内置 WKWebView）

/// 开发文档：地址来自 `GET /v1/plugin/devkit` 的 `docMd`（拼成当前线路绝对地址）。
/// 后端现在给的是 markdown（`aevis-plugin-doc.md`）：先走 `APIClient.mediaSession`（自签主线路带 pinning）
/// 取回文本，再包一层等宽 HTML 交给 WKWebView 渲染；HTML 页面则直接让 WKWebView 加载 URL。
struct PluginDocReaderView: View {
    let url: URL

    @Environment(\.dismiss) private var dismiss
    @State private var html: String?
    @State private var loading = false
    @State private var errorText = ""

    private var needsTextFetch: Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "md" || ext == "markdown" || ext == "txt"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                AEBackPill(title: "开发文档") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)

            ZStack {
                if !needsTextFetch {
                    PluginDocWebView(url: url, html: nil)
                } else if let html {
                    PluginDocWebView(url: url, html: html)
                } else if !errorText.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.ae(size: 28, weight: .light))
                            .foregroundStyle(AE.textSecondary.opacity(0.6))
                        Text("开发文档暂时打不开")
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Text(errorText)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 24)
                        Button {
                            Task { await load() }
                        } label: {
                            Text("重试")
                                .font(.ae(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 9)
                                .background(AE.accentDeep, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    ProgressView("正在加载开发文档…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .onAppear {
            if needsTextFetch && html == nil && errorText.isEmpty && !loading {
                Task { await load() }
            }
        }
    }

    private func load() async {
        await MainActor.run {
            loading = true
            errorText = ""
        }
        do {
            let data = try await PluginDevKitFile.fetch(url)
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
                throw PluginFileError.readFailed("文档内容是空的，或者不是 UTF-8 文本")
            }
            let page = Self.textPage(text)
            await MainActor.run {
                html = page
                loading = false
            }
        } catch {
            await MainActor.run {
                loading = false
                errorText = error.localizedDescription
            }
        }
    }

    /// 把 markdown/纯文本转义后放进等宽 HTML（不解析 markdown 语法，原样展示，避免自己造一个不完整的渲染器）。
    private static func textPage(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let head = "<!doctype html><html><head><meta charset='utf-8'>"
            + "<meta name='viewport' content='width=device-width,initial-scale=1,viewport-fit=cover'>"
            + "<style>html,body{margin:0;padding:0;background:transparent}"
            + "body{padding:14px 16px 48px;font:13.5px/1.7 ui-monospace,Menlo,monospace;color:#1C2231;"
            + "white-space:pre-wrap;word-break:break-word;-webkit-text-size-adjust:100%}"
            + "@media(prefers-color-scheme:dark){body{color:#F2F1EC}}</style></head><body>"
        return head + escaped + "</body></html>"
    }
}

/// 极简 WKWebView 容器：`html` 非空时渲染 HTML 字符串，否则直接加载 `url`。
struct PluginDocWebView: UIViewRepresentable {
    let url: URL
    let html: String?

    final class Coordinator {
        var lastKey = ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.backgroundColor = .clear
        web.isOpaque = false
        web.scrollView.contentInsetAdjustmentBehavior = .automatic
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let key: String
        if let html {
            key = "html:" + url.absoluteString + ":" + String(html.count)
        } else {
            key = "url:" + url.absoluteString
        }
        guard context.coordinator.lastKey != key else { return }
        context.coordinator.lastKey = key
        if let html {
            web.loadHTMLString(html, baseURL: url)
        } else {
            web.load(URLRequest(url: url))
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

// MARK: - 创作者中心接口封装（devkit / mine / publish）

/// 调试开关（创作插件 › 调试 › 记录接口调用）。开关存本地 UserDefaults，
/// 宿主 `PluginBridge` 读取后把接口调用写进系统日志。
enum PluginDebugFlags {
    static let logCallsKey = "aevis.plugin.debug.logCalls"
}

/// `GET /v1/plugin/devkit` 的返回（后端契约：sdkZip / sdkJs / docMd / preview / apiVersion，
/// 都是相对路径，如 `/plugin-dev/aevis-plugin-doc.md`，按当前线路拼绝对地址）。
struct PluginDevKit {
    var sdkZip: String = ""
    var sdkJs: String = ""
    var docMd: String = ""
    var preview: String = ""
    var apiVersion: Int = 0
}

/// `/v1/plugin/mine` 里 versions[] 的一条。
struct PluginSubmissionVersion: Identifiable {
    var id: String { version }
    var version: String
    var status: String      // pending / online / rejected
    var note: String        // 审核备注（驳回原因）
    var createdAt: String
}

/// `/v1/plugin/mine` 里的一条投稿。
struct PluginSubmission: Identifiable {
    var id: String
    var name: String
    var icon: String
    var description: String
    var author: String
    /// 当前上架版本（plugin.latest_version；未上架为空）。
    var version: String
    /// draft / pending / online / rejected / offline
    var status: String
    var downloads: Int
    var updatedAt: String
    var versions: [PluginSubmissionVersion]
}

struct PluginPublishResult {
    var id: String
    var version: String
    var status: String
    var files: Int
    var zipSize: Int
}

enum PluginCreatorAPI {
    /// `GET /v1/plugin/devkit`（公开）。
    static func devkit() async throws -> PluginDevKit {
        let json = try await APIClient.request("/v1/plugin/devkit")
        let d = (json["data"] as? [String: Any]) ?? json
        var k = PluginDevKit()
        k.sdkZip = (d["sdkZip"] as? String) ?? ""
        k.sdkJs = (d["sdkJs"] as? String) ?? ""
        k.docMd = (d["docMd"] as? String) ?? ""
        k.preview = (d["preview"] as? String) ?? ""
        k.apiVersion = (d["apiVersion"] as? NSNumber)?.intValue
            ?? (d["apiVersion"] as? Int) ?? 0
        return k
    }

    /// `GET /v1/plugin/mine`（Bearer 登录）→ `{ items: [...] }`。
    static func mine() async throws -> [PluginSubmission] {
        guard let token = Session.shared.token, !token.isEmpty else {
            throw PluginFileError.notLoggedIn
        }
        let json = try await APIClient.request("/v1/plugin/mine", token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["items"] as? [[String: Any]])
            ?? (json["items"] as? [[String: Any]]) ?? []
        return rows.compactMap { r in
            guard let id = r["id"] as? String, !id.isEmpty else { return nil }
            let vs = (r["versions"] as? [[String: Any]]) ?? []
            let versions: [PluginSubmissionVersion] = vs.compactMap { v in
                guard let ver = v["version"] as? String, !ver.isEmpty else { return nil }
                return PluginSubmissionVersion(
                    version: ver,
                    status: (v["status"] as? String) ?? "",
                    note: (v["note"] as? String) ?? "",
                    createdAt: (v["created_at"] as? String) ?? "")
            }
            return PluginSubmission(
                id: id,
                name: (r["name"] as? String) ?? id,
                icon: (r["icon"] as? String) ?? "",
                description: (r["description"] as? String) ?? "",
                author: (r["author"] as? String) ?? "",
                version: (r["version"] as? String) ?? "",
                status: (r["status"] as? String) ?? "",
                downloads: (r["downloads"] as? NSNumber)?.intValue ?? 0,
                updatedAt: (r["updatedAt"] as? String) ?? "",
                versions: versions)
        }
    }

    /// `POST /v1/plugin/publish`（Bearer 登录）：body `{ "zip": base64 }`。
    /// 服务端做 manifest / 权限 / 大小 / 路径全部校验，这里只把 zip 原样提交，不伪造结果。
    static func publish(zip: Data) async throws -> PluginPublishResult {
        guard let token = Session.shared.token, !token.isEmpty else {
            throw PluginFileError.notLoggedIn
        }
        guard zip.count <= PluginStoreAPI.maxZipBytes else { throw PluginFileError.tooLarge }
        let json = try await APIClient.request(
            "/v1/plugin/publish", method: "POST",
            body: ["zip": zip.base64EncodedString()], token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return PluginPublishResult(
            id: (d["id"] as? String) ?? "",
            version: (d["version"] as? String) ?? "",
            status: (d["status"] as? String) ?? "pending",
            files: (d["files"] as? NSNumber)?.intValue ?? 0,
            zipSize: (d["zipSize"] as? NSNumber)?.intValue ?? zip.count)
    }

    /// devkit 返回的是相对路径（默认 `/plugin-dev/...`），按当前线路拼成绝对地址。
    static func absoluteURL(_ raw: String) -> URL? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return APIClient.mediaURL(t)
    }
}

// MARK: - 本地 zip 安装 / 开发资料下载

enum PluginFileError: LocalizedError {
    case notLoggedIn
    case emptyFile
    case tooLarge
    case noPermission
    case readFailed(String)
    case writeFailed(String)
    case downloadFailed(Int)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "请先登录再投稿"
        case .emptyFile: return "这个文件是空的"
        case .tooLarge: return "插件包超过 20MB 限制"
        case .noPermission: return "没有权限读取这个文件，先把它存到「文件」里再选"
        case .readFailed(let why): return "读取失败：\(why)"
        case .writeFailed(let why): return "保存失败：\(why)"
        case .downloadFailed(let code): return "下载失败（\(code)）"
        }
    }
}

/// 本地安装：`.fileImporter` 给的是沙盒外 URL，必须先拿 security scope 再读字节；
/// 装包仍走现有 `PluginRegistry.install`（SHA 传空 → 跳过校验，解压/路径/大小/文件数闸门全部保留）。
enum PluginLocalInstaller {
    static func readZip(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard scoped || FileManager.default.isReadableFile(atPath: url.path) else {
            throw PluginFileError.noPermission
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > PluginStoreAPI.maxZipBytes { throw PluginFileError.tooLarge }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PluginFileError.readFailed(error.localizedDescription)
        }
        guard !data.isEmpty else { throw PluginFileError.emptyFile }
        guard data.count <= PluginStoreAPI.maxZipBytes else { throw PluginFileError.tooLarge }
        return data
    }

    static func install(_ url: URL) throws -> PluginInstalled {
        let zip = try readZip(url)
        let raw = url.deletingPathExtension().lastPathComponent
        let ascii = String(raw.filter {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-")
        })
        let candidate = String(ascii.prefix(48))
        let fallbackID = candidate.count >= 3 ? candidate : "local.plugin"
        // manifest.json 里的 id / version 会在 PluginRegistry.install 内覆盖这里的占位值。
        let placeholder = PluginStoreItem(id: fallbackID, name: raw.isEmpty ? fallbackID : raw)
        return try PluginRegistry.install(item: placeholder, zip: zip, expectedSHA256: "")
    }
}

/// 开发资料下载：走 `APIClient.mediaSession`（自签主线路带 pinning），
/// 落盘到 `Documents/PluginDevKit/`（Info.plist 已开 UIFileSharingEnabled，
/// 用户可在「文件」App › 我的 iPhone › Aevis › PluginDevKit 里看到）。
enum PluginDevKitFile {
    static func fetch(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 30
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await APIClient.mediaSession(for: url).data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else { throw PluginFileError.downloadFailed(code) }
        guard data.count <= PluginStoreAPI.maxZipBytes else { throw PluginFileError.tooLarge }
        return data
    }

    static func save(_ data: Data, filename: String) throws -> URL {
        let dir = FilePorter.folder("PluginDevKit")
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        var safe = filename.components(separatedBy: bad).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if safe.isEmpty || safe.hasPrefix(".") { safe = "plugin-devkit.bin" }
        let url = dir.appendingPathComponent(safe)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw PluginFileError.writeFailed(error.localizedDescription)
        }
        return url
    }
}

// MARK: - 公共小组件

/// 胶囊按钮文案：`filled == true` 深色实心主操作，否则玻璃描边次操作。
@ViewBuilder
func pluginPillLabel(_ title: String, filled: Bool) -> some View {
    if filled {
        Text(title)
            .font(.ae(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(AE.accentDeep, in: Capsule())
    } else {
        Text(title)
            .font(.ae(size: 12, weight: .medium))
            .foregroundStyle(AE.accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassSurface(in: Capsule(), tint: AE.accent, interactive: true)
    }
}

/// 插件图标（圆角方块）：包内本地图标 > 商店远程图标（CachedRemoteImage）> 默认拼图图标。
struct PluginIconTile: View {
    let localImage: UIImage?
    let remoteIcon: String
    let id: String
    var size: CGFloat = 48
    var corner: CGFloat = 12

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(AE.accent.opacity(0.14))
            if let localImage {
                Image(uiImage: localImage)
                    .resizable()
                    .scaledToFill()
            } else if let url = APIClient.mediaURL(remoteIcon) {
                CachedRemoteImage(url: url, scope: "plugin:\(id)") {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.ae(size: size * 0.45))
                        .foregroundStyle(AE.accent)
                }
            } else {
                Image(systemName: "puzzlepiece.extension")
                    .font(.ae(size: size * 0.45))
                    .foregroundStyle(AE.accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// 已装插件的包内图标：`PluginManifest` 不保存 `icon` 字段，这里直接读安装目录里的 manifest.json
/// 找 icon 相对路径（拒绝 `..` / 绝对路径 / 反斜杠 / 盘符，与 PluginRegistry 的 entry 校验同一口径）。
enum PluginInstalledIcon {
    private static var cache: [String: UIImage] = [:]
    private static var miss: Set<String> = []

    static func image(for p: PluginInstalled) -> UIImage? {
        let key = p.id + "#" + p.version
        if let hit = cache[key] { return hit }
        if miss.contains(key) { return nil }
        if let img = loadImage(p) {
            cache[key] = img
            return img
        }
        miss.insert(key)
        return nil
    }

    private static func loadImage(_ p: PluginInstalled) -> UIImage? {
        let dir = PluginRegistry.installDir(id: p.id, version: p.version)
        let fm = FileManager.default
        var base: URL?
        if fm.fileExists(atPath: dir.appendingPathComponent("manifest.json").path) {
            base = dir
        } else if let subs = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for s in subs {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: s.path, isDirectory: &isDir), isDir.boolValue,
                   fm.fileExists(atPath: s.appendingPathComponent("manifest.json").path) {
                    base = s
                    break
                }
            }
        }
        guard let base else { return nil }
        guard let data = try? Data(contentsOf: base.appendingPathComponent("manifest.json")),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let icon = raw["icon"] as? String else { return nil }
        let rel = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rel.isEmpty, !rel.hasPrefix("/"), !rel.contains("\\"), !rel.contains(":") else { return nil }
        guard !rel.split(separator: "/").contains(where: { $0 == ".." }) else { return nil }
        let file = base.appendingPathComponent(rel)
        let std = (file.path as NSString).standardizingPath
        guard std.hasPrefix(base.path + "/") else { return nil }
        return UIImage(contentsOfFile: std)
    }
}

/// 系统分享面板（UIActivityViewController）——用于「下载 → 存储到文件」。
enum FileShareSheet {
    @MainActor
    static func present(_ url: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              let root = window.rootViewController else { return }
        var top = root
        while let p = top.presentedViewController { top = p }
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        top.present(vc, animated: true)
    }
}
