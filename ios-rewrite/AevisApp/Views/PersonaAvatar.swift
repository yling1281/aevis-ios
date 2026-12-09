import SwiftUI
import UIKit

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
