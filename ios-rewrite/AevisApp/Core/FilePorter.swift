import Foundation
import CryptoKit

/// 外部文件进 App 的**唯一入口**（2026-12-12）。
///
/// 为什么需要它：`.fileImporter` 只是把「系统文件选择器」弹出来，用户选中的 URL 指向
/// App 沙盒**之外**（iCloud Drive / 「我的 iPhone」/ 第三方 App 的容器）。这种 URL 是
/// **security-scoped** 的：不先 `startAccessingSecurityScopedResource()` 就直接
/// `Data(contentsOf:)` / `FileManager.copyItem`，拿到的要么是 0 字节，要么直接报
/// 「Permission denied」——用户看到的现象就是「点了导入但什么都没进来」。
/// 所以**每一处**碰外部 URL 的地方都包一层 start / defer stop，别省这两句。
///
/// 用法（表情包 / 聊天记录 / DeepSeek 包 / 字体 全走这里）：
/// ```swift
/// let local = try FilePorter.copyIn(url, subdir: "Fonts")   // 落盘后的 App 内路径
/// let data  = try FilePorter.readData(url)                  // 只读不落盘
/// ```
///
/// 约束：单文件上限 32 MB（`defaultMaxBytes`）。重名自动加 `-1` `-2`，**永不覆盖**用户已有文件。
enum FilePorter {

    /// 默认单文件上限：32 MB。字体几 MB、表情包整包几十张图也就十几 MB，够用。
    static let defaultMaxBytes = 32 * 1024 * 1024

    // MARK: - 路径

    /// App 的 Documents 目录（用户可见、会被 iCloud 备份，导进来的文件就该放这儿）。
    static func documentsDir() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// `Documents/<subdir>/`，不存在就建。
    static func folder(_ subdir: String) -> URL {
        let dir = documentsDir().appendingPathComponent(subdir, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: - 导入（外部 URL → App 私有目录）

    /// 把 `.fileImporter` 给的 URL **真正拷进** `Documents/<subdir>/`，返回落盘后的本地 URL。
    ///
    /// 内部顺序（每一步都别删）：
    ///   1. `startAccessingSecurityScopedResource()` —— 沙盒外 URL 的钥匙，少了读不到；
    ///   2. 查大小，超限直接抛 `tooLarge`，不白拷 32 MB；
    ///   3. `copyItem` 到去重后的目标名；
    ///   4. 失败时把可能存在的半截文件删掉（否则用户会看到一个 0 字节的坏文件）；
    ///   5. `defer stopAccessing…` 交还权限。
    static func copyIn(_ url: URL, subdir: String, maxBytes: Int = defaultMaxBytes) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard scoped || FileManager.default.isReadableFile(atPath: url.path) else {
            throw FilePorterError.noPermission
        }

        if let size = byteSize(of: url), size > maxBytes {
            throw FilePorterError.tooLarge
        }
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else { throw FilePorterError.readFailed }

        let dir = folder(subdir)
        let dest = uniqueURL(in: dir, filename: name)

        do {
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: dest)    // 半截文件不许留在磁盘上
            throw FilePorterError.writeFailed
        }

        // 有些文件提供方（云端占位文件）查不到 fileSize，拷完再量一次兜底
        if let copied = byteSize(of: dest), copied > maxBytes {
            try? FileManager.default.removeItem(at: dest)
            throw FilePorterError.tooLarge
        }
        return dest
    }

    /// 内容寻址版落盘：`Documents/<subdir>/<sha1前8位>_<原文件名>`。
    ///
    /// 和 `copyIn` 的区别（字体导入只走这个）：
    ///   · **同一份文件重复导入不再生成 `-1` `-2` 副本** —— 名字里带内容哈希，已存在就直接复用
    ///     （返回 `existed = true`），用户连点两次「导入」不会堆出一排同名字体；
    ///   · 名字换了、内容一样（同一个 ttf 改了个名）也认：扫目录找同哈希前缀且字节完全相同的文件；
    ///   · 失败一律把**系统原文**带出去（`*Detail`），不再统一糊成「存进 App 出错了」。
    ///
    /// 内存：字体几 MB，整读一次算哈希可接受；读的时候用 `mappedIfSafe`，不会真复制一份页。
    static func copyInHashed(_ url: URL,
                            subdir: String,
                            maxBytes: Int = defaultMaxBytes) throws -> (url: URL, existed: Bool) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard scoped || FileManager.default.isReadableFile(atPath: url.path) else {
            throw FilePorterError.noPermission
        }
        if let size = byteSize(of: url), size > maxBytes {
            throw FilePorterError.tooLargeDetail(byteText(size))
        }
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else {
            throw FilePorterError.readFailedDetail("文件名是空的（或以点开头，系统不认）")
        }

