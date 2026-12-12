import SwiftUI
import UIKit

// MARK: - 字幕设置（spec §10）
//
// 值全部挂 `UserDefaults`（本机），全局只有一份：字幕是**全局浮层**，
// 挂在根 ZStack 最上层，所有页面共用（音乐模块自己的页面除外）。

enum MusicSubtitlePosition: String, CaseIterable {
    case top, middle, bottom

    var label: String {
        switch self {
        case .top: return "顶部"
        case .middle: return "中间"
        case .bottom: return "底部"
        }
    }
}

@MainActor
final class MusicSubtitleSettings: ObservableObject {
    static let shared = MusicSubtitleSettings()

    @Published var enabled: Bool = true { didSet { save() } }
    @Published var startHex: UInt32 = 0xFFFFFF { didSet { save() } }
    @Published var endHex: UInt32 = 0x6E6BE0 { didSet { save() } }
    @Published var gradient: Bool = true { didSet { save() } }
    @Published var opacity: Double = 1 { didSet { save() } }
    @Published var position: MusicSubtitlePosition = .top { didSet { save() } }
    @Published var pinned: Bool = false { didSet { save() } }

    /// 起始色板（spec §10「一排 7 个色点」）
    static let palette: [(name: String, hex: UInt32)] = [
        ("白", 0xFFFFFF), ("深墨", 0x2F3A56), ("玫红", 0xE15C6B),
        ("橙", 0xE08A2E), ("绿", 0x3FA36B), ("蓝", 0x3E7BFA), ("青", 0x2BC6C6)
    ]

    private init() {
        let d = UserDefaults.standard
        if d.object(forKey: Keys.enabled) != nil { enabled = d.bool(forKey: Keys.enabled) }
        if d.object(forKey: Keys.start) != nil { startHex = UInt32(truncatingIfNeeded: d.integer(forKey: Keys.start)) }
        if d.object(forKey: Keys.end) != nil { endHex = UInt32(truncatingIfNeeded: d.integer(forKey: Keys.end)) }
        if d.object(forKey: Keys.gradient) != nil { gradient = d.bool(forKey: Keys.gradient) }
        if d.object(forKey: Keys.opacity) != nil { opacity = d.double(forKey: Keys.opacity) }
        if let raw = d.string(forKey: Keys.position), let p = MusicSubtitlePosition(rawValue: raw) { position = p }
        if d.object(forKey: Keys.pinned) != nil { pinned = d.bool(forKey: Keys.pinned) }
    }

    var startColor: Color { Color.hex(startHex) }
    var endColor: Color { Color.hex(endHex) }

