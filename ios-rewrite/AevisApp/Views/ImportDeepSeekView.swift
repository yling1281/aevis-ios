import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 导入 DeepSeek（主页「服务」宫格入口）。
///
/// 2026-12-12 重做：**全部在本机解析，不再把文件/链接丢给服务端**。
/// 官方导出包实测 45,416,491 字节 / 582 个 entry，传到生产机（3.9G 内存）扛不住，
/// 而且老接口只认「一个会话」，新包是 578 个会话 + 100MB+ 总量。
///
/// 三种输入统一成同一个结果：`[DSSessionRef]`（会话清单）→ 用户勾选 → 落地。
///
/// 1. **分享链接** `https://chat.deepseek.com/share/<shareId>`
///    → `GET https://chat.deepseek.com/api/v0/share/content?share_id=<shareId>`（免登录）
///    → `data.biz_data.messages`（和导出包里的 `messages[]` 同构），一个会话。
/// 2. **直链 zip**（华为云 OBS 签名链接等）→ `URLSession.download` 下到临时文件（不进内存）
///    → 再走本地 zip 解析。判定：Content-Type 含 zip / 文件头是 `PK\x03\x04`。
/// 3. **本地 zip / json**（`.fileImporter`）→ 复制到临时目录再映射解析（`mappedIfSafe`）。
///
/// 包结构（实测 v3 导出）：
/// ```
/// manifest.json                  {"export_format_version": 3}
/// user.json                      {"user_id": ..., "email": ...}
/// chat_session_index.json        [{"id","title","message_count","updated_at", ...}]
/// chat_sessions/<uuid>.json      × 578，正文在 messages[].fragments[type=RESPONSE].content
/// ```
/// 注意：`chat_session_index.json` 按名字排序排在 `chat_sessions/` 之前 —— 旧代码「取第一个
/// json」永远取到索引，所以一条对话也解析不出来。现在按索引里的 id 精确取会话文件。
///
/// 内存铁律：**绝不 `ZipReader.entries`（全解）**。用 `entryNames` 只读目录 + `entryData`
/// 单个解压，逐个释放；45MB 包全程峰值 ≈ 1 个会话 json（几百 KB）。
///
/// 落地：`LocalStore.merge(cloud:)` 按所选角色 pid 写进本地聊天，去重是 merge 自带的。
struct ImportDeepSeekView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var link = ""
    @State private var parsing = false
    @State private var importing = false
    @State private var errorText = ""
    @State private var showPicker = false
    /// 解析出的候选会话（倒序：新的在前）
    @State private var refs: [DSSessionRef] = []
    /// 索引里 `message_count == 0` 的空会话数（汇总里要说清楚跳过了几个）
    @State private var emptyCount = 0
    @State private var showSessions = false
    @State private var personas: [Persona] = []
    @State private var packs: [ImportedPack] = ImportedPack.load()
    @State private var toast = ""
    /// 「正在解析 12/578…」；空 = 不显示
    @State private var progress = ""
    /// 导入完成后的一行汇总（常驻，别只用 toast 一闪而过）
    @State private var summaryText = ""
    /// 大包落到本机临时目录，导入时重新映射，不长期占内存
    ///
    /// ⚠️ 2026-12-12 修复：原来 `.onDisappear { clearStagedZip() }`。iOS 在 push 出来的页面里
    /// **弹出 sheet 时就会触发宿主的 onDisappear**，于是「选完文件 → 弹会话勾选 sheet →
    /// 临时 zip 被删掉 → 点导入时每个会话都解不出来」——用户看到的是一条也导不进去。
    /// 现在只在「换文件 / 导入完成 / 进页面清陈旧文件」三处清理。
    @State private var stagedZip: URL?
    /// 展开详情的那个包（点一条看标题 / 条数 / 时间 / 角色，并可删除）
    @State private var expandedPack: UUID?
    /// 上一次解析是「本地文件」还是「链接」，决定错误行的「重试」按钮干什么
    @State private var lastInputWasLocal = false
    /// 上一次从 ImportInbox 取过的文件名（避免同一个坏文件在本次停留里被反复重试）
    @State private var lastInboxName = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("把 DeepSeek 的历史对话搬到 Aevis：分享链接、导出包直链、本地 zip / json 都行。"
                         + "解析全部在本机完成，文件不会上传服务器。")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    stepsCard
                    linkCard
                    localCard

                    if !progress.isEmpty { progressLine }
                    if !errorText.isEmpty { errorLine }
                    if !summaryText.isEmpty { summaryLine }
                    historySection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .background(Color.clear)
        // 2026-12-12：这一页隐藏了导航栏（自绘 topBar），系统宿主底色会挡住根层背景，自己垫一张
        .appBackground()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .overlay(alignment: .bottom) { toastBar }
        .task {
            purgeStaleTempZips()
            loadPersonas()
        }
        // 2026-12-12 入口修复 C：进页面先复位一次，绝不让上一次残留的 parsing=true 把按钮永久变灰。
        // ⚠️ 这里**不复位 `errorText`**：弹 sheet 后回到本页也会触发 onAppear，
        // 一复位就把刚算出来的错误文案吞掉（用户看到的就是「点了没反应」）。
        .onAppear {
            parsing = false
            importing = false
            progress = ""
            // 从微信/浏览器「用其他应用打开」进来的包：进来就自动接上，用户不用再点一次。
            consumeInboxIfAny()
        }
        // 停在本页时又被投递了一个文件（App 前台，onOpenURL 已经落进 ImportInbox）
        .onReceive(NotificationCenter.default.publisher(for: .aevisImportArrived)) { _ in
            consumeInboxIfAny()
        }
        // 这里**不能**清 stagedZip：本页 push 在 NavigationStack 里，弹出会话勾选 sheet 时
        // 宿主会收到 onDisappear，一清就等于把用户刚选的包扔掉（导入时全解不出正文）。
        // 陈旧临时文件由 `purgeStaleTempZips()` 在进页面时按时间清。
        // 2026-12-12 入口修复 B：`.fileImporter` 不挂在这一层（和下面的 `.sheet` 同级会互相吞），
        // 挪到 `localCard` 里。这一层只留 `.sheet`。
        .sheet(isPresented: $showSessions) {
            DSSessionSheet(
                refs: refs,
                emptyCount: emptyCount,
                personas: personas,
                defaultSelected: defaultSelection(refs)
            ) { picked, persona in
                Task { await land(picked, into: persona) }
            }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 2) {
            Button { dismiss() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                    Text("导入 DeepSeek")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    // MARK: - 三步说明

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("从哪拿数据")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            stepRow(1, "分享链接：DeepSeek 会话右上角「分享」→ 复制链接（chat.deepseek.com/share/…）")
            stepRow(2, "导出包：DeepSeek › 设置 › 数据管理 › 导出历史会话，得到一个 zip 或一个下载直链")
            stepRow(3, "粘链接或选本地文件 › 勾选要导入的会话 › 选角色 › 按时间顺序写进聊天记录")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        // 2026-12-13（液态玻璃补全）：实色 `AE.card` 面板 → 统一玻璃底座；圆角 16 不变。
        .glassSurface(cornerRadius: 16)
    }

    private func stepRow(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(AE.accentDeep, in: Circle())
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 链接

    private var linkCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                TextField("粘贴分享链接或 zip 直链", text: $link)
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit { if canSubmit { Task { await parseLink() } } }
                if !link.isEmpty {
                    Button { link = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button { Task { await parseLink() } } label: {
                HStack(spacing: 6) {
                    if parsing { ProgressView().controlSize(.mini).tint(.white) }
                    Text(parsing ? "正在解析…" : "开始解析")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(AE.accentDeep, in: Capsule())
                .opacity(canSubmit ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit || parsing)
        }
        .padding(14)
        // 2026-12-13（液态玻璃补全）：实色 `AE.card` 面板 → 统一玻璃底座；圆角 16 不变。
        .glassSurface(cornerRadius: 16)
    }

    private var canSubmit: Bool {
        !parsing && !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 本地包

    private var localCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { openPicker() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 14, weight: .medium))
                    Text(parsing ? "正在解析…" : "导入本地 zip / json")
                        .font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(AE.accent)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            // 只被「正在解析」挡住；`importing` 不该挡选文件（那会把按钮一起变灰，像是坏了）
            .disabled(parsing)

            Text("支持 DeepSeek 导出的 zip（自动列 chat_sessions/ 里的会话、用 chat_session_index.json 补标题）、"
                 + "单个会话 json，或分享接口返回的 json。单文件上限 128MB，全程本机解析、不上传服务器。")
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        // 2026-12-12 修复：
        // · `allowedContentTypes` 显式写全 zip / json，再用 `.data` / `.item` 兜底 —— DeepSeek 包经
        //   浏览器/微信转存后常被系统判成 `public.item` / `public.data`，只写 `.zip` 时选择器里是灰的；
        // · 取消（`CocoaError.userCancelled`）不再报错，否则用户点「取消」会看到一句看不懂的英文；
        // · 空选择（某些文件提供方返回空数组）显式提示，不再静默什么都不发生。
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.zip, .json, .data, .item],
            allowsMultipleSelection: false
        ) { result in
            handlePick(result)
        }
    }

    /// 点「导入本地 zip / json」：先把状态复位，再弹选择器。
    /// 两个真实坑都在这里兜住：
    /// · 上一次留下 `parsing = true` → 按钮是灰的、点了没反应；
    /// · `showPicker` 卡在 true（上次选择器没正常收场）→ 再赋 true 没有任何变化、也弹不出来。
    private func openPicker() {
        guard !parsing else {
            errorText = "上一次解析还没结束。稍等几秒，或返回再进来一次。"
            return
        }
        errorText = ""
        summaryText = ""
        lastInputWasLocal = true
        showSessions = false
        if showPicker {
            showPicker = false
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                showPicker = true
            }
            return
        }
        showPicker = true
    }

    /// 取走 `Documents/ImportInbox/` 里别人「用其他应用打开 / 拷贝到 Aevis」递进来的文件。
    ///
    /// 走的是**同一条** `parseLocalFile`，不另写一套解析。
    /// 解析成功（没落 `errorText`）才从队列里删掉；失败就留着，用户下次进页面还能再试。
    /// `lastInboxName` 防止「解析失败的文件」在同一次停留里被 `onAppear` 反复重试。
    private func consumeInboxIfAny() {
        guard !parsing, !importing else { return }
        guard let url = ImportInbox.pending().first else { return }
        guard url.lastPathComponent != lastInboxName else { return }
        lastInboxName = url.lastPathComponent
        lastInputWasLocal = true
        Task { @MainActor in
            await parseLocalFile(url)
            if errorText.isEmpty { ImportInbox.remove(url) }
        }
    }

    private func handlePick(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                errorText = "没拿到文件（选择器返回空）。再点一次「导入本地 zip / json」试试。"
                return
            }
            Task { await parseLocalFile(url) }
        case .failure(let error):
            // 用户点「取消」不是错误，别弹一句英文 Cocoa 错误吓人。
            if Self.isCancelled(error) { return }
            errorText = "打开文件选择器失败：\(Self.readablePickError(error))"
        }
    }

    // MARK: - 状态行

    private var progressLine: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini).tint(AE.accent)
            Text(progress)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var errorLine: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(AE.warm)
            Text(errorText)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            // 每种失败都给一条可重试的路：本地文件重开选择器，链接重试解析。
            // 老版本只有一句错文案，用户只能退出去重进。
            Button {
                if lastInputWasLocal {
                    openPicker()
                } else if !link.dsTrimmed.isEmpty {
                    Task { await parseLink() }
                } else {
                    errorText = ""
                }
            } label: {
                Text(lastInputWasLocal ? "重选文件" : "重试")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AE.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(AE.warm.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var summaryLine: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(AE.accent)
            Text(summaryText)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 已导入的包

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("已导入的包")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("\(packs.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 0)
                if !packs.isEmpty {
                    Button {
                        packs = []
                        ImportedPack.save(packs)
                    } label: {
                        Text("清空记录")
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if packs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 24))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                    Text("还没有导入包")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                // 2026-12-13（液态玻璃补全）：实色 `AE.card` 面板 → 统一玻璃底座；圆角 14 不变。
                .glassSurface(cornerRadius: 14)
            } else {
                ForEach(packs) { pack in
                    packRow(pack)
                }
            }
        }
    }

    /// 一条导入记录：点一下展开「标题 / 条数 / 导入时间 / 目标角色」，并能在里面删掉这条记录。
    /// 之前是不可点的静态卡片，用户点了没反应，也没法删错的记录。
    private func packRow(_ pack: ImportedPack) -> some View {
        let open = expandedPack == pack.id
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    expandedPack = open ? nil : pack.id
                }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pack.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(open ? 4 : 2)
                            .multilineTextAlignment(.leading)
                        Text(pack.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                VStack(alignment: .leading, spacing: 6) {
                    packDetailRow("标题", pack.title)
                    packDetailRow("消息", pack.detailCountText)
                    packDetailRow("导入时间", pack.atText)
                    packDetailRow("目标角色", pack.personaName.dsTrimmed.isEmpty ? "未命名角色" : pack.personaName)
                    HStack(spacing: 8) {
                        Button(role: .destructive) {
                            deletePack(pack)
                        } label: {
                            Text("删除这条包")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(AE.warm, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Text("只删这条导入记录，聊天记录里已导入的消息不会回滚")
                            .font(.system(size: 10))
                            .foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        // 2026-12-13（液态玻璃补全）：实色 `AE.card` 面板 → 统一玻璃底座；圆角 14 不变。
        .glassSurface(cornerRadius: 14)
    }

    private func packDetailRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(AE.textSecondary)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func deletePack(_ pack: ImportedPack) {
        packs.removeAll { $0.id == pack.id }
        if expandedPack == pack.id { expandedPack = nil }
        ImportedPack.save(packs)
        showToast("已删除这条导入记录")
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

    // MARK: - 数据

    private func loadPersonas() {
        var list = LocalStore.loadPersonas()
        if list.isEmpty { list = LocalStore.fallbackPersonas() }
        personas = list
    }

    /// 默认选中：按「新的在前」取前 `DSLimit.defaultPick` 个（只是默认勾选，不是上限）。
    private func defaultSelection(_ list: [DSSessionRef]) -> Set<String> {
        var out: Set<String> = []
        for ref in list {
            if out.count >= DSLimit.defaultPick { break }
            out.insert(ref.id)
        }
        return out
    }

    /// 入口修复 C：下载/解析可能一直挂着（网络不回包、provider 卡住、用户中途切走），
    /// 60 秒后强制把 `parsing` 复位。否则 `parsing` 永久为 true →
    /// 「导入本地 zip」和「开始解析」两个按钮一直是灰的，表现就是**能看、点不动**。
    private func parsingWatchdog(_ what: String) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, parsing else { return }
            parsing = false
            progress = ""
            errorText = "\(what)超过 60 秒还没结束，已中止。换个文件或稍后再试。"
        }
    }

    @MainActor
    private func parseLink() async {
        let raw = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            errorText = "请先粘贴 DeepSeek 分享链接或导出包直链"
            return
        }
        parsing = true
        errorText = ""
        summaryText = ""
        progress = ""
        lastInputWasLocal = false
        // 上一次的勾选表可能还挂着（`showSessions` 卡 true 会让下一次解析弹不出来）
        showSessions = false
        let watchdog = parsingWatchdog("下载解析")
        defer {
            watchdog.cancel()
            parsing = false
            progress = ""
        }
        do {
            // 1) 分享链接
            if let shareId = Self.shareID(from: raw) {
                progress = "正在读取 DeepSeek 分享会话…"
                let obj = try await Self.fetchShare(shareId: shareId)
                guard let conv = DSImport.conv(fromObject: obj) else {
                    throw DSMsg("这条分享里没有可读的对话内容（可能只有附件）")
                }
                refs = [DSSessionRef(conv: conv)]
                emptyCount = 0
                showSessions = true
                return
            }
            // 2) 直链：下载到临时文件，绝不 dataTask 进内存
            guard let url = Self.httpURL(raw) else {
                throw DSMsg("链接格式不对：只认 chat.deepseek.com/share/… 或 http(s) 的 zip 直链")
            }
            progress = "正在下载…"
            let (tmp, response) = try await URLSession.shared.download(from: url)
            defer { try? FileManager.default.removeItem(at: tmp) }

            let bytes = Self.fileSize(tmp)
            guard bytes > 0 else { throw DSMsg("下载到的文件是空的") }
            guard bytes <= DSLimit.fileBytes else {
                throw DSMsg("文件 \(Self.mbText(bytes))，超过 128MB 上限")
            }
            let ctype = ((response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let head = Self.headBytes(tmp, count: 4)
            let headIsZip = head.count >= 4
                && head[0] == 0x50 && head[1] == 0x4B && head[2] == 0x03 && head[3] == 0x04
            let looksZip = ctype.contains("zip") || headIsZip

            if looksZip {
                clearStagedZip()
                let staged = try Self.stage(tmp)
                stagedZip = staged
                try await loadZip(staged)
            } else {
                let data = try Data(contentsOf: tmp, options: .mappedIfSafe)
                if ChatArchiveZip.isZip(data) {
                    clearStagedZip()
                    let staged = try Self.stage(tmp)
                    stagedZip = staged
                    try await loadZip(staged)
                } else {
                    try loadJSON(data: data,
                                 hint: "这个链接返回的不是 zip 也不是 json（可能是下载页或登录页），"
                                     + "请改用导出包直链，或把 zip 下载到本机后再选文件")
                }
            }
        } catch {
            errorText = readable(error)
        }
    }

    @MainActor
    private func parseLocalFile(_ url: URL) async {
        parsing = true
        errorText = ""
        summaryText = ""
        progress = ""
        lastInputWasLocal = true
        showSessions = false
        let watchdog = parsingWatchdog("解析文件")
        defer {
            watchdog.cancel()
            parsing = false
            progress = ""
        }

        // 外部 URL（iCloud Drive / 微信 / 第三方 App 容器）必须先拿 security scope，
        // 否则 `Data(contentsOf:)` 会抛 "Permission denied" 或读到 0 字节。
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if !scoped && !FileManager.default.isReadableFile(atPath: url.path) {
            errorText = "没有权限读这个文件。先在「文件」App 里把它下载到本机"
                + "（iCloud 的小云朵图标消失后再选），然后重试。"
            return
        }

        do {
            // ⚠️ 别用 `fileSize == 0` 判「空文件」：iCloud 占位文件 / 云盘提供方经常取不到
            // fileSize（返回 0），旧代码在这里直接报「这个文件是空的」—— 用户明明选的是
            // 一个 45MB 的导出包，这就是「本地文件导入几乎都不行」的头号原因。
            let declared = Self.fileSize(url)
            if declared > DSLimit.fileBytes {
                throw DSFail.tooLarge(Self.mbText(declared))
            }

            // ① 先只读 4 个字节判 zip：45MB 的包没必要整读一遍只为看魔数
            //    （旧代码 `Data(contentsOf:)` 整读 → 45MB 常驻，再拷一份到 tmp，峰值翻倍）。
            let head = Self.headBytes(url, count: 4)
            if Self.isZipHead(head) {
                try await stageAndLoadZip(url)
                return
            }

            // ② 不是 zip：按 json 文本整读。上限与页面文案一致（都是 128MB）——
            //    旧代码这里卡 32MB，和文案对不上，大一点的单会话 json 会被莫名拒绝。
            let data: Data
            do {
                data = try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                throw DSFail.readFailed(error.localizedDescription)
            }
            guard !data.isEmpty else { throw DSFail.emptyFile }
            if data.count > DSLimit.fileBytes {
                throw DSFail.tooLarge(Self.mbText(data.count))
            }
            // head 读不到（个别提供方不给 FileHandle）时，这里再判一次，别把 zip 当 json 解
            if ChatArchiveZip.isZip(data) {
                try await stageAndLoadZip(url)
                return
            }
            guard data.count <= DSLimit.jsonBytes else {
                throw DSFail.notJSON(Self.mbText(data.count))
            }
            try loadJSON(data: data,
                         hint: "这个文件不是 DeepSeek 导出的 zip，也不是能认的 json")
        } catch {
            errorText = readable(error)
        }
    }

    /// 把外部文件拷进 tmp 再解析 zip。拷一份是因为 security scope 一交还，
    /// 后面勾选完真正导入时（几秒到几分钟后）原 URL 可能已经读不到了。
    @MainActor
    private func stageAndLoadZip(_ url: URL) async throws {
        progress = "正在准备文件…"
        clearStagedZip()
        do {
            stagedZip = try Self.stage(url)
        } catch {
            throw DSFail.stageFailed
        }
        guard let staged = stagedZip else { throw DSFail.stageFailed }
        try await loadZip(staged)
    }

    /// 解析 zip：先读目录（不解压）→ 找 `chat_session_index.json` → 生成会话清单。
    /// 只有**旧格式没有索引**时才逐个 entry 试解（上限 `DSLimit.scanCeiling`，只留元信息，不留正文）。
    @MainActor
    private func loadZip(_ url: URL) async throws {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw DSFail.readFailed(error.localizedDescription)
        }
        guard !data.isEmpty else { throw DSFail.emptyFile }
        // 空 zip（只有 EOCD，`PK\x05\x06`）交给下面的目录解析给出「空包」文案
        guard Self.isZipHead(Self.headBytes(url, count: 4)) || ChatArchiveZip.isZip(data) else {
            throw DSFail.notZipArchive
        }

        progress = "正在读取压缩包目录…"
        let names: [String]
        do {
            names = try ZipReader.entryNames(data)
        } catch {
            // ZipReader 的报错文案（truncated / noCentralDirectory）本来就是中文，直接透传
            throw DSMsg(Self.zipErrorText(error))
        }
        let files = DSImport.payloadFiles(names)
        guard !files.isEmpty else { throw DSFail.emptyArchive }

        // 索引读不动不算致命（下面还有逐 entry 扫一遍的兜底），但要留住这句真话 ——
        // 兜底也失败时，它才是用户能看到的唯一线索。以前这里是 `try?`，直接吞掉。
        var indexError: Error?
        if let indexName = DSImport.indexName(in: files) {
            do {
                if let raw = try ZipReader.entryData(data, name: indexName) {
                    let parsed = DSImport.refs(fromIndexData: raw, files: files)
                    if !parsed.refs.isEmpty {
                        refs = parsed.refs
                        emptyCount = parsed.empty
                        progress = ""
                        showSessions = true
                        return
                    }
                }
            } catch {
                indexError = error
            }
        }

        // 没有索引（老版本导出 / 手工打的包）：逐个 json 试
        var candidates = DSImport.sessionCandidates(files)
        if candidates.isEmpty {
            // 2026-12-13：有些包把会话全塞在一个 `conversations.json` / `chats.json` 里，
            // 严格列表把它们当「元数据」排掉了 → 用户看到「包里 N 个 json 但都不是对话正文」。
            // 兜底再放宽一轮（仍然排除 *index*.json / manifest.json / user.json）。
            candidates = DSImport.relaxedCandidates(files)
        }
        guard !candidates.isEmpty else {
            if let indexError {
                throw DSMsg("压缩包的会话索引读不出来：\(indexError.localizedDescription)"
                            + "。包里也没有别的会话 json，请重新从 DeepSeek 导出一份再试。")
            }
            throw DSFail.noSessionFiles(DSImport.archiveHint(files))
        }
        var out: [DSSessionRef] = []
        var empty = 0
        /// 第一条真实错误（解压失败 / CRC / 方法不支持…）。
        /// 2026-12-13：原来这里 `try?` 直接吞掉，几十个会话全解不开也只会报
        /// 「压缩包里没找到对话文件」，用户根本不知道是包坏了还是 App 不支持。
        var firstError: Error?
        var failCount = 0
        for (i, name) in candidates.enumerated() {
            progress = "正在解析 \(i + 1)/\(candidates.count)…"
            await Task.yield()
            if out.count >= DSLimit.scanCeiling { break }
            do {
                guard let entry = try ZipReader.entryData(data, name: name) else { continue }
                if let conv = DSImport.conv(fromData: entry) {
                    // 只留元信息，正文丢掉 —— 导入时重新按 entry 解，避免几百 MB 常驻
                    out.append(DSSessionRef(id: "entry:" + name,
                                            title: conv.title,
                                            messageCount: conv.messages.count,
                                            updatedAt: conv.updatedAt,
                                            entryName: name,
                                            conv: nil))
                } else {
                    empty += 1
                }
            } catch {
                failCount += 1
                if firstError == nil { firstError = error }
            }
        }
        guard !out.isEmpty else {
            if let firstError {
                throw DSMsg("压缩包能打开，但一个会话都解不出来：\(firstError.localizedDescription)"
                            + "（共试了 \(candidates.count) 个文件，失败 \(failCount) 个）。"
                            + "如果这个包是分卷/加密压缩的，请用 DeepSeek 原始导出的 zip。")
            }
            throw DSFail.noSessionFiles(DSImport.archiveHint(files))
        }
        if failCount > 0 {
            NSLog("[ImportDeepSeek] scan: \(failCount)/\(candidates.count) entries failed, first=\(firstError?.localizedDescription ?? "-")")
        }
        out.sort { a, b in a.updatedAt == b.updatedAt ? a.id < b.id : a.updatedAt > b.updatedAt }
        refs = out
        emptyCount = empty
        progress = ""
        showSessions = true
    }

    /// 解析 json（分享接口返回体 / 单会话文件 / 会话数组）。
    @MainActor
    private func loadJSON(data: Data, hint: String) throws {
        guard let obj = DSImport.jsonObject(data) else {
            // 分清两种：文本但结构不认识 / 根本不是文本（图片、别的压缩格式…）
            if DSImport.looksLikeText(data) {
                throw DSFail.unknownJSON
            }
            throw DSFail.notText
        }
        var list: [DSSessionRef] = []
        var empty = 0
        if let arr = obj as? [[String: Any]] {
            for item in arr {
                if let conv = DSImport.conv(fromObject: item) {
                    list.append(DSSessionRef(conv: conv))
                } else {
                    empty += 1
                }
            }
            guard !list.isEmpty else { throw DSFail.indexOnly }
        } else if let conv = DSImport.conv(fromObject: obj) {
            list.append(DSSessionRef(conv: conv))
        } else {
            throw DSMsg(hint)
        }
        list.sort { a, b in a.updatedAt == b.updatedAt ? a.id < b.id : a.updatedAt > b.updatedAt }
        refs = list
        emptyCount = empty
        showSessions = true
    }

    /// 落地：解析被选中的**全部**会话（不设条数/会话数上限），按时间从旧到新拼进同一个角色。
    @MainActor
    private func land(_ picked: [DSSessionRef], into persona: Persona) async {
        guard !importing else { return }
        importing = true
        errorText = ""
        summaryText = ""
        defer {
            importing = false
            progress = ""
        }

        let ordered = picked.sorted { a, b in
            a.updatedAt == b.updatedAt ? a.id < b.id : a.updatedAt < b.updatedAt
        }
        // zip 里挑出来的会话，正文要在这一步才解（识别时只留了元信息，省内存）。
        // 临时包不见了（被系统清、或上一次 onDisappear 误删）时**必须明说**，
        // 否则每个会话都解成 nil，最后只憋出一句「没有可导入的正文」——用户完全不知道为什么。
        let needsZip = ordered.contains { $0.conv == nil && $0.entryName != nil }
        var zip: Data?
        if needsZip {
            guard let url = stagedZip, FileManager.default.fileExists(atPath: url.path) else {
                errorText = "临时包不见了（可能是系统清理了临时文件）。请重新点「导入本地 zip / json」选一次这个包，"
                    + "勾选的会话会重新解一遍。"
                return
            }
            do {
                zip = try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                errorText = "临时包读不出来了（\(error.localizedDescription)），"
                    + "请重新点「导入本地 zip / json」选一次这个 zip。"
                return
            }
        }

        var rows: [[String: Any]] = []
        var skipped = 0
        var imported = 0
        var singleTitle = ""
        var newest = ""
        /// 解压/读取失败：单独计数 + 记住**第一条**真实原因（别只留最后一条，
        /// 最后一条往往是「临时文件读不到」这种次生错误，掩盖真正的原因）。
        var failed = 0
        var firstError: Error?

        for (i, ref) in ordered.enumerated() {
            progress = "正在导入 \(i + 1)/\(ordered.count)…"
            await Task.yield()
            var conv = ref.conv
            if conv == nil, let zip, let entry = ref.entryName {
                do {
                    guard let raw = try ZipReader.entryData(zip, name: entry) else {
                        failed += 1
                        if firstError == nil {
                            firstError = DSMsg("压缩包里找不到 \(entry)")
                        }
                        continue
                    }
                    conv = DSImport.conv(fromData: raw)
                } catch {
                    failed += 1
                    if firstError == nil { firstError = error }
                    continue
                }
            }
            guard let conv, !conv.messages.isEmpty else {
                skipped += 1
                continue
            }
            let mapped: [[String: Any]] = conv.messages.map { m in
                var row: [String: Any] = ["role": m.role, "content": m.content,
                                          "w": "", "i": "", "q": ""]
                // 消息自带时间就带上（`t` 是本地消息的时间戳口径，见 Models.swift:269/290）；
                // 缺的由 `LocalStore.merge` 按保序的近似补齐，不会全填同一个值。
                if let t = Self.epoch(m.createdAt) { row["t"] = t }
                return row
            }
            rows.append(contentsOf: mapped)
            imported += 1
            singleTitle = conv.title
            if conv.updatedAt > newest { newest = conv.updatedAt }
        }

        guard !rows.isEmpty else {
            // 分清两种失败：**解不开**（包坏了 / 不支持）和**解开但没有正文**（只有附件/思考）。
            // 以前不管哪种都报「没有可导入的正文」，等于把真正的原因藏起来。
            if let firstError {
                errorText = "解压失败：\(firstError.localizedDescription)"
                    + "（成功 \(imported) 个，失败 \(failed) 个）。"
                    + "如果这个包是从微信/网盘转存过的，先在电脑上确认能正常解压，或重新从 DeepSeek 导出一次。"
            } else {
                errorText = "选中的会话里没有可导入的正文（可能只有附件或思考过程）"
            }
            return
        }

        let added = LocalStore.merge(cloud: [persona.id: rows])
        let packTitle = imported == 1 ? singleTitle : "DeepSeek 导出包（\(imported) 个会话）"
        let pack = ImportedPack(
            title: packTitle.isEmpty ? "DeepSeek 会话" : packTitle,
            count: rows.count,
            dateText: Self.dateText(newest),
            personaName: persona.name,
            added: added,
            at: Date()
        )
        packs.insert(pack, at: 0)
        // 2026-12-12：这里原来 `if packs.count > 30 { prefix(30) }`，会把导入历史静默截断。
        // 纯本地场景下没理由丢记录，直接全留（单条 ~100 字节，几百次导入也就几十 KB）。
        ImportedPack.save(packs)

        var parts: [String] = [
            "共识别 \(refs.count + emptyCount) 个会话",
            "导入 \(rows.count) 条消息"
        ]
        if added != rows.count { parts.append("新增 \(added) 条") }
        if skipped > 0 { parts.append("跳过 \(skipped) 个空会话") }
        if failed > 0 {
            parts.append("\(failed) 个会话解不开已跳过"
                         + (firstError.map { "（\($0.localizedDescription)）" } ?? ""))
        }
        summaryText = parts.joined(separator: " · ")

        // 2026-12-13：正文已经在上面全部落库，这份 45MB 的临时 zip 没用了。
        // 以前只在「换文件」时清，一直躺到下次进页 6 小时才被扫掉。
        clearStagedZip()

        if added > 0 {
            showToast("导入 \(added) 条")
        } else {
            showToast("这些消息之前已经导入过了")
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await MainActor.run { withAnimation { toast = "" } }
        }
    }

    /// 错误 → 一句人话。`DSFail` / `DSMsg` / `ChatArchiveZipError` 自带中文，
    /// 其它（Foundation / URLSession）兜一层中文前缀，别把 `NSURLErrorDomain -1009` 甩给用户。
    private func readable(_ error: Error) -> String {
        if let fail = error as? DSFail { return fail.errorDescription ?? "解析失败，稍后再试" }
        if let msg = error as? DSMsg { return msg.errorDescription ?? "解析失败，稍后再试" }
        if let zip = error as? ChatArchiveZipError { return zip.errorDescription ?? "压缩包解析失败" }
        if error is DecodingError { return "这个文件的结构不认识（不是 DeepSeek 导出的格式）" }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet:
                return "网络断了，连上再试一次"
            case NSURLErrorTimedOut:
                return "下载超时，换个网络或稍后再试"
            default:
                return "下载失败（网络错误 \(ns.code)），稍后再试"
            }
        }
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "解析失败，稍后再试" : "解析失败：\(text)"
    }

    private func clearStagedZip() {
        if let url = stagedZip { try? FileManager.default.removeItem(at: url) }
        stagedZip = nil
    }

    /// 进页面时清一次本页留在 tmp 的旧包（> 6 小时）。
    /// 原来靠 `onDisappear` 清，结果弹 sheet 时就把正在用的包删了（见 `stagedZip` 注释）。
    private func purgeStaleTempZips() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
        guard let list = try? fm.contentsOfDirectory(at: dir,
                                                    includingPropertiesForKeys: [.contentModificationDateKey],
                                                    options: [.skipsHiddenFiles])
        else { return }
        let cut = Date().addingTimeInterval(-6 * 3600)
        for url in list where url.lastPathComponent.hasPrefix("aevis-ds-") {
            // 正在用的那个别删
            if let stagedZip, url.standardizedFileURL == stagedZip.standardizedFileURL { continue }
            let at = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if at < cut { try? fm.removeItem(at: url) }
        }
    }
}

