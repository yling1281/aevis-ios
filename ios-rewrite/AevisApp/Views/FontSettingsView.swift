import SwiftUI
import Foundation
import UniformTypeIdentifiers

/// 字体设置页（2026-12-12，2026-12-13 补挂生效链路、补「从链接导入」）。
///
/// 干什么：用户从「文件」App 里挑一个自己下载的字体（ttf / otf / ttc）→ 真正拷进
/// `Documents/Fonts/<sha1前8位>_<原名>` → 注册进 CoreText（`.process`，iOS 上唯一可靠的
/// 作用域）→ 立刻生效。不是「弹个选择器就完事」。
///
/// 链路（每一环都是踩过的坑）：
///   1. 选文件 `.fileImporter(allowedContentTypes: [.font, .data])`：`.data` 是为了让
///      ttc / otc 不被系统判成 `public.data` 而在选择器里变灰；选完再用
///      `FontStore.looksLikeFont(_:)` 按扩展名卡一道（不然选张图也会被拷进去）；
///   2. 拷文件 `FontStore.importFont(fromExternal:)` → `FilePorter.copyInHashed`
///      （security-scoped 的 start / stop 在 `FilePorter` 里，这页不用管）；
///   3. 注册 + 验证在 `FontStore.resolve(_:)`：注册失败带 CoreText 错误码、名字取不到也报，
///      **不吞异常**，本页把 `error.localizedDescription` 原样贴在行内；
///   4. 生效：`FontCenter.shared.version` 递增 + `.aevisFontChanged`，预览区立刻换字，
///      其它页面用 `FontStore.font(size:)` 取同一份结果。
///
/// 2026-12-13 追加**第二条入口：从直链导入**（用户原话「实在不行我们直链导入也可以」）。
/// 为什么必须有：很多字体站在手机上下载会跳到登录页 / 只给 zip，用户在「文件」App 里根本
/// 找不到 ttf，只能眼看着字体装不上。直链这条路绕开文件选择器：
///   https 直链 → `URLSession.download` 落临时文件 → 补后缀 → **仍走
///   `FontStore.importFont(fromExternal:)`**（校验 / 落盘 / 注册 / 设当前，一条都不另写）。
/// 老路（`.fileImporter` + `handleImport`）**一行未动**，两条入口共用同一套落盘逻辑。
///
/// 入口：设置 → 主题配置 → 字体（`ThemeSettingsView` 的 `navigationDestination`）。
struct FontSettingsView: View {
    /// 当前选中字体的文件名；空串 = 系统默认。key 直接用 `FontStore.currentKey`，不写死字符串免得对不上。
    @AppStorage(FontStore.currentKey) private var currentFontID: String = ""
    /// 字体变化广播（导入 / 删除 / 切换都会递增，页面跟着重算）
    @StateObject private var fontCenter = FontCenter.shared

    @State private var fonts: [AevisFont] = []
    @State private var showImporter = false
    @State private var tip = ""
    @State private var tipIsError = false
    @State private var pendingDelete: AevisFont? = nil

    // MARK: 直链导入（2026-12-13）

