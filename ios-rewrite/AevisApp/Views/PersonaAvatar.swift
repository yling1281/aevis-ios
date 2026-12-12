import SwiftUI
import UIKit

// MARK: - 角色头像（2026-12-10 2.70）

/// 统一的角色头像视图（2026-12-10 2.70）。
///
/// 用户反馈「头像本地弄好后错乱 / 有的界面不认」的根因：每个界面都自己写了一套判断，
/// 有的认 `local://`、有的只认 http，marker 一换就串图。这里把解析顺序**收敛成唯一一套**：
/// 1. `local://<id>` → 读本机头像文件（`LocalAvatarStore` 提供）；
/// 2. 远程 URL（http(s) 或 `/static/...` 相对路径）→ `CachedRemoteImage`（磁盘硬缓存 + 304）；
/// 3. 都没有 → 首字 + 按 persona.id 哈希的稳定渐变底。
///
/// 聊天列表、聊天气泡、角色设置、会话二级菜单全部改用它，别再在 View 里手写判断。
struct PersonaAvatar: View {
    let persona: Persona
    var size: CGFloat = 44
    /// 磁盘缓存作用域；默认按 persona 绑定。
    var scope: String = ""

    private var resolvedScope: String {
        let s = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "persona:\(persona.id)" : s
    }

    var body: some View {
        // 只在这里读一次本机头像文件 —— 别在渲染路径里重复读文件。
        let local = LocalAvatarStore.image(personaID: persona.id)
        return Group {
            if LocalAvatarStore.isLocal(persona.avatar), let local {
                Image(uiImage: local)
                    .resizable()
                    .scaledToFill()
            } else if let url = Self.remoteURL(persona.avatar) {
                CachedRemoteImage(url: url, scope: resolvedScope) {
                    placeholder
                }
            } else if let local {
                Image(uiImage: local)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: max(1, size / 26)))
    }

    private var placeholder: some View {
        let tint = Self.tint(persona.id.isEmpty ? persona.name : persona.id)
        return ZStack {
            Circle().fill(
                LinearGradient(colors: tint, startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            Text(Self.initial(persona.name))
                .font(.system(size: max(11, size * 0.36), weight: .medium))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }

    // MARK: - 地址解析

    /// 远程地址：排除 `local://` marker；相对路径拼当前线路 base。空 / 非法 → nil。
    static func remoteURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("local://") else { return nil }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return URL(string: s) }
        let base = APIClient.base
        return URL(string: s.hasPrefix("/") ? base + s : base + "/" + s)
    }

    // MARK: - 哈希色（同一个人在任何设备、任何次启动都是同一个色）

    private static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return h
    }

    private static let palette: [[Color]] = [
        [Color.hex(0x4C6EF5), Color.hex(0x22B8CF)],
        [Color.hex(0x7048E8), Color.hex(0xE64980)],
        [Color.hex(0x0CA678), Color.hex(0x66A80F)],
        [Color.hex(0xE8590C), Color.hex(0xF08C00)],
        [Color.hex(0x1C7ED6), Color.hex(0x5F3DC4)],
        [Color.hex(0xC2255C), Color.hex(0x862E9C)],
        [Color.hex(0x1098AD), Color.hex(0x0B7285)],
        [Color.hex(0x495057), Color.hex(0x212529)]
    ]

    private static func tint(_ seed: String) -> [Color] {
        let key = seed.isEmpty ? "Aevis" : seed
        let idx = Int(stableHash(key) % UInt64(palette.count))
        return palette[idx]
    }

    private static func initial(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = t.first { return String(c) }
        return "A"
    }
}

// MARK: - 用户自己的头像（2026-12-12：纯本地，不上传云端）