// MARK: - 输入判定 / 文件工具

/// 只保留**内存保护**类的阈值：会话数 / 消息条数**不设上限**。
///
/// 2026-12-12 用户明确要求：聊天数据是纯本地存储、不上传服务器，本地没有存储成本，
/// 任何「一次最多导 N 个会话 / M 条消息」都是在无理由地丢用户的对话 —— 全部删掉。
/// 下面两项是「不设就没法读」的保护，性质不同，保留：
private enum DSLimit {
    /// 单文件上限 128MB（旧代码 43MB 的包就被卡住；安卓同值，别只改一边）
    static let fileBytes = 128 * 1024 * 1024
    /// 单个 json 上限。**必须与文案一致**：页面写「单文件上限 128MB」，
    /// 旧代码这里偷偷卡 32MB，大一点的单会话 json 会被莫名拒绝，用户以为是坏了。
    static let jsonBytes = 128 * 1024 * 1024
    /// 默认勾选数量（新的在前）。**只是默认勾选，不是上限**，用户可以全选。
    static let defaultPick = 20
    /// 无索引的包里最多试解多少个 json（只影响「识别」这一步，不丢已识别的会话；
    /// 510 个会话的包如果只扫 120 个就等于隐性截断，所以放宽到 2000）。
    static let scanCeiling = 2000
}

