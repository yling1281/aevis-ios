import Foundation
import CryptoKit

extension Notification.Name {
    /// 换账号（登录 / 退出登录 / 掉签）时广播一次。
    ///
    /// 订阅方收到后**重新从本机加载**（不是清空）：聊天记录 / 人设 / 网易云登录态
    /// 现在都按账号分文件、分键存，重读一遍拿到的就是新账号的那份。
    static let aevisAccountScopeChanged = Notification.Name("aevis.accountScopeChanged")
}

/// 本机数据按登录账号隔离（2026-12-13）。
///
/// 用户报障：「A 账号聊的天、下的歌、网易云登录态，B 账号登录后全能看到」。
/// 根因是这些东西以前都放在**设备级**的位置：
///   · `Documents/convs.json`（聊天记录，全局单文件）
///   · `Documents/aevis-personas.json`（人设，全局单文件）
///   · `UserDefaults["aevisNeteaseCookie" …]`（网易云登录态，键里没带账号）
///   · `UserDefaults["aevisMusicStoreV1"]`（音乐批注本 / 喜欢的歌 / 播放次数）
///
/// 现在统一按 `AccountScope.key` 分：
///   · 文件 → `Documents/u-<key>/<name>`
///   · UserDefaults → `<base>#<key>`
///
/// **故意不分（设备级）**：字体 `Documents/Fonts/`、模型 logo 缓存 `Caches/`、
/// 云端配置硬缓存 `aevis-hardcache-*`、网易云设备指纹 `aevisNeteaseDeviceID`、
/// 短信冷却 `aevisNeteaseLastCodeSent`。换账号不该让字体和线路配置变来变去。
enum AccountScope {
    /// 未登录时用的标识。
    static let anonKey = "anon"

    /// 被隔离的文件名（都在账号目录里）。
    static let convsFile = "convs.json"
    static let personasFile = "aevis-personas.json"

    /// 升级前那两个**全局**文件 → 迁移时可以整份复制过来，老文件保留不删。
    private static let legacyFiles = [convsFile, personasFile]

    /// 升级前那些**没带账号**的 UserDefaults 键 → 迁移时复制成 `<base>#<key>`。
    private static let legacyDefaultsKeys = [
        "aevisNeteaseCookie",
        "aevisNeteaseNickname",
        "aevisNeteaseAvatar",
        "aevisNeteaseUID",
        "aevisMusicStoreV1"
    ]

    /// 老数据到底属于哪个账号（升级前登录的那个）—— 冷启动时由 `Session` 记下。
    /// 只有它登录时才把老数据搬进它的目录，别人登录绝不搬（否则等于把 A 的聊天送给 B）。
    private static let legacyOwnerKey = "aevisAccountScopeLegacyOwnerV1"
    /// 迁移标记（按账号）：`aevisAccountScopeMigratedV1#<key>`
    private static let migratedPrefix = "aevisAccountScopeMigratedV1"

    /// 目录缓存一把锁、迁移一把锁 —— 迁移过程里会调 `dir(forKey:)`，
    /// 共用同一把 NSLock（非递归）会自己把自己锁死。
    private static let dirLock = NSLock()
    private static let migrateLock = NSLock()
    private static var dirCache: [String: URL] = [:]
    /// 内存里的「已经迁过」标记：`key` 一致就直接跳过，避免每次读聊天都查一遍磁盘。
    private static var migratedFor: String?

    // MARK: - 标识

    /// 当前账号的稳定短标识：email 小写去空白后的 SHA-1 前 16 位；未登录 = `anon`。
    ///
    /// 用 email 而不是 uid：`Session.email` 冷启动就有（UserDefaults），uid 只在登录
    /// 响应里出现，很多调用点（聊天列表渲染）拿不到。
    static var key: String {
        let s = Session.shared
        guard let token = s.token, !token.isEmpty else { return anonKey }
        return shortKey(forEmail: s.email)
    }

