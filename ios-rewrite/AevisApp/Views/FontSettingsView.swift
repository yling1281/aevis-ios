import SwiftUI
import UniformTypeIdentifiers

/// 字体设置页（2026-12-12）。
///
/// 干什么：用户从「文件」App 里挑一个自己下载的字体（ttf / otf / ttc）→ 真正拷进
/// `Documents/Fonts/` → 注册进 CoreText → 立刻能在聊天里生效。不是「弹个选择器就完事」。
///
/// 两条链路：
///   · 选文件 `.fileImporter(allowedContentTypes: [.font])` —— 系统 `UIDocumentPickerViewController`，
///     只认 UniformTypeIdentifiers，零第三方库；
///   · 拷文件 `FontStore.importFont(fromExternal:)` → `FilePorter.copyIn`，
///     security-scoped 的 start / stop 在 `FilePorter` 里，这页不用管。
///
/// 换字体即时生效：`@AppStorage("aevisFontID")` 一改，body 就重算，
/// 预览区和会话页读的都是同一个 key，不用重启 App。
///
/// 注：入口暂未挂到设置页（本轮只交付页面本身），接线时
/// `NavigationLink { FontSettingsView() }` 即可。
struct FontSettingsView: View {
    /// 当前选中字体的文件名；空串 = 系统默认。key 直接用 `FontStore.currentKey`，不写死字符串免得对不上。
    @AppStorage(FontStore.currentKey) private var currentFontID: String = ""

    @State private var fonts: [AevisFont] = []
    @State private var showImporter = false
    @State private var tip = ""
    @State private var tipIsError = false
    @State private var pendingDelete: AevisFont? = nil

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
        .task { fonts = FontStore.installed() }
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
                    fonts = FontStore.installed()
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

            Text("从「文件」App 里选 ttf / otf / ttc。导入后只在本机生效，不会上传；单个文件上限 32 MB。")
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    /// 选完文件：逐个真正拷进 App（`FontStore.importFont` 里会 startAccessingSecurityScopedResource），
    /// 成功的立刻设为当前字体；失败的把 `errorDescription` 原样给用户看。
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let e):
            showTip("导入失败：\(e.localizedDescription)", isError: true)
        case .success(let urls):
            guard !urls.isEmpty else { return }
            var ok: [AevisFont] = []
            var failText = ""
            for url in urls {
                do {
                    ok.append(try FontStore.importFont(fromExternal: url))
                } catch {
                    failText = error.localizedDescription
                }
            }
            fonts = FontStore.installed()
            if let last = ok.last {
                currentFontID = last.id
                FontStore.setCurrent(last.id)
            }
            if ok.isEmpty {
                showTip("导入失败：\(failText.isEmpty ? "读不了这个文件" : failText)", isError: true)
            } else if failText.isEmpty {
                showTip("已导入 \(ok.count) 个字体，并设为当前字体", isError: false)
            } else {
                showTip("成功 \(ok.count) 个，有 \(urls.count - ok.count) 个没导进来：\(failText)", isError: true)
            }
        }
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