private extension ImportDeepSeekView {
    /// `https://chat.deepseek.com/share/<id>?from=…` → `<id>`
    static func shareID(from raw: String) -> String? {
        guard let range = raw.range(of: "chat.deepseek.com/share/") else { return nil }
        var rest = String(raw[range.upperBound...])
        if let cut = rest.firstIndex(where: { ch in
            ch == "?" || ch == "#" || ch == "/" || ch == " " || ch == "\n"
        }) {
            rest = String(rest[..<cut])
        }
        let id = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    static func httpURL(_ raw: String) -> URL? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.hasPrefix("http://") || t.hasPrefix("https://") else { return nil }
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// 分享接口：免登录，`data.biz_code == 0` 才算成功，正文在 `data.biz_data`。
    static func fetchShare(shareId: String) async throws -> [String: Any] {
        var comps = URLComponents(string: "https://chat.deepseek.com/api/v0/share/content")
        comps?.queryItems = [URLQueryItem(name: "share_id", value: shareId)]
        guard let url = comps?.url else { throw DSMsg("分享链接格式不对") }

        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://chat.deepseek.com/share/\(shareId)", forHTTPHeaderField: "Referer")
        req.setValue(DSImport.mobileUA, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw DSMsg("分享链接没有响应，检查网络后再试")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw DSMsg(http.statusCode == 404
                        ? "这条分享不存在或已被删除"
                        : "分享接口返回 HTTP \(http.statusCode)")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DSMsg("分享接口返回的不是 JSON")
        }
        let code = (root["code"] as? Int) ?? -1
        guard code == 0 else {
            let msg = ((root["msg"] as? String) ?? "").dsTrimmed
            throw DSMsg(msg.isEmpty ? "分享链接无效或已失效" : msg)
        }
        let box = (root["data"] as? [String: Any]) ?? [:]
        let bizCode = (box["biz_code"] as? Int) ?? 0
        guard bizCode == 0 else {
            let msg = ((box["biz_msg"] as? String) ?? "").dsTrimmed
            throw DSMsg(msg.isEmpty ? "分享链接无效或已失效" : msg)
        }
        return (box["biz_data"] as? [String: Any]) ?? [:]
    }

    static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }

