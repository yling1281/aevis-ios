import Foundation

/// 「用其他应用打开 / 拷贝到 Aevis」递进来的文件，先落进这里排队（2026-12-13）。
///
/// 为什么需要：以前 App 只认 `aevis://` 深链（`AevisApp.swift` 的 `onOpenURL` 只管
/// 支付回跳和第三方登录），微信 / QQ / 浏览器里点「用其他应用打开」根本进不来，
/// 用户只能先「存储到文件」再用 App 内选择器 —— 一半人卡在这一步。
///
/// 现在 file URL 先 `accept` 到 `Documents/ImportInbox/`，导入页（`ImportDeepSeekView`）
/// 进页面时自动取第一个走同一条 `parseLocalFile`；当时不在导入页也没关系，
/// 文件留在队列里，下次进来自动接上（不加弹窗，避免打断用户）。
enum ImportInbox {

    /// 队列目录：`Documents/ImportInbox/`（不存在就建）。
    static var folder: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImportInbox", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 单个文件上限，与导入页文案一致（`DSLimit.fileBytes` = 128MB）。
    private static let maxBytes = 128 * 1024 * 1024

    /// 把外部 URL 拷进队列，返回 App 内的本地路径。
    ///
    /// 顺序不能改：先拿 security scope（沙盒外的 URL 少了它就是 0 字节 / Permission denied），
    /// 再查大小，最后 `copyItem`；重名时文件名前加毫秒时间戳，顺便保证 `pending()` 的先后顺序。
    @discardableResult
    static func accept(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard scoped || FileManager.default.isReadableFile(atPath: url.path) else {
            throw ImportInboxError.noPermission
        }
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           size > maxBytes {
            throw ImportInboxError.tooLarge(size)
        }
        let raw = url.lastPathComponent
        guard !raw.isEmpty, !raw.hasPrefix(".") else { throw ImportInboxError.badName }

        let stamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let dest = folder.appendingPathComponent("\(stamp)-\(safe(raw))")
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw ImportInboxError.copyFailed
        }
        return dest
    }

    /// 待处理的文件，按投递时间**正序**（最早的先导）。
    static func pending() -> [URL] {
        let fm = FileManager.default
        guard let list = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return list
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                if da != db { return da < db }
                return a.lastPathComponent < b.lastPathComponent
            }
    }

    /// 导入成功后把这条从队列里删掉。
    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// 去掉路径分隔符等危险字符（文件名来自外部，不能直接拼路径）。
    private static func safe(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = name.components(separatedBy: bad).joined(separator: "_")
        let out = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "导入文件" : String(out.prefix(120))
    }
}

enum ImportInboxError: LocalizedError {
    case noPermission
    case tooLarge(Int)
    case badName
    case copyFailed

    var errorDescription: String? {
        switch self {
        case .noPermission:
            return "没有权限读取这个文件，先在「文件」App 里把它下载到本机再试"
        case .tooLarge(let size):
            let mb = String(format: "%.1fMB", Double(size) / 1_048_576.0)
            return "这个文件 \(mb)，超过 128MB 上限"
        case .badName:
            return "文件名不合法（空的或以点开头）"
        case .copyFailed:
            return "把文件拷进 App 失败了（可能磁盘空间不够）"
        }
    }
}

extension Notification.Name {
    /// 有新文件投进 `ImportInbox`。`ImportDeepSeekView` 订阅它，停在本页时立刻接上。
    static let aevisImportArrived = Notification.Name("aevisImportArrived")
}
