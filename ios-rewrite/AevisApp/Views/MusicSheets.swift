import SwiftUI
import UIKit
import WebKit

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
    /// 浮层位置：相对「预设位置」的位移（pt，x 向右 / y 向下）。
    ///
    /// 2026-12-13 用户原话：「那个是可以拖动的知道吧，那个不是固定的，就是我们那个推出来的话，
    /// 那个就是那个歌词它是可以拖动的」。音乐页里的浮层和全 App 的浮层共用这**一份**位移，
    /// 所以拖一次两边都在同一个位置（键：`aevisSubtitleOffsetX` / `aevisSubtitleOffsetY`）。
    @Published var offsetX: Double = 0 { didSet { save() } }
    @Published var offsetY: Double = 0 { didSet { save() } }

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
        if d.object(forKey: Keys.offsetX) != nil { offsetX = d.double(forKey: Keys.offsetX) }
        if d.object(forKey: Keys.offsetY) != nil { offsetY = d.double(forKey: Keys.offsetY) }
    }

    /// 浮层回到预设位置（拖乱了 / 换了预设位置时用）
    func resetOffset() {
        offsetX = 0
        offsetY = 0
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
        static let offsetX = "aevisSubtitleOffsetX"
        static let offsetY = "aevisSubtitleOffsetY"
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
        d.set(offsetX, forKey: Keys.offsetX)
        d.set(offsetY, forKey: Keys.offsetY)
    }
}

// MARK: - 全局字幕浮层（spec §10）

/// 放歌时三行歌词浮在 App 各个页面上（音乐模块自己的页面除外）。
/// 挂在 `AevisApp` 根视图最上层，**只读**播放器状态。
///
/// 2026-12-13：浮层本体抽成 `MusicSubtitleFloatLayer` —— 音乐页里挂的是同一个组件，
/// 位置记忆只有一份（`aevisSubtitleOffsetX/Y`），拖哪边另一边都跟着走。
struct MusicSubtitleOverlay: View {
    @ObservedObject private var settings = MusicSubtitleSettings.shared

    var body: some View {
        // 2026-12-13 用户要求删掉底部那条迷你播放条：
        // 「下面箭头指的那个直接删掉，因为的话那个的话没必要，你上面那个是可以拖动的」。
        // 会随手拖动的歌词浮层已经在放歌了，底下再常驻一条横条是重复入口，还挡住主页内容。
        // 所以这一层**只留歌词浮层**，不再包含任何底栏（`MusicMiniPlayerBar` 结构体保留但不再挂载）。
        MusicSubtitleFloatLayer(hidesOnMusicScreen: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .onChange(of: settings.position) { _ in
                // 用户选了预设位置 → 清掉拖拽记忆，立刻按预设走
                settings.resetOffset()
            }
    }
}

// MARK: - 可拖动的歌词浮层（音乐页 / 其它页共用同一份位置）

/// 三行歌词浮层：**可以拖**，松手把位移写进 `MusicSubtitleSettings.offsetX/Y`
/// （UserDefaults `aevisSubtitleOffsetX` / `aevisSubtitleOffsetY`），下次打开还在上次的位置；
/// 拖出安全区会被夹回来。
///
/// 为什么不用 `.sheet`：sheet 的下滑关闭会和拖动抢手势。这里是纯 `.overlay`，
/// `GeometryReader` 里只放一个 `position` 过的卡片 —— 空白区域没有视图、不拦截点击，
/// 所以不会挡住页面自己的按钮（拖动只发生在卡片上）。
///
/// 收起浮层不用点空白：齿轮 →「字幕」→「显示字幕」就是总闸。
struct MusicSubtitleFloatLayer: View {
    /// true = 音乐模块自己的页面里不显示（全局浮层用；音乐页里挂的是 false）
    var hidesOnMusicScreen: Bool = false

    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var settings = MusicSubtitleSettings.shared
    @ObservedObject private var store = MusicStore.shared

    /// 拖动中的瞬时位移；松手后写回 `settings.offsetX/Y` 并清 0
    @State private var live: CGSize = .zero

    private var lines: [MusicLyricLine] { store.lines(for: player.song?.id) }
    private var index: Int? { MusicLRC.index(in: lines, at: player.elapsed) }

    private var visible: Bool {
        guard settings.enabled, player.song != nil, !lines.isEmpty else { return false }
        if hidesOnMusicScreen, player.musicScreenVisible { return false }
        return player.isPlaying || player.elapsed > 0
    }

    var body: some View {
        GeometryReader { geo in
            let cardWidth = min(max(geo.size.width - 56, 180), 460)
            if visible {
                card
                    .frame(width: cardWidth)
                    .position(center(geo, cardWidth: cardWidth))
                    .gesture(drag(geo, cardWidth: cardWidth))
                    .disabled(settings.pinned)
                    .opacity(settings.opacity)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.22), value: visible)
    }

    // MARK: 位置

