import Foundation
import CryptoKit
import Compression

/// 本机插件注册表 + 安全安装。
///
/// 目录：`Documents/Plugins/<id>/<version>/`，注册表 `Documents/Plugins/registry.json`。
/// 插件是设备级资源（和字体一样），不按账号隔离；插件**存储**按插件 id + 账号隔离。
///
/// 解压是纯 Foundation + Compression 自己实现的 ZIP 读取器（不引第三方库）：
/// 拒绝 `..` / 绝对路径 / 符号链接 / 20MB 以上的 zip / 50MB 以上的解压总量 / 2000 个以上文件。
enum PluginRegistry {
    static let maxExpandedBytes = 50 * 1024 * 1024
    static let maxFiles = 2000

    static var root: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Plugins", isDirectory: true)
    }

    private static var registryFile: URL { root.appendingPathComponent("registry.json") }

    private static func ensureRoot() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: - 注册表

    static func installed() -> [PluginInstalled] {
        guard let data = try? Data(contentsOf: registryFile),
              let list = try? JSONDecoder().decode([PluginInstalled].self, from: data) else { return [] }
        return list
    }

    static func installedVersion(_ pluginID: String) -> String? {
        installed().first(where: { $0.id == pluginID })?.version
    }

    static func isInstalled(_ pluginID: String) -> Bool { installedVersion(pluginID) != nil }

    private static func save(_ list: [PluginInstalled]) {
        ensureRoot()
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: registryFile, options: .atomic)
    }

    /// 安装 / 升级：校验 SHA256 → 安全解压到临时目录 → 读 manifest → 原子搬到正式目录 → 写注册表。
    static func install(item: PluginStoreItem, zip: Data,
                        expectedSHA256: String? = nil) throws -> PluginInstalled {
        let pid = try safeName(item.id)
        let ver = try safeName(item.version.isEmpty ? "1.0.0" : item.version)
        guard zip.count <= PluginStoreAPI.maxZipBytes else { throw PluginError.tooLarge }

        let expected = (expectedSHA256 ?? item.sha256)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !expected.isEmpty {
            let actual = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
            guard actual == expected else {
                NSLog("[Plugin] sha256 mismatch: \(actual) != \(expected)")
                throw PluginError.badZip
            }
        }

        ensureRoot()
        let fm = FileManager.default
        let temp = root.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        try extract(zip, to: temp)
        // 2026-12-17：很多本地 zip 是「包一层文件夹」的（myplugin/manifest.json）——
        // 先摊平到 temp 根，否则 findManifest / entry / 安装目录全对不上 → 本地安装报 manifest 错。
        flattenSingleTopFolder(in: temp)
        let manifest = try findManifest(in: temp)
        let resolvedID = manifest.id.isEmpty ? item.id : manifest.id
        let safeResolvedID = try safeName(resolvedID)
        let resolvedVersion: String
        if manifest.version.isEmpty { resolvedVersion = ver }
        else { resolvedVersion = try safeName(manifest.version) }

        // entry 必须落在安装目录内（拒绝 ../ 与绝对路径）。
        let entryRel = try safeRelativePath(manifest.entry)
        guard fm.fileExists(atPath: temp.appendingPathComponent(entryRel).path) else {
            throw PluginError.manifest
        }

        let final = installDir(id: safeResolvedID, version: resolvedVersion)
        // 2026-12-18：先建父目录 Plugins/<id>/ —— 否则首次装一个插件时 moveItem 会报
        // 「无法移动…因为群组不存在，或者文件夹根本不存在」（父目录不存在）。
        try fm.createDirectory(at: final.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        if fm.fileExists(atPath: final.path) { try? fm.removeItem(at: final) }
        try fm.moveItem(at: temp, to: final)

        let record = PluginInstalled(
            id: safeResolvedID,
            version: resolvedVersion,
            manifest: manifest,
            permissions: manifest.permissions,
            installedAt: Date().timeIntervalSince1970
        )
        var list = installed().filter { $0.id != safeResolvedID }
        list.append(record)
        save(list)
        return record
    }

    static func installDir(id: String, version: String) -> URL {
        let base = root.appendingPathComponent(safeNameOrFallback(id), isDirectory: true)
        return base.appendingPathComponent(safeNameOrFallback(version), isDirectory: true)
    }

    /// manifest.entry 指向的本地 html（不存在就返回 nil，由 UI 明确报错，不打开空页）。
    static func entryURL(for plugin: PluginInstalled) -> URL? {
        guard let rel = try? safeRelativePath(plugin.manifest.entry) else { return nil }
        let u = installDir(id: plugin.id, version: plugin.version).appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    static func remove(_ pluginID: String) {
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            if dir.lastPathComponent == safeNameOrFallback(pluginID) {
                try? fm.removeItem(at: dir)
            }
        }
        save(installed().filter { $0.id != pluginID })
    }

    // MARK: - 插件隔离存储（H5 storage.* 的落点）

    private static func storageFile(_ pluginID: String) -> URL {
        let dir = root
            .appendingPathComponent("_storage", isDirectory: true)
            .appendingPathComponent(AccountScope.key, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(safeNameOrFallback(pluginID) + ".json")
    }

    static func storageAll(_ pluginID: String) -> [String: Any] {
        guard let data = try? Data(contentsOf: storageFile(pluginID)),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return dict
    }

    static func storageGet(_ pluginID: String, _ key: String) -> Any? { storageAll(pluginID)[key] }

    static func storageSet(_ pluginID: String, _ key: String, _ value: Any) {
        var dict = storageAll(pluginID)
        dict[key] = jsonSafe(value)
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        try? data.write(to: storageFile(pluginID), options: .atomic)
    }

    static func storageRemove(_ pluginID: String, _ key: String) {
        var dict = storageAll(pluginID)
        dict.removeValue(forKey: key)
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        try? data.write(to: storageFile(pluginID), options: .atomic)
    }

    /// JS 传过来的值递归洗成 JSON 原生类型（挡住非 JSON 对象导致写盘失败）。
    static func jsonSafe(_ value: Any) -> Any {
        if value is NSNull { return NSNull() }
        if let s = value as? String { return s }
        if let n = value as? NSNumber {
            // WKWebView 把 JS 的 true/false 也桥成 NSNumber；靠 objCType 区分，
            // 否则 JS 的数字 2 会被误判成 Bool(true) 写进存储。
            let t = String(cString: n.objCType)
            if t == "c" || t == "B" { return n.boolValue }
            return n
        }
        if let arr = value as? [Any] { return arr.map { jsonSafe($0) } }
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict { out[k] = jsonSafe(v) }
            return out
        }
        return NSNull()
    }

    // MARK: - ZIP 安全解压

    private struct ZipEntry {
        let name: String
        let method: UInt16
        let compressed: Int
        let uncompressed: Int
        let localOffset: Int
        let isDir: Bool
        let isSymlink: Bool
    }

    private static func extract(_ zip: Data, to destRoot: URL) throws {
        let entries = try parseCentralDirectory(zip)
        guard entries.count <= maxFiles else { throw PluginError.tooLarge }
        let declaredTotal = entries.reduce(0) { $0 + $1.uncompressed }
        guard declaredTotal <= maxExpandedBytes else { throw PluginError.tooLarge }

        let fm = FileManager.default
        var written = 0
        for e in entries where !e.isDir {
            guard !e.isSymlink else { throw PluginError.unsafePath }
            let rel = try safeRelativePath(e.name)
            let dest = destRoot.appendingPathComponent(rel)
            let standardized = (dest.path as NSString).standardizingPath
            guard standardized.hasPrefix(destRoot.path + "/") else { throw PluginError.unsafePath }

            let bytes = try readEntry(e, from: zip)
            written += bytes.count
            guard written <= maxExpandedBytes else { throw PluginError.tooLarge }
            try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try bytes.write(to: dest, options: .atomic)
        }
    }

    private static func parseCentralDirectory(_ zip: Data) throws -> [ZipEntry] {
        guard zip.count >= 22 else { throw PluginError.badZip }
        let floor = max(0, zip.count - 65557)
        var eocd = -1
        for i in stride(from: zip.count - 4, through: floor, by: -1) {
            if (try? u32(zip, i)) == 0x06054b50 { eocd = i; break }
        }
        guard eocd >= 0 else { throw PluginError.badZip }
        let count = Int(try u16(zip, eocd + 10))
        let cdSize = Int(try u32(zip, eocd + 12))
        let cdOff = Int(try u32(zip, eocd + 16))
        guard cdOff >= 0, cdOff + cdSize <= zip.count else { throw PluginError.badZip }

        var out: [ZipEntry] = []
        var p = cdOff
        for _ in 0..<count {
            guard (try? u32(zip, p)) == 0x02014b50 else { throw PluginError.badZip }
            let method = try u16(zip, p + 10)
            let comp = Int(try u32(zip, p + 20))
            let uncomp = Int(try u32(zip, p + 24))
            let nameLen = Int(try u16(zip, p + 28))
            let extraLen = Int(try u16(zip, p + 30))
            let commentLen = Int(try u16(zip, p + 32))
            let extAttr = try u32(zip, p + 38)
            let localOff = Int(try u32(zip, p + 42))
            guard p + 46 + nameLen <= zip.count else { throw PluginError.badZip }
            let nameData = zip.subdata(in: (p + 46)..<(p + 46 + nameLen))
            guard let name = String(data: nameData, encoding: .utf8), !name.isEmpty else {
                throw PluginError.badZip
            }
            let mode = Int(extAttr >> 16)
            out.append(ZipEntry(
                name: name, method: method, compressed: comp, uncompressed: uncomp,
                localOffset: localOff,
                isDir: name.hasSuffix("/"),
                isSymlink: (mode & 0xF000) == 0xA000
            ))
            p += 46 + nameLen + extraLen + commentLen
            guard p <= zip.count else { throw PluginError.badZip }
        }
        return out
    }

    private static func readEntry(_ e: ZipEntry, from zip: Data) throws -> Data {
        guard (try? u32(zip, e.localOffset)) == 0x04034b50 else { throw PluginError.badZip }
        let nameLen = Int(try u16(zip, e.localOffset + 26))
        let extraLen = Int(try u16(zip, e.localOffset + 28))
        let start = e.localOffset + 30 + nameLen + extraLen
        guard start >= 0, start + e.compressed <= zip.count else { throw PluginError.badZip }
        let raw = zip.subdata(in: start..<(start + e.compressed))
        if e.method == 0 { return raw }
        if e.method == 8 {
            guard e.uncompressed >= 0, e.uncompressed <= maxExpandedBytes else { throw PluginError.tooLarge }
            do {
                return try ZipReader.inflate(raw, expected: e.uncompressed, name: e.name)
            } catch {
                throw PluginError.badZip
            }
        }
        throw PluginError.badZip
    }

    private static func u16(_ data: Data, _ off: Int) throws -> UInt16 {
        guard off >= 0, off + 2 <= data.count else { throw PluginError.badZip }
        let bytes = [UInt8](data.subdata(in: off..<(off + 2)))
        return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
    }

    private static func u32(_ data: Data, _ off: Int) throws -> UInt32 {
        guard off >= 0, off + 4 <= data.count else { throw PluginError.badZip }
        let b = [UInt8](data.subdata(in: off..<(off + 4)))
        return UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
    }

    private static func safeRelativePath(_ raw: String) throws -> String {
        guard !raw.isEmpty, !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains(":") else {
            throw PluginError.unsafePath
        }
        guard !raw.unicodeScalars.contains(where: { $0.value == 0 }) else { throw PluginError.unsafePath }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains("..") else { throw PluginError.unsafePath }
        let cleaned = parts.filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
        guard !cleaned.isEmpty else { throw PluginError.unsafePath }
        return cleaned
    }

    private static func safeName(_ raw: String) throws -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let out = raw.filter { allowed.contains($0) }
        guard !out.isEmpty, out != ".", out != ".." else { throw PluginError.unsafePath }
        return out
    }

    private static func safeNameOrFallback(_ raw: String) -> String {
        (try? safeName(raw)) ?? "unknown"
    }

    /// zip 只有一个顶层目录、且 manifest 在那个目录里 → 把它的内容摊到 root 根。
    private static func flattenSingleTopFolder(in root: URL) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: root.appendingPathComponent("manifest.json").path),
              !fm.fileExists(atPath: root.appendingPathComponent("plugin.json").path),
              let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]),
              items.count == 1 else { return }
        let top = items[0]
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: top.path, isDirectory: &isDir), isDir.boolValue else { return }
        guard fm.fileExists(atPath: top.appendingPathComponent("manifest.json").path)
                || fm.fileExists(atPath: top.appendingPathComponent("plugin.json").path) else { return }
        let kids = (try? fm.contentsOfDirectory(at: top, includingPropertiesForKeys: nil)) ?? []
        for k in kids {
            let dst = root.appendingPathComponent(k.lastPathComponent)
            try? fm.removeItem(at: dst)
            try? fm.moveItem(at: k, to: dst)
        }
        try? fm.removeItem(at: top)
    }

    private static func findManifest(in root: URL) throws -> PluginManifest {
        let fm = FileManager.default
        var found: URL?
        for name in ["manifest.json", "plugin.json"] {
            let c = root.appendingPathComponent(name)
            if fm.fileExists(atPath: c.path) { found = c; break }
        }
        if found == nil {
            let subs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for s in subs {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: s.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let m = s.appendingPathComponent("manifest.json")
                if fm.fileExists(atPath: m.path) { found = m; break }
            }
        }
        guard let url = found, let data = try? Data(contentsOf: url),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw PluginError.manifest
        }
        let m = PluginManifest.parse(dict)
        guard !m.entry.isEmpty else { throw PluginError.manifest }
        return m
    }
}
