import SwiftUI
import Foundation
import CoreText

/// 一个用户导入的字体（存在 `Documents/Fonts/<fileName>`）。
///
/// `id` 直接用**文件名**：字体文件重名会被 `FilePorter` 自动改成 `-1` `-2`，
/// 所以文件名在本机天然唯一，且删了重导还是同一个 id，比随机 UUID 好排查。
struct AevisFont: Identifiable, Codable, Equatable {
    let id: String
    /// 列表里显示的名字（取字体的 display name，取不到退回文件名）
    var displayName: String
    /// `Documents/Fonts/` 下的文件名
    var fileName: String
    /// `Font.custom(_:)` 要的 PostScript 名（取不到退回文件名去后缀）
    var postScriptName: String
}

/// 自定义字体库（2026-12-12）。
///
/// 关键点（都是踩过的坑，别简化）：
///   1. **注册只对本次进程有效**。`CTFontManagerRegisterFontsForURL` 不落盘注册表，
///      `.user` 作用域也只是缓存，所以**每次冷启动都要把已装字体重新注册一遍** ——
///      这就是 `installed()` 一边扫描一边注册的原因，别改成「只扫不注册」。
///   2. 名字**绝不写死**：用 `CTFontManagerCreateFontDescriptorsFromURL` 拿 descriptor，
///      再取 `kCTFontNameAttribute`（PostScript 名）和 `kCTFontDisplayNameAttribute`（显示名）。
///      取不到就退回文件名（去后缀），宁可显示得丑，也不能猜一个不存在的字体名让
///      `Font.custom` 静默回落到系统字体。
///   3. 选中项存在 `UserDefaults["aevisFontID"]`（= 文件名），空串 = 系统默认。
///      页面用 `@AppStorage("aevisFontID")` 就能立刻看到换字体的效果，不用重启。
enum FontStore {

    /// `Documents/` 下的子目录
    static let subdir = "Fonts"
    /// 当前选中字体的 key，页面用 `@AppStorage` 监听同一个 key
    static let currentKey = "aevisFontID"

    /// 本进程内的扫描缓存（`installed()` 会被 body 反复调用，不能每次都读盘）
    private static var cache: [AevisFont]?

    // MARK: - 已装列表

    /// 扫描 `Documents/Fonts/`，**并把每个字体重新注册进 CoreText**，返回列表。
    /// 注册失败的（文件损坏 / 不是字体）直接跳过，不崩、不挡其它字体。
    static func installed() -> [AevisFont] {
        if let cache { return cache }
        let dir = FilePorter.folder(subdir)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var list: [AevisFont] = []
        for name in names.sorted() {
            guard isFontFile(name) else { continue }
            let url = dir.appendingPathComponent(name)
            guard let names2 = registerAndResolveNames(url) else { continue }
            list.append(AevisFont(id: name,
                                  displayName: names2.display,
                                  fileName: name,
                                  postScriptName: names2.postScript))
        }
        cache = list
        return list
    }

    /// 强制下次 `installed()` 重新扫盘（导入 / 删除后调）
    static func reload() {
        cache = nil
    }

    // MARK: - 当前选中

    /// 当前字体 id（= 文件名）。空串 = 系统默认。
    static func currentID() -> String {
        (UserDefaults.standard.string(forKey: currentKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func setCurrent(_ id: String) {
        UserDefaults.standard.set(id, forKey: currentKey)
    }

    /// 当前字体对应的 `Font`。没选 / 文件不见了 / 注册失败 → nil（调用方回落到系统字体）。
    static func font(size: CGFloat) -> Font? {
        let id = currentID()
        guard !id.isEmpty else { return nil }
        guard let f = installed().first(where: { $0.id == id }) else { return nil }
        return Font.custom(f.postScriptName, size: size)
    }

    /// 当前字体对象（列表里打勾用）
    static func current() -> AevisFont? {
        let id = currentID()
        guard !id.isEmpty else { return nil }
        return installed().first(where: { $0.id == id })
    }

    // MARK: - 导入 / 删除

    /// 导入字体：外部 URL → `Documents/Fonts/`（security-scoped 由 `FilePorter` 处理）
    /// → 注册进 CoreText → 读出名字。不是字体文件就删掉并抛错，不留垃圾。
    static func importFont(fromExternal url: URL) throws -> AevisFont {
        let local = try FilePorter.copyIn(url, subdir: subdir)
        guard let resolved = registerAndResolveNames(local) else {
            try? FileManager.default.removeItem(at: local)
            throw FontStoreError.notAFont
        }
        reload()
        return AevisFont(id: local.lastPathComponent,
                         displayName: resolved.display,
                         fileName: local.lastPathComponent,
                         postScriptName: resolved.postScript)
    }

    /// 删除一个已导入字体；如果删的正好是当前选中项，自动回落到系统默认。
    static func remove(_ id: String) {
        let url = FilePorter.folder(subdir).appendingPathComponent(id)
        unregister(url)
        try? FileManager.default.removeItem(at: url)
        if currentID() == id { setCurrent("") }
        reload()
    }

    // MARK: - CoreText

    /// 注册 + 取名字。返回 nil 表示「这个文件不是可用字体」。
    private static func registerAndResolveNames(_ url: URL) -> (postScript: String, display: String)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // 重复注册会返回 false + kCTFontManagerErrorAlreadyRegistered，属于正常情况，不看返回值
        var err: Unmanaged<CFError>?
        _ = CTFontManagerRegisterFontsForURL(url as CFURL, .user, &err)

        guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let d = descs.first else { return nil }

        let attrPS = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String
        let attrDisplay = CTFontDescriptorCopyAttribute(d, kCTFontDisplayNameAttribute) as? String

        // descriptor 上取不到就换成字体对象再取一次
        let font = CTFontCreateWithFontDescriptor(d, 12, nil)
        let ps = nonEmpty(attrPS) ?? nonEmpty(CTFontCopyPostScriptName(font) as String) ?? fallbackName(url)
        let display = nonEmpty(attrDisplay) ?? nonEmpty(CTFontCopyFamilyName(font) as String) ?? ps
        return (ps, display)
    }

    private static func unregister(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var err: Unmanaged<CFError>?
        _ = CTFontManagerUnregisterFontsForURL(url as CFURL, .user, &err)
    }

    // MARK: - 小工具

    /// `UTType.font` 覆盖的后缀（ttf / otf / ttc，以及可变字体的 ttf）
    private static func isFontFile(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["ttf", "otf", "ttc", "otc"].contains(ext)
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    /// 兜底名：去掉后缀的文件名（绝不写死字体名）
    private static func fallbackName(_ url: URL) -> String {
        let base = (url.lastPathComponent as NSString).deletingPathExtension
        return base.isEmpty ? "自定义字体" : base
    }
}

// MARK: - 错误

enum FontStoreError: LocalizedError {
    case notAFont

    var errorDescription: String? {
        switch self {
        case .notAFont: return "这个文件不是可用的字体（支持 ttf / otf / ttc）"
        }
    }
}
