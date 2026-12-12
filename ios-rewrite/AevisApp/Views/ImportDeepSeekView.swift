import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 导入 DeepSeek（主页「服务」宫格入口）。
///
/// 真实链路（后端 `srv_edit/aevis_import.py`）：
///   `POST /v1/import/deepseek/parse`
///     · `{"url":"<分享链接/直链>"}`       —— 服务端下载 + 解包（白名单域名 + SSRF 防护）
///     · `{"url":"<整段 JSON 文本>"}`      —— 也认（本地 zip 我们解出 json 后走这条）
///   200 `{code:0,data:{title,count,messages:[{role,content,createdAt}],truncated}}`
///   4xx `{code,data:null,msg:"人话"}` → `APIClient` 抛 `APIError.http(code,msg)`，界面原样显示
///
/// 注意：后端返回的是**一个会话**（title + messages），不是 `convs[]` 数组。
/// 所以「已导入的包」是本机自己记的导入历史（UserDefaults），不是服务端列表。
///
/// 本地 zip：用工程自带的 `ZipReader`（`Core/ChatArchiveZip.swift`）解出里面第一个
/// `*.json`，把文本当 `url` 传给服务端做宽容解析 —— 客户端不重复实现 DeepSeek 的格式矩。
/// 落地：`LocalStore.merge(cloud:)` 按所选角色 pid 写进本地聊天，去重是 merge 自带的。
struct ImportDeepSeekView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var link = ""
    @State private var parsing = false
    @State private var importing = false
    @State private var errorText = ""
    @State private var showPicker = false
    @State private var pending: ImportConv? = nil
    @State private var personas: [Persona] = []
    @State private var packs: [ImportedPack] = ImportedPack.load()
    @State private var toast = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("把 DeepSeek 的历史对话搬到 Aevis：先导出，再粘链接或选本地包，"
                         + "最后挑一个角色按时间顺序写进聊天记录。")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    stepsCard
                    linkCard
                    localCard

                    if !errorText.isEmpty { errorLine }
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
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.zip, .json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { Task { await parseLocalFile(url) } }
            case .failure(let error):
                errorText = "选文件失败：\(error.localizedDescription)"
            }
        }
        .sheet(item: $pending) { conv in
            ImportConvSheet(conv: conv, personas: personas) { persona in
                Task { await land(conv, into: persona) }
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
            Text("怎么导出")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            stepRow(1, "DeepSeek 客户端 › 设置 › 数据管理 › 导出历史会话（得到一个 zip 或一个下载链接）")
            stepRow(2, "把链接粘到下面「开始下载」，或者直接选本地的 zip / json")
            stepRow(3, "选会话 › 选角色 › 按时间戳自动匹配导入")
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
                TextField("输入 DeepSeek 导出链接", text: $link)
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
                    Text(parsing ? "正在下载解析…" : "开始下载")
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
                    Text(parsing ? "正在解析…" : "导入本地 zip")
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
            .disabled(parsing)

            Text("支持 DeepSeek 导出的 zip（自动取里面的 json）或直接选 json 文件；"
                 + "文件留在本机，只有解析时把文本发给服务器，服务端不落库。")
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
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

    @MainActor
    private func parseLink() async {
        let raw = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            errorText = "请先粘贴 DeepSeek 导出链接"
            return
        }
        guard let token = session.token, !token.isEmpty else {
            errorText = "请先登录再导入"
            return
        }
        parsing = true
        errorText = ""
        defer { parsing = false }
        do {
            let json = try await DeepSeekImportAPI.parse(payload: ["url": raw], token: token)
            guard let conv = ImportConv(json: json) else {
                errorText = "这个链接里没有解析出对话，换一个文件或链接试试"
                return
            }
            pending = conv
        } catch {
            errorText = readable(error)
        }
    }

    @MainActor
    private func parseLocalFile(_ url: URL) async {
        guard let token = session.token, !token.isEmpty else {
            errorText = "请先登录再导入"
            return
        }
        parsing = true
        errorText = ""
        defer { parsing = false }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard !data.isEmpty else {
                errorText = "这个文件是空的"
                return
            }
            let payload: [String: Any]
            if ChatArchiveZip.isZip(data) {
                let entries = try ZipReader.entries(data)
                // 与服务端 `_unzip_json` 同口径：跳过目录 / __MACOSX，按名字排序取第一个 .json
                var candidates: [(name: String, data: Data)] = []
                for entry in entries {
                    let low = entry.name.lowercased()
                    if low.hasSuffix("/") || low.contains("__macosx") { continue }
                    if low.hasSuffix(".json") { candidates.append((entry.name, entry.data)) }
                }
                candidates.sort { $0.name < $1.name }
                guard let first = candidates.first,
                      let text = String(data: first.data, encoding: .utf8) else {
                    errorText = "压缩包里没有可读的 json，不是 DeepSeek 导出的会话包"
                    return
                }
                payload = ["url": Self.cleanText(text), "filename": url.lastPathComponent]
            } else {
                guard let text = String(data: data, encoding: .utf8) else {
                    errorText = "这个文件不是 UTF-8 文本（只认 zip / json）"
                    return
                }
                payload = ["url": Self.cleanText(text), "filename": url.lastPathComponent]
            }
            let json = try await DeepSeekImportAPI.parse(payload: payload, token: token)
            guard let conv = ImportConv(json: json) else {
                errorText = "文件里没有解析出对话，换一个包试试"
                return
            }
            pending = conv
        } catch {
            errorText = readable(error)
        }
    }

    @MainActor
    private func land(_ conv: ImportConv, into persona: Persona) async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        pending = nil

        let rows: [[String: Any]] = conv.messages.map { m in
            ["role": m.role, "content": m.content, "w": "", "i": "", "q": ""]
        }
        let added = LocalStore.merge(cloud: [persona.id: rows])
        let pack = ImportedPack(
            title: conv.title,
            count: conv.messages.count,
            dateText: conv.dateText,
            personaName: persona.name,
            added: added,
            at: Date()
        )
        packs.insert(pack, at: 0)
        if packs.count > 30 { packs = Array(packs.prefix(30)) }
        ImportedPack.save(packs)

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

    /// 服务端判定「粘的是 JSON 文本」靠 `url[:1] in ("{","[")`，所以首字符必须是 { 或 [。
    static func cleanText(_ raw: String) -> String {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 会话 / 消息 / 导入历史

private struct ImportMsg: Identifiable {
    let id: Int
    var role: String
    var content: String
    var createdAt: String
}

private struct ImportConv: Identifiable {
    let id = UUID()
    var title: String
    var messages: [ImportMsg]
    var truncated: Bool

    init?(json: [String: Any]) {
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["messages"] as? [[String: Any]]) ?? []
        var list: [ImportMsg] = []
        for (idx, row) in rows.enumerated() {
            guard let content = row["content"] as? String else { continue }
            let body = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty { continue }
            let rawRole = (row["role"] as? String)?.lowercased() ?? ""
            let role = rawRole == "user" ? "user" : "assistant"
            let at = (row["createdAt"] as? String) ?? ""
            list.append(ImportMsg(id: idx, role: role, content: body, createdAt: at))
        }
        guard !list.isEmpty else { return nil }
        // 后端已按导出顺序给；只有全部带时间戳时才按时间稳定排序（时间戳含时区，字符串比较够用）
        if list.allSatisfy({ !$0.createdAt.isEmpty }) {
            list.sort { $0.createdAt < $1.createdAt }
        }
        self.messages = list
        let rawTitle = (d["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = rawTitle.isEmpty ? "和 DeepSeek 的对话" : rawTitle
        self.truncated = (d["truncated"] as? Bool) ?? false
    }

    /// 「2026-11-02 10:00」；没有时间戳就说清楚。
    var dateText: String {
        guard let first = messages.first(where: { !$0.createdAt.isEmpty }) else { return "无时间戳" }
        let raw = first.createdAt
        return String(raw.prefix(16)).replacingOccurrences(of: "T", with: " ")
    }

    var rangeText: String {
        let filled = messages.filter { !$0.createdAt.isEmpty }
        guard let first = filled.first, let last = filled.last else { return "服务端未给时间戳" }
        let a = String(first.createdAt.prefix(10))
        let b = String(last.createdAt.prefix(10))
        return a == b ? a : "\(a) → \(b)"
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

// MARK: - 选会话 → 选角色

private struct ImportConvSheet: View {
    let conv: ImportConv
    let personas: [Persona]
    var onPick: (Persona) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var asking = false

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("服务端解析出 1 个会话。点它选择导入到哪个角色。")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        if personas.isEmpty {
                            dismiss()
                        } else {
                            asking = true
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(conv.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("\(conv.messages.count) 条 · \(conv.rangeText)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                            if conv.truncated {
                                Text("服务端提示：超过单次导入上限，后面的消息被截断")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(AE.warm)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text(personas.isEmpty ? "还没有角色，先去创建一个" : "点这里选角色")
                                .font(.system(size: 11))
                                .foregroundStyle(AE.accent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    if personas.isEmpty {
                        Text("这个账号本机还没有任何角色。先去「聊天 → 新建角色」建一个，再回来导入。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Button { dismiss() } label: {
                        Text("取消")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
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
        }
        .glassSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("导入到哪个角色？", isPresented: $asking, titleVisibility: .visible) {
            ForEach(personas) { persona in
                Button(persona.name.isEmpty ? "未命名角色" : persona.name) {
                    onPick(persona)
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(conv.messages.count) 条消息会按时间顺序接到这个角色的聊天记录后面。")
        }
    }
}

// MARK: - 接口

private enum DeepSeekImportAPI {
    /// 只做一次 `POST /v1/import/deepseek/parse`。
    /// `payload` 要么 `["url": 链接]`，要么 `["url": JSON 文本, "filename": 文件名]`。
    static func parse(payload: [String: Any], token: String?) async throws -> [String: Any] {
        guard let token, !token.isEmpty else {
            throw APIError.http(4401, "请先登录再导入")
        }
        return try await APIClient.request(
            "/v1/import/deepseek/parse", method: "POST", body: payload, token: token)
    }
}