    /// 当前句的填色；渐变开关关了就用起始色单色
    var activeGradient: LinearGradient {
        LinearGradient(
            colors: gradient ? [startColor, endColor] : [startColor, startColor],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// `Color` → 0xRRGGBB（自定义取色器回写用）
    static func hex(from color: Color) -> UInt32 {
        let ui = UIColor(color)
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return 0xFFFFFF }
        let ri = UInt32((max(0, min(1, r)) * 255).rounded())
        let gi = UInt32((max(0, min(1, g)) * 255).rounded())
        let bi = UInt32((max(0, min(1, b)) * 255).rounded())
        return (ri << 16) | (gi << 8) | bi
    }

    private enum Keys {
        static let enabled = "aevisSubtitleEnabled"
        static let start = "aevisSubtitleStart"
        static let end = "aevisSubtitleEnd"
        static let gradient = "aevisSubtitleGradient"
        static let opacity = "aevisSubtitleOpacity"
        static let position = "aevisSubtitlePosition"
        static let pinned = "aevisSubtitlePinned"
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(enabled, forKey: Keys.enabled)
        d.set(Int(startHex), forKey: Keys.start)
        d.set(Int(endHex), forKey: Keys.end)
        d.set(gradient, forKey: Keys.gradient)
        d.set(opacity, forKey: Keys.opacity)
        d.set(position.rawValue, forKey: Keys.position)
        d.set(pinned, forKey: Keys.pinned)
    }
}

// MARK: - 全局字幕浮层（spec §10）

/// 放歌时三行歌词浮在 App 各个页面上（音乐模块自己的页面除外）。
/// 挂在 `AevisApp` 根视图最上层，**只读**播放器状态。
///
/// 2026-12-12 用户要求：「显示字幕如果位置是不固定的话懂吗？就是可以拖动的」。
/// 所以这一版：
/// - 字幕卡**可以拖**（想放哪放哪），松手后把**归一化坐标**存进 `UserDefaults`
///   （`aevis.lyricOverlay.pos`），下次启动 / 换页面都按存的位置显示；
/// - 拖出安全区会被**夹回来**（`safeAreaInsets` + 卡片自身尺寸），不会跑到刘海或 Dock 下面；
/// - 面板里选「顶部/中间/底部」预设 → 清掉记忆位置，回到预设；
/// - 面板里打开「位置固定」→ 禁止拖动（只是锁住，不改已存坐标）。
///
/// 同一层里还挂了**全 App 悬浮迷你播放器**（`MusicMiniPlayerBar`）：
/// 用户在主页 / 聊天 / 设置里也能看到当前这首歌、点一下进播放页。
struct MusicSubtitleOverlay: View {
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var settings = MusicSubtitleSettings.shared
    @ObservedObject private var store = MusicStore.shared

    /// 归一化坐标（0…1）。nil = 还没拖过 → 用面板里的预设位置。
    @State private var pos: CGPoint? = MusicSubtitleOverlay.loadPosition()
    /// 本次拖动中的位移
    @State private var drag: CGSize = .zero

    private static let posKey = "aevis.lyricOverlay.pos"

    private var lines: [MusicLyricLine] { store.lines(for: player.song?.id) }
    private var index: Int? { MusicLRC.index(in: lines, at: player.elapsed) }

    private var visible: Bool {
        guard settings.enabled, player.song != nil, !player.musicScreenVisible else { return false }
        guard !lines.isEmpty else { return false }
        return player.isPlaying || player.elapsed > 0
    }

    var body: some View {
        GeometryReader { geo in
            let cardWidth = min(max(geo.size.width - 56, 200), 460)
            ZStack(alignment: .bottom) {
                if visible {
                    card
                        .frame(width: cardWidth)
                        .position(center(geo, cardWidth: cardWidth))
                        .gesture(dragGesture(geo, cardWidth: cardWidth))
                        .disabled(settings.pinned)
                        .opacity(settings.opacity)
                        .transition(.opacity)
                }
                MusicMiniPlayerBar()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .animation(.easeInOut(duration: 0.22), value: visible)
        .onChange(of: settings.position) { _ in
            // 用户选了预设位置 → 清掉拖拽记忆，立刻按预设走
            pos = nil
            MusicSubtitleOverlay.clearPosition()
        }
    }

    // MARK: 位置

    private static func loadPosition() -> CGPoint? {
        guard let raw = UserDefaults.standard.string(forKey: posKey) else { return nil }
        let parts = raw.split(separator: ",")
        guard parts.count == 2,
              let x = Double(parts[0]), let y = Double(parts[1]),
              x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    private static func savePosition(_ p: CGPoint) {
        UserDefaults.standard.set("\(p.x),\(p.y)", forKey: posKey)
    }

    private static func clearPosition() {
        UserDefaults.standard.removeObject(forKey: posKey)
    }

    /// 基准中心点（未拖动时）
    private func basePoint(_ geo: GeometryProxy) -> CGPoint {
        if let pos {
            return CGPoint(x: pos.x * geo.size.width, y: pos.y * geo.size.height)
        }
        switch settings.position {
        case .top: return CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.17)
        case .middle: return CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.5)
        case .bottom: return CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.78)
        }
    }