    /// `.fileImporter` 的 completion 在用户点「取消」时也会走 `.failure(CocoaError.userCancelled)`。
    /// 不识别它就会出现「我按个取消，屏幕上冒出一句英文错误」。
    static func isCancelled(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSUserCancelledError { return true }
        return ns.code == NSUserCancelledError
    }

    /// 文件选择器自身失败的文案（不是文件内容的问题）。
    static func readablePickError(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError {
            return "没有权限读这个文件，先在「文件」App 里把它下载到本机再选"
        }
        return ns.localizedDescription
    }

    /// `ZipReader` 抛的错已经是中文，这里只补一句「怎么办」。
    static func zipErrorText(_ error: Error) -> String {
        let base = (error as? ChatArchiveZipError)?.errorDescription
            ?? error.localizedDescription
        return "\(base)。如果这个包是分卷/加密压缩的，请用 DeepSeek 原始导出的 zip。"
    }

    static func headBytes(_ url: URL, count: Int) -> [UInt8] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        return [UInt8](handle.readData(ofLength: count))
    }

    /// 文件头是不是 `PK\x03\x04`（普通 zip）/ `PK\x05\x06`（空 zip）。
    static func isZipHead(_ head: [UInt8]) -> Bool {
        guard head.count >= 4, head[0] == 0x50, head[1] == 0x4B else { return false }
        return (head[2] == 0x03 && head[3] == 0x04) || (head[2] == 0x05 && head[3] == 0x06)
    }

    /// 复制到临时目录：`.fileImporter` 给的 security-scoped URL 在作用域结束后可能不可读，
    /// 而导入是几秒后再按 entry 解压，必须自己持有一份。
    static func stage(_ src: URL) throws -> URL {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("aevis-ds-\(UUID().uuidString).zip")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: src, to: dest)
        return dest
    }

    static func mbText(_ bytes: Int) -> String {
        String(format: "%.1fMB", Double(bytes) / 1_048_576.0)
    }

    /// `2026-09-14T09:56:57.104Z` → `2026-09-14`；空 → 无时间戳
    static func dateText(_ raw: String) -> String {
        let t = raw.dsTrimmed
        return t.isEmpty ? "无时间戳" : String(t.prefix(10))
    }

    /// ISO8601 文本 → 秒级时间戳（本地消息行 `t` 的口径，见 `Models.swift:290`）。
    ///
    /// DeepSeek 的时间带毫秒（`…T09:56:57.104Z`），`ISO8601DateFormatter` 默认不认，
    /// 所以两个 formatter 都试一遍；纯秒/毫秒数字也认（老格式导出）。
    /// 拿不到就返回 nil —— 交给 `LocalStore.merge` 补「保序的近似」，不要在这里瞎填 0。
    ///
    /// formatter 必须是**静态复用**：一次导入几万条消息，每条 new 两个 formatter 会明显卡主线程。
    private static let isoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func epoch(_ raw: String) -> Double? {
        let t = raw.dsTrimmed
        guard !t.isEmpty else { return nil }
        if let sec = Double(t) {
            guard sec > 0 else { return nil }
            // 毫秒级（>1e12）先换算成秒，和 `DSImport.isoSeconds` 同口径
            return sec > 1e12 ? sec / 1000 : sec
        }
        if let d = isoFraction.date(from: t) { return d.timeIntervalSince1970 }
        if let d = isoPlain.date(from: t) { return d.timeIntervalSince1970 }
        return nil
    }
}

