import ActivityKit
import Foundation
import UIKit

// MARK: - 音乐 Live Activity 的 App 端封装
//
// 设计原则：**只对外暴露静态方法，不依赖 `MusicPlayer` 的任何内部实现**。
// 谁是播放器、什么时机切歌，由接线方（`MusicView.swift` / `MusicPlayer`）决定；
// 这个文件只负责「起 / 更新 / 收」三件事，外加把封面压成可以直接内嵌的小图。
//
// 关键性能约定（照做，否则会掉帧 / 掉电）：
// - **进度绝对不要在 App 端每秒 update**。Widget 里用 `Text(timerInterval:)` /
//   `ProgressView(timerInterval:)` 让系统自己走秒，App 只给 `startedAt` + `duration`。
// - `update` 只在三个时机调：① 切歌 ② 播放/暂停切换 ③ 歌词行变化（建议 ≥5 秒一次）。
// - `start` 前先把历史卡片全收掉，同一时间只留一条音乐卡片。
//
// 封面不走 App Group（自签名 IPA 被重签工具换成描述文件里那套 entitlements，`containerURL` 恒 nil），
// 改为把 48×48 JPEG 的 `Data` 直接塞进 `ContentState`。整条 payload 上限 4KB，
// 下面 `payloadLimit` 留了余量，超了先丢封面、再截歌词，绝不让 update 整条失败。
//
// 版本门槛：**整个能力就按 iOS 16.2 起算**（不是 16.1）。
// 原因：`Activity.request(attributes:content:pushType:)`、`ActivityContent(state:staleDate:)`、
// `Activity.update(_:)`、`Activity.end(_:dismissalPolicy:)` 这几个我们真正在用的 API 全是 **16.2**；
// 只有 `DynamicIsland` 那套 UI 是 16.1。为了 16.1（只存在于 iPhone 14 Pro 一小批老系统）
// 到处写 `#available` 分支不划算，统一抬到 16.2，编译期一次干净。
// 16.0/16.1 上就是没有灵动岛，播放本身完全不受影响 —— 调用方用 `if #available(iOS 16.2, *)` 静默跳过。

@available(iOS 16.2, *)
enum MusicLiveActivity {
    /// 当前这条 Activity（进程被杀 / 系统回收后会变 nil，`update` 会回落到按属性捞）
    private static var current: Activity<MusicActivityAttributes>?

    /// ActivityKit 的 payload 硬上限是 4KB，这里留 500 字节余量给系统字段。
    private static let payloadLimit = 3500

    /// 系统设置里「实时活动」总开关 + 本 App 是否允许。
    /// 关掉时所有调用都要静默跳过，不能报错弹窗。
    static var isSupported: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    // MARK: - 起

    /// 开始一首歌的灵动岛。`startedAt` 传「这一遍真正开播的时间点」，
    /// 暂停再继续时也要把它往前推（否则进度条会跳）。重播/切歌则重新给。
    static func start(
        songId: String,
        title: String,
        artist: String,
        coverData: Data?,
        lyricLine: String,
        duration: Double,
        startedAt: Date
    ) async {
        guard isSupported else { return }

        // 同一时间只允许一条音乐卡片：先把旧的（含别的歌、含没关干净的僵尸）全部立即收掉
        await endAllImmediately()

        let state = MusicActivityAttributes.ContentState(
            title: title,
            artist: artist,
            coverData: coverData,
            lyricLine: lyricLine,
            isPlaying: true,
            duration: duration,
            startedAt: startedAt,
            elapsed: 0
        )
        guard let fitted = fitted(state) else { return }

        do {
            let activity = try await Activity.request(
                attributes: MusicActivityAttributes(songId: songId),
                content: ActivityContent(state: fitted, staleDate: staleDate(startedAt: startedAt, duration: duration)),
                pushType: nil
            )
            current = activity
        } catch {
            // 典型原因：系统关了实时活动 / 同一 App 卡片数量超限 / 设备不支持。
            // 一律静默 —— 用户要的是听歌，灵动岛没有就没有。
            NSLog("[Music] Live Activity 启动失败：\(error.localizedDescription)")
            current = nil
        }
    }

    // MARK: - 更新

    /// 切歌 / 暂停恢复 / 歌词行变化时调。**不要每秒调**。
    /// `startedAt` 语义：进度条的起点 —— 暂停恢复时传「恢复播放的那一刻」。
    static func update(
        title: String,
        artist: String,
        coverData: Data?,
        lyricLine: String,
        isPlaying: Bool,
        duration: Double,
        startedAt: Date,
        elapsed: Double = 0
    ) async {

        let state = MusicActivityAttributes.ContentState(
            title: title,
            artist: artist,
            coverData: coverData,
            lyricLine: lyricLine,
            isPlaying: isPlaying,
            duration: duration,
            startedAt: startedAt,
            elapsed: max(elapsed, 0)
        )
        guard let fitted = fitted(state) else { return }

        let content = ActivityContent(
            state: fitted,
            // 暂停时不给 staleDate：暂停可能很久，给个过期时间会让系统把卡片灰掉
            staleDate: isPlaying ? staleDate(startedAt: startedAt, duration: duration) : nil
        )

        // 自己握着的优先；进程被系统回收过的话按属性捞一遍，避免「卡片还在但永远不动」
        if let activity = current ?? Activity<MusicActivityAttributes>.activities.first {
            await activity.update(content)
            current = activity
        }
    }

    // MARK: - 收