    /// email → 短标识的纯函数（迁移时要对「别的账号」也算一次）。
    static func shortKey(forEmail email: String) -> String {
        let who = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !who.isEmpty else { return anonKey }
        let digest = Insecure.SHA1.hash(data: Data(who.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(16))
    }

    /// 给 UserDefaults 用的键：`<base>#<短标识>`。
    static func key(_ base: String) -> String { base + "#" + key }

    // MARK: - 目录 / 文件

    /// 当前账号的数据目录 `Documents/u-<key>/`（不存在就建）。
    static var dir: URL { dir(forKey: key) }

    static func dir(forKey k: String) -> URL {
        dirLock.lock()
        if let hit = dirCache[k] {
            dirLock.unlock()
            return hit
        }
        dirLock.unlock()

        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("u-\(k)", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        dirLock.lock()
        dirCache[k] = url
        dirLock.unlock()
        return url
    }

    /// 当前账号目录下的一个文件：`Documents/u-<key>/<name>`。
    static func file(_ name: String) -> URL { dir.appendingPathComponent(name) }

    // MARK: - 老数据迁移

    /// 冷启动时由 `Session.init` 调一次：记下「升级前那个账号」的 email。
    ///
    /// 只在还没记过的时候写，所以整个设备上只会记住第一个装上新版本的账号 ——
    /// 那正是老全局数据的真正主人。
    static func rememberLegacyOwner(_ email: String) {
        let d = UserDefaults.standard
        guard d.string(forKey: legacyOwnerKey) == nil else { return }
        let who = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !who.isEmpty else { return }
        d.set(who, forKey: legacyOwnerKey)
    }

    /// 老数据搬家：**复制**（不是移动）到当前账号目录，老文件原样留着当兜底。
    ///
    /// 三条保险：
    /// 1. 未登录不迁（否则会搬进 `u-anon`，账号一登录就"聊天记录没了"）；
    /// 2. 只迁给老数据真正的主人（`legacyOwnerKey` 对得上），别的账号登录一律跳过；
    /// 3. 迁过就打标记 —— 否则用户删掉聊天后，下次启动又从老文件"复活"一遍。
    static func migrateIfNeeded() {
        let k = key
        if migratedFor == k { return }
        guard k != anonKey else { return }

        let d = UserDefaults.standard
        let flag = "\(migratedPrefix)#\(k)"
        if d.bool(forKey: flag) {
            migratedFor = k
            return
        }

        migrateLock.lock()
        defer { migrateLock.unlock() }
        if migratedFor == k || d.bool(forKey: flag) { return }
        let fm = FileManager.default
        let base = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let legacyPresent = legacyFiles.contains { fm.fileExists(atPath: base.appendingPathComponent($0).path) }
        let defaultsPresent = legacyDefaultsKeys.contains { d.object(forKey: $0) != nil }

        // 全新安装 / 老数据早迁完了：没什么可搬，记个标记省得以后每次算。
        guard legacyPresent || defaultsPresent else {
            d.set(true, forKey: flag)
            migratedFor = k
            return
        }

        // 老数据属于升级时的那个账号：不是它登录就**什么都不搬**（等它自己回来再搬）。
        // 这里把 `migratedFor` 也置上：跳过也是结论，不然每读一行聊天都要再 stat 一遍老文件。
        if let owner = d.string(forKey: legacyOwnerKey), !owner.isEmpty,
           shortKey(forEmail: owner) != k {
            NSLog("[AccountScope] legacy data belongs to another account, skip migrate for \(k)")
            migratedFor = k
            return
        }

        let target = dir(forKey: k)
        for name in legacyFiles {
            let from = base.appendingPathComponent(name)
            let to = target.appendingPathComponent(name)
            guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { continue }
            do {
                try fm.copyItem(at: from, to: to)
                NSLog("[AccountScope] migrated \(name) → u-\(k)")
            } catch {
                NSLog("[AccountScope] migrate \(name) failed: \(error.localizedDescription)")
            }
        }
        for base0 in legacyDefaultsKeys {
            let scoped = "\(base0)#\(k)"
            guard d.object(forKey: scoped) == nil, let v = d.object(forKey: base0) else { continue }
            d.set(v, forKey: scoped)
        }

        d.set(true, forKey: flag)
        migratedFor = k
    }

    // MARK: - 换账号广播

    /// 账号发生变化时调一次（`Session.save` 换账号 / `Session.signOut`）：
    /// 先补迁移，再让内存里各个 Store 重新加载。
    ///
    /// - Parameter purgeNeteaseCookies: 是否顺手清掉 `music.163.com` 的 cookie 罐。
    ///   换账号必须清：WebView 和 `HTTPCookieStorage` 是**设备级**的，不清的话 B 打开
    ///   网易云网页登录页会直接带出 A 的 `MUSIC_U`（等于把 A 的号送给 B）。
    ///   同一账号重登（token 刷新）不清，否则用户每次都要重扫一次码。
    static func notifyChanged(purgeNeteaseCookies: Bool = true) {
        migrateIfNeeded()
        // 网易云「推荐歌单 / 推荐新歌」是按账号推的，内存缓存必须一起扔掉，
        // 否则 B 登录后 5 分钟内还能看到 A 的推荐。
        NeteaseAPI.scopeDidChange(purgeCookies: purgeNeteaseCookies)
        NotificationCenter.default.post(name: .aevisAccountScopeChanged, object: nil)
    }
}
