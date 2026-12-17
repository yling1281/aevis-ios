import SwiftUI

/// 聊天里那张**歌卡**（分享正在听的歌时出现的那一条）。
///
/// ## 为什么单独画，不塞进 `MessageBubble`
/// 跟转账 / 小手机同一个理由：它是一条**事件**（"我把我正在听的东西给你了"），
/// 不是一句话。做成普通气泡会让人以为我发了「《晴天》- 周杰伦」这么一句 ——
/// 那是下面紧跟的那条文本该干的事（两条是同一个动作产生的，见 `SongShareStore`）。
///
/// ## 长什么样
/// 左边封面（方形圆角，跟系统「正在播放」一个气质）、右边歌名 + 专辑/时长，
/// 下面一行小字「一起听」提示。整块用玻璃质感，跟旁边的卡片是一套。
struct SongCardBubble: View {
    let share: SongShare
    /// 是不是我发的（决定靠哪边）。目前分享只有「我发出去」这一种。
    var isMine: Bool = true
    /// 点一下 → 打开播放器（回到那首歌）。
    var onTap: () -> Void = {}

    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        HStack(spacing: 0) {
            if isMine { Spacer(minLength: 36) }

            Button(action: onTap) { card }
                .buttonStyle(.plain)

            if !isMine { Spacer(minLength: 36) }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 9) {
            SongCardFace(share: share)

            HStack(spacing: 5) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 9.5, weight: .medium))
                Text("已分享给你们的一起听")
                    .font(.aevis(10.5))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(settings.accentColor.opacity(0.9))
        }
        .padding(11)
        .frame(maxWidth: 262, alignment: .leading)
        .aevisGlass(cornerRadius: 16)
        // 玻璃本身不隔离点击（`aevisGlass` 里的覆盖层都是 allowsHitTesting(false)），
        // 这里再兜一层形状，保证整块卡片都能点。
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 那张"脸"

/// 歌卡的**脸**：封面 + 歌名 / 歌手 / 专辑·时长。
///
/// 两处共用：聊天里那张 `SongCardBubble`，和 ta 邀请你一起听时那张
/// `ListenInviteCard`（用户 2026-12 要求「复用现有的分享卡片组件」）。
/// 尺寸做成参数，两边的字号/封面大小各自定 —— 但**排版是同一套**，
/// 所以用户看到"分享出去的那张"和"邀请我的那张"是同一个东西。
struct SongCardFace: View {
    let share: SongShare
    var coverSide: CGFloat = 54
    var titleSize: CGFloat = 14

    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        HStack(spacing: 11) {
            cover

            VStack(alignment: .leading, spacing: 3) {
                Text(share.title)
                    .font(.aevis(titleSize, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(share.artist.isEmpty ? share.album : share.artist)
                    .font(.aevis(11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(share.subtitle)
                    .font(.aevis(10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    /// 封面：没图就退回一个音符渐变块（跟唱片那张假封面同一套配色思路）。
    private var cover: some View {
        Color.clear
            .frame(width: coverSide, height: coverSide)
            .overlay(
                AsyncImage(url: share.coverURL) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [settings.accentColor.opacity(0.9),
                                         settings.accentColor.opacity(0.38)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: "music.note")
                                .font(.system(size: coverSide * 0.36, weight: .light))
                                .foregroundStyle(.white.opacity(0.92))
                        }
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