// MARK: - 本地错误（文案原样上屏，不走 APIClient 的码表）

private struct DSMsg: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// 本地解析的**分类**错误（2026-12-12）。
///
/// 原来所有失败都憋成一句 `DSMsg`，用户看到的是「解析失败」而不知道是文件不对、太大、
/// 还是权限问题。现在每类一句人话 —— 页面上的错误行会原样显示，并给「重选文件」按钮。
private enum DSFail: LocalizedError {
    /// 0 字节
    case emptyFile
    /// 超过 128MB；参数是「45.3MB」这种人类可读大小
    case tooLarge(String)
    /// `Data(contentsOf:)` 失败；参数是系统原文
    case readFailed(String)
    /// 既不是 zip 也不是 json，且超了 json 上限
    case notJSON(String)
    /// 不是文本（图片 / 别的压缩格式 / 二进制）
    case notText
    /// 是 json，但结构不认识
    case unknownJSON
    /// 是 DeepSeek 的索引文件，里面没有正文
    case indexOnly
    /// 文件头不是 PK
    case notZipArchive
    /// zip 里一个文件都没有
    case emptyArchive
    /// zip 里没有会话文件；参数是「这个包里都有啥」的提示
    case noSessionFiles(String)
    /// 拷到临时目录失败
    case stageFailed

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "这个文件是空的（0 字节）。请在 DeepSeek 里重新导出一次，"
                + "或在「文件」App 里确认这个文件已经下载到本机。"
        case .tooLarge(let size):
            return "这个文件 \(size)，超过 128MB 上限。可以在电脑上解压后只挑要的会话 json 导进来。"
        case .readFailed(let why):
            return "读这个文件失败（\(why)）。如果是 iCloud 里的文件，"
                + "先在「文件」App 里点一下下载（云朵图标消失），再重试。"
        case .notJSON(let size):
            return "这个文件 \(size)，既不是 zip 也不是能读的 json。请确认选的是 DeepSeek 导出的 zip。"
        case .notText:
            return "这个文件不是 DeepSeek 导出的 zip / json：既不是压缩包，也不是文本"
                + "（可能是图片或别的格式）。"
        case .unknownJSON:
            return "这个 json 的结构不认识：既没有 messages 数组，也不是 chat_session_index 索引。"
                + "请选 chat_sessions/ 下的会话 json，或整个导出包的 zip。"
        case .indexOnly:
            return "这个 json 是会话索引（只有标题和条数），里面没有对话正文。"
                + "请改选 chat_sessions/ 下的会话 json，或者整个导出包的 zip。"
        case .notZipArchive:
            return "这个文件不是 ZIP 压缩包（文件头不是 PK）。可能没下载完整，重新下载一次再试。"
        case .emptyArchive:
            return "这个压缩包里一个文件都没有（空包）。请重新导出一次。"
        case .noSessionFiles(let hint):
            return "压缩包里没找到对话文件。\(hint)"
        case .stageFailed:
            return "把文件拷进 App 的临时目录失败（可能磁盘空间不够）。清理一下空间再试。"
        }
    }
}

