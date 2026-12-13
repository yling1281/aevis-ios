import SwiftUI
import Foundation
import CoreText
import UIKit

/// 字体变化的广播器（2026-12-13）。
///
/// 为什么要它：`FontStore` 是个 `enum`（纯静态），没法 `objectWillChange`；而
/// 「换字体 / 导入 / 删除」之后**界面必须重算**，否则用户点完什么都不动 =
/// 用户口中的「导入字体你还是没挂好」。所以单开一个轻量 `ObservableObject`：
/// 谁需要在字体变化时刷新，就 `@StateObject private var center = FontCenter.shared`
/// 或订阅 `.aevisFontChanged`（两条都发，两套写法都能接到）。
final class FontCenter: ObservableObject {
    static let shared = FontCenter()
    /// 每变一次 +1；页面把它读进 body 就会跟着重算
    @Published private(set) var version = 0
    private init() {}
    func bump() {
        version &+= 1
    }
}

extension Notification.Name {
    /// 导入 / 删除 / 切换自定义字体（`object` 为 nil）
    static let aevisFontChanged = Notification.Name("aevisFontChanged")
}

/// 一个用户导入的字体（存在 `Documents/Fonts/<sha1前8位>_<原文件名>`）。
///
/// `id` 直接用**文件名**：文件名里带内容哈希（`FilePorter.copyInHashed`），同一份文件
/// 重复导入会复用同一个名字，所以它在本地天然唯一，且删了重导还是同一个 id，比随机 UUID 好排查。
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
///   1. **注册只对本次进程有效**。`CTFontManagerRegisterFontsForURL(.process)` 不落盘注册表，
///      所以**每次冷启动都要把已装字体重新注册一遍** —— 这就是 `installed()` 一边扫描一边
///      注册的原因，别改成「只扫不注册」。（用 `.process` 而不是 `.user`：iOS 上 `.user`
///      只是登记到用户域，当次进程 `UIFont(name:)` 常常查不到 → `Font.custom` 静默回落，
///      用户看到的就是「导入了但字体没变」。）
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
    /// 单个字体文件上限（和界面文案一致）
    static let maxBytes = 32 * 1024 * 1024

    /// `kCTFontManagerErrorAlreadyRegistered` = 105。
    /// 这里写成数字而不是 `CTFontManagerError.alreadyRegistered`：后者在不同 SDK 上的
    /// 枚举名变过，写数字在哪个 Xcode 上都编得过，语义也不会漂。
    private static let alreadyRegistered = Int32(105)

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
            guard let names2 = try? resolve(url) else { continue }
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

    /// 扩展名是不是系统认的字体（ttf / otf / ttc / otc）。
    ///
    /// 选择器放开了 `.data`（ttc 常被判成 `public.data`），所以**选完必须再用这个卡一道**，
    /// 否则用户选一张 jpg 也会被当成字体拷进 `Documents/Fonts/`。
    static func looksLikeFont(_ fileName: String) -> Bool {
        isFontFile(fileName)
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

    /// 当前字体对应的 `Font`。没选 / 文件不见了 / 系统取不到名字 → nil（调用方回落到系统字体）。
    static func font(size: CGFloat) -> Font? {
        guard let f = current() else { return nil }
        // 再用 UIFont 验一次：`Font.custom` 认的就是 UIFont 的名字表，
        // 取不到就说明这个 postScriptName 在系统里其实不存在（会静默回落），这里直接给 nil，
        // 让上层用系统字体，而不是显示一个「看起来没生效」的假成功。
        guard UIFont(name: f.postScriptName, size: size) != nil else { return nil }
        return Font.custom(f.postScriptName, size: size)
    }

    /// 当前自定义字体 + 指定字重；没选字体 / 取不到名字 → 返回 nil（调用方回落系统字体）。
    ///
    /// 为什么要单独一个带 weight 的：全 App 的排版全是 `.system(size:weight:)`，
    /// 只换字号不换字重会让「标题 semibold / 正文 regular」的层级全塌掉。
    static func font(size: CGFloat, weight: Font.Weight) -> Font? {
        guard let f = current() else { return nil }
        guard UIFont(name: f.postScriptName, size: size) != nil else { return nil }
        return Font.custom(f.postScriptName, size: size).weight(weight)
    }

    /// 当前字体对象（列表里打勾用）
    static func current() -> AevisFont? {
        let id = currentID()
        guard !id.isEmpty else { return nil }
        return installed().first(where: { $0.id == id })
    }

    // MARK: - 导入 / 删除

    /// 导入字体：外部 URL → `Documents/Fonts/<sha1前8位>_<名>`（security-scoped 由 `FilePorter` 处理）
    /// → 注册进 CoreText → 用 UIFont 验名字 → 设为当前字体并广播。
    ///
    /// 失败一律**带具体原因抛出**（不是字体 / 注册失败带 CoreText 错误码 / 系统取不到名字），
    /// 页面把 `localizedDescription` 原样贴到行内。不是字体文件的那种，会把刚拷进来的删掉不留垃圾。
    static func importFont(fromExternal url: URL) throws -> AevisFont {
        guard isFontFile(url.lastPathComponent) else {
            throw FontStoreError.wrongExtension(url.lastPathComponent)
        }
        let copied = try FilePorter.copyInHashed(url, subdir: subdir, maxBytes: maxBytes)
        let local = copied.url

        let resolved: (postScript: String, display: String)
        do {
            resolved = try resolve(local)
        } catch {
            // 只有「这次新拷进来的」才删；内容相同复用的那份是用户已有的文件，不能动
            if !copied.existed {
                unregister(local)
                try? FileManager.default.removeItem(at: local)
            }
            reload()
            throw error
        }

        let font = AevisFont(id: local.lastPathComponent,
                             displayName: resolved.display,
                             fileName: local.lastPathComponent,
                             postScriptName: resolved.postScript)
        setCurrent(font.id)
        notifyChanged()
        return font
    }

    /// 删除一个已导入字体；如果删的正好是当前选中项，自动回落到系统默认。
    static func remove(_ id: String) {
        let url = FilePorter.folder(subdir).appendingPathComponent(id)
        unregister(url)
        try? FileManager.default.removeItem(at: url)
        if currentID() == id { setCurrent("") }
        notifyChanged()
    }

    // MARK: - 广播

    /// 字体变了：让 `FontCenter` 递增（SwiftUI 重算）+ 发 `.aevisFontChanged`。
    ///
    /// - Parameter refreshList: `true`（默认）= 清扫描缓存，下次 `installed()` 重新读盘 —— 导入 / 删除
    ///   这类**文件集合变了**的操作用；只是「换选中项」时传 `false`，别为一次点击把几十个字体重注册一遍。
    static func notifyChanged(refreshList: Bool = true) {
        if refreshList { reload() }
        Task { @MainActor in
            FontCenter.shared.bump()
            NotificationCenter.default.post(name: .aevisFontChanged, object: nil)
        }
    }

    // MARK: - CoreText

    /// 注册 + 取名字。失败**抛具体原因**（注册错误码 / 不是字体 / 名字取不到）。
    ///
    /// 作用域说明（这是「导入了但字体不生效」的根因，别改回 `.user`）：
    /// iOS 上能真正让本进程立刻用上字体的是 `.process`；`.user` 在某些系统版本上
    /// 只是登记到用户域、`UIFont(name:)` 当次进程里查不到，于是 `Font.custom` 静默回落成系统字体
    /// —— 表现就是「选了没反应」。所以先 `.process`，失败再兜一次 `.user`，两个都失败才报错。
    private static func resolve(_ url: URL) throws -> (postScript: String, display: String) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FontStoreError.fileMissing(url.lastPathComponent)
        }

        let processCode = register(url, scope: .process)
        if processCode != 0 && processCode != alreadyRegistered {
            let userCode = register(url, scope: .user)
            if userCode != 0 && userCode != alreadyRegistered {
                throw FontStoreError.registerFailed(Int(processCode), Int(userCode))
            }
        }

        guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let d = descs.first else {
            throw FontStoreError.notAFont
        }
        let font = CTFontCreateWithFontDescriptor(d, 12, nil)
        let descriptorPS = nonEmpty(CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String)
        let realPS = nonEmpty(CTFontCopyPostScriptName(font) as String)
        let family = nonEmpty(CTFontCopyFamilyName(font) as String)
        // CFTypeRef 必须 `as? String`：Copy 系列 API 返回的是 `CFTypeRef?`，
        // 直接 `as String` 在 arm64 Release 下报「not convertible to 'String'」（2026-12-13 CI 实测）。
        let display = nonEmpty(CTFontDescriptorCopyAttribute(d, kCTFontDisplayNameAttribute) as? String)
            ?? family ?? descriptorPS ?? fallbackName(url)

        // 真正的验收：系统能不能按这个名字把字体取出来（`Font.custom` 走的就是这张表）
        let candidates = [descriptorPS, realPS].compactMap { $0 }
        guard let usable = candidates.first(where: { UIFont(name: $0, size: 12) != nil }) else {
            throw FontStoreError.unavailable(descriptorPS ?? realPS ?? fallbackName(url))
        }
        return (usable, display)
    }

    /// 注册一个 URL，返回 CoreText 错误码（0 = 成功）。
    private static func register(_ url: URL, scope: CTFontManagerScope) -> Int32 {
        var err: Unmanaged<CFError>?
        let ok = CTFontManagerRegisterFontsForURL(url as CFURL, scope, &err)
        if ok { return 0 }
        guard let e = err?.takeRetainedValue() else { return -1 }
        return Int32(CFErrorGetCode(e))
    }

    private static func unregister(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        for scope in [CTFontManagerScope.process, .user] {
            var err: Unmanaged<CFError>?
            _ = CTFontManagerUnregisterFontsForURL(url as CFURL, scope, &err)
        }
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

// MARK: - 全 App 字体入口

extension Font {
    /// 全 App 唯一的字体入口。
    /// 用户选了自定义字体 → 走它；没选 / 取不到 → 原样回落 `.system(size:weight:design:)`。
    /// 语义和 `.system(size:weight:design:)` 完全对齐，所以调用点可以直接替换，不用改布局。
    static func ae(size: CGFloat,
                   weight: Font.Weight = .regular,
                   design: Font.Design = .default) -> Font {
        if let custom = FontStore.font(size: size, weight: weight) { return custom }
        return .system(size: size, weight: weight, design: design)
    }
}

// MARK: - 错误

enum FontStoreError: LocalizedError {
    case notAFont
    /// 扩展名不在 ttf / otf / ttc / otc 里
    case wrongExtension(String)
    /// 文件不存在了（被系统清掉 / 改名）
    case fileMissing(String)
    /// CoreText 注册失败，带 `.process` 与 `.user` 两个作用域的错误码
    case registerFailed(Int, Int)
    /// 注册了但 `UIFont(name:)` 取不到 —— `Font.custom` 一定会静默回落，所以直接报出来
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .notAFont:
            return "这个文件不是可用的字体（支持 ttf / otf / ttc）"
        case .wrongExtension(let name):
            return "「\(name)」不是字体文件：只支持 .ttf / .otf / .ttc"
        case .fileMissing(let name):
            return "「\(name)」已经不在 App 里了（可能被系统清理），请重新导入"
        case .registerFailed(let processCode, let userCode):
            return "系统注册字体失败（CoreText 错误码 process=\(processCode) / user=\(userCode)）。"
                + "多半是文件损坏或字体被版权保护，换一个 ttf/otf 再试"
        case .unavailable(let name):
            return "字体注册成功，但系统取不到它的名字「\(name)」—— 这种 .ttc 合集常这样，"
                + "换单个 .ttf / .otf 再试"
        }
    }
}