    private func center(_ geo: GeometryProxy, cardWidth: CGFloat) -> CGPoint {
        clamped(
            CGPoint(x: basePoint(geo).x + drag.width, y: basePoint(geo).y + drag.height),
            geo: geo,
            cardWidth: cardWidth
        )
    }

    /// 夹在安全区内：左右留 12pt，顶部避开状态栏 / 返回键，底部避开迷你播放器 + Dock。
    private func clamped(_ point: CGPoint, geo: GeometryProxy, cardWidth: CGFloat) -> CGPoint {
        let inset = geo.safeAreaInsets
        let halfWidth = cardWidth / 2
        let minX = halfWidth + 12
        let maxX = max(geo.size.width - halfWidth - 12, minX)
        let minY = inset.top + 56
        let maxY = max(geo.size.height - 168, minY)
        return CGPoint(
            x: min(max(point.x, minX), maxX),
            y: min(max(point.y, minY), maxY)
        )
    }

    private func dragGesture(_ geo: GeometryProxy, cardWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                drag = value.translation
            }
            .onEnded { value in
                let base = basePoint(geo)
                let target = clamped(
                    CGPoint(x: base.x + value.translation.width, y: base.y + value.translation.height),
                    geo: geo,
                    cardWidth: cardWidth
                )
                let normalized = CGPoint(
                    x: min(max(target.x / max(geo.size.width, 1), 0), 1),
                    y: min(max(target.y / max(geo.size.height, 1), 0), 1)
                )
                pos = normalized
                MusicSubtitleOverlay.savePosition(normalized)
                drag = .zero
            }
    }