private extension String {
    var dsTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - 会话 / 消息 / 导入历史

private struct ImportMsg {
    let id: Int
    var role: String
    var content: String
    var createdAt: String
}

/// 一个已解析的会话（只在内存里活一小会儿）。
private struct ImportConv {
    var title: String
    var messages: [ImportMsg]
    /// DeepSeek 的 `updated_at`（ISO8601 带毫秒），用于排序 / 展示
    var updatedAt: String
}

/// 会话清单里的一行（zip 里未必已经解析，导入时再按 `entryName` 解）。
private struct DSSessionRef: Identifiable {
    let id: String
    var title: String
    /// 索引里的 `message_count`；未知则为 nil（老格式导出）
    var messageCount: Int?
    var updatedAt: String
    var entryName: String?
    /// 已解析好的会话（分享链接 / 直接给的 json）；zip 里的是 nil
    var conv: ImportConv?

    init(id: String, title: String, messageCount: Int?, updatedAt: String,
         entryName: String?, conv: ImportConv?) {
        self.id = id
        self.title = title
        self.messageCount = messageCount
        self.updatedAt = updatedAt
        self.entryName = entryName
        self.conv = conv
    }

    init(conv: ImportConv) {
        self.init(id: "conv-" + UUID().uuidString,
                  title: conv.title,
                  messageCount: conv.messages.count,
                  updatedAt: conv.updatedAt,
                  entryName: nil,
                  conv: conv)
    }

    var displayTitle: String {
        let t = title.dsTrimmed
        return t.isEmpty ? DSImport.fallbackTitle : t
    }

    var countText: String {
        guard let count = messageCount else { return "条数未知" }
        return "\(count) 条"
    }

    var dateText: String {
        let t = updatedAt.dsTrimmed
        guard !t.isEmpty else { return "无时间戳" }
        return String(t.prefix(10))
    }
}

/// 「已导入的包」本机记录（UserDefaults，JSON）。服务端不存导入历史。
private struct ImportedPack: Identifiable, Codable {
    var id = UUID()
    var title: String
    var count: Int
    var dateText: String
    var personaName: String
    var added: Int
    var at: Date

    var subtitle: String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        var parts = ["\(count) 条"]
        if dateText != "无时间戳" { parts.append(dateText) }
        parts.append("到「\(personaName)」")
        if added != count { parts.append("新增 \(added) 条") }
        parts.append(f.string(from: at) + " 导入")
        return parts.joined(separator: " · ")
    }

    /// 展开详情用：「12 条（新增 10）」
    var detailCountText: String {
        added == count ? "\(count) 条" : "\(count) 条（本次新增 \(added)）"
    }