    /// 直链 sheet 是否弹出
    @State private var showLinkSheet = false
    /// 用户粘进来的链接
    @State private var linkText = ""
    /// 下载中（按钮转圈 + 禁用，防连点下两次）
    @State private var linkBusy = false
    /// sheet 内的红字失败原因（真实原因，不糊成「网络不太稳定」）
    @State private var linkError = ""
    /// 打开 sheet 直接聚焦输入框，少点一下
    @FocusState private var linkFocused: Bool
    /// 直链单文件上限：30 MB（与界面文案一致）。
    /// 比文件选择器的 32 MB 略小是有意的：直链不知道内容是什么，留 2 MB 余量给 HTTP 头 / 分块开销。
    private static let linkMaxBytes = 30 * 1024 * 1024

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: AE.groupGap) {
                previewCard
                listCard
                importCard

                if !tip.isEmpty {
                    Text(tip)
                        .font(.system(size: 12))
                        .foregroundStyle(tipIsError ? AE.warm : AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        .background(Color.clear)
        // push 页系统会给不透明宿主底色，根层背景透不上来 —— 自己垫一张
        .appBackground()
        .navigationTitle("字体")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .task { reloadFonts() }
        // 字体变了（导入 / 删除 / 别处切换）→ 列表与预览一起刷新。
        // 只靠 `@AppStorage` 不够：删除当前字体时 key 会被清空，但那一条也要从列表里消失。
        .onReceive(NotificationCenter.default.publisher(for: .aevisFontChanged)) { _ in
            reloadFonts()
        }
        .onChange(of: fontCenter.version) { _ in
            reloadFonts()
        }
        // 系统文件选择器。`[.font, .data]` 不是随手加的：
        // `public.font` 是抽象类型，ttf/otf 能 conform，但 **ttc / otc 从「文件」App 转存进来时常被判成
        // `public.data`** → 只写 `.font` 时这些文件在选择器里是灰的、点不动（和「导入 DeepSeek」同一个坑）。
        // 所以放进 `.data` 全放行，类型靠 `FontStore.looksLikeFont(_:)` 按扩展名（ttf/otf/ttc/otc）卡。
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.font, .data],
                      allowsMultipleSelection: true) { result in
            handleImport(result)
        }
        .confirmationDialog("删除这个字体？",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let f = pendingDelete {
                    FontStore.remove(f.id)
                    reloadFonts()
                    showTip("已删除「\(f.displayName)」", isError: false)
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("文件会从 App 里删掉，聊天恢复用系统默认字体。")
        }
    }

    // MARK: - 预览

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "textformat")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AE.accent)
                Text("预览")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 8)
                Text(currentName)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }

            Text("今天也想和你说说话。The quick brown fox 0123")
                .font(previewFont)
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    /// 预览用字：跟随当前选中项，取不到就系统字体（绝不因为字体坏了显示空白）
    private var previewFont: Font {
        FontStore.font(size: 17) ?? .system(size: 17)
    }

    private var currentName: String {
        guard !currentFontID.isEmpty else { return "系统默认" }
        if let f = fonts.first(where: { $0.id == currentFontID }) { return f.displayName }
        return "系统默认"
    }

    // MARK: - 列表

    private var listCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "character.cursor.ibeam")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AE.accent)
                Text("已导入的字体")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 8)
                Text("\(fonts.count) 个")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 13)
            .padding(.bottom, 9)

            systemRow
            if !fonts.isEmpty { divider }

            ForEach(fonts) { f in
                fontRow(f)
                if f.id != fonts.last?.id { divider }
            }

            if fonts.isEmpty {
                Text("还没导入过字体。下面的「导入字体文件」可以从「文件」App 里挑 ttf / otf / ttc。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private var systemRow: some View {
        Button {
            currentFontID = ""
            FontStore.setCurrent("")
            FontStore.notifyChanged(refreshList: false)   // 只换选中项，不用重扫磁盘
            showTip("已切换为系统默认字体", isError: false)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "textformat.alt")
                    .font(.system(size: 15))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text("系统默认")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    Text("跟随后台与系统设置，最稳的一档")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 8)
                if currentFontID.isEmpty {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AE.accent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func fontRow(_ f: AevisFont) -> some View {
        HStack(spacing: 8) {
            Button {
                currentFontID = f.id
                FontStore.setCurrent(f.id)
                FontStore.notifyChanged(refreshList: false)
                showTip("已切换到「\(f.displayName)」", isError: false)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "textformat")
                        .font(.system(size: 15))
                        .foregroundStyle(AE.accent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.displayName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        Text(f.postScriptName)
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if currentFontID == f.id {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AE.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                pendingDelete = f
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
            .padding(.leading, 16)
    }

    // MARK: - 导入

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                tip = ""
                showImporter = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                    Text("导入字体文件")
                        .font(.system(size: 14.5, weight: .semibold))
                }
                .foregroundStyle(AE.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 2026-12-13：第二条入口「从链接导入」。视觉上完全复用上面那一行的写法（同样的
            // 图标 + 14.5 号半粗字 + 整行可点 + accent 色），只是中间垫一条分隔线把两个动作分开，
            // 不新造卡片、不新造按钮样式 —— 这一页的视觉只有一套。
            divider

            Button {
                linkError = ""
                showLinkSheet = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .font(.system(size: 13, weight: .semibold))
                    Text("从链接导入")
                        .font(.system(size: 14.5, weight: .semibold))
                }
                .foregroundStyle(AE.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text("从「文件」App 里选 ttf / otf / ttc。导入后只在本机生效，不会上传；单个文件上限 32 MB。")
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
        // ⚠️ sheet 挂在这一层（导入卡），**不挂在根 ScrollView**：根那一层已经挂了
        // `.fileImporter`，本工程实测同宿主上的 fileImporter 和 sheet 会互相吞掉
        // （`ImportDeepSeekView` 里踩过，注释写着「不挂在这一层」）。挂到子视图互不干扰。
        .sheet(isPresented: $showLinkSheet) { linkImportSheet }
    }


    /// 选完文件：先按扩展名筛掉明显不是字体的（`.data` 放太开了），再逐个真正拷进 App，
    /// 成功的立刻设为当前字体并广播；失败的把「哪个文件 + 具体原因」一起给用户看。
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let e):
            showTip("导入失败：\(e.localizedDescription)", isError: true)
        case .success(let urls):
            guard !urls.isEmpty else { return }
            var ok: [AevisFont] = []
            var fails: [String] = []
            for url in urls {
                let name = url.lastPathComponent
                guard FontStore.looksLikeFont(name) else {
                    fails.append("「\(name)」不是字体文件（只支持 ttf / otf / ttc）")
                    continue
                }
                do {
                    ok.append(try FontStore.importFont(fromExternal: url))
                } catch {
                    fails.append("「\(name)」：\(error.localizedDescription)")
                }
            }
            reloadFonts()
            if let last = ok.last { currentFontID = last.id }
            if ok.isEmpty {
                showTip("导入失败：" + (fails.first ?? "读不了这个文件"), isError: true)
            } else if fails.isEmpty {
                showTip("已导入 \(ok.count) 个字体，并设为当前字体", isError: false)
            } else {
                // 成功也把失败原因带上：只报「1 个成功」会让用户以为另一个也进去了
                showTip("成功 \(ok.count) 个；失败 \(fails.count) 个 —— \(fails[0])", isError: true)
            }
        }
    }

    /// 重新扫盘（`FontStore.reload()` 已在导入/删除里调过，这里只把结果读进 @State）
    private func reloadFonts() {
        fonts = FontStore.installed()
    }

    // MARK: - 从链接导入（2026-12-13）

    /// 直链弹层：系统 `.sheet`（不自己画浮层 —— 自绘浮层要自己处理键盘、下滑关闭、无障碍，
    /// 这一页没必要）。内容只有「输入 → 下载并安装 → 灰字说明 / 红字失败原因」。
    private var linkImportSheet: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                Image(systemName: "link")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AE.accent)
                Text("从链接导入字体")
                    .font(.system(size: AE.sectionTitle, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
            }

            TextField("粘贴字体直链（.ttf / .otf / .ttc）", text: $linkText)
                .textFieldStyle(.plain)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)   // URL 不能自动首字母大写，否则 ttf 变 Ttf
                .autocorrectionDisabled()              // 同理：自动纠错会把链接改坏
                .submitLabel(.go)
                .focused($linkFocused)
                .font(.system(size: 14))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .disabled(linkBusy)
                .onSubmit { Task { await importFromLink() } }

            Button {
                Task { await importFromLink() }
            } label: {
                HStack(spacing: 8) {
                    if linkBusy {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                            .scaleEffect(0.85)
                    }
                    Text(linkBusy ? "正在下载…" : "下载并安装")
                        .font(.system(size: 14.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .opacity(canStartLinkDownload ? 1 : 0.45)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canStartLinkDownload)

            Text("只支持 https 直链（http 会被拒绝），单文件不超过 30 MB。")
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !linkError.isEmpty {
                // 失败原因用红字单独一行：必须和上面的灰色说明区分开，否则用户以为那只是提示
                Text(linkError)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(20)
        .presentationDetents([.height(320), .medium])
        .presentationDragIndicator(.visible)
        .onAppear { linkFocused = true }
        // 关掉 sheet 就把上一次的红字清掉，下次打开是干净的
        .onDisappear {
            linkError = ""
            linkFocused = false
        }
    }

    /// 按钮可用条件：不在下载中，且输入框里有非空白内容（不在用户还没输时就报「链接格式不对」）
    private var canStartLinkDownload: Bool {
        !linkBusy && !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 直链全流程：校验 → 下载到临时文件 → 查状态码 / 大小 → **补后缀搬到 temp** → 交给
    /// `FontStore.importFont(fromExternal:)`（落盘 / 注册 CoreText / 设为当前 / 广播都它负责）。
    ///
    /// 三条「为什么」：
    ///   1. 用 `download(for:)` 而不是 `data(for:)`：字体 5~25 MB，进内存再写盘在低端机上会被
    ///      系统直接杀掉（内存警告），下载到临时文件是系统给的正规通路；
    ///   2. 必须先看 `statusCode`：404 / 403 页面也会被「下载成功」，内容是个 HTML，喂给
    ///      `importFont` 只会得到一句「不是字体」，用户根本不知道是自己链接错了还是服务器挂了；
    ///   3. 必须**搬家成一个带后缀的名字**：`importFont(fromExternal:)` 第一件事就是
    ///      `FontStore.isFontFile(url.lastPathComponent)` 按后缀卡（我读过实现，确实按后缀），
    ///      而 `URLSession` 的下载临时文件是 UUID 名字、没有后缀 —— 直接喂进去永远报「不是字体文件」。
    @MainActor
    private func importFromLink() async {
        guard !linkBusy else { return }          // 连点两下不许下两份
        linkError = ""

        let target: (url: URL, ext: String)
        do {
            target = try Self.fontLinkTarget(linkText)
        } catch {
            linkError = linkErrorText(error)
            return
        }

        linkBusy = true
        defer { linkBusy = false }

        // 临时文件无论成功 / 失败 / 抛错都要清掉：字体走完 `importFont` 已经拷进 Documents，
        // 临时目录里的那份没有任何用处，留着只会让沙盒越用越大。
        var staged: URL?
        defer {
            if let staged { try? FileManager.default.removeItem(at: staged) }
        }

        do {
            var req = URLRequest(url: target.url)
            req.timeoutInterval = 30             // 30 秒：几 MB 的字体在 3G 上也够，卡住就报超时
            // 部分字库站开了防盗链 / 拦空 UA，带一个像样的 UA 比空着成功率高
            req.setValue("Aevis-iOS", forHTTPHeaderField: "User-Agent")

            let (downloaded, response) = try await URLSession.shared.download(for: req)
            staged = downloaded

            // 非 200 直接报码：把「服务器返回 403」给用户，比「网络不太稳定」有用一百倍
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw FontLinkError.status(http.statusCode)
            }

            let bytes = Self.fileSize(downloaded)
            guard bytes > 0 else { throw FontLinkError.emptyFile }
            guard bytes <= Self.linkMaxBytes else { throw FontLinkError.tooLarge(bytes) }

            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("aevis-font-\(UUID().uuidString).\(target.ext)")
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.moveItem(at: downloaded, to: dest)
            } catch {
                throw FontLinkError.stageFailed(error.localizedDescription)
            }
            staged = dest                        // 原文件已移走，清理点换成新路径

            let font = try FontStore.importFont(fromExternal: dest)
            reloadFonts()
            // `importFont` 只写了 UserDefaults，`@AppStorage` 要自己同步一次，否则本页
            // 「已导入列表」打勾了、预览区却还挂着上一个字体
            currentFontID = font.id
            linkText = ""
            showLinkSheet = false
            showTip("已安装「\(font.displayName)」", isError: false)
        } catch {
            // 失败留在 sheet 里、红字给真实原因；不关窗，用户可以改链接再点一次
            linkError = linkErrorText(error)
        }
    }

    /// 直链合法性校验（纯函数，不碰网络）：只收 **https** + 字体后缀。
    ///
    /// 细节都是被链接的真实形态逼出来的：
    ///   · 大小写：`.TTF` / `.OTF` 要认（站长写啥的都有）；
    ///   · 带 query：`https://x.com/a.ttf?v=2` 要能识别 —— 用 `url.path` 取后缀，
    ///     它天然不含 `?` 之后的参数（别自己 split("?")，会漏掉 `#` 和转义）；
    ///   · 前后空白 / 零宽字符：从别处复制粘贴常带，先清掉再解析，否则 `URL(string:)` 返回 nil。
    private static func fontLinkTarget(_ raw: String) throws -> (url: URL, ext: String) {
        let text = raw
            .replacingOccurrences(of: "\u{200B}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw FontLinkError.empty }

        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              !scheme.isEmpty,
              url.host?.isEmpty == false else {
            throw FontLinkError.badURL
        }
        // http 直接拒（不发请求）：字体要注册进 CoreText，来源必须是可验证的加密链路；
        // 而且 App 已开 ATS，明文请求本来也会被系统拦掉，不如当场说清楚。
        if scheme == "http" { throw FontLinkError.insecure }
        guard scheme == "https" else { throw FontLinkError.badURL }

        let ext = (url.path as NSString).pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext) else {
            throw FontLinkError.badExtension(ext)
        }
        return (url, ext)
    }

    /// 失败原因 → 给用户看的一句话。
    ///
    /// 分层：直链自己的错误（文案在 `FontLinkError` 里，逐条写清「下一步怎么做」）→
    /// 落盘 / 注册的错误（`FontStoreError` / `FilePorterError` 的 `errorDescription` 本身就是
    /// 人话，原样用）→ 传输层错误交给 `APIClient.userFacingMessage`（全工程唯一口径，
    /// 服务端/系统给了人话就用它，只在彻底没信息时才兜底）。
    private func linkErrorText(_ error: Error) -> String {
        if let e = error as? FontLinkError { return e.errorDescription ?? "下载失败" }
        if error is FontStoreError || error is FilePorterError {
            return error.localizedDescription
        }
        let ns = error as NSError
        let code = ns.domain == NSURLErrorDomain ? ns.code : 0
        let text = APIClient.userFacingMessage(code: code, serverMessage: ns.localizedDescription)
        return text.isEmpty ? "下载失败：\(ns.localizedDescription)" : text
    }

    /// 文件字节数（查不到就当 0，由调用方报「空文件」）
    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }


    // MARK: - 提示

    private func showTip(_ text: String, isError: Bool) {
        tip = text
        tipIsError = isError
        Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            await MainActor.run {
                // 期间又冒出新提示就别清掉
                if tip == text { tip = "" }
            }
        }
    }
}