    /// 暂停后用户手动关歌 / 播放页退出 / App 主动停歌时调。
    /// `.immediate` = 立刻收掉卡片，不留一条「永远停在 00:00」的僵尸卡片。
    /// `finalLyric` 只用于日志，`dismissalPolicy: .immediate` 下卡片不会再渲染内容。
    static func end(finalLyric: String = "") async {
        NSLog("[Music] Live Activity 结束（最后一行为：%@）", finalLyric.isEmpty ? "-" : finalLyric)
        await endAllImmediately()
    }

    private static func endAllImmediately() async {
        // 整个 enum 已经是 `@available(iOS 16.2, *)`，所以这里 `end(_:dismissalPolicy:)`（16.2 API）
        // 天然在可用性上下文里 —— 不要再往方法内部加 `guard #available`，加了纯属噪音。
        for activity in Activity<MusicActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        current = nil
    }

    /// 歌播完的那一刻：到点系统自己把卡片标成过期（变灰），不占着不走。
    private static func staleDate(startedAt: Date, duration: Double) -> Date {
        let total = duration.isFinite && duration > 0 ? duration : 0
        return startedAt.addingTimeInterval(total)
    }

    // MARK: - payload 体积兜底

    /// 发之前量一下真实字节数（`JSONEncoder` 会把 `Data` 编成 base64，量到的就是系统实际收的大小）。
    /// 超限就依次降级：丢封面 → 截歌词 → 实在不行这次不刷新（宁可卡片停一帧，也不能整条被系统丢掉）。
    private static func fitted(_ state: MusicActivityAttributes.ContentState) -> MusicActivityAttributes.ContentState? {
        var candidate = state
        if encodedSize(candidate) > payloadLimit {
            candidate.coverData = nil
            NSLog("[Music] Live Activity payload 超限，已丢弃封面小图")
        }
        if encodedSize(candidate) > payloadLimit {
            candidate.lyricLine = String(candidate.lyricLine.prefix(40))
            NSLog("[Music] Live Activity payload 仍超限，已截断歌词")
        }
        let size = encodedSize(candidate)
        guard size <= payloadLimit else {
            NSLog("[Music] Live Activity payload 仍然超限（%d 字节），本次跳过", size)
            return nil
        }
        return candidate
    }

    private static func encodedSize(_ state: MusicActivityAttributes.ContentState) -> Int {
        (try? JSONEncoder().encode(state))?.count ?? 0
    }

    // MARK: - 封面小图（内嵌进 state，不落盘、不走 App Group）

    /// 把封面缩成 `maxEdge` 见方的 JPEG，返回可直接塞进 `ContentState` 的 `Data`。
    /// 目标 < 1.5KB；q0.4 还超就退 q0.25；仍超 2KB 就返回 nil（宁可不显示封面，
    /// 也不能让整个 update 因为 payload 超 4KB 而失败）。
    ///
    /// ⚠️ 是 `async`：得先把图从网易云 CDN 下下来才能压。
    /// 接线时一行：`let coverData = await MusicLiveActivity.prepareCoverData(url: song.cover)`
    static func prepareCoverData(url: URL?, maxEdge: CGFloat = 48) async -> Data? {
        guard let url = url else { return nil }
        do {
            let (raw, _) = try await URLSession.shared.data(from: url)
            guard let image = UIImage(data: raw) else { return nil }
            return compress(image, maxEdge: maxEdge)
        } catch {
            NSLog("[Music] 封面下载失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 同上的同步版本：播放器里锁屏封面（`artworkCache`）已经下过一张 `UIImage`，
    /// 直接拿它压，省掉第二次 CDN 请求（灵动岛封面和锁屏封面本来就是同一张）。
    static func prepareCoverData(image: UIImage, maxEdge: CGFloat = 48) -> Data? {
        compress(image, maxEdge: maxEdge)
    }

    /// 冷启动 / 退出账号时清理残留卡片：进程被杀后系统可能还挂着上次那条，
    /// 不及时收掉会出现「没在放歌却一直有卡片」。`start` 里也会清，但那要等用户再播一次。
    static func endAll() async {
        await endAllImmediately()
    }

    /// 等比缩到 `maxEdge` 见方（只缩不放）+ 质量阶梯。
    /// `format.scale = 1`：按**像素**算，48 就是 48px，不跟屏幕倍率走
    /// （否则 @3x 会变成 144px，字节数直接翻好几倍）。
    private static func compress(_ image: UIImage, maxEdge: CGFloat) -> Data? {
        let side = max(image.size.width, image.size.height)
        guard side > 0, maxEdge > 0 else { return nil }
        let scale = min(1, maxEdge / side)
        let target = CGSize(
            width: max((image.size.width * scale).rounded(), 1),
            height: max((image.size.height * scale).rounded(), 1)
        )

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let small = renderer.image { context in
            // 透明封面的透明区在 JPEG 里会变黑，先铺一层黑，和深色卡片更搭
            context.cgContext.setFillColor(UIColor.black.cgColor)
            context.cgContext.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }

        for quality in [CGFloat(0.4), 0.25] {
            guard let jpeg = small.jpegData(compressionQuality: quality) else { continue }
            if jpeg.count <= 1536 {
                // 留一条常态日志：真机上跑一遍就能看到实际字节数，不用猜
                NSLog("[Music] 封面 %dpx q%.2f → %d 字节", Int(maxEdge), quality, jpeg.count)
                return jpeg
            }
        }
        // 最后一档：q0.25 但放宽到 2KB（再大就干脆不要封面）
        if let jpeg = small.jpegData(compressionQuality: 0.25), jpeg.count <= 2048 {
            NSLog("[Music] 封面 %dpx q0.25 → %d 字节（走了放宽档）", Int(maxEdge), jpeg.count)
            return jpeg
        }
        NSLog("[Music] 封面压缩后仍超过 2KB，放弃封面")
        return nil
    }
}
