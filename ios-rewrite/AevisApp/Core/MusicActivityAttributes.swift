import ActivityKit
import Foundation

// MARK: - 音乐 Live Activity 的属性 / 状态
//
// ⚠️ 这个文件 **两个 target 都要加**（`AevisApp` + `AevisMusicWidget`）：
//    - App 端 `MusicLiveActivity` 要用它 request / update；
//    - Widget 端 `ActivityConfiguration(for: MusicActivityAttributes.self)` 要用它渲染。
//    只加一边 → 另一边直接 `cannot find type 'MusicActivityAttributes' in scope`。
//
// ── 封面为什么是内嵌的 `coverData`（既不是 URL，也不是 App Group 里的文件名）──
//
// 1. **不能是 URL**：Live Activity 的界面跑在 Widget Extension 里，渲染时机由系统决定
//    （可能只有几十毫秒），**里面不能 AsyncImage、不能发网络请求**，退到后台更没网。
// 2. **也不走 App Group**（试过，已弃用）：我们出的是**未签名 IPA**，用户用「全能签 / AltStore」
//    这类工具拿自己的证书 + 描述文件重签时，**工程里写的 entitlements 会被替换成描述文件里那套**，
//    声明的 `com.apple.security.application-groups` 基本不生效 → `containerURL(...)` 恒为 nil
//    → 封面永远出不来；多一份 entitlements 还会给重签增加失败概率（主 App 都装不上），风险收益完全不划算。
// 3. 所以封面走**小图内嵌**：App 端把封面缩成 48×48 的 JPEG，作为 `Data` 直接塞进 `ContentState`。
//    `ContentState` 本身 Codable，Data 天然可编码；整条 state 的 payload 上限 **4KB**。
// 4. 代价：封面只有 48px，锁屏上 56pt 的封面在 @2x/@3x 屏会略微发虚；
//    要更清晰就调大 `prepareCoverData(maxEdge:)`，但字节数跟着涨（controller 里有 3500 字节硬校验兜底）。

struct MusicActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        /// 封面小图：48×48 JPEG 的原始字节（约 1~1.6KB，JSON 编码时 Data 转 base64 会再涨 4/3）。
        /// `nil` = 没有封面 → Widget 端退化成音符占位（白渐变底），其它内容不受影响。
        var coverData: Data?
        /// 当前这一句歌词（没有就空串）
        var lyricLine: String
        var isPlaying: Bool
        /// 总时长（秒）
        var duration: Double
        /// 开始播放的那个时间点（用于让系统自己推进度，不要每秒 update）
        var startedAt: Date
        /// 写这次 state 时**已经播到第几秒**。
        /// 播放中不用它（进度由 `startedAt + 系统计时` 推算）；
        /// **暂停时必须用它** —— `ProgressView(timerInterval:)` 不会自己冻住，
        /// 不用 elapsed 冻结的话，暂停后卡片进度条还在往前走（用户报「显示的还是在播放」）。
        var elapsed: Double = 0
    }

    /// 歌曲 id，整场 Live Activity 的生命周期标识
    var songId: String
}