    /// 展开详情用：完整到分钟
    var atText: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: at)
    }

    private static let key = "aevis.deepseek.importedPacks"

    static func load() -> [ImportedPack] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([ImportedPack].self, from: data)
        else { return [] }
        return list
    }

    static func save(_ list: [ImportedPack]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

// MARK: - 解析（DeepSeek 导出格式的唯一真源，别在别处再写一套）

private enum DSImport {
    static let fallbackTitle = "和 DeepSeek 的对话"
    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// 取文件名。**同时认 `/` 和 `\`**：Windows 上 `Compress-Archive` / 资源管理器打的包，
    /// 条目名是 `chat_sessions\s-1.json`（反斜杠），只按 `/` 切会让 basename 变成整条路径，
    /// 索引就永远对不上会话文件（用户那边表现为「导入 0 个」）。
    static func baseName(_ path: String) -> String {
        guard let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else {
            return path
        }
        return String(last)
    }

    /// 去掉目录项 / `__MACOSX` / 隐藏文件（macOS 打的包会混进来）。
    static func payloadFiles(_ names: [String]) -> [String] {
        names.filter { name in
            guard !name.hasSuffix("/"), !name.hasSuffix("\\") else { return false }
            let low = name.lowercased()
            guard !low.contains("__macosx") else { return false }
            guard !baseName(low).hasPrefix(".") else { return false }
            return true
        }
    }

    /// 索引文件（按 basename 找，root 或子目录都能命中）。
    static func indexName(in files: [String]) -> String? {
        if let exact = files.first(where: { baseName($0).lowercased() == "chat_session_index.json" }) {
            return exact
        }
        // 兜底：名字里带 index 且是 json（个别导出改名叫 sessions_index.json）
        return files.first { name in
            let b = baseName(name).lowercased()
            return b.hasSuffix(".json") && b.contains("index")
        }
    }

    /// 元数据 / 不是会话的文件。
    static func isMeta(_ name: String) -> Bool {
        let b = baseName(name).lowercased()
        if b == "manifest.json" || b == "user.json" || b == "chat_session_index.json"
            || b == "settings.json" || b == "personas.json"
            || b == "chat.json" || b == "chats.json" || b == "conversations.json" {
            return true
        }
        // 任何 *index*.json 都是索引，不是会话正文（老代码把 chat_session_index.json 当会话解析 → 0 条）
        if b.hasSuffix(".json") && b.contains("index") { return true }
        return false
    }

    /// 会话文件可能放在哪个目录里（DeepSeek 导出用 chat_sessions/，别人手打的包常是
    /// conversations/、sessions/、data/，甚至没有目录直接摊在根上）。
    private static let sessionDirs = ["chat_sessions/", "conversations/", "sessions/", "data/"]

    private static func isSessionPath(_ name: String) -> Bool {
        let low = name.lowercased()
        return sessionDirs.contains { dir in
            let win = dir.replacingOccurrences(of: "/", with: "\\")
            return low.hasPrefix(dir) || low.hasPrefix(win)
                || low.contains("/" + dir) || low.contains("\\" + dir)
        }
    }

    /// 可能是会话的 json：优先会话目录下的，其余排后面。
    static func sessionCandidates(_ files: [String]) -> [String] {
        let jsons = files.filter { name in
            let low = name.lowercased()
            guard low.hasSuffix(".json") || low.hasSuffix(".jsonl") else { return false }
            return !isMeta(name)
        }
        let sessions = jsons.filter { isSessionPath($0) }
        let others = jsons.filter { !isSessionPath($0) }
        return sessions + others
    }

    /// 放宽版候选：连 `conversations.json` / `chats.json` / 单个会话数组也试。
    ///
    /// 只在严格版为空时用。仍然排除 `*index*.json`（真的只有标题没有正文）、
    /// `manifest.json`、`user.json` —— 这三个永远解析不出会话，没必要为它们解压。
    static func relaxedCandidates(_ files: [String]) -> [String] {
        files.filter { name in
            let low = name.lowercased()
            guard low.hasSuffix(".json") || low.hasSuffix(".jsonl") else { return false }
            let b = baseName(low)
            if b.contains("index") || b == "manifest.json" || b == "user.json" { return false }
            return true
        }
    }

    /// 包里「都有啥」——用于「没找到会话文件」时给用户一句能对照的话。
    static func archiveHint(_ files: [String]) -> String {
        guard !files.isEmpty else { return "这个包里是空的。" }
        let jsons = files.filter { $0.lowercased().hasSuffix(".json") }
        let listing = files.prefix(4).map { baseName($0) }.joined(separator: "、")
        if jsons.isEmpty {
            return "包里没有任何 json（前几个文件：\(listing)）。这不像 DeepSeek 导出的会话包。"
        }
        return "包里有 \(jsons.count) 个 json（前几个：\(listing)），但都不是对话正文。"
            + "DeepSeek 导出包应有 chat_sessions/<id>.json。"
    }

    /// `chat_session_index.json` → 会话清单（带 `message_count`，不用解任何会话文件）。
    static func refs(fromIndexData data: Data,
                     files: [String]) -> (refs: [DSSessionRef], empty: Int) {
        guard let rows = jsonObject(data) as? [[String: Any]] else {
            return ([], 0)
        }
        var byBase: [String: String] = [:]
        for f in files {
            let b = baseName(f).lowercased()
            if byBase[b] == nil { byBase[b] = f }
        }
        // 索引里的 id 有时不是文件名（比如带前缀），最后再按「文件名包含 id」兜一层
        func sessionEntry(for sid: String) -> String? {
            if let hit = byBase[(sid + ".json").lowercased()] { return hit }
            let low = sid.lowercased()
            if let hit = byBase.first(where: { $0.key == low + ".jsonl" })?.value { return hit }
            return files.first { baseName($0).lowercased().contains(low) }
        }
        var out: [DSSessionRef] = []
        var empty = 0
        for row in rows {
            guard let sid = (row["id"] as? String)?.dsTrimmed, !sid.isEmpty else { continue }
            let count = intValue(row["message_count"]) ?? intValue(row["messages_count"])
            if let count, count <= 0 {
                empty += 1
                continue
            }
            guard let entry = sessionEntry(for: sid) else { continue }
            let title = ((row["title"] as? String) ?? "").dsTrimmed
            let updated = tsText(row["updated_at"]) ?? tsText(row["inserted_at"]) ?? ""
            out.append(DSSessionRef(id: sid,
                                    title: title,
                                    messageCount: count,
                                    updatedAt: updated,
                                    entryName: entry,
                                    conv: nil))
        }
        out.sort { a, b in a.updatedAt == b.updatedAt ? a.id < b.id : a.updatedAt > b.updatedAt }
        return (out, empty)
    }

    /// 解析 JSON，**自动吃掉 UTF-8 BOM**。
    /// `JSONSerialization` 遇到 BOM 会直接报错，而 Windows / 部分导出工具写的 json 带 BOM，
    /// 用户看到的就是「结构不认识」。
    static func jsonObject(_ data: Data) -> Any? {
        var body = data
        if body.count >= 3 {
            let head = [UInt8](body.prefix(3))
            if head[0] == 0xEF, head[1] == 0xBB, head[2] == 0xBF {
                body = Data(body.dropFirst(3))
            }
        }
        return try? JSONSerialization.jsonObject(with: body)
    }

    /// 是不是「看起来像文本」（用来区分「json 结构不认识」和「根本不是文本」）。
    /// 只在文件不大时做判断，避免为几十 MB 的二进制白造一个 String。
    static func looksLikeText(_ data: Data) -> Bool {
        if data.count <= 8 * 1024 * 1024 { return String(data: data, encoding: .utf8) != nil }
        let probe = data.prefix(4096)
        return !probe.contains(0)
    }

    static func conv(fromData data: Data) -> ImportConv? {
        guard let obj = jsonObject(data) else { return nil }
        return conv(fromObject: obj)
    }

    /// 兼容：单会话文件 / 分享接口包装（`data.biz_data`）/ 裸 `{"messages":[…]}` / 数组。
    static func conv(fromObject obj: Any) -> ImportConv? {
        if let arr = obj as? [[String: Any]] {
            // 数组一般是会话列表，取第一条有正文的
            for item in arr {
                if let parsed = conv(fromObject: item) { return parsed }
            }
            return nil
        }
        guard let root = obj as? [String: Any] else { return nil }
        // 分享接口多包了两层：{"data":{"biz_data":{...}}}
        if let inner = root["biz_data"] as? [String: Any], let parsed = conv(fromObject: inner) {
            return parsed
        }
        if let inner = root["data"] as? [String: Any], let parsed = conv(fromObject: inner) {
            return parsed
        }
        let rows = (root["messages"] as? [[String: Any]])
            ?? (root["chat_messages"] as? [[String: Any]])
            ?? []
        guard !rows.isEmpty else { return nil }
        let title = ((root["title"] as? String) ?? "").dsTrimmed
        let updated = tsText(root["updated_at"]) ?? tsText(root["inserted_at"]) ?? ""
        return conv(messages: rows, title: title, updatedAt: updated)
    }

    static func conv(messages rows: [[String: Any]],
                     title: String,
                     updatedAt: String) -> ImportConv? {
        var list: [ImportMsg] = []
        list.reserveCapacity(rows.count)
        for (idx, row) in rows.enumerated() {
            // 实测导出是 `"USER"` / `"ASSISTANT"` 大写，老格式是小写，两边都认。
            // `system` / `tool` 不是对话正文（老代码把它们全当 assistant 塞进聊天记录）。
            let rawRole = ((row["role"] as? String) ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let role: String
            switch rawRole {
            case "user", "human": role = "user"
            case "assistant", "ai", "model", "bot": role = "assistant"
            default: continue
            }
            let isUser = role == "user"
            // 用户这一轮只有附件（没有 REQUEST 正文）→ 留占位，否则整轮问答缺「提问」那一半；
            // ASSISTANT 只有 THINK/FILE 的轮次不占位（纯思考不该进正文）。
            let body = text(of: row) ?? (isUser ? attachmentPlaceholder(of: row) : nil)
            guard let content = body, !content.isEmpty else { continue }
            let at = tsText(row["inserted_at"])
                ?? tsText(row["created_at"])
                ?? tsText(row["createdAt"]) ?? ""
            list.append(ImportMsg(id: idx, role: role, content: content, createdAt: at))
        }
        guard !list.isEmpty else { return nil }
        let head = title.dsTrimmed
        return ImportConv(title: head.isEmpty ? fallbackTitle : head,
                          messages: list,
                          updatedAt: updatedAt)
    }

    /// 整数兜底：`message_count` 在不同来源里出现过 `578` / `"578"` / `578.0`。
    static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s.dsTrimmed) }
        return nil
    }

    /// 时间字段 → 展示 / 排序用的字符串。既认 ISO8601 文本，也认秒 / 毫秒数字
    /// （老代码只认 String，数字时间戳的包排序会全乱，显示成「无时间戳」）。
    static func tsText(_ value: Any?) -> String? {
        if let s = value as? String {
            let t = s.dsTrimmed
            return t.isEmpty ? nil : t
        }
        if let n = value as? NSNumber { return isoSeconds(n.doubleValue) }
        return nil
    }

    /// 秒 / 毫秒时间戳 → ISO8601（`2026-09-14T09:56:57Z`）。明显不在合理区间的当成脏数据丢掉。
    static func isoSeconds(_ raw: Double) -> String? {
        guard raw > 0 else { return nil }
        var sec = raw
        if sec > 1e12 { sec /= 1000 }               // 毫秒
        guard sec > 978_307_200, sec < 4_102_444_800 else { return nil }
        let f = ISO8601DateFormatter()
        return f.string(from: Date(timeIntervalSince1970: sec))
    }

    /// 正文片段的类型白名单。
    ///
    /// ⚠️ 用户正文在 **`REQUEST`** 里、AI 正文在 **`RESPONSE`** 里 —— 只认 RESPONSE 会把
    /// **每一句用户提问都丢掉**（真实包抽样 40 个会话：`USER/REQUEST` 2885 条 vs
    /// `ASSISTANT/RESPONSE` 2991 条），导进去只剩一串没有提问的 AI 回答。
    ///
    /// 不进正文的：`THINK`（思考过程）/ `CONTENT_RISK`（风控提示）/ `TIP`（免责声明）/
    /// `TOOL_SEARCH` 等 `TOOL_*`（工具调用）/ `FILE`（附件，导出包里没有本体）。
    /// `TEMPLATE_RESPONSE` 是官方兜底话术，算正文，保住轮次。
    ///
    /// 按**类型**判定、不按 role 分两套：role 大小写在不同来源里不一致（`"USER"` / `"user"`）。
    static let textFragmentTypes: Set<String> = ["RESPONSE", "REQUEST", "TEXT", "TEMPLATE_RESPONSE"]

    /// 正文；取不到就交给 `attachmentPlaceholder` 兜（只对用户轮）。
    static func text(of row: [String: Any]) -> String? {
        if let fragments = row["fragments"] as? [[String: Any]] {
            var parts: [String] = []
            for f in fragments {
                let type = ((f["type"] as? String) ?? "").uppercased()
                guard textFragmentTypes.contains(type) else { continue }
                let c = contentText(f["content"])
                if !c.isEmpty { parts.append(c) }
            }
            if !parts.isEmpty { return parts.joined(separator: "\n\n") }
        }
        // 老格式 / 裸 messages：正文直接在 content 上
        let plain = contentText(row["content"])
        return plain.isEmpty ? nil : plain
    }

    /// `content` 可能是字符串，也可能是 `{"text": …}` / `[{…}]` 这种嵌套（部分导出工具会包一层），
    /// 老代码 `as? String` 一律取不到 → 整条消息被静默丢掉。
    static func contentText(_ value: Any?) -> String {
        if let s = value as? String { return s.dsTrimmed }
        if let box = value as? [String: Any] {
            for key in ["text", "content", "value", "body"] {
                if let inner = box[key] {
                    let t = contentText(inner)
                    if !t.isEmpty { return t }
                }
            }
            return ""
        }
        if let arr = value as? [Any] {
            // 富文本片段数组：只收字符串项，别把图片结构当正文
            let parts = arr.map { contentText($0) }.filter { !$0.isEmpty }
            return parts.joined(separator: "\n\n")
        }
        return ""
    }

    /// 用户轮只有附件时的占位文案（导出包里 `export_path` 常为 null，没有本体可拿）。
    ///
    /// - 一个附件：`[图片] 《剥离计划：前男友破产之后》.docx`
    /// - 多个：`[图片] a.png、b.webp（共 3 个）`
    /// - 没有文件名：`[图片]`
    ///
    /// 没有 `FILE` 片段时返回 nil（这一轮就真的没东西，正常跳过）。
    static func attachmentPlaceholder(of row: [String: Any]) -> String? {
        guard let fragments = row["fragments"] as? [[String: Any]] else { return nil }
        var names: [String] = []
        var hasFile = false
        for f in fragments {
            guard ((f["type"] as? String) ?? "").uppercased() == "FILE" else { continue }
            hasFile = true
            let files = (f["files"] as? [[String: Any]]) ?? []
            for file in files {
                let name = fileText(file)
                if !name.isEmpty { names.append(name) }
            }
            // 有的来源把文件名直接放在 FILE 片段上（没有 files 数组）
            if files.isEmpty {
                let name = fileText(f)
                if !name.isEmpty { names.append(name) }
            }
        }
        guard hasFile else { return nil }
        if names.isEmpty { return "[图片]" }
        if names.count == 1 { return "[图片] \(names[0])" }
        let head = names.prefix(2).joined(separator: "、")
        return "[图片] \(head)（共 \(names.count) 个）"
    }

    /// 附件名：导出包 / 分享接口都是 `file_name`，个别形状只有 `name`。
    private static func fileText(_ dict: [String: Any]) -> String {
        ((dict["file_name"] as? String) ?? (dict["name"] as? String) ?? "").dsTrimmed
    }
}