    private var card: some View {
        VStack(spacing: 4) {
            if let i = index, lines.indices.contains(i - 1) {
                Text(lines[i - 1].text)
                    .font(.system(size: 11))
                    .foregroundStyle(settings.startColor.opacity(0.55))
            }
            Text(currentText)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(settings.activeGradient)
            if let i = index, lines.indices.contains(i + 1) {
                Text(lines[i + 1].text)
                    .font(.system(size: 11))
                    .foregroundStyle(settings.startColor.opacity(0.55))
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Color.black.opacity(0.22),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var currentText: String {
        guard let i = index, lines.indices.contains(i) else { return lines.first?.text ?? "" }
        return lines[i].text
    }
}

// MARK: - 全 App 悬浮迷你播放器

/// 迷你播放器：**音乐页以外**常驻在底部胶囊 Dock 上方（主页 / 聊天 / 设置 / 二级页都能看到）。
///
/// 用户原话「还有这个就是那个悬浮的那个」。只读 `MusicPlayer.shared`：
/// 封面 + 歌名 + 歌手 + 播放键 + 细进度条；点整行进播放页，点播放键直接播/停。
/// 高度卡在 Dock 上方 88pt，不压胶囊；没有歌 / 正在音乐模块里时自动隐藏。
struct MusicMiniPlayerBar: View {
    @ObservedObject private var player = MusicPlayer.shared
    @State private var showPlayer = false

    private var visible: Bool {
        player.song != nil && !player.musicScreenVisible
    }

    var body: some View {
        Group {
            if visible { bar }
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            CoverImage(url: player.song?.cover, size: 40, radius: 9,
                       cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })

            VStack(alignment: .leading, spacing: 2) {
                Text(player.song?.name ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if player.isLoading {
                ProgressView().controlSize(.small)
            } else {
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AE.accent)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                Capsule()
                    .fill(AE.accent.opacity(0.55))
                    .frame(width: max(geo.size.width * player.progress, 0), height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture {
            if player.song != nil { showPlayer = true }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 88)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .fullScreenCover(isPresented: $showPlayer) { MusicPlayerView() }
    }

    private var subtitle: String {
        if player.isLoading { return "正在取播放地址…" }
        if !player.errorText.isEmpty { return player.errorText }
        let artist = player.song?.artist ?? ""
        return artist.isEmpty ? MusicTime.full(player.elapsed) : "\(artist) · \(MusicTime.full(player.elapsed))"
    }
}

// MARK: - 面板公共头

/// 三个面板共用的小标题栏：中标题 + 右「完成」（左留 56 宽保持居中）。
struct MusicSheetHeader: View {
    let title: String
    var trailing: String = "完成"
    let action: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0).frame(width: 52)
            Spacer(minLength: 0)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: action) {
                Text(trailing)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .frame(width: 52, alignment: .trailing)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
}

/// 分组标题（面板里统一用它，不各自手写字号）
struct MusicSheetSection: View {
    let title: String
    var note: String = ""

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
            if !note.isEmpty {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary.opacity(0.8))
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 播放队列（spec §5）

struct MusicQueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayer.shared

    /// 当前之后的队列下标（「接下来播」）
    private var upcoming: [Int] {
        guard !player.queue.isEmpty else { return [] }
        let start = min(player.queueIndex + 1, player.queue.count)
        guard start < player.queue.count else { return [] }
        return Array(start..<player.queue.count)
    }

    private var modeText: String {
        switch player.repeatMode {
        case .list: return "顺序播放"
        case .single: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            MusicSheetHeader(title: "播放队列") { dismiss() }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    MusicSheetSection(title: "接下来播")
                    VStack(alignment: .leading, spacing: 6) {
                        if upcoming.isEmpty {
                            Text("还没有插队的歌")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(AE.textPrimary)
                            Text("「下一首播放」和角色点给你的歌会排在这里，总是先播。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            ForEach(upcoming, id: \.self) { index in
                                row(player.queue[index], index: index, active: false)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    HStack(spacing: 8) {
                        MusicSheetSection(title: "播放列表", note: "· \(modeText)")
                        Button { player.cycleRepeat() } label: {
                            Text("切换")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(AE.accent)
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(spacing: 0) {
                        if player.queue.isEmpty {
                            Text("队列是空的，先去网易云挑一首。")
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                                .padding(.vertical, 18)
                        } else {
                            ForEach(player.queue.indices, id: \.self) { index in
                                row(player.queue[index], index: index, active: index == player.queueIndex)
                                if index != player.queue.count - 1 {
                                    Divider().opacity(0.35)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassCard(cornerRadius: 16)

                    Text("长按一首歌可以「下一首播放」")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .glassSheetBackground()
    }

    private func row(_ song: NeteaseSong, index: Int, active: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(song.name)
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Color.hex(0xE15C6B) : AE.textPrimary)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.system(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if active {
                // 声波跳动：三根柱子的高度按 index 错开，一个呼吸动画
                WaveformIcon()
            }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await player.playInQueue(player.queue, startAt: index) }
        }
        .contextMenu {
            Button("下一首播放") { player.enqueueNext(song) }
        }
    }
}

/// 队列当前行右侧的「声波跳动」（spec §5：当前播放那行带声波图标）
struct WaveformIcon: View {
    @State private var phase = false

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Capsule()
                    .fill(Color.hex(0xE15C6B))
                    .frame(width: 2.5, height: phase ? barHeight(i, high: true) : barHeight(i, high: false))
            }
        }
        .frame(width: 16, height: 14)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { phase = true }
        }
    }

    private func barHeight(_ i: Int, high: Bool) -> CGFloat {
        let highs: [CGFloat] = [12, 8, 14]
        let lows: [CGFloat] = [5, 13, 6]
        return high ? highs[i % 3] : lows[i % 3]
    }
}

// MARK: - 批注本（spec §7）

struct MusicAnnotationSheet: View {
    let songID: Int64?
    let songName: String

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = MusicStore.shared

    @State private var feeling = ""
    @State private var note = ""

    private var id: Int64? { songID }
    private var likedRows: [String] { id.map { store.liked($0) } ?? [] }
    private var playCount: Int { id.map { store.playCount(for: $0) } ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            MusicSheetHeader(title: "批注本 · \(songName.isEmpty ? "这首歌" : songName)") {
                persist()
                dismiss()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("写下对这首歌的感受", text: $feeling)
                            .font(.system(size: 14))
                            .foregroundStyle(AE.textPrimary)
                        Divider().opacity(0.4)
                        TextField("写进批注本", text: $note, axis: .vertical)
                            .font(.system(size: 14))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(2...5)
                    }
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    MusicSheetSection(title: "批注")
                    VStack(alignment: .leading, spacing: 6) {
                        if store.note(for: id ?? 0).isEmpty && note.isEmpty {
                            Text("还没有批注")
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                        } else {
                            Text(note.isEmpty ? store.note(for: id ?? 0) : note)
                                .font(.system(size: 13))
                                .foregroundStyle(AE.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    MusicSheetSection(title: "喜欢的句子")
                    VStack(alignment: .leading, spacing: 8) {
                        if likedRows.isEmpty {
                            Text("长按歌词可以收进这里")
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                        } else {
                            ForEach(likedRows.indices, id: \.self) { index in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(likedRows[index])
                                        .font(.system(size: 13))
                                        .foregroundStyle(AE.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    Button {
                                        if let id = id { store.removeLikedLine(at: index, for: id) }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12))
                                            .foregroundStyle(AE.textSecondary)
                                            .frame(width: 28, height: 24)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    Text("在这里听过 \(playCount) 次")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .glassSheetBackground()
        .onAppear {
            guard let id = id else { return }
            feeling = store.feeling(for: id)
            note = store.note(for: id)
        }
        .onDisappear { persist() }
    }

    @MainActor
    private func persist() {
        guard let id = id else { return }
        store.setFeeling(feeling, for: id)
        store.setNote(note, for: id)
    }
}

// MARK: - 绑定歌词（首页空状态 / 音乐库都能开）

struct MusicLyricBindSheet: View {
    let song: NeteaseSong?

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = MusicStore.shared
    @State private var text = ""

    var body: some View {
        VStack(spacing: 0) {
            MusicSheetHeader(title: "绑定歌词") {
                if let id = song?.id { store.bindLyrics(text, for: id) }
                dismiss()
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("把 LRC 歌词贴进来（形如 `[00:12.00]这一句`），只存本机。")
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                TextField("[00:12.00]歌词……", text: $text, axis: .vertical)
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(6...14)
                    .padding(10)
                    .glassCard(cornerRadius: 14)

                if song == nil {
                    Text("先播一首歌再来绑定。")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
        }
        .glassSheetBackground()
        .onAppear {
            guard let id = song?.id else { return }
            text = store.lyricText[id] ?? ""
        }
    }
}

// MARK: - 字幕设置面板（spec §10）

struct MusicSubtitleSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = MusicSubtitleSettings.shared
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var store = MusicStore.shared

    var body: some View {
        VStack(spacing: 0) {
            MusicSheetHeader(title: "字幕") { dismiss() }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    preview
                        .padding(12)
                        .frame(maxWidth: .infinity)
                        .background(Color.adaptive(dark: Color.hex(0x1B1B22), light: Color.hex(0xEDEDF2)),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(spacing: 10) {
                        Toggle(isOn: $settings.enabled) {
                            Text("显示字幕")
                                .font(.system(size: 14))
                                .foregroundStyle(AE.textPrimary)
                        }
                        .tint(AE.accentDeep)
                    }
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    Text("放歌时，上一句、当前句、下一句三行歌词浮在 App 的各个页面上（音乐页除外）；退出 App 后转到灵动岛和锁屏显示。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    MusicSheetSection(title: "颜色")
                    VStack(alignment: .leading, spacing: 12) {
                        colorRow(title: "起始色", hex: settings.startHex) { hex in
                            settings.startHex = hex
                        }
                        HStack(spacing: 8) {
                            Text("自定义起始色")
                                .font(.system(size: 13))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 0)
                            ColorPicker("", selection: colorBinding(\.startHex), supportsOpacity: false)
                                .labelsHidden()
                        }

                        HStack(spacing: 8) {
                            Text("渐变")
                                .font(.system(size: 13))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 0)
                            Toggle("", isOn: $settings.gradient).labelsHidden().tint(AE.accentDeep)
                        }

                        if settings.gradient {
                            colorRow(title: "结束色", hex: settings.endHex) { hex in
                                settings.endHex = hex
                            }
                            HStack(spacing: 8) {
                                Text("自定义结束色")
                                    .font(.system(size: 13))
                                    .foregroundStyle(AE.textPrimary)
                                Spacer(minLength: 0)
                                ColorPicker("", selection: colorBinding(\.endHex), supportsOpacity: false)
                                    .labelsHidden()
                            }
                        }
                    }
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    MusicSheetSection(title: "透明度")
                    HStack(spacing: 10) {
                        Slider(value: $settings.opacity, in: 0.2...1)
                            .tint(AE.accentDeep)
                        Text("\(Int((settings.opacity * 100).rounded()))%")
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    MusicSheetSection(title: "位置")
                    VStack(spacing: 10) {
                        Picker("位置", selection: $settings.position) {
                            ForEach(MusicSubtitlePosition.allCases, id: \.self) { p in
                                Text(p.label).tag(p)
                            }
                        }
                        .pickerStyle(.segmented)

                        HStack(spacing: 8) {
                            Text("位置固定（禁止拖动）")
                                .font(.system(size: 13))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 0)
                            Toggle("", isOn: $settings.pinned).labelsHidden().tint(AE.accentDeep)
                        }
                    }
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    Text("也可以直接在 App 里拖动字幕：松手后位置会记住，下次打开还在那儿；拖出屏幕边缘会自动夹回安全区。选了上面三个预设位置会清掉拖拽记忆。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .glassSheetBackground()
    }

    // MARK: 预览

    private var preview: some View {
        VStack(spacing: 5) {
            Text(neighbor(-1))
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.55))
            Text(neighbor(0))
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(settings.activeGradient)
            Text(neighbor(1))
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .opacity(settings.opacity)
    }

    private func neighbor(_ offset: Int) -> String {
        let lines = store.lines(for: player.song?.id)
        if lines.isEmpty {
            // 没在放歌也要能预览颜色：给三行占位
            switch offset {
            case -1: return "上一句歌词"
            case 1: return "下一句歌词"
            default: return "当前这一句"
            }
        }
        let index = MusicLRC.index(in: lines, at: player.elapsed) ?? 0
        let j = index + offset
        return lines.indices.contains(j) ? lines[j].text : ""
    }

    // MARK: 色板

    private func colorRow(title: String, hex: UInt32, onSelect: @escaping (UInt32) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                ForEach(MusicSubtitleSettings.palette.indices, id: \.self) { i in
                    Button { onSelect(MusicSubtitleSettings.palette[i].hex) } label: {
                        Circle()
                            .fill(Color.hex(MusicSubtitleSettings.palette[i].hex))
                            .frame(width: 20, height: 20)
                            .overlay {
                                if hex == MusicSubtitleSettings.palette[i].hex {
                                    Circle().stroke(AE.accent, lineWidth: 2).padding(-3)
                                }
                            }
                            .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(MusicSubtitleSettings.palette[i].name)
                }
            }
        }
    }

    private func colorBinding(_ keyPath: ReferenceWritableKeyPath<MusicSubtitleSettings, UInt32>) -> Binding<Color> {
        Binding(
            get: { Color.hex(settings[keyPath: keyPath]) },
            set: { settings[keyPath: keyPath] = MusicSubtitleSettings.hex(from: $0) }
        )
    }
}