    /// 预设中心（没拖过时的位置）
    private func presetCenter(_ geo: GeometryProxy) -> CGPoint {
        switch settings.position {
        case .top: return CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.20)
        case .middle: return CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.50)
        case .bottom: return CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.80)
        }
    }

    private func center(_ geo: GeometryProxy, cardWidth: CGFloat) -> CGPoint {
        let base = presetCenter(geo)
        let raw = CGPoint(x: base.x + CGFloat(settings.offsetX) + live.width,
                          y: base.y + CGFloat(settings.offsetY) + live.height)
        return clamped(raw, geo: geo, cardWidth: cardWidth)
    }

    /// 夹在安全区内：左右各留 12pt，顶部避开状态栏，底部避开控制条 / Dock
    private func clamped(_ point: CGPoint, geo: GeometryProxy, cardWidth: CGFloat) -> CGPoint {
        let inset = geo.safeAreaInsets
        let half = cardWidth / 2
        let minX = half + 12
        let maxX = max(geo.size.width - half - 12, minX)
        let minY = inset.top + 56
        let maxY = max(geo.size.height - inset.bottom - 120, minY)
        return CGPoint(x: min(max(point.x, minX), maxX),
                       y: min(max(point.y, minY), maxY))
    }

    private func drag(_ geo: GeometryProxy, cardWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard !settings.pinned else { return }
                live = value.translation
            }
            .onEnded { value in
                guard !settings.pinned else { live = .zero; return }
                let base = presetCenter(geo)
                let target = clamped(
                    CGPoint(x: base.x + CGFloat(settings.offsetX) + value.translation.width,
                            y: base.y + CGFloat(settings.offsetY) + value.translation.height),
                    geo: geo,
                    cardWidth: cardWidth
                )
                // 存「相对预设位置」的位移：换机型 / 横竖屏都不会跑出安全区
                settings.offsetX = Double(target.x - base.x)
                settings.offsetY = Double(target.y - base.y)
                live = .zero
            }
    }

    // MARK: 卡片

    private var card: some View {
        VStack(spacing: 4) {
            if let i = index, lines.indices.contains(i - 1) {
                Text(lines[i - 1].text)
                    .font(.ae(size: 11))
                    .foregroundStyle(settings.startColor.opacity(0.55))
                    // 用户要的「歌词那种模糊动效」：当前行清晰，上下两句跟着离得远就越糊。
                    // 三行只差一行，所以固定一个 2pt 的柔化就够；切换行时靠下面那条 animation 淡进淡出。
                    .blur(radius: 2)
            }
            Text(currentText)
                .font(.ae(size: 15, weight: .bold))
                .foregroundStyle(settings.activeGradient)
            if let i = index, lines.indices.contains(i + 1) {
                Text(lines[i + 1].text)
                    .font(.ae(size: 11))
                    .foregroundStyle(settings.startColor.opacity(0.55))
                    .blur(radius: 2)
            }
        }
        // 换行时三行的模糊/亮度一起过渡，不要「咔」地跳
        .animation(.easeInOut(duration: 0.32), value: index)
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Color.black.opacity(0.22),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .topTrailing) {
            // 右上角一个小握把：告诉用户「这个能拖」
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.ae(size: 8, weight: .semibold))
                .foregroundStyle(settings.startColor.opacity(0.5))
                .padding(5)
                .allowsHitTesting(false)
        }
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
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if player.isLoading {
                ProgressView().controlSize(.small)
            } else {
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.ae(size: 16, weight: .semibold))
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
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: action) {
                Text(trailing)
                    .font(.ae(size: 14, weight: .semibold))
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
                .font(.ae(size: 12, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
            if !note.isEmpty {
                Text(note)
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary.opacity(0.8))
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 音乐模块面板统一外观（2026-12-13）

/// 三个面板（播放队列 / 热门评论 / 分享这首歌）统一的「深色圆角半屏」。
///
/// - `.presentationDetents([.large])`：都是接近全屏的半屏（截图 3/4/5 的高度）；
/// - 深色底：音乐模块整页是深色的，面板再用系统浅色磨砂会和页面割裂。
///   部署目标是 iOS 16.0，`.presentationBackground` 是 16.4+，**不能裸用**，
///   所以自己铺一层深色底（`ignoresSafeArea`）+ 强制深色方案，圆角由系统 sheet 给。
extension View {
    func musicDarkSheet() -> some View {
        ZStack {
            Color.hex(0x13131A).ignoresSafeArea()
            // iPad 自适应：内容封顶 720pt 居中，深色底仍铺满 sheet；iPhone 不受影响。
            self.frame(maxWidth: 720)
        }
        .environment(\.colorScheme, .dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 播放队列（spec §5；2026-12-13 按截图 3 重排）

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
                                .font(.ae(size: 13, weight: .medium))
                                .foregroundStyle(AE.textPrimary)
                            Text("「下一首播放」和角色点给你的歌会排在这里，总是先播。")
                                .font(.ae(size: 11.5))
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
                                .font(.ae(size: 11.5, weight: .semibold))
                                .foregroundStyle(AE.accent)
                                .frame(minWidth: 44, minHeight: 28)
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(spacing: 0) {
                        if player.queue.isEmpty {
                            Text("队列是空的，先去网易云挑一首。")
                                .font(.ae(size: 12))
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
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .musicDarkSheet()
    }

    /// 一行：歌名 15（当前红色）+ 歌手 12 灰；当前行右侧带声波。
    private func row(_ song: NeteaseSong, index: Int, active: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(song.name)
                    .font(.ae(size: 15, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Color.hex(0xE15C6B) : AE.textPrimary)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if active {
                // 声波跳动：三根柱子的高度按 index 错开，一个呼吸动画
                WaveformIcon()
            }
        }
        .padding(.vertical, 8)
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

// MARK: - 热门评论（2026-12-13，截图 4）

/// 网易云真实热门评论。**不造假数据**：接口失败就是「评论加载失败 · 重试」，
/// 一首歌真没评论就是「还没有评论」。
///
/// 数据来源：`NeteaseAPI.comments(id:limit:offset:)`
/// → `GET https://music.163.com/api/v1/resource/comments/R_SO_4_<id>?limit=20&offset=0`（公开，免登录）。
struct MusicCommentsSheet: View {
    let songID: Int64?
    let songName: String

    @Environment(\.dismiss) private var dismiss
    @State private var comments: [NeteaseComment] = []
    @State private var loading = false
    @State private var failure = ""
    /// 加载过一次没有（区分「还没加载」和「加载完是空的」）
    @State private var loaded = false

    /// 名字颜色：截图里是蓝的（深色底上取一个能读的蓝）
    private let nameBlue = Color.hex(0x7FA6F0)

    var body: some View {
        VStack(spacing: 0) {
            MusicSheetHeader(title: songName.isEmpty ? "热门评论" : songName) { dismiss() }

            if loading {
                loadingState
            } else if !failure.isEmpty {
                failureState
            } else if comments.isEmpty {
                emptyState
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(comments.enumerated()), id: \.element.id) { pair in
                            commentRow(pair.element)
                            if pair.offset != comments.count - 1 {
                                Divider().opacity(0.28).padding(.leading, 52)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
                }
            }
        }
        .musicDarkSheet()
        .task(id: songID) { await load() }
    }

    private var loadingState: some View {
        VStack(spacing: 10) {
            ProgressView().tint(AE.textSecondary)
            Text("正在取评论…")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var failureState: some View {
        VStack(spacing: 12) {
            Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                .font(.ae(size: 26, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
            Text("评论加载失败 · 重试")
                .font(.ae(size: 14, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text(failure)
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 32)
            Button {
                Task { await load() }
            } label: {
                Text("重试")
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.16), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left")
                .font(.ae(size: 24, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
            Text("还没有评论")
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 一项：32 圆头像 / 名字 13 蓝 / 内容 14 / 日期 11 灰 / 右侧拇指 + 赞数
    private func commentRow(_ c: NeteaseComment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            CachedRemoteImage(url: c.avatar, scope: "nc:\(c.id)") {
                Circle().fill(Color.white.opacity(0.14))
            }
            .frame(width: 32, height: 32)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 5) {
                Text(c.nickname)
                    .font(.ae(size: 13, weight: .medium))
                    .foregroundStyle(nameBlue)
                    .lineLimit(1)
                Text(c.content)
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(c.dateText)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
            }

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                Image(systemName: "hand.thumbsup")
                    .font(.ae(size: 13, weight: .semibold))
                Text("\(c.likedCount)")
                    .font(.ae(size: 11.5))
                    .monospacedDigit()
            }
            .foregroundStyle(AE.textSecondary)
            .frame(minWidth: 44, alignment: .trailing)
        }
        .padding(.vertical, 12)
    }

    @MainActor
    private func load() async {
        guard let id = songID, id > 0 else {
            failure = "这首歌没有网易云 id（本地导入的音频没有评论）"
            comments = []
            loaded = true
            return
        }
        loading = true
        failure = ""
        comments = []
        defer { loading = false; loaded = true }
        do {
            comments = try await NeteaseAPI.comments(id: id, limit: 20, offset: 0)
        } catch {
            // 错误原样展示（风控 / 业务码的文案已经在 `NeteaseError.errorDescription` 里写好人话了）
            failure = (error as? LocalizedError)?.errorDescription ?? "网络不太稳定"
            comments = []
        }
    }
}

// MARK: - 分享这首歌（2026-12-13，截图 5）

/// 左「取消」+ 标题；卡片：`歌名 · 歌手` + 一句想说的话；「发给」列表＝角色名（蓝字）。
///
/// 2026-12-13 改真发送：用户原话「分享是直接就是分享这个气泡加那个，就是还要发一条消息」。
/// 点角色 = 往那个角色的会话里插一条 `Msg`（`music` 存卡片 JSON、`content` 存给模型看的说明），
/// 有附言再插一条；然后发 `MusicShareInbox.arrived`，聊天页收到就让 TA 回一条。
/// 不再碰剪贴板，也不要用户自己去粘贴。
struct MusicShareSheet: View {
    let songName: String
    let artist: String
    let songID: Int64?
    let cover: String
    /// 时长（秒）与整首歌词：**只用来给模型补充上下文**，卡片上不画
    /// （2026-12 合并旧工程 `SongShare.modelContext`）。
    var duration: Double = 0
    var lyric: String = ""
    let personas: [Persona]
    /// 这首歌的来源音源（2026-12-16 多音源）：分享卡片上显示 `♪ <音源名> · 分享` + 对应主题色播放键
    var source: MusicSource = .netease
    /// 源内字符串 id（QQ songmid / 酷狗 FileHash / 汽水 track_id）。2026-12-29：以前分享面板只有
    /// 数字 `songID`（非网易云的稳定负摘要），`send()` 又要求 `id > 0` → 酷狗/QQ/汽水根本发不出卡片。
    var sourceID: String = ""

    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var toast = ""

    private let nameBlue = Color.hex(0x7FA6F0)

    private var songLine: String {
        let title = songName.isEmpty ? "这首歌" : songName
        return artist.isEmpty ? title : "\(title) · \(artist)"
    }

    var body: some View {
        VStack(spacing: 0) {
            // 左「取消」+ 居中标题（不用 `MusicSheetHeader`：那边的按钮在右）
            HStack(spacing: 0) {
                Button { dismiss() } label: {
                    Text("取消")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .frame(width: 56, height: 40, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                Text("分享这首歌")
                    .font(.ae(size: 15, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                Spacer(minLength: 0).frame(width: 56)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(songLine)
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(2)
                        Divider().opacity(0.3)
                        TextField("想对 TA 说的话（可选）", text: $note)
                            .font(.ae(size: 14))
                            .foregroundStyle(AE.textPrimary)
                            .submitLabel(.done)
                    }
                    .padding(14)
                    .glassCard(cornerRadius: 16)

                    MusicSheetSection(title: "发给")
                    VStack(spacing: 0) {
                        if personas.isEmpty {
                            Text("还没有角色，先去「角色设置」里建一个")
                                .font(.ae(size: 12))
                                .foregroundStyle(AE.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 14)
                        } else {
                            ForEach(Array(personas.enumerated()), id: \.element.id) { pair in
                                Button { send(to: pair.element) } label: {
                                    HStack(spacing: 10) {
                                        PersonaAvatar(persona: pair.element, size: 30)
                                        Text(pair.element.name)
                                            .font(.ae(size: 15, weight: .medium))
                                            .foregroundStyle(nameBlue)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.ae(size: 12, weight: .semibold))
                                            .foregroundStyle(AE.textSecondary.opacity(0.7))
                                    }
                                    .frame(minHeight: 48)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if pair.offset != personas.count - 1 {
                                    Divider().opacity(0.28).padding(.leading, 40)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .glassCard(cornerRadius: 16)

                    Text("点角色会把这张卡片直接发进我和 TA 的聊天，TA 会当场看到并回我。")
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !toast.isEmpty {
                        Text(toast)
                            .font(.ae(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.14), in: Capsule())
                            .frame(maxWidth: .infinity)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
        }
        .musicDarkSheet()
    }

    private func send(to persona: Persona) {
        // 2026-12-29：非网易云（酷狗 / QQ / 汽水）的 id 是负数摘要，不能再用 id > 0 拦；
        // 真正可分享的判据是「源内字符串 id 非空」，卡片里存 sourceID，点开/长按按 source 路由。
        let sid = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = songID, (source == .netease ? id > 0 : !sid.isEmpty) else {
            show(source == .netease ? "这首歌拿不到网易云 id，先换成网易云的歌再分享"
                                    : "这首歌缺少源内 id，重新从\(source.title)里点一首再分享")
            return
        }
        // 显式标类型：三目里出现 `nil` 时，有上下文类型才推得动（避免 'nil' 与 'Double' 不匹配）
        let snapDuration: Double? = duration > 0 ? duration : nil
        let cleanLyric = lyric.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapLyric: String? = cleanLyric.isEmpty ? nil : cleanLyric
        let info = MusicCardInfo(id: id,
                                 name: songName.isEmpty ? "这首歌" : songName,
                                 artist: artist,
                                 cover: cover,
                                 duration: snapDuration,
                                 lyric: snapLyric,
                                 source: source,
                                 sourceID: (sid.isEmpty ? nil : sid))
        let tail = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = LocalStore.load(pid: persona.id)
        // 卡片：content 是给模型看的说明（落进上下文），music 是给界面渲染的载荷
        // （2026-12：content 仍是这句短的 —— 预览/列表要短；完整歌词由 `MusicCardInfo` 带着，
        //   `ChatView` 拼 payload 时才展开，见 `ChatView.modelContent(for:)`）
        var card = Msg(role: "user", content: "[分享了歌曲] \(songLine)")
        card.music = info.encoded()
        list.append(card)
        if !tail.isEmpty { list.append(Msg(role: "user", content: tail)) }
        LocalStore.save(pid: persona.id, msgs: list)
        // 会话列表按最近聊天排序、未读角标都靠这一个通知重算
        LocalStore.notifyConvsChanged()
        // 聊天页没在的时候（分享面板是从音乐页弹的）收不到通知，留个标记让它进页面时补一轮回复
        UserDefaults.standard.set(true, forKey: "aevisMusicSharePending_\(persona.id)")
        NotificationCenter.default.post(name: MusicShareInbox.arrived, object: nil,
                                        userInfo: ["pid": persona.id])
        show("已发给 \(persona.name)，去聊天里看看")
    }

    private func show(_ text: String) {
        withAnimation(.easeInOut(duration: 0.16)) { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { toast = "" }
            }
        }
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
                            .font(.ae(size: 14))
                            .foregroundStyle(AE.textPrimary)
                        Divider().opacity(0.4)
                        TextField("写进批注本", text: $note, axis: .vertical)
                            .font(.ae(size: 14))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(2...5)
                    }
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    MusicSheetSection(title: "批注")
                    VStack(alignment: .leading, spacing: 6) {
                        if store.note(for: id ?? 0).isEmpty && note.isEmpty {
                            Text("还没有批注")
                                .font(.ae(size: 12))
                                .foregroundStyle(AE.textSecondary)
                        } else {
                            Text(note.isEmpty ? store.note(for: id ?? 0) : note)
                                .font(.ae(size: 13))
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
                                .font(.ae(size: 12))
                                .foregroundStyle(AE.textSecondary)
                        } else {
                            ForEach(likedRows.indices, id: \.self) { index in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(likedRows[index])
                                        .font(.ae(size: 13))
                                        .foregroundStyle(AE.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    Button {
                                        if let id = id { store.removeLikedLine(at: index, for: id) }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.ae(size: 12))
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
                        .font(.ae(size: 12))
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
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                TextField("[00:12.00]歌词……", text: $text, axis: .vertical)
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(6...14)
                    .padding(10)
                    .glassCard(cornerRadius: 14)

                if song == nil {
                    Text("先播一首歌再来绑定。")
                        .font(.ae(size: 12))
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
                                .font(.ae(size: 14))
                                .foregroundStyle(AE.textPrimary)
                        }
                        .tint(AE.accentDeep)
                    }
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    Text("放歌时，上一句、当前句、下一句三行歌词浮在 App 的各个页面上（音乐页除外）；退出 App 后转到灵动岛和锁屏显示。")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    MusicSheetSection(title: "颜色")
                    VStack(alignment: .leading, spacing: 12) {
                        colorRow(title: "起始色", hex: settings.startHex) { hex in
                            settings.startHex = hex
                        }
                        HStack(spacing: 8) {
                            Text("自定义起始色")
                                .font(.ae(size: 13))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 0)
                            ColorPicker("", selection: colorBinding(\.startHex), supportsOpacity: false)
                                .labelsHidden()
                        }

                        HStack(spacing: 8) {
                            Text("渐变")
                                .font(.ae(size: 13))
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
                                    .font(.ae(size: 13))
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
                            .font(.ae(size: 12))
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
                                .font(.ae(size: 13))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 0)
                            Toggle("", isOn: $settings.pinned).labelsHidden().tint(AE.accentDeep)
                        }

                        // 拖动位移存在本机（aevisSubtitleOffsetX/Y）；拖乱了可以一键回到预设位置
                        HStack(spacing: 8) {
                            Text("重置字幕位置")
                                .font(.ae(size: 13))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 0)
                            Button { settings.resetOffset() } label: {
                                Text("回到预设")
                                    .font(.ae(size: 12, weight: .semibold))
                                    .foregroundStyle(AE.accent)
                                    .frame(minHeight: 24)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                    .glassCard(cornerRadius: 16)

                    Text("也可以直接在 App 里拖动字幕（播放页里也能拖，两个位置是同一份记忆）：松手后位置会记住，下次打开还在那儿；拖出屏幕边缘会自动夹回安全区。选了上面三个预设位置会清掉拖拽记忆。")
                        .font(.ae(size: 10.5))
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
                .font(.ae(size: 11))
                .foregroundStyle(Color.white.opacity(0.55))
            Text(neighbor(0))
                .font(.ae(size: 15, weight: .bold))
                .foregroundStyle(settings.activeGradient)
            Text(neighbor(1))
                .font(.ae(size: 11))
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
                .font(.ae(size: 13))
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

// MARK: - 选择角色（一起听 / 播放页顶部那个「切换角色」）

/// 用户 2026-12-13 原话：「都说了点击切换角色应该是这个界面。」（截图：底部双列卡片 sheet）
///
/// 以前是 `confirmationDialog`（系统列表）：一屏最多塞五六行、没头像没简介，看不出选的是谁。
/// 现在严格按截图做：
/// - 底部 sheet + 顶部灰条（`presentationDragIndicator(.visible)` 由调用方挂）；
/// - 标题「选择角色」17pt semibold 居中，右上角 32pt 圆形 X；
/// - 副标题 13pt `AE.textSecondary`；
/// - 内容 `LazyVGrid` 双列，每卡：72pt 圆头像 → 名字 15pt bold → 简介 11pt 两行截断；
/// - 选中态 2pt 描边 + 右上角圆形勾；点卡片**立刻选中并关闭**。
///
/// 颜色全部走 `AE` / `Color.adaptive`（浅色近白 `#F7F5F8`、深色跟着卡面走），不写死白 / 黑。
struct MusicPersonaPickerSheet: View {
    let personas: [Persona]
    let selectedID: String
    /// 选中即生效：调用方写 `personaID`，本页负责把自己关掉
    let onPick: (Persona) -> Void

    @Environment(\.dismiss) private var dismiss

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        VStack(spacing: 0) {
            header

            if personas.isEmpty {
                emptyState
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(personas) { p in
                            Button {
                                onPick(p)
                                dismiss()
                            } label: {
                                card(p)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
        }
        .padding(.top, 18)
        .glassSheetBackground()
    }

    // MARK: 头部

    private var header: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 5) {
                Text("选择角色")
                    .font(.ae(size: 17, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("选一位陪你听歌，TA 会知道你们在听什么")
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 56)

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(AE.textSecondary.opacity(0.12)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .accessibilityLabel("关闭")
        }
        .padding(.bottom, 16)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text("还没有角色")
                .font(.ae(size: 14, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text("先去设置里建一个角色，回来就能一起听。")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 40)
    }

    // MARK: 卡片

    private func card(_ p: Persona) -> some View {
        let selected = !selectedID.isEmpty && p.id == selectedID
        return VStack(spacing: 8) {
            PersonaAvatar(persona: p, size: 72)

            Text(p.name)
                .font(.ae(size: 15, weight: .bold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)

            if !brief(p).isEmpty {
                Text(brief(p))
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 152, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.adaptive(dark: Color.hex(0x1E2028), light: Color.hex(0xF7F5F8)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(selected ? AE.textPrimary : AE.textSecondary.opacity(0.16),
                        lineWidth: selected ? 2 : 0.5)
        )
        .overlay(alignment: .topTrailing) {
            if selected {
                Image(systemName: "checkmark")
                    .font(.ae(size: 11, weight: .bold))
                    .foregroundStyle(AE.card)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(AE.textPrimary))
                    .padding(8)
            }
        }
    }

    /// 简介：先用 `tagline`（一句话人设），没有就取人设正文第一句，都没有就不显示这行
    private func brief(_ p: Persona) -> String {
        let tag = p.tagline.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tag.isEmpty { return tag }
        let body = p.persona.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return "" }
        guard let firstSentence = body.split(whereSeparator: { $0 == "\n" || $0 == "。" || $0 == "；" }).first
        else { return "" }
        return String(firstSentence.prefix(40))
    }
}

// MARK: - 切换音源（2026-12-16 多音源）
//
// 用户原话：「头像旁边左边第二个箭头那个改成切换音源」「上面那个切换音源也可以」。
// 四个音源：网易云（已接入真实接口）/ QQ音乐 / 酷狗 / 汽水音乐（后三个接口还没给，占位）。
// 点一行 = 把 `MusicSourceCenter.shared.current` 切过去（落盘，下次进来还是它），然后关面板。
// 搜索范围（单音源 / 多音源同时搜索）的开关也放这里一份 —— 搜索框下面那条也有一份，两处同步。

struct MusicSourcePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = MusicSourceCenter.shared

    var body: some View {
        VStack(spacing: 0) {
            MusicSheetHeader(title: "切换音源", trailing: "关闭") { dismiss() }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    MusicSheetSection(title: "音源", note: "点一个就切过去")
                    VStack(spacing: 0) {
                        ForEach(Array(MusicSource.allCases.enumerated()), id: \.element.id) { pair in
                            sourceRow(pair.element)
                            if pair.offset != MusicSource.allCases.count - 1 {
                                Divider().opacity(0.28).padding(.leading, 46)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .glassCard(cornerRadius: 16)

                    MusicSheetSection(title: "搜索范围", note: "随时可切")
                    VStack(spacing: 0) {
                        Toggle(isOn: $center.searchAllSources) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("多音源同时搜索")
                                    .font(.ae(size: 14.5, weight: .semibold))
                                    .foregroundStyle(AE.textPrimary)
                                Text("开：四个音源并发一起搜，哪个源失败都不影响其它源的结果；关：只搜当前音源。")
                                    .font(.ae(size: 11))
                                    .foregroundStyle(AE.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tint(AE.accent)
                        .padding(.vertical, 12)
                    }
                    .padding(.horizontal, 12)
                    .glassCard(cornerRadius: 16)

                    Text("网易云客户端直连；QQ音乐、酷狗、汽水音乐直连官方上游，搜索 / 播放 / 扫码登录都能用。上游业务失败会显示上游的真实原因，不会假装成功。")
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
        }
        .musicDarkSheet()
    }

    private func sourceRow(_ source: MusicSource) -> some View {
        let selected = center.current == source
        let state = center.loginState(for: source)
        return Button {
            center.current = source
            dismiss()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(source.themeColor.opacity(0.18))
                    Circle().fill(source.themeColor).frame(width: 10, height: 10)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(source.title)
                        .font(.ae(size: 15, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(sourceSubtitle(source, state))
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if selected {
                    Text("当前")
                        .font(.ae(size: 10.5, weight: .semibold))
                        .foregroundStyle(source.themeColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(source.themeColor.opacity(0.16)))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.ae(size: 11, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                }
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切到\(source.title)音源\(selected ? "，当前已选中" : "")")
    }

    private func sourceSubtitle(_ source: MusicSource, _ state: MusicLoginState) -> String {
        if state.loggedIn {
            return state.nickname.isEmpty ? "已接入 · 已登录" : "已接入 · 已登录（\(state.nickname)）"
        }
        return "已接入 · 未登录"
    }
}

// MARK: - 登录态 / 账号页（每个音源各自多账号并存 / 切换 / 退出）

/// 用户口径（2026-12-16 追加）：
/// - 点登录态胶囊进账号页；每个音源一个账号列表，可并存、切换、单独退出；
/// - 点「登录 / 切换账号」→ **先选平台**（汽水音乐 / QQ音乐 / 网易云音乐 / 酷狗音乐）→ 走该平台登录；
/// - 登录成功后（账号资料读完）登录页自动关、账号页弹「登录成功」，直接显示该音源的账号页；
/// - QQ音乐 / 酷狗 / 汽水音乐直连官方上游：扫码（2 秒轮询）/ 手动贴 Cookie，上游失败显示真实 msg。
///
/// 账号数据统一走 `MusicAccountStore`（按 音源 + 账号 存），网易云真实会话仍由 `NeteaseSession` 管，
/// 切号时把该账号的 cookie 回写过去，不动现有网易云登录与后端账号隔离。
struct MusicSourceLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = MusicSourceCenter.shared
    @ObservedObject private var accounts = MusicAccountStore.shared
    @ObservedObject private var ncSession = NeteaseSession.shared

    /// 进「我的音乐 / 歌单」整屏页（由 `MusicCloudBrowser` 关掉本面板后再开）
    var onOpenMine: () -> Void = {}

    /// 三步：账号页 ⇄ 选择平台 → 直连扫码（网易云沿用现有四入口登录页）
    private enum Step: Equatable {
        case accountPage, pickPlatform, qr(MusicSource)
    }
    @State private var step: Step = .accountPage
    /// 点网易云登录时拉起现有登录面板（网页 / 手机号 / 扫码 / 直接出码）
    @State private var showNeteaseLogin = false
    /// 直连扫码：二维码图 / 轮询 token / 状态文案
    @State private var qrImage: UIImage?
    @State private var qrToken = ""
    @State private var qrNote = ""
    @State private var qrTask: Task<Void, Never>?
    /// 手动贴 Cookie（仅用户主动粘贴，不打印不写日志）
    @State private var showCookieInput = false
    @State private var cookieText = ""
    @State private var cookieBusy = false
    @State private var toast = ""
    @State private var toastTask: Task<Void, Never>?
    /// 官方网页登录（WKWebView）当前打开的音源；非 nil 就 fullScreenCover 官方登录页
    @State private var webLoginSource: MusicSource?
    /// 登录成功后的确认文案（四家登录页的「官方网页登录」区块都会显示）
    @State private var webNote = ""

    private var current: MusicSource { center.current }

    /// 当前步骤是不是某家的登录页（QQ / 酷狗 / 汽水）；登录页用四家统一的浅色玻璃外观
    private var isLoginStep: Bool {
        if case .qr = step { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            if case let .qr(source) = step {
                // 与网易云登录页同一套顶栏：左「‹ 返回」胶囊 + 居中「X 登录」+ 右「关闭」
                MusicLoginTopBar(title: "\(source.loginTitle)登录",
                                 onBack: { backFromLogin() },
                                 onClose: { dismiss() })
            } else if step == .pickPlatform {
                MusicLoginTopBar(title: "选择平台登录",
                                 onBack: { step = .accountPage },
                                 onClose: { dismiss() })
            } else {
                MusicLoginTopBar(title: "登录态", onBack: nil, onClose: { dismiss() })
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    if case let .qr(source) = step {
                        qrBlock(source)
                    } else if step == .pickPlatform {
                        platformBlock
                    } else {
                        accountBlock
                    }
                    if !toast.isEmpty { toastView }
                    tipText
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
        }
        // 登录页与网易云登录页同一套浅色玻璃外观；账号页 / 选平台仍是音乐模块的深色面板
        .modifier(MusicSourceLoginChrome(light: isLoginStep))
        .sheet(isPresented: $showNeteaseLogin) { NeteaseLoginSheet() }
        .fullScreenCover(item: $webLoginSource) { source in
            if let config = MusicOfficialWebConfig.config(for: source) {
                // 校验通过 → 登记账号（写 Keychain）→ 关网页 → 自动回账号页
                OfficialWebLoginPage(config: config) { state, cookie in
                    finishWebLogin(source, state: state, cookie: cookie)
                }
            }
        }
        .onAppear {
            accounts.reconcileNetease()
            Task { await center.refreshRemoteLoginStates() }
        }
        .task(id: step) {
            if case let .qr(source) = step { await startQR(source) }
        }
        .onChange(of: ncSession.loggedIn) { _ in accounts.reconcileNetease() }
        .onChange(of: webLoginSource) { value in
            // 官方网页登录页被关掉（没登上 / 主动关）→ 还停在扫码页就重新出码，保证扫码区块是活的
            if value == nil, case let .qr(source) = step { restartQR(source) }
        }
        // 登录页在资料读完后自己关掉并发出通知 → 这里弹「登录成功」+ 直接显示该音源账号页
        .onReceive(NotificationCenter.default.publisher(for: MusicAccountStore.loginSucceeded)) { note in
            let raw = (note.userInfo?["source"] as? String) ?? ""
            handleLoginSuccess(MusicSource(rawValue: raw) ?? .netease)
        }
        .onDisappear {
            qrTask?.cancel()
            toastTask?.cancel()
        }
    }

    // MARK: 账号页（当前音源：账号信息 / 切换 / 单独退出）

    @ViewBuilder
    private var accountBlock: some View {
        MusicSheetSection(title: "当前音源", note: "· \(current.loginTitle)")

        if let active = accounts.activeAccount(for: current) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    accountAvatar(active)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(active.displayName)
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        Text("\(current.title) · 已登录")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                        // 会员状态占位（本轮不调各平台会员接口）
                        Text(active.vipText)
                            .font(.ae(size: 10.5, weight: .medium))
                            .foregroundStyle(AE.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AE.textSecondary.opacity(0.12)))
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 10) {
                    actionButton("切换账号", primary: false) { step = .pickPlatform }
                    actionButton("退出登录", primary: true) { signOutAccount(active) }
                }

                if current == .netease { mineLink }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(current.title)还没登录")
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("登录后这里显示账号信息；每个音源可以同时保存多个账号，随时切换。")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                actionButton("登录", primary: true) { step = .pickPlatform }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16)
        }

        let list = accounts.accounts(for: current)
        MusicSheetSection(title: "\(current.title)的账号", note: "· \(list.count) 个")
        VStack(spacing: 0) {
            if list.isEmpty {
                Text("还没有已保存的账号，点下面的「登录 / 登录其他账号」加一个。")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 16)
                    .padding(.horizontal, 12)
            } else {
                ForEach(list) { account in
                    accountRow(account)
                    if account.id != list.last?.id {
                        Divider().opacity(0.28).padding(.leading, 46)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .glassCard(cornerRadius: 16)

        actionButton(accounts.activeAccount(for: current) == nil ? "登录" : "登录其他账号",
                     primary: false) { step = .pickPlatform }
    }

    /// 网易云「我的音乐 / 歌单」入口（老版点头像直接进 `NeteaseMineView`，这个入口不能丢）
    private var mineLink: some View {
        Button {
            onOpenMine()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "music.note.list")
                    .font(.ae(size: 12, weight: .semibold))
                Text("我的音乐 · 我喜欢的 · 我的歌单")
                    .font(.ae(size: 12.5, weight: .medium))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 10, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
            }
            .foregroundStyle(AE.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 40)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AE.textSecondary.opacity(0.10)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("进入我的音乐和歌单")
    }

    private func accountAvatar(_ account: MusicAccount) -> some View {
        Text(String(account.displayName.first ?? "音"))
            .font(.ae(size: 14, weight: .semibold))
            .foregroundStyle(account.source.themeColor)
            .frame(width: 38, height: 38)
            .background(Circle().fill(account.source.themeColor.opacity(0.16)))
            .overlay(Circle().stroke(account.source.themeColor.opacity(0.30), lineWidth: 0.5))
    }

    /// 账号列表一行：昵称 + 会员状态占位；非当前账号可「切换」，每个账号都能单独「退出」
    private func accountRow(_ account: MusicAccount) -> some View {
        let isActive = accounts.activeIDs[account.source] == account.id
        return HStack(spacing: 10) {
            accountAvatar(account)
            Button {
                if !isActive { switchTo(account) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(account.displayName)
                            .font(.ae(size: 14, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        if isActive {
                            Text("当前")
                                .font(.ae(size: 9.5, weight: .semibold))
                                .foregroundStyle(account.source.themeColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(account.source.themeColor.opacity(0.16)))
                        }
                    }
                    Text(account.vipText + (account.uid.isEmpty ? "" : " · ID \(account.uid)"))
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isActive)

            if !isActive {
                Button { switchTo(account) } label: {
                    Text("切换")
                        .font(.ae(size: 11.5, weight: .semibold))
                        .foregroundStyle(AE.accent)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button { signOutAccount(account) } label: {
                Text("退出")
                    .font(.ae(size: 11.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
    }

    // MARK: 选择平台登录（汽水音乐 / QQ音乐 / 网易云音乐 / 酷狗音乐）

    /// 点「登录」后的第一步：选平台（顺序按用户这一轮给的口径；顶栏走统一的 `MusicLoginTopBar`）。
    /// 选了网易云 → 拉起现有 `NeteaseLoginSheet`；另外三家 → 统一登录页（官方网页登录 / 扫码 / 贴 Cookie）。
    @ViewBuilder
    private var platformBlock: some View {
        Text("点一个平台走它的登录流程；登录成功后登录页自动关闭，直接回到该音源的账号页。")
            .font(.ae(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

        VStack(spacing: 0) {
            ForEach(Array(MusicSource.loginPlatformOrder.enumerated()), id: \.element.id) { pair in
                platformRow(pair.element)
                if pair.offset != MusicSource.loginPlatformOrder.count - 1 {
                    Divider().opacity(0.28).padding(.leading, 46)
                }
            }
        }
        .padding(.horizontal, 12)
        .glassCard(cornerRadius: 16)
    }

    private func platformRow(_ source: MusicSource) -> some View {
        let count = accounts.accounts(for: source).count
        return Button {
            tapPlatform(source)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(source.themeColor.opacity(0.18))
                    Circle().fill(source.themeColor).frame(width: 10, height: 10)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(source.loginTitle)
                        .font(.ae(size: 15, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(count > 0 ? "已保存 \(count) 个账号 · 可再登录一个" : "官方网页登录 / 扫码登录 / 贴 Cookie")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("登录")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.accent)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 10, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
            }
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(source.loginTitle)，点这里登录")
    }

    // MARK: 三家统一登录页（① 官方网页登录（推荐） ② 扫码登录 ③ 底部提示）
    //
    // 和网易云登录页（NeteaseLoginSheet）同一套结构与浅色玻璃卡片外观：
    //   区块一：「官方网页登录（推荐）」—— 说明 + 主按钮「打开X官方登录页」+ 登录成功提示
    //   区块二：「扫码登录」—— 白底二维码卡片（240×240）+ 说明 +「刷新二维码 / 手机号登录 / 贴 Cookie」
    // 汽水：官方网页登录排第一，扫码区块保留但文案写明「扫不了就用上面的官方网页登录」。

    @ViewBuilder
    private func qrBlock(_ source: MusicSource) -> some View {
        officialWebBlock(source)
        scanBlock(source)
    }

    // MARK: 一、官方网页登录（推荐，排第一）

    private func officialWebBlock(_ source: MusicSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MusicSheetSection(title: "官方网页登录（推荐）")

            VStack(alignment: .leading, spacing: 10) {
                Text("在 App 内登录\(source.loginTitle)")
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)

                Text(officialWebIntro(source))
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    webNote = ""
                    // 打开官方网页期间先停掉扫码轮询，避免两边同时登成功
                    qrTask?.cancel()
                    webLoginSource = source
                } label: {
                    Text("打开\(source.loginTitle)官方登录页")
                        .font(.ae(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AE.accentDeep))
                }
                .buttonStyle(.plain)

                if !webNote.isEmpty {
                    loginSuccessLine(webNote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassCard(cornerRadius: 16)
        }
    }

    private func officialWebIntro(_ source: MusicSource) -> String {
        switch source {
        case .qq:
            return "打开的是 QQ音乐官方网页，用真实浏览器指纹登录：在页面里点「登录」，按提示用 QQ / 微信授权或手机号登录。登录在手机上完成，不经过服务器，成功后自动回到账号页。"
        case .kugou:
            return "打开的是酷狗音乐官方网页，用真实浏览器指纹登录：在页面里点「登录」，按提示用手机号 / 验证码登录。登录在手机上完成，不经过服务器，成功后自动回到账号页。"
        case .soda:
            return "扫码扫不动、登不上，就直接用这里：打开的是抖音 · 汽水音乐官方网页，用抖音账号登录（扫码或手机号都行）。登录在手机上完成，不经过服务器，成功后自动回到账号页。"
        case .netease:
            return ""
        }
    }

    // MARK: 二、扫码登录（QR → 2 秒轮询 → 登记账号）

    private func qrIntro(_ source: MusicSource) -> String {
        switch source {
        case .soda:
            return "用汽水音乐 App「扫一扫」登录（没装汽水 App 就用上面的官方网页登录，用抖音账号登）。"
        default:
            return "用\(source.loginTitle) App「扫一扫」登录；扫不了就用上面的官方网页登录。"
        }
    }

    private func scanBlock(_ source: MusicSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MusicSheetSection(title: "扫码登录", note: "· 登录成功自动回账号页")

            VStack(alignment: .leading, spacing: 12) {
                Text(qrIntro(source))
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white)
                    if let qrImage {
                        Image(uiImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .padding(12)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 240, height: 240)
                .frame(maxWidth: .infinity, alignment: .center)

                Text(qrNote.isEmpty ? "正在从上游取二维码…" : qrNote)
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .center)

                HStack(spacing: 8) {
                    loginButton("刷新二维码", primary: false) { restartQR(source) }
                    loginButton("手机号登录", primary: false) {
                        // 按 §6.4：QQ 官方仓库没有手机号登录；酷狗手机号直连（RSA/AES）暂未搬完；汽水没有手机号登录
                        switch source {
                        case .qq:
                            showToast("QQ音乐暂不支持手机号登录（官方仓库无该接口），请用官方网页登录或扫码")
                        case .kugou:
                            showToast("酷狗手机号登录直连暂未开放，请用官方网页登录或扫码")
                        case .soda, .netease:
                            showToast("\(source.loginTitle)不支持手机号登录，请用官方网页登录或扫码")
                        }
                    }
                    loginButton("贴 Cookie", primary: false) {
                        showCookieInput.toggle()
                    }
                }

                if showCookieInput {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("只在你主动粘贴时提交；cookie 不打印、不写日志。")
                            .font(.ae(size: 10.5))
                            .foregroundStyle(AE.textSecondary)
                        TextField("粘贴 \(source.loginTitle) Cookie", text: $cookieText)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textPrimary)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                        loginButton(cookieBusy ? "提交中…" : "提交 Cookie", primary: true) {
                            Task { await submitCookie(source) }
                        }
                        .disabled(cookieBusy || cookieText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16)
        }
    }

    /// 登录成功提示（与网易云登录页的 successLine 同一观感）
    private func loginSuccessLine(_ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(.ae(size: 11))
                .foregroundStyle(AE.accent)
            Text(text)
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// 浅色登录页里的按钮：次按钮用深色 6% 底（账号页那种白 10% 底在浅色上看不见）
    private func loginButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.ae(size: 12.5, weight: .semibold))
                .foregroundStyle(primary ? Color.white : AE.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(primary ? AE.accentDeep : AE.textPrimary.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    private func restartQR(_ source: MusicSource) {
        qrImage = nil
        qrToken = ""
        qrNote = ""
        showCookieInput = false
        Task { await startQR(source) }
    }

    private func startQR(_ source: MusicSource) async {
        qrTask?.cancel()
        let task = Task {
            do {
                let qr = try await MusicSourceRouter.loginQRStart(for: source)
                guard !Task.isCancelled else { return }
                let image = Self.decodeQR(qr.qrDataURL)
                await MainActor.run {
                    qrImage = image
                    qrToken = qr.pollToken
                    qrNote = image == nil
                        ? "二维码解码失败，点「刷新二维码」重试"
                        : (source == .soda
                           ? "请用已登录的抖音 App 扫码验证（汽水音乐 App 可能无法确认）；扫不了就用上面的官方网页登录"
                           : "请用\(source.loginTitle) App 扫码；扫不了就用上面的官方网页登录")
                }
                guard image != nil else { return }
                await pollQR(source, token: qr.pollToken)
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { qrNote = MusicSourceRouter.tip(for: error) }
            }
        }
        qrTask = task
    }

    /// 2 秒一次轮询：上游用业务码区分「未扫 / 待确认」，这些不是失败，显示真实 msg 后继续。
    private func pollQR(_ source: MusicSource, token: String) async {
        for _ in 0..<90 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            do {
                let state = try await MusicSourceRouter.loginQRPoll(for: source, token: token)
                if state.loggedIn {
                    await MainActor.run {
                        // 扫码成功后 provider 会把 Cookie / sessionid 放在 state.credential 里，
                        // 必须原样交给账号存储写 Keychain —— 少了这一步就是「提示登录成功但实际没登录」。
                        MusicAccountStore.shared.register(providerState: state, for: source,
                                                          cookie: state.credential)
                        step = .accountPage
                        if center.current != source { center.current = source }
                        showToast("登录成功")
                    }
                    return
                }
                await MainActor.run {
                    qrNote = state.nickname.isEmpty
                        ? "等待扫码 / 确认中…"
                        : state.nickname
                }
            } catch {
                if Task.isCancelled { return }
                let tip = MusicSourceRouter.tip(for: error)
                await MainActor.run { qrNote = tip }
                // 二维码已过期 / 失效 / 上游 404 → 不空转轮询，等用户点「刷新二维码」
                if tip.contains("过期") || tip.contains("失效") || tip.contains("404") {
                    return
                }
            }
        }
        await MainActor.run { qrNote = "二维码已过期，点「刷新二维码」重试" }
    }

    private func submitCookie(_ source: MusicSource) async {
        let cookie = cookieText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cookie.isEmpty, !cookieBusy else { return }
        await MainActor.run { cookieBusy = true }
        do {
            let state = try await MusicSourceRouter.submitCookie(for: source, cookie: cookie)
            guard state.loggedIn else {
                throw APIError.http(200, "这个 Cookie 没有登录态，请换一个再试")
            }
            await MainActor.run {
                // cookie 只留在本机账号记录，绝不打印 / 写日志
                MusicAccountStore.shared.register(providerState: state, for: source, cookie: cookie)
                cookieText = ""
                cookieBusy = false
                step = .accountPage
                if center.current != source { center.current = source }
                showToast("登录成功")
            }
        } catch {
            await MainActor.run {
                cookieBusy = false
                // 鉴权失效：清 Keychain + 移除该账号，提示重新登录；其它错误显示上游真实 msg
                if let api = error as? APIError, case let .http(code, _) = api,
                   code == 401 || code == 403 || code == 4401 {
                    let note = center.invalidateActiveAccount(for: source)
                    qrNote = note.isEmpty ? MusicSourceRouter.tip(for: error) : note
                } else {
                    qrNote = MusicSourceRouter.tip(for: error)
                }
            }
        }
    }

    /// qrDataUrl → UIImage（`data:image/png;base64,...`）
    private static func decodeQR(_ text: String) -> UIImage? {
        guard text.hasPrefix("data:image/"), let comma = text.firstIndex(of: ",") else { return nil }
        let payload = String(text[text.index(after: comma)...])
        guard let data = Data(base64Encoded: payload) else { return nil }
        return UIImage(data: data)
    }

    private var toastView: some View {
        Text(toast)
            .font(.ae(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            // 深色底：账号页（深色面板）和登录页（浅色玻璃）上都看得清
            .background(AE.accentDeep.opacity(0.92), in: Capsule())
            .frame(maxWidth: .infinity)
            .transition(.opacity)
    }

    private var tipText: some View {
        Text("每个音源各自保存账号，可同时登录多个、随时切换；退出某个账号不影响其它音源。网易云登录态只存本机；QQ音乐 / 酷狗 / 汽水音乐登录直连官方上游（优先用 App 内官方网页登录，也可以用扫码 / 粘贴 Cookie），上游失败会显示真实原因。")
            .font(.ae(size: 10.5))
            .foregroundStyle(AE.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 2)
    }

    private func actionButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.ae(size: 13.5, weight: .semibold))
                .foregroundStyle(primary ? Color.white : AE.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(primary ? AE.accentDeep : Color.white.opacity(0.10)))
        }
        .buttonStyle(.plain)
    }

    // MARK: 动作

    private func tapPlatform(_ source: MusicSource) {
        switch source {
        case .netease:
            // 网易云沿用现有四入口登录页（网页 / 手机号 / PC 扫码 / 直接出码）
            step = .accountPage
            showNeteaseLogin = true
        case .qq, .kugou, .soda:
            // 三家统一登录页：官方网页登录（推荐）/ 扫码（取二维码 → 2 秒轮询）/ 贴 Cookie
            qrImage = nil
            qrToken = ""
            qrNote = ""
            showCookieInput = false
            cookieText = ""
            webNote = ""
            step = .qr(source)
        }
    }

    /// 三家登录页「‹ 返回」：取消扫码轮询，回到「选择平台登录」
    private func backFromLogin() {
        qrTask?.cancel()
        qrImage = nil
        qrToken = ""
        qrNote = ""
        showCookieInput = false
        cookieText = ""
        webNote = ""
        step = .pickPlatform
    }

    /// 官方网页登录成功：cookie 已过 `submitCookie` 校验 → 登记多账号（写 Keychain）→ 关网页 → 自动回账号页
    private func finishWebLogin(_ source: MusicSource, state: MusicLoginState, cookie: String) {
        // cookie 只留在本机账号记录 / Keychain，绝不打印、不写日志
        MusicAccountStore.shared.register(providerState: state, for: source, cookie: cookie)
        webLoginSource = nil
        webNote = "登录成功，可以返回听歌了。"
        qrTask?.cancel()
        step = .accountPage
        if center.current != source { center.current = source }
        showToast("登录成功")
    }

    /// 登录页 `finishLogin()` 发通知：弹「登录成功」，直接显示刚登录那个音源的账号页
    private func handleLoginSuccess(_ source: MusicSource) {
        step = .accountPage
        if center.current != source { center.current = source }
        accounts.reconcileNetease()
        showToast("登录成功")
    }

    /// 切换到某个已保存账号（网易云回写 cookie + refresh，其它音源接入后同入口）
    private func switchTo(_ account: MusicAccount) {
        guard accounts.activate(account.id, for: account.source) else {
            showToast("这个账号的登录态已失效，请重新登录")
            return
        }
        if center.current != account.source { center.current = account.source }
        showToast("已切到 \(account.displayName)")
    }

    /// 单独退出某个账号（不影响同一音源的其它账号）
    private func signOutAccount(_ account: MusicAccount) {
        let name = account.displayName
        accounts.signOut(account)
        showToast("已退出 \(name)")
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.16)) { toast = text }
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { toast = "" }
            }
        }
    }
}

/// `MusicSourceLoginSheet` 的外观切换：账号页 / 选平台沿用音乐模块深色面板（`.musicDarkSheet()`）；
/// 三家登录页与网易云登录页同一套浅色玻璃卡片（`.musicLoginSheet()`）。
struct MusicSourceLoginChrome: ViewModifier {
    let light: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if light {
            content.musicLoginSheet()
        } else {
            content.musicDarkSheet()
        }
    }
}

// MARK: - 四家统一登录页（2026-12-17）
//
// 用户原话：「汽水不行……酷狗可以，但是登录页面搞一下统一一下，每个渠道也看一下官方网页登录……
//           这个也可以省得就是说有些不行」。
//
// 四家（网易云 / QQ音乐 / 酷狗 / 汽水音乐）的登录页统一成同一套浅色玻璃卡片结构：
//   顶栏：「‹ 返回」胶囊 + 居中「X 登录」+ 右「关闭」（`MusicLoginTopBar`）
//   ① 官方网页登录（推荐）：WKWebView 打开官方网页（真实浏览器指纹），登录完抓 Cookie 交给现有校验/保存链路
//   ② 扫码登录：白底二维码卡片 +「刷新二维码 / 手机号登录 / 贴 Cookie」
//   ③ 底部提示文案
// 网易云沿用 `NeteaseLoginSheet` 的四入口（官方网页 / 手机号 / PC 扫码 / 直接出码），只套同一套顶栏与容器
// （`musicLoginSheet()`）；另外三家走本文件的 `OfficialWebLoginPage` + `MusicSourceLoginSheet` 的登录页区块。

/// 四家登录页统一顶栏：左「‹ 返回」胶囊 + 居中标题 + 右「关闭」。
struct MusicLoginTopBar: View {
    let title: String
    /// 传 nil 表示没有上一步（此时左侧留空，标题仍然居中）
    var onBack: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 96)

            HStack(spacing: 8) {
                if let onBack {
                    Button(action: onBack) {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.ae(size: 10.5, weight: .semibold))
                            Text("返回")
                                .font(.ae(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(AE.textPrimary)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(Capsule().fill(AE.textPrimary.opacity(0.06)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                }
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Text("关闭")
                        .font(.ae(size: 13.5, weight: .semibold))
                        .foregroundStyle(AE.accent)
                        .frame(minWidth: 40, minHeight: 30, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }
}

extension View {
    /// 四家统一登录页外观（与网易云登录页一致）：浅色玻璃底 + 深色标题 + 大圆角。
    /// 网易云 `NeteaseLoginSheet` 与 QQ / 酷狗 / 汽水的登录步骤都用它，保证四家看起来是同一套页面。
    func musicLoginSheet() -> some View {
        ZStack {
            Color.adaptive(dark: AE.bgDark, light: AE.bgLight).ignoresSafeArea()
            // iPad 自适应：内容封顶 720pt 居中；iPhone 不受影响。
            self.frame(maxWidth: 720)
        }
        .environment(\.colorScheme, .light)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: 官方网页登录配置（打开哪一页 / 用什么 UA / 哪些 cookie 算登录成功 / 怎么交给 submitCookie）

/// 一家直连音源的「官方网页登录」配置。
struct MusicOfficialWebConfig {
    let source: MusicSource
    /// 打开的官方页面（移动 Safari UA 下带登录入口）
    let startURL: URL
    let userAgent: String
    let pageZoom: CGFloat
    /// 只认这些域名下的 cookie（避免把别的站点的同名 cookie 当成登录态）
    let cookieDomains: [String]
    /// 登录成功判据：每一组至少命中一个非空 cookie（组内任一即可），全部组都命中才算成功
    let requiredGroups: [[String]]
    /// 从 cookie 字典（name → value）拼出交给 `MusicSourceRouter.submitCookie` 的 cookie 串；缺关键字段返回 nil
    let buildCookie: ([String: String]) -> String?
}

extension MusicOfficialWebConfig {
    /// 移动 Safari UA（与 `NeteaseWebLoginMode.mobileLogin` 同口径）
    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// 网易云沿用现有 `NeteaseWebLoginView` / `NeteaseWebLoginPage`，这里返回 nil。
    static func config(for source: MusicSource) -> MusicOfficialWebConfig? {
        switch source {
        case .netease:
            return nil

        case .qq:
            // 2026-12-17 curl 实测：移动 UA 打开 https://y.qq.com/ 是手机版首页，HTML 里带「登录」入口；
            // 登录后 cookie 里会有 uin（或 p_uin，形如 o123456）与 qqmusic_key（新）/ qm_keyst（旧）。
            return MusicOfficialWebConfig(
                source: .qq,
                startURL: URL(string: "https://y.qq.com/") ?? URL(fileURLWithPath: "/"),
                userAgent: mobileUA,
                pageZoom: 1,
                cookieDomains: ["qq.com"],
                requiredGroups: [["uin", "p_uin"], ["qqmusic_key", "qm_keyst"]],
                buildCookie: { pairs in
                    let rawUin = pairs["uin"] ?? pairs["p_uin"] ?? ""
                    let uin = String(rawUin.filter { $0.isNumber })
                    let key = pairs["qqmusic_key"] ?? pairs["qm_keyst"] ?? ""
                    guard !uin.isEmpty, !key.isEmpty else { return nil }
                    // 2026-12-29：只挑 4 个字段会丢掉上游 vkey 也要的 qm_keyst / psrf_qq… 等字段。
                    // 把该域下拿到的登录相关 cookie 尽量整包交给 submitCookie（只限白名单字段，排除隐私/统计类）。
                    let keep: Set<String> = ["uin", "p_uin", "qqmusic_key", "qm_keyst", "p_skey", "skey", "psrf_musickey_createtime", "psrf_qqunionid", "psrf_qqopenid", "psrf_qqaccess_token", "psrf_qqrefresh_token", "psrf_qqnickname", "psrf_qqvipopenid", "psrf_qqvipunionid", "psrf_qqvipflag", "psrf_access_token", "wxopenid", "wxunionid", "wxuin", "wxskey", "openid", "unionid", "qm_keyst", "euin", "encryptUin", "encrypt_uin"]
                    var parts = ["uin=\(uin)", "qqmusic_key=\(key)"]
                    for name in keep.subtracting(["uin", "qqmusic_key"]).sorted() {
                        if let v = pairs[name], !v.isEmpty { parts.append("\(name)=\(v)") }
                    }
                    return parts.joined(separator: "; ")
                })

        case .kugou:
            // 2026-12-17 curl 实测：移动 UA 打开 https://m.kugou.com/ 是手机版首页，带 kguser 登录入口；
            // 登录后 cookie 里同时有非空的 token 与 userid（提交给 submitCookie 的格式：token=…; userid=…）。
            return MusicOfficialWebConfig(
                source: .kugou,
                startURL: URL(string: "https://m.kugou.com/") ?? URL(fileURLWithPath: "/"),
                userAgent: mobileUA,
                pageZoom: 1,
                cookieDomains: ["kugou.com"],
                requiredGroups: [["token"], ["userid"]],
                buildCookie: { pairs in
                    let token = pairs["token"] ?? ""
                    let userid = pairs["userid"] ?? ""
                    guard !token.isEmpty, !userid.isEmpty else { return nil }
                    var parts = ["token=\(token)", "userid=\(userid)"]
                    for name in ["vip_type", "vip_token", "t1"] where !(pairs[name] ?? "").isEmpty {
                        parts.append("\(name)=\(pairs[name] ?? "")")
                    }
                    return parts.joined(separator: "; ")
                })

        case .soda:
            // 2026-12-17 curl 实测：https://www.qishui.com/ 在移动 / 桌面 UA 下都只是「下载汽水音乐 PC 版」落地页
            // （SPA 路由只有 /、/download、/qishui，没有登录入口）；music.douyin.com（抖音/汽水官方页）才带
            // 抖音账号登录 SDK（window.ucDouyinLogin / accountSDK douyinLogin），所以官方网页登录走它。
            // 登录成功判据：出现非空 sessionid（或 auth.sessionid / sessionid_ss）。
            return MusicOfficialWebConfig(
                source: .soda,
                startURL: URL(string: "https://music.douyin.com/") ?? URL(fileURLWithPath: "/"),
                userAgent: mobileUA,
                pageZoom: 1,
                cookieDomains: ["douyin.com", "qishui.com", "amemv.com"],
                requiredGroups: [["sessionid", "auth.sessionid", "sessionid_ss"]],
                buildCookie: { pairs in
                    let session = pairs["sessionid"] ?? pairs["auth.sessionid"] ?? pairs["sessionid_ss"] ?? ""
                    guard !session.isEmpty else { return nil }
                    return "sessionid=\(session)"
                })
        }
    }
}

// MARK: 旧 cookie 清理（开始官方网页登录前）

/// `WKWebsiteDataStore.default()` 是 App 内所有 webview 共用的，可能残留上一个账号的 cookie；
/// 开页面之前先把该音源域名下的旧 cookie 删掉，避免把旧登录态当成这次刚登录的。
/// （只删该音源域名，不动网易云 `163.com` 那几份。）
enum MusicWebCookiePurge {
    /// 逐个删掉 `domains` 命中的旧 cookie；删完才返回（await 回来后再挂 webview）
    static func purge(domains: [String]) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.getAllCookies { cont.resume(returning: $0) }
        }
        let stale = cookies.filter { c in
            domains.contains { c.domain.lowercased().contains($0) }
        }
        for cookie in stale {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                store.delete(cookie) { cont.resume() }
            }
        }
    }
}

// MARK: 登录态探测（每 1.2 秒读一次 WKHTTPCookieStore，命中判据就拼 cookie 回调）

/// 官方网页登录的探测状态：加载进度、失败文案、cookie 轮询。
/// ⚠️ WKWebView 的 cookie 不进 `HTTPCookieStorage`，只能从 `WKWebsiteDataStore.default().httpCookieStore` 读。
@MainActor
final class OfficialWebLoginProbe: ObservableObject {
    @Published var progress: Double = 0
    @Published var done = false
    @Published var loadError = ""
    @Published var slowNote = ""

    /// 命中判据后回调：拼好的 cookie 串（只交给本地校验 / Keychain，不打印、不写日志）
    var onCookie: (String) -> Void = { _ in }

    private let config: MusicOfficialWebConfig
    private weak var webView: WKWebView?
    private var observer: NSKeyValueObservation?
    private var pollTask: Task<Void, Never>?
    /// 已经交给校验的 cookie：校验没通过时同一串不再重复提交，等页面换出新 cookie 再试
    private var submittedCookie = ""

    init(config: MusicOfficialWebConfig) {
        self.config = config
    }

    /// 挂上 webview：顺带订阅加载进度（顶部那条细线）
    func attach(_ web: WKWebView) {
        webView = web
        observer = web.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            let value = view.estimatedProgress
            Task { @MainActor in self?.progress = value }
        }
    }

    /// 每 1.2 秒查一次，最多 200 轮（≈4 分钟）。
    /// 为什么不只靠 `didFinish`：这几家登录都是前端路由 / 弹窗登录，跳转不一定再触发 delegate，轮询是兜底。
    func startPolling() {
        pollTask?.cancel()
        slowNote = ""
        pollTask = Task { [weak self] in
            for round in 0..<200 {
                if Task.isCancelled { return }
                guard let self else { return }
                let hit = await self.checkOnce()
                if hit || Task.isCancelled { return }
                if round == 100 {
                    self.slowNote = "还没检测到登录成功：在页面里完成登录后会自动回来；已经登录了就点「重新检测」。"
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
            guard let self, !Task.isCancelled else { return }
            self.slowNote = "等了 4 分钟还没检测到登录成功：已登录就点「重新检测」，没登上就点「重开页面」。"
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        observer?.invalidate()
        observer = nil
    }

    /// 校验没通过：清掉 done 继续轮询（同一串 cookie 会被跳过，页面换出新 cookie 才会再次提交）
    func allowRecheck() {
        done = false
        startPolling()
    }

    /// 「重新检测」：重新跑一轮轮询
    func retryCheck() {
        startPolling()
    }

    /// 「重开页面」/「重试」：清状态后由页面换一个新的 webview 重新加载官方页
    func resetForReload() {
        stop()
        progress = 0
        done = false
        loadError = ""
        slowNote = ""
        webView = nil
    }

    /// 查一次 cookie：每一条判据都命中非空 cookie → 拼串回调并返回 true。
    ///
    /// 轮询里每轮只调用一次（`await self.checkOnce()`），`onCookie` 只回调一次。
    @discardableResult
    func checkOnce() async -> Bool {
        guard !done else { return true }
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.getAllCookies { cont.resume(returning: $0) }
        }
        let mine = cookies.filter { c in
            !c.value.isEmpty && config.cookieDomains.contains { c.domain.lowercased().contains($0) }
        }
        var pairs: [String: String] = [:]
        for c in mine where pairs[c.name] == nil { pairs[c.name] = c.value }
        for group in config.requiredGroups {
            guard group.contains(where: { !(pairs[$0] ?? "").isEmpty }) else { return false }
        }
        guard let cookie = config.buildCookie(pairs), !cookie.isEmpty, cookie != submittedCookie else { return false }
        submittedCookie = cookie
        done = true
        stop()
        onCookie(cookie)
        return true
    }
}

// MARK: - OfficialWebLoginView（通用 WKWebView 官方网页登录）

/// 通用官方网页登录 webview：移动 Safari UA + 共享默认存储（登录完才读得到 cookie）。
/// 页面里的「登录」弹窗/新窗口（`target=_blank` / `window.open`）也在当前 webview 里打开，避免点了没反应。
@MainActor
struct OfficialWebLoginView: UIViewRepresentable {
    let config: MusicOfficialWebConfig
    let probe: OfficialWebLoginProbe

    func makeUIView(context: Context) -> WKWebView {
        let webConfig = WKWebViewConfiguration()
        // 与 App 共享默认存储：只有这样登录完才从 WKHTTPCookieStore 读得到 cookie
        webConfig.websiteDataStore = WKWebsiteDataStore.default()

        let web = WKWebView(frame: .zero, configuration: webConfig)
        web.customUserAgent = config.userAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.pageZoom = config.pageZoom
        probe.attach(web)
        web.load(URLRequest(url: config.startURL))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(probe: probe) }

    /// `didCommit` / `didFinish` 各查一次 cookie（SPA 有时只打其中一次），剩下的交给轮询；
    /// 加载失败写进 `probe.loadError`，页面显示「重试」。
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let probe: OfficialWebLoginProbe

        init(probe: OfficialWebLoginProbe) {
            self.probe = probe
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                probe.loadError = ""
                probe.slowNote = ""
            }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            Task { @MainActor in await probe.checkOnce() }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                probe.loadError = ""
                await probe.checkOnce()
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            let text = error.localizedDescription
            Task { @MainActor in probe.loadError = text }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            let text = error.localizedDescription
            Task { @MainActor in probe.loadError = text }
        }

        /// 页面里「登录」按钮常用 `target=_blank` / `window.open` 开新窗口：不处理的话点了没反应。
        /// 这里把那个请求直接在当前 webview 里加载，登录流程留在同一个页面里。
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}

// MARK: - OfficialWebLoginPage（整页：关闭 + 标题 + 进度条 + 失败重试 + 校验提示）

/// 官方网页登录整页。抓到 cookie 后**先走现有校验链路** `MusicSourceRouter.submitCookie(for:cookie:)`：
/// - 校验通过 → `onSuccess(state, cookie)` 交给登录页登记账号（写 Keychain）并关闭回到账号页；
/// - 校验没通过 → 页面不关，显示上游真实原因，可「重开页面」再登一次。
@MainActor
struct OfficialWebLoginPage: View {
    let config: MusicOfficialWebConfig
    /// 校验通过后回调：state 是 `submitCookie` 校验回来的真实昵称 / uid，cookie 是这次抓到的整串
    let onSuccess: (MusicLoginState, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var probe: OfficialWebLoginProbe
    /// 清完旧 cookie 之后才挂 webview（避免把上一个账号残留的 cookie 当成这次登录成功）
    @State private var ready = false
    @State private var validating = false
    @State private var verifyError = ""
    /// 「重开页面」时 +1 → `.id(tick)` 换一个新的 webview 重新加载
    @State private var tick = 0
    @State private var started = false

    init(config: MusicOfficialWebConfig, onSuccess: @escaping (MusicLoginState, String) -> Void) {
        self.config = config
        self.onSuccess = onSuccess
        _probe = StateObject(wrappedValue: OfficialWebLoginProbe(config: config))
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            if validating {
                banner(text: "已拿到登录信息，正在向\(config.source.loginTitle)校验…", tint: AE.accent) {
                    EmptyView()
                }
            } else if !verifyError.isEmpty {
                banner(text: "校验没通过：\(verifyError)", tint: AE.warm) {
                    pageButton("重开页面", primary: true) { retry() }
                    pageButton("重新检测", primary: false) { probe.retryCheck() }
                }
            } else if !probe.loadError.isEmpty {
                banner(text: "页面没打开：\(probe.loadError)", tint: AE.warm) {
                    pageButton("重试", primary: true) { retry() }
                }
            } else if !probe.slowNote.isEmpty, !probe.done {
                banner(text: probe.slowNote, tint: AE.textSecondary) {
                    pageButton("重新检测", primary: false) { probe.retryCheck() }
                    pageButton("重开页面", primary: false) { retry() }
                }
            }

            ZStack(alignment: .top) {
                if ready {
                    OfficialWebLoginView(config: config, probe: probe)
                        .id(tick)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在打开\(config.source.loginTitle)官方登录页…")
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if probe.progress > 0, probe.progress < 1, !probe.done {
                    ProgressView(value: probe.progress)
                        .progressViewStyle(.linear)
                        .tint(AE.accent)
                        .frame(height: 2)
                }
            }
        }
        .background(Color.adaptive(dark: AE.bgDark, light: AE.bgLight).ignoresSafeArea())
        .onAppear {
            guard !started else { return }
            started = true
            probe.onCookie = { cookie in handleCookie(cookie) }
            // 开页面之前清掉该音源域名下残留的旧 cookie；清完再挂 webview、开始轮询
            Task {
                await MusicWebCookiePurge.purge(domains: config.cookieDomains)
                ready = true
                probe.startPolling()
            }
        }
        .onDisappear { probe.stop() }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(AE.textPrimary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")

            VStack(alignment: .leading, spacing: 1) {
                Text("\(config.source.loginTitle)官方登录页")
                    .font(.ae(size: 14.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text(subtitle)
                    .font(.ae(size: 10.5))
                    .foregroundStyle(statusTint)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if probe.progress > 0, probe.progress < 1, !probe.done {
                Text("\(Int(probe.progress * 100))%")
                    .font(.ae(size: 10.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var subtitle: String {
        if validating { return "已拿到登录信息，正在校验…" }
        if !verifyError.isEmpty { return "校验没通过，看下面的提示" }
        if !probe.loadError.isEmpty { return "页面没打开" }
        return probe.done ? "登录成功" : "登录在手机上完成，不经过服务器"
    }

    private var statusTint: Color {
        if !verifyError.isEmpty || !probe.loadError.isEmpty { return AE.warm }
        return AE.textSecondary
    }

    // MARK: 小件

    private func banner<Action: View>(text: String, tint: Color, @ViewBuilder action: () -> Action) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func pageButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.ae(size: 12.5, weight: .semibold))
                .foregroundStyle(primary ? Color.white : AE.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(primary ? AE.accentDeep : AE.textPrimary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    // MARK: 动作

    /// 抓到 cookie：先走现有校验（`submitCookie`），通过才回调 + 关页面；不通过把上游原话显示出来
    private func handleCookie(_ cookie: String) {
        guard !validating else { return }
        validating = true
        verifyError = ""
        let source = config.source
        Task {
            do {
                let state = try await MusicSourceRouter.submitCookie(for: source, cookie: cookie)
                guard state.loggedIn else {
                    throw MusicSourceError.unsupported("已拿到登录信息，但\(source.loginTitle)没认这个登录态，请重开页面再登一次")
                }
                validating = false
                onSuccess(state, cookie)
                dismiss()
            } catch {
                validating = false
                verifyError = MusicSourceRouter.tip(for: error)
                // 同一串 cookie 不再重复提交；继续轮询，页面换出新 cookie 会自动再校验
                probe.allowRecheck()
            }
        }
    }

    private func retry() {
        verifyError = ""
        validating = false
        probe.resetForReload()
        tick += 1
        probe.startPolling()
    }
}