/// 用户**自己**的头像：本地存、本地显示（用户原话「这个头像接口的话最好是本地，
/// 就是不上传到云端了，本地显示」）。
///
/// 为什么改：原来走的是 `选图 → 上传 → 拿服务端路径 → 写库`，任何一跳失败
/// （断网 / 登录态过期 / 服务端 5xx）用户就"连头像都换不了"。
/// 现在整条网络链路去掉，只写本机文件。
///
/// 存法复用 `LocalAvatarStore`（角色头像那套，不再另写一份）：
/// - 文件：`Documents/Personas/user-<毫秒>.jpg`
/// - `Session.avatar` 里的串：`local://user-<毫秒>`
/// 文件名带毫秒是刻意的：串一变 SwiftUI 才会重画头像栏（同名文件改内容不触发刷新），
/// 写新图时顺手删掉上一张，不会无限堆盘。
///
/// 老用户兼容：`Session.avatar` 里还留着服务端路径（`/static/upload/x.jpg` 或 `https://...`）
/// 的继续按远程图显示，用户重新选一次头像才会被本地值覆盖。
extension LocalAvatarStore {

    /// 用户头像的文件名前缀（`local://` 之后那一段）。
    static var userIDPrefix: String { "user-" }

    /// 存一张用户头像（调用方负责先下采样），返回要写进 `Session.avatar` 的串。
    /// 失败返回 nil（调用方提示「换一张试试」），不抛错。
    static func saveUser(_ image: UIImage) -> String? {
        let id = userIDPrefix + String(Int(Date().timeIntervalSince1970 * 1000))
        guard let marker = save(image, personaID: id) else { return nil }
        // `fileURL(personaID: "")` 的父目录就是 Personas 目录（`dir` 是 private，跨文件用这个拿）
        let folder = fileURL(personaID: "").deletingLastPathComponent()
        let keep = id + ".jpg"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
            for name in names
            where name.hasPrefix(userIDPrefix) && name.hasSuffix(".jpg") && name != keep {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        return marker
    }

    /// 已经是本地头像就直接读文件；文件被清掉 / 串不是 `local://` → nil。
    static func localImage(_ raw: String) -> UIImage? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLocal(s) else { return nil }
        let id = String(s.dropFirst("local://".count))
        guard !id.isEmpty else { return nil }
        return image(personaID: id)
    }

    /// **全 App 唯一**的用户头像地址解析（别在 View 里各写一份）。
    /// - `local://<id>` → 本机 `Documents/Personas/<id>.jpg`（文件不在 → nil，调用方走占位）；
    /// - `http(s)://...` → 原样；
    /// - 其余（老服务端相对路径 `/static/upload/x.jpg`）→ 拼当前线路 base。
    static func resolve(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if isLocal(s) {
            let id = String(s.dropFirst("local://".count))
            guard !id.isEmpty else { return nil }
            let file = fileURL(personaID: id)
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return URL(string: s) }
        let base = APIClient.base
        return URL(string: s.hasPrefix("/") ? base + s : base + "/" + s)
    }
}

/// 用户头像的显示组件：本地文件 → 远程硬缓存 → 占位，三级回落，永不空白。
///
/// 调用方只负责外面那层 `.frame` / `clipShape` / 描边（各处圆角不一样），
/// 解析和回落都收在这里。
struct UserAvatarImage<Placeholder: View>: View {
    /// `Session.avatar` / `info.avatar` 的原始串（`local://`、`http(s)`、`/static/...` 都行）。
    let raw: String
    /// 远程图磁盘缓存作用域（同一个人用同一个 scope，换账号别串图）。
    let scope: String
    private let placeholder: () -> Placeholder

    init(raw: String,
         scope: String = "user",
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.raw = raw
        self.scope = scope
        self.placeholder = placeholder
    }

    var body: some View {
        if LocalAvatarStore.isLocal(raw) {
            // `local://` 一定只读本机文件：文件丢了就占位，
            // 绝不把 file:// 地址丢给 `CachedRemoteImage` 去发请求。
            if let local = LocalAvatarStore.localImage(raw) {
                Image(uiImage: local)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        } else if let url = LocalAvatarStore.resolve(raw) {
            CachedRemoteImage(url: url, scope: scope) {
                placeholder()
            }
        } else {
            // 老服务端路径拼不出 URL / 空串 → 渐变首字占位（不留白洞、不崩）
            placeholder()
        }
    }
}
