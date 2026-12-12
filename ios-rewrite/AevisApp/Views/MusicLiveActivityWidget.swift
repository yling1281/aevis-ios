// ⚠️⚠️ 这个文件**只能**加进 `AevisMusicWidget`（Widget Extension target），绝对不能加进 `AevisApp` target。
// 原因：这里是 `@main` 的 WidgetBundle，和 `AevisApp.swift` 的 `@main` 同处一个 target 会直接冲突
// （duplicate '@main' / 'main' attribute cannot be used in a module that contains top-level code）。
// 反过来它也不能进 App 的 Sources phase。⚠️⚠️
//
// 只属于 Widget target 的还有一件事：这里**看不到** App target 里的任何自定义类型 ——
// `AE`（品牌色）、`MusicPlayer`、`NeteaseSong` 一律不能引用，用了就是 cannot find type。
// 所以本文件所有配色都是写死的白 / 白透明度。
//
// 封面：来自 `context.state.coverData`（App 端压好的 48×48 JPEG，Data 直接内嵌在 state 里）。
// 不用 App Group、不读文件 —— 自签名 IPA 重签时 entitlements 会被换掉，共享容器恒为 nil。

import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

@main
struct AevisMusicWidgetBundle: WidgetBundle {
    var body: some Widget {
        AevisMusicLiveActivity()
    }
}

struct AevisMusicLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MusicActivityAttributes.self) { context in
            // MARK: 锁屏 / 通知中心样式
            MusicLockScreenCard(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // MARK: 展开态 - 左：封面
                DynamicIslandExpandedRegion(.leading) {
                    MusicCover(data: context.state.coverData, size: 44, radius: 10)
                        .padding(.leading, 2)
                }

                // MARK: 展开态 - 右：播放状态 + 剩余时间
                // ⚠️ 剩余时间交给 `Text(timerInterval:)` 自己走，不要在这里算秒数。
                // 暂停时传 `pauseTime`，系统就把数字冻住，不会继续倒数。
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.9))
                        Text(
                            timerInterval: context.state.progressRange,
                            pauseTime: context.state.isPlaying ? nil : Date(),
                            countsDown: true
                        )
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.7))
                        .lineLimit(1)
                    }
                    .padding(.trailing, 2)
                }

                // MARK: 展开态 - 中：歌名 + 歌手（拼成一个 Text，避免 center 区多视图排版飘）
                DynamicIslandExpandedRegion(.center) {
                    (Text(context.state.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color.white)
                     + Text("  " + context.state.artist)
                        .font(.system(size: 11))
                        .foregroundColor(Color.white.opacity(0.7)))
                        .lineLimit(1)
                }

                // MARK: 展开态 - 底部：当前歌词 + 细进度条
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.state.lyricText)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.85))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        // 不要自己算百分比：系统按时间区间自己走（`label:` 显式给空，兼容性最好）
                        // 暂停时必须换成静态进度（见 `MusicProgress`）：`timerInterval` 版不会冻住。
                        MusicProgress(state: context.state)
                    }
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                // MARK: 紧凑态 - 左：封面
                MusicCover(data: context.state.coverData, size: 22, radius: 6)
                    .padding(.leading, 2)
            } compactTrailing: {
                // MARK: 紧凑态 - 右：一行极短歌词（最多 6 个字符）+ 播放状态点
                // 没有歌词就退回剩余时间，别留一块空白
                HStack(spacing: 3) {
                    if context.state.shortLyric.isEmpty {
                        Text(
                            timerInterval: context.state.progressRange,
                            pauseTime: context.state.isPlaying ? nil : Date(),
                            countsDown: true
                        )
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                    } else {
                        Text(context.state.shortLyric)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }

                    Circle()
                        .fill(context.state.isPlaying ? Color.white : Color.white.opacity(0.35))
                        .frame(width: 5, height: 5)
                }
                .padding(.trailing, 2)
            } minimal: {
                // MARK: 极简态 - 只有音符
                Image(systemName: "music.note")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white)
            }
            .keylineTint(Color.white.opacity(0.45))
        }
    }
}

// MARK: - 锁屏卡片

private struct MusicLockScreenCard: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 11) {
                MusicCover(data: state.coverData, size: 56, radius: 10)

                VStack(alignment: .leading, spacing: 3) {
                    Text(state.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                    Text(state.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }

            // 当前这一句歌词：一行截断，没有就占位保持高度稳定（避免卡片高度跳）
            Text(state.lyricText)
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 9) {
                MusicProgress(state: state)

                // 只读显示播放状态，锁屏上不做可点交互（点开 App 再控）
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .padding(12)
        .background(
            Color.black.opacity(0.55),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

// MARK: - 封面

/// 封面是 App 端压好的 48×48 JPEG，`Data` 直接从 `ContentState.coverData` 里来
/// （Live Activity 里不能异步下载 / 不能 AsyncImage，也不走 App Group —— 自签名 IPA 拿不到共享容器）。
/// 没有 / 解不出来 —— 就退回音符占位（白渐变底），绝不留白块。
private struct MusicCover: View {
    let data: Data?
    let size: CGFloat
    var radius: CGFloat = 10

    var body: some View {
        Group {
            if let data = data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color.white.opacity(0.26), Color.white.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.white.opacity(0.15), lineWidth: 0.5)
        )
    }
}

// MARK: - 进度条
//
// 播放中：`ProgressView(timerInterval:)` 让系统自己走秒（App 端不用每秒 update）。
// **暂停中**：必须换成 `ProgressView(value:)` 的静态值 —— `timerInterval` 版本没有 pause 参数，
// 暂停后它照样往前走，看起来像"还在播放"（用户原话：「从灵动岛点进去会暂停音乐，
// 但是你显示的还是在播放」）。静态值取 App 端写进来的 `elapsed`。
private struct MusicProgress: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
        Group {
            if state.isPlaying {
                ProgressView(timerInterval: state.progressRange, countsDown: false) {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(Color.white.opacity(0.9))
                .labelsHidden()
            } else {
                ProgressView(value: state.frozenFraction) {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(Color.white.opacity(0.9))
                .labelsHidden()
            }
        }
    }
}

// MARK: - state 的展示用派生值

private extension MusicActivityAttributes.ContentState {
    /// 进度条 / 倒计时的结束时间。`duration` 异常（0 / NaN / 负数）时兜底 +1s，
    /// 因为 `timerInterval` 要求 lowerBound < upperBound，给个空区间会崩。
    var endAt: Date {
        let total = (duration.isFinite && duration > 1) ? duration : 1
        return startedAt.addingTimeInterval(total)
    }

    var progressRange: ClosedRange<Date> {
        startedAt...endAt
    }

    /// 暂停时那根**不动**的进度条：App 端写进来的已播秒数 / 总时长
    var frozenFraction: Double {
        let total = (duration.isFinite && duration > 1) ? duration : 1
        let played = (elapsed.isFinite && elapsed > 0) ? elapsed : 0
        return min(max(played / total, 0), 1)
    }

    /// 歌词行；空串时给一个空格占位，保证卡片高度不跳
    var lyricText: String {
        let trimmed = lyricLine.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? " " : trimmed
    }

    /// 紧凑态那一行：最多 6 个字，超出截断
    var shortLyric: String {
        let trimmed = lyricLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return String(trimmed.prefix(6))
    }
}
