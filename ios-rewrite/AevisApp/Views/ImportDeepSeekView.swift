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
    @State private var stagedZip: URL?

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
        .task { loadPersonas() }
        // 2026-12-12 入口修复 C：进页面先复位一次，绝不让上一次残留的 parsing=true 把按钮永久变灰
        .onAppear {
            parsing = false
            importing = false
            errorText = ""
            progress = ""
        }
        .onDisappear { clearStagedZip() }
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
        .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
        .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var canSubmit: Bool {
        !parsing && !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 本地包

    private var localCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showPicker = true } label: {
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
            .disabled(parsing || importing)

            Text("支持 DeepSeek 导出的 zip（自动读 chat_session_index.json 列出全部会话）、"
                 + "单个会话 json，或分享接口返回的 json。单文件上限 128MB，全程本机解析。")
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        // 2026-12-12 入口修复 A+B：`allowedContentTypes: [.data]` 全放行
        // （DeepSeek 导出包经浏览器/微信转存后常被系统判成 `public.data`，
        // 只写 .zip/.json 时选择器里文件是灰的、手指点不动）；类型改由 `parseLocalFile`
        // 里的魔数自己判断。挂在 localCard 这一层，避免和根层的 `.sheet` 争 presentation。
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { Task { await parseLocalFile(url) } }
            case .failure(let error):
                errorText = "选文件失败：\(error.localizedDescription)"
            }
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
                .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                ForEach(packs) { pack in
                    packRow(pack)
                }
            }
        }
    }

    private func packRow(_ pack: ImportedPack) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(pack.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(pack.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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

    /// 默认选中：按「新的在前」取前 20 个，且总消息数不超过 `DSLimit.messages`。
    private func defaultSelection(_ list: [DSSessionRef]) -> Set<String> {
        var out: Set<String> = []
        var messages = 0
        for ref in list {
            if out.count >= DSLimit.defaultPick { break }
            let add = ref.messageCount ?? 0
            if messages + add > DSLimit.messages { break }
            out.insert(ref.id)
            messages += add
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
        let watchdog = parsingWatchdog("解析文件")
        defer {
            watchdog.cancel()
            parsing = false
            progress = ""
        }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let bytes = Self.fileSize(url)
            guard bytes > 0 else { throw DSMsg("这个文件是空的") }
            guard bytes <= DSLimit.fileBytes else {
                throw DSMsg("文件 \(Self.mbText(bytes))，超过 128MB 上限")
            }
            // 类型只看内容、不看扩展名：从浏览器/微信/QQ 转存到「文件」App 后扩展名常常丢了，
            // 系统一律报 `public.data`，靠扩展名（`.zip` / `.json`）判断会整片误杀。
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard !data.isEmpty else { throw DSMsg("这个文件是空的") }

            // ① 前 4 字节 `PK\x03\x04` → zip
            if ChatArchiveZip.isZip(data) {
                clearStagedZip()
                progress = "正在准备文件…"
                let staged = try Self.stage(url)
                stagedZip = staged
                try await loadZip(staged)
                return
            }
            // ② 不是 zip：按 UTF-8 文本当 json 读（导出的单会话 json 一般 < 2MB，
            //    超过 32MB 基本是误选，不冒 JSONSerialization 爆内存的险）
            guard bytes <= DSLimit.jsonBytes else {
                throw DSMsg("这个文件 \(Self.mbText(bytes))，既不是 zip 也不是能读的 json"
                            + "（超过 32MB），请选 DeepSeek 导出的 zip 包")
            }
            // ③ 连 UTF-8 都不是 → 明确说清楚，别让用户对着「没反应」猜
            guard String(data: data, encoding: .utf8) != nil else {
                throw DSMsg("这个文件不是 DeepSeek 导出的 zip / json（读不出是压缩包，也不是文本）")
            }
            try loadJSON(data: data, hint: "这个文件不是 DeepSeek 导出的 json")
        } catch {
            errorText = readable(error)
        }
    }

    /// 解析 zip：先读目录（不解压）→ 找 `chat_session_index.json` → 生成会话清单。
    /// 只有**旧格式没有索引**时才逐个 entry 试解（最多扫 120 个，只留元信息，不留正文）。
    @MainActor
    private func loadZip(_ url: URL) async throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard ChatArchiveZip.isZip(data) else { throw DSMsg("这个文件不是 ZIP 压缩包") }

        progress = "正在读取压缩包目录…"
        let names = try ZipReader.entryNames(data)
        let files = DSImport.payloadFiles(names)
        guard !files.isEmpty else { throw DSMsg("这个压缩包是空的") }

        if let indexName = DSImport.indexName(in: files),
           let raw = try? ZipReader.entryData(data, name: indexName) {
            let parsed = DSImport.refs(fromIndexData: raw, files: files)
            if !parsed.refs.isEmpty {
                refs = parsed.refs
                emptyCount = parsed.empty
                progress = ""
                showSessions = true
                return
            }
        }

        // 没有索引（老版本导出 / 手工打的包）：逐个 json 试
        let candidates = DSImport.sessionCandidates(files)
        guard !candidates.isEmpty else {
            throw DSMsg("压缩包里没有会话 json，不像 DeepSeek 导出的会话包")
        }
        var out: [DSSessionRef] = []
        var empty = 0
        for (i, name) in candidates.enumerated() {
            progress = "正在解析 \(i + 1)/\(candidates.count)…"
            await Task.yield()
            if out.count >= DSLimit.scanCeiling { break }
            // `try?` 已拍平：抛错和「名字不命中」都落成 nil，一起跳过
            guard let entry = try? ZipReader.entryData(data, name: name) else { continue }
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
        }
        guard !out.isEmpty else {
            throw DSMsg("压缩包里没有解析出对话，导出的包可能不完整")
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
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            throw DSMsg(hint)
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
        } else if let conv = DSImport.conv(fromObject: obj) {
            list.append(DSSessionRef(conv: conv))
        } else {
            empty = 1
        }
        guard !list.isEmpty else { throw DSMsg(hint) }
        list.sort { a, b in a.updatedAt == b.updatedAt ? a.id < b.id : a.updatedAt > b.updatedAt }
        refs = list
        emptyCount = empty
        showSessions = true
    }

    /// 落地：只解析被选中的会话（最多 60 个），按时间从旧到新拼进同一个角色。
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
        var zip: Data?
        if ordered.contains(where: { $0.conv == nil }), let url = stagedZip {
            zip = try? Data(contentsOf: url, options: .mappedIfSafe)
        }

        var rows: [[String: Any]] = []
        var skipped = 0
        var overCap = 0
        var imported = 0
        var singleTitle = ""
        var newest = ""

        for (i, ref) in ordered.enumerated() {
            progress = "正在导入 \(i + 1)/\(ordered.count)…"
            await Task.yield()
            var conv = ref.conv
            if conv == nil, let zip, let entry = ref.entryName,
               let raw = try? ZipReader.entryData(zip, name: entry) {
                conv = DSImport.conv(fromData: raw)
            }
            guard let conv, !conv.messages.isEmpty else {
                skipped += 1
                continue
            }
            if rows.count + conv.messages.count > DSLimit.messages {
                overCap += 1
                continue
            }
            let mapped: [[String: Any]] = conv.messages.map { m in
                ["role": m.role, "content": m.content, "w": "", "i": "", "q": ""]
            }
            rows.append(contentsOf: mapped)
            imported += 1
            singleTitle = conv.title
            if conv.updatedAt > newest { newest = conv.updatedAt }
        }

        guard !rows.isEmpty else {
            errorText = "选中的会话里没有可导入的正文（可能只有附件或思考过程）"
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
        if packs.count > 30 { packs = Array(packs.prefix(30)) }
        ImportedPack.save(packs)

        var parts: [String] = [
            "共识别 \(refs.count + emptyCount) 个会话",
            "导入 \(rows.count) 条消息"
        ]
        if added != rows.count { parts.append("新增 \(added) 条") }
        if skipped > 0 { parts.append("跳过 \(skipped) 个空会话") }
        if overCap > 0 { parts.append("\(overCap) 个会话超出 \(DSLimit.messages) 条总上限，未导入") }
        summaryText = parts.joined(separator: " · ")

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

    private func readable(_ error: Error) -> String {
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "解析失败，稍后再试" : text
    }

    private func clearStagedZip() {
        if let url = stagedZip { try? FileManager.default.removeItem(at: url) }
        stagedZip = nil
    }
}

// MARK: - 上限 / 输入判定 / 文件工具

/// 一次导入的硬上限（与安卓对齐）。
private enum DSLimit {
    /// 单文件上限 128MB（旧代码 43MB 的包就被卡住）
    static let fileBytes = 128 * 1024 * 1024
    /// 单个 json 上限 32MB（导出的单会话 json 一般 < 2MB）
    static let jsonBytes = 32 * 1024 * 1024
    /// 一次最多导入的会话数
    static let sessions = 60
    /// 一次最多导入的消息条数（合计）。
    ///
    /// 2026-12-12 由 5000 提到 20000：真实包「最新 60 个会话」合计 5,215 条，
    /// 5000 会把最后一个会话从中间截断，用户看到半个对话。~40k 条纯文本在本地
    /// SQLite 里也就 20MB 量级，宁可多存一点也不截断（超了仍然红字明说）。
    static let messages = 20000
    /// 默认勾选数量（新的在前）
    static let defaultPick = 20
    /// 无索引时最多扫多少个 json（够挑 60 个就够了）
    static let scanCeiling = 120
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

    static func headBytes(_ url: URL, count: Int) -> [UInt8] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        return [UInt8](handle.readData(ofLength: count))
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
}

// MARK: - 本地错误（文案原样上屏，不走 APIClient 的码表）

private struct DSMsg: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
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

    static func baseName(_ path: String) -> String {
        guard let last = path.split(separator: "/").last else { return path }
        return String(last)
    }

    /// 去掉目录项 / `__MACOSX` / 隐藏文件（macOS 打的包会混进来）。
    static func payloadFiles(_ names: [String]) -> [String] {
        names.filter { name in
            guard !name.hasSuffix("/") else { return false }
            let low = name.lowercased()
            guard !low.contains("__macosx") else { return false }
            guard !baseName(low).hasPrefix(".") else { return false }
            return true
        }
    }

    /// 索引文件（按 basename 找，root 或子目录都能命中）。
    static func indexName(in files: [String]) -> String? {
        files.first { baseName($0).lowercased() == "chat_session_index.json" }
    }

    static func isMeta(_ name: String) -> Bool {
        let b = baseName(name).lowercased()
        return b == "manifest.json" || b == "user.json" || b == "chat_session_index.json"
            || b == "settings.json" || b == "personas.json"
            || b == "chat.json" || b == "chats.json"
    }

    /// 可能是会话的 json：优先 `chat_sessions/` 下的，其余排后面。
    static func sessionCandidates(_ files: [String]) -> [String] {
        let jsons = files.filter { $0.lowercased().hasSuffix(".json") && !isMeta($0) }
        let sessions = jsons.filter { $0.lowercased().hasPrefix("chat_sessions/") }
        let others = jsons.filter { !$0.lowercased().hasPrefix("chat_sessions/") }
        return sessions + others
    }

    /// `chat_session_index.json` → 会话清单（带 `message_count`，不用解任何会话文件）。
    static func refs(fromIndexData data: Data,
                     files: [String]) -> (refs: [DSSessionRef], empty: Int) {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return ([], 0)
        }
        var byBase: [String: String] = [:]
        for f in files {
            let b = baseName(f)
            if byBase[b] == nil { byBase[b] = f }
        }
        var out: [DSSessionRef] = []
        var empty = 0
        for row in rows {
            guard let sid = (row["id"] as? String)?.dsTrimmed, !sid.isEmpty else { continue }
            let count = row["message_count"] as? Int
            if let count, count <= 0 {
                empty += 1
                continue
            }
            guard let entry = byBase[sid + ".json"] else { continue }
            let title = ((row["title"] as? String) ?? "").dsTrimmed
            let updated = ((row["updated_at"] as? String)
                           ?? (row["inserted_at"] as? String) ?? "")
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

    static func conv(fromData data: Data) -> ImportConv? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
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
        let updated = ((root["updated_at"] as? String)
                       ?? (root["inserted_at"] as? String) ?? "")
        return conv(messages: rows, title: title, updatedAt: updated)
    }

    static func conv(messages rows: [[String: Any]],
                     title: String,
                     updatedAt: String) -> ImportConv? {
        var list: [ImportMsg] = []
        list.reserveCapacity(rows.count)
        for (idx, row) in rows.enumerated() {
            // 实测导出是 `"USER"` / `"ASSISTANT"` 大写，老格式是小写，两边都认
            let rawRole = ((row["role"] as? String) ?? "").lowercased()
            let isUser = rawRole == "user"
            let role = isUser ? "user" : "assistant"
            // 用户这一轮只有附件（没有 REQUEST 正文）→ 留占位，否则整轮问答缺「提问」那一半；
            // ASSISTANT 只有 THINK/FILE 的轮次不占位（纯思考不该进正文）。
            let body = text(of: row) ?? (isUser ? attachmentPlaceholder(of: row) : nil)
            guard let content = body, !content.isEmpty else { continue }
            let at = ((row["inserted_at"] as? String)
                      ?? (row["created_at"] as? String)
                      ?? (row["createdAt"] as? String) ?? "")
            list.append(ImportMsg(id: idx, role: role, content: content, createdAt: at))
        }
        guard !list.isEmpty else { return nil }
        let head = title.dsTrimmed
        return ImportConv(title: head.isEmpty ? fallbackTitle : head,
                          messages: list,
                          updatedAt: updatedAt)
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
                let c = ((f["content"] as? String) ?? "").dsTrimmed
                if !c.isEmpty { parts.append(c) }
            }
            if !parts.isEmpty { return parts.joined(separator: "\n\n") }
        }
        // 老格式 / 裸 messages：正文直接在 content 上
        let plain = ((row["content"] as? String) ?? "").dsTrimmed
        return plain.isEmpty ? nil : plain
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
                let name = (((file["file_name"] as? String) ?? (file["name"] as? String)) ?? "").dsTrimmed
                if !name.isEmpty { names.append(name) }
            }
        }
        guard hasFile else { return nil }
        if names.isEmpty { return "[图片]" }
        if names.count == 1 { return "[图片] \(names[0])" }
        let head = names.prefix(2).joined(separator: "、")
        return "[图片] \(head)（共 \(names.count) 个）"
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
    @State private var limitText = ""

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

    /// 已选会话的条数合计（未知条数的按 0 算，导入时还会再兜一次上限）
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
                    if !limitText.isEmpty {
                        Text(limitText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.warm)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AE.warm.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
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
                Text("已选 \(picked.count) / \(DSLimit.sessions) 个 · \(pickedMessages) 条")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                Button {
                    selected = []
                    limitText = ""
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
        .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var headerText: String {
        var text = "共识别 \(refs.count + emptyCount) 个会话"
        if emptyCount > 0 { text += "，跳过 \(emptyCount) 个空会话" }
        text += "。一次最多导入 \(DSLimit.sessions) 个会话 / \(DSLimit.messages) 条消息，"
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
                    Text("\(ref.countText) · \(ref.dateText)")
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

    /// 勾选：超过会话数上限 / 消息总数上限就**明说**，不静默截断。
    private func toggle(_ ref: DSSessionRef) {
        if selected.contains(ref.id) {
            selected.remove(ref.id)
            limitText = ""
            return
        }
        if selected.count >= DSLimit.sessions {
            limitText = "一次最多导入 \(DSLimit.sessions) 个会话，超出部分不会导入，先取消几个再选。"
            return
        }
        let add = ref.messageCount ?? 0
        if pickedMessages + add > DSLimit.messages {
            limitText = "一次最多导入 \(DSLimit.messages) 条消息，这个会话加上就超了，超出部分不会导入。"
            return
        }
        selected.insert(ref.id)
        limitText = ""
    }
}