        let bytes: Data
        do {
            bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw FilePorterError.readFailedDetail(error.localizedDescription)
        }
        guard !bytes.isEmpty else { throw FilePorterError.readFailedDetail("文件是 0 字节") }
        if bytes.count > maxBytes { throw FilePorterError.tooLargeDetail(byteText(bytes.count)) }

        let prefix = sha1Prefix(bytes)
        let dir = folder(subdir)
        let safe = sanitized(name)
        let target = dir.appendingPathComponent("\(prefix)_\(safe)")

        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) { return (target, true) }

        // 同一内容、不同文件名：复用已有的那一份（比对字节，哈希撞车也不会认错文件）
        if let siblings = try? fm.contentsOfDirectory(atPath: dir.path) {
            for sibling in siblings where sibling.hasPrefix(prefix + "_") {
                let candidate = dir.appendingPathComponent(sibling)
                if let old = try? Data(contentsOf: candidate, options: .mappedIfSafe),
                   old == bytes {
                    return (candidate, true)
                }
            }
        }

        do {
            try bytes.write(to: target, options: .atomic)
        } catch {
            try? fm.removeItem(at: target)      // 半截文件不许留在磁盘上
            throw FilePorterError.writeFailedDetail(error.localizedDescription)
        }
        return (target, false)
    }

    /// 只读不落盘（解析类用：DeepSeek 会话包、聊天记录 zip…）。
    /// 同样必须先拿 security scope，否则 `Data(contentsOf:)` 会失败或读到空。
    static func readData(_ url: URL, maxBytes: Int = defaultMaxBytes) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard scoped || FileManager.default.isReadableFile(atPath: url.path) else {
            throw FilePorterError.noPermission
        }

        if let size = byteSize(of: url), size > maxBytes {
            throw FilePorterError.tooLarge
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw FilePorterError.readFailed
        }
        guard !data.isEmpty else { throw FilePorterError.readFailed }
        guard data.count <= maxBytes else { throw FilePorterError.tooLarge }
        return data
    }

    // MARK: - 导出（App → 「文件」App）

    /// 导出：数据先写进 `tmp/AevisExport/<filename>`，把 URL 交给 `.fileExporter`。
    /// 写在 tmp 是为了导出失败/取消也不污染 Documents。
    static func exportTemp(data: Data, filename: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AevisExport", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = sanitized(filename)
        let url = dir.appendingPathComponent(safe.isEmpty ? "Aevis-导出" : safe)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - 小工具

    /// 内容哈希前 4 字节 = 8 个十六进制字符（文件名前缀，见 `copyInHashed`）。
    private static func sha1Prefix(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data)
            .prefix(4)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// `12.3 MB` 这类给人看的大小（错误文案里用）。
    private static func byteText(_ bytes: Int) -> String {
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        return String(format: "%.0f KB", Double(bytes) / 1024)
    }

    /// 文件大小（字节）。云端占位文件、非文件 URL 取不到就返回 nil（调用方跳过预检）。
    private static func byteSize(of url: URL) -> Int? {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey])
        return v?.fileSize
    }

    /// 去重：`a.ttf` 已存在就依次试 `a-1.ttf`、`a-2.ttf`…（**绝不覆盖**已有文件）。
    private static func uniqueURL(in dir: URL, filename: String) -> URL {
        let fm = FileManager.default
        let raw = sanitized(filename)
        let name = raw.isEmpty ? "导入文件" : raw
        let ns = name as NSString
        let base = ns.deletingPathExtension
        let ext = ns.pathExtension

        var candidate = dir.appendingPathComponent(name)
        var i = 1
        while fm.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base)-\(i)" : "\(base)-\(i).\(ext)"
            candidate = dir.appendingPathComponent(next)
            i += 1
            if i > 999 { break }
        }
        return candidate
    }

    /// 去掉路径分隔符等危险字符（文件名来自外部，不能直接拼路径）。
    private static func sanitized(_ filename: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = filename.components(separatedBy: bad).joined(separator: "_")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 错误（默认文案就是给人看的中文，上层直接 error.localizedDescription）

enum FilePorterError: LocalizedError {
    case tooLarge
    case noPermission
    case readFailed
    case writeFailed
    /// 带真实大小 / 真实系统原文的变体（界面直接显示，别再吞异常）
    case tooLargeDetail(String)
    case readFailedDetail(String)
    case writeFailedDetail(String)

    var errorDescription: String? {
        switch self {
        case .tooLarge:     return "这个文件太大了（上限 32 MB）"
        case .noPermission: return "没有权限读取这个文件，请在「文件」里把它下载到本机后重试"
        case .readFailed:   return "读不了这个文件，可能已经损坏或不是普通文件"
        case .writeFailed:  return "存进 App 的时候出错了，请重试"
        case .tooLargeDetail(let size):
            return "这个文件 \(size)，超过上限（字体最多 32 MB）"
        case .readFailedDetail(let why):
            return "读不了这个文件：\(why)"
        case .writeFailedDetail(let why):
            return "存进 App 失败了：\(why)"
        }
    }
}