// MARK: - 直链导入错误（2026-12-13）

/// 「从链接导入」专用的失败原因。
///
/// 为什么单开一个枚举而不复用 `FontStoreError`：那些是**文件层**的错误（不是字体 / 注册失败），
/// 这些是**链接层**的（不是我粘错 / 服务器不给 / 太大）。分开写才能做到「每条都说清下一步」——
/// 用户报过「什么叫网络不太稳定啊」，所以这里的文案一律带可执行动作，页面直接原样贴红字。
private enum FontLinkError: LocalizedError {
    /// 输入框是空的
    case empty
    /// 不是合法 URL / 不是 https
    case badURL
    /// 明文 http
    case insecure
    /// 后缀不是 ttf / otf / ttc
    case badExtension(String)
    /// 服务器不是 200
    case status(Int)
    /// 0 字节
    case emptyFile
    /// 超过 30 MB
    case tooLarge(Int)
    /// 搬到临时目录失败（沙盒满 / 权限）
    case stageFailed(String)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "先把字体直链粘进来"
        case .badURL:
            return "链接格式不对：要以 https:// 开头，并且直接指向 .ttf / .otf / .ttc 文件"
        case .insecure:
            return "只支持 https：这是 http 链接，明文下载的字体不会装进系统。把开头的 http:// 改成 https:// 再试"
        case .badExtension(let ext):
            return ext.isEmpty
                ? "链接里看不到文件后缀：要给直链（.ttf / .otf / .ttc），不是下载页或文章页"
                : "这个链接是 .\(ext) 文件：字体只支持 .ttf / .otf / .ttc"
        case .status(let code):
            return "服务器返回 \(code)"
        case .emptyFile:
            return "下载到的是 0 字节空文件：这个地址多半要登录，或者返回的是下载页"
        case .tooLarge(let bytes):
            return "文件太大（\(String(format: "%.1f", Double(bytes) / 1_048_576)) MB，上限 30MB）"
        case .stageFailed(let detail):
            return "存到本机失败：\(detail)"
        }
    }
}