// MARK: - 选会话 → 选角色

private struct DSSessionSheet: View {
    let refs: [DSSessionRef]
    let emptyCount: Int
    let personas: [Persona]
    var onConfirm: ([DSSessionRef], Persona) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var asking = false

    init(refs: [DSSessionRef],
         emptyCount: Int,
         personas: [Persona],
         defaultSelected: Set<String>,
         onConfirm: @escaping ([DSSessionRef], Persona) -> Void) {
        self.refs = refs
        self.emptyCount = emptyCount
        self.personas = personas
        self.onConfirm = onConfirm
        _selected = State(initialValue: defaultSelected)
    }

    private var picked: [DSSessionRef] {
        refs.filter { selected.contains($0.id) }
    }

    /// 已选会话的条数合计（未知条数的按 0 算，只是给用户看个量级）
    private var pickedMessages: Int {
        picked.reduce(0) { $0 + ($1.messageCount ?? 0) }
    }

    private var canImport: Bool {
        !picked.isEmpty && !personas.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    summaryBlock
                    LazyVStack(spacing: 8) {
                        ForEach(refs) { ref in
                            row(ref)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 12)
            }
            .background(Color.clear)
            .navigationTitle("选择会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                        .font(.system(size: 14))
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
        }
        .glassSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("导入到哪个角色？", isPresented: $asking, titleVisibility: .visible) {
            ForEach(personas) { persona in
                Button(persona.name.isEmpty ? "未命名角色" : persona.name) {
                    let list = picked
                    onConfirm(list, persona)
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(picked.count) 个会话、约 \(pickedMessages) 条消息会按时间顺序接到这个角色的聊天记录后面。")
        }
    }

    private var summaryBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(headerText)
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text("已选 \(picked.count) 个 · \(pickedMessages) 条")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                Button {
                    selected = []
                } label: {
                    Text("全不选")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 2026-12-13（液态玻璃补全）：实色 `AE.card` 面板 → 统一玻璃底座；圆角 14 不变。
        .glassSurface(cornerRadius: 14)
    }

    private var headerText: String {
        var text = "共识别 \(refs.count + emptyCount) 个会话"
        if emptyCount > 0 { text += "，跳过 \(emptyCount) 个空会话" }
        text += "。会话数和消息条数都不设上限（只存本机，不上传服务器），"
        text += "默认按最新的往后勾选（最多 \(DSLimit.defaultPick) 个）。"
        return text
    }

    private func row(_ ref: DSSessionRef) -> some View {
        let on = selected.contains(ref.id)
        return Button {
            toggle(ref)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(on ? AE.accent : AE.textSecondary.opacity(0.55))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ref.displayTitle)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text("\(ref.countText) · 最后 \(ref.dateText)")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? AE.accentSoft : AE.card,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            Button {
                if personas.isEmpty { return }
                asking = true
            } label: {
                Text(personas.isEmpty
                     ? "还没有角色，先去聊天页创建一个"
                     : "导入 \(picked.count) 个会话（\(pickedMessages) 条）")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(AE.accentDeep, in: Capsule())
                    .opacity(canImport ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!canImport)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
    }

    /// 勾选 / 取消勾选。**没有任何上限**（纯本地存储），勾多少导多少。
    private func toggle(_ ref: DSSessionRef) {
        if selected.contains(ref.id) {
            selected.remove(ref.id)
            return
        }
        selected.insert(ref.id)
    }
}
