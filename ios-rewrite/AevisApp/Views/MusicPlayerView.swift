import SwiftUI
import UIKit

// MARK: - 播放页（spec §4）—— 2026-12-13 与「一起听主页」合并
//
// 用户原话：「你的播放页一共是有一起听，还有点进去的一个页面知道吧，你这个两个是要合并到一起的」。
// 所以这一页现在**同时**是「一起听」和「播放页」，全 App 只有这一个播放页：
// - 顶部：返回 + 角色头像/名字（点＝「选择角色」面板）+ 齿轮（字幕）+ 筛选（我的音乐库）
// - 中部：∞ 双人头像 + 「XX 在等你按下播放，你们一共听了 …」
// - 背景：当前歌词**大号半透明**铺在后面（截图里那种「压在后面的字」），盖在封面虚化之上
// - 前景：封面态 / 歌词态 / 单句态三选一，点封面看歌词，往下滑收起
// - 底部：进度 + 主控制 + 次要行（喜欢 / 批注 / 一起听 / 分享）+ 三态切换 + 网易云/音乐库入口
//
// 尺寸适配（用户原话：「你那个需要去适配一下，就是这个尺寸，你没有适配真正成功的这个尺寸」）：
// 旧版把封面写成 `CoverImage(size: 300)`、歌词区写成 `.frame(height: 460)`——这是按 iPad 排的，
// iPhone SE（375×667）上「300 封面 + 460 歌词 + 三条控制行」直接把内容顶出可视区，
// 右侧 / 底部的控件落在屏幕外，看着就像「要往右滑才看得到」。
// 现在：根容器一律 `maxWidth: .infinity`，封面尺寸由**可用宽高**算（`coverSide(_:)`），
// 歌词区不再写死高度，所有文字 `lineLimit` + `minimumScaleFactor`，内容宽度恒等于屏宽 − 32。

struct MusicPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var store = MusicStore.shared

    /// 角色 id 存本机：主页 push 与「悬浮迷你条」两个入口进来看到的是同一个 TA
    @AppStorage("aevisMusicPersonaID") private var personaID = ""

    private enum Mode { case cover, lyrics, single }

    @State private var mode: Mode = .cover
    @State private var dragging = false
    @State private var dragFraction: Double = 0
    @State private var toast = ""
    @State private var showQueue = false
    @State private var showAnnotations = false
    @State private var showPersona = false
    @State private var showSubtitle = false
    @State private var showLibrary = false
    @State private var showBrowser = false
    @State private var showLyricBind = false
    @State private var personas: [Persona] = []
    @State private var preparing = false
    /// 网易云解析出来的歌词文档（逐行 + 作词作曲）。**不用歌手名兜底**。
    @State private var doc: MusicLyricDocument?
    /// 背景大图（本地缓存优先，不在每次打开时重新拉）
    @State private var backdropImage: UIImage?

    // MARK: 派生值

    private var persona: Persona? {
        personas.first { $0.id == personaID } ?? personas.first
    }
    private var personaName: String { persona?.name ?? "TA" }

    /// 歌词行：优先用本页自己拉到的那份（解析更全），退回本机存的（手动绑定的 LRC）
    private var lines: [MusicLyricLine] {
        if let doc, !doc.lines.isEmpty { return doc.lines }
        return store.lines(for: player.song?.id)
    }
    private var currentIndex: Int? { MusicLRC.index(in: lines, at: player.elapsed) }
    private var total: Double {
        player.duration > 0 ? player.duration : (player.song?.seconds ?? 0)
    }
    private var fraction: Double { dragging ? dragFraction : player.progress }
    private var showSeconds: Double { dragging ? dragFraction * total : player.elapsed }

    var body: some View {
        ZStack {
            backdrop
            lyricBackdrop

            VStack(spacing: 0) {
                topBar
                togetherHead
                content
                bottomBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 任务 3：拖出来的歌词浮层（和全局字幕浮层共用同一份位置记忆）
            MusicSubtitleFloatLayer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .aeEdgeSwipeBack { dismiss() }
        .sheet(isPresented: $showQueue) { MusicQueueSheet() }
        .sheet(isPresented: $showSubtitle) { MusicSubtitleSheet() }
        .sheet(isPresented: $showLyricBind) { MusicLyricBindSheet(song: player.song) }
        .sheet(isPresented: $showPersona) {
            MusicPersonaPickerSheet(personas: personas, selectedID: persona?.id ?? "") { picked in
                personaID = picked.id
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAnnotations) {
            MusicAnnotationSheet(songID: player.song?.id, songName: player.song?.name ?? "")
        }
        .fullScreenCover(isPresented: $showBrowser) { MusicCloudBrowser() }
        .fullScreenCover(isPresented: $showLibrary) { MusicLibraryView() }
        .overlay(alignment: .bottom) { toastView }
        .task {
            await loadPersonas()
            await prepareIfNeeded()
        }
        .task(id: player.song?.id) { await loadLyricsAndArtwork() }
        .onAppear { player.musicScreenVisible = true }
        .onDisappear { player.musicScreenVisible = false }
    }

    // MARK: 背景

    private var backdrop: some View {
        ZStack {
            Color.hex(0x14141A)
            if let image = backdropImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .blur(radius: 60)
                    .opacity(0.9)
            }
            Color.black.opacity(0.45)
        }
        .ignoresSafeArea()
    }

    /// 当前歌词以大号半透明字铺在背景层（截图里「写普通的曲折 / 用普通的风格」压在后面的效果）。
    /// 只做装饰：`allowsHitTesting(false)`，不影响任何点击。
    private var lyricBackdrop: some View {
        VStack(alignment: .trailing, spacing: 14) {
            ForEach(Array(backdropLines.enumerated()), id: \.offset) { item in
                Text(item.element)
                    .font(.system(size: 40, weight: .heavy))
                    .foregroundStyle(Color.white.opacity(0.10))
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 背景三层字：当前句 + 后面两句（跳过空行）。
    private var backdropLines: [String] {
        guard !lines.isEmpty else { return [] }
        let start = min(max(currentIndex ?? 0, 0), lines.count - 1)
        let end = min(start + 3, lines.count)
        return lines[start..<end].map { $0.text }.filter { !$0.isEmpty }
    }

    // MARK: 顶栏（返回 + 角色 + 齿轮 + 筛选）

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            // 点这里 = 「选择角色」（用户截图里那个双列卡片面板）
            Button { showPersona = true } label: {
                HStack(spacing: 7) {
                    if let p = persona {
                        PersonaAvatar(persona: p, size: 26)
                    }
                    Text(personaName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.62))
                }
                .padding(.leading, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel("切换角色，当前是 \(personaName)")

            Spacer(minLength: 6)

            Button { showSubtitle = true } label: { circleIcon("gearshape") }
                .buttonStyle(.plain)
                .accessibilityLabel("字幕设置")
            Button { showLibrary = true } label: { circleIcon("slider.horizontal.3") }
                .buttonStyle(.plain)
                .accessibilityLabel("我的音乐库")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func circleIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.white.opacity(0.12)))
            .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.5))
            .contentShape(Circle())
    }

    // MARK: 一起听（∞ 双头像 + 状态文案）

    private var togetherHead: some View {
        VStack(spacing: 7) {
            HStack(spacing: 0) {
                // 两个头像错相位呼吸（差 0.6s）
                BreathingAvatar(isPlaying: player.isPlaying, delay: 0) {
                    DuoAvatar(raw: persona?.avatar ?? "",
                              personaID: persona?.id,
                              initial: persona?.name ?? "",
                              size: 54)
                }
                SoundWaveLine(width: 72, height: 24, isPlaying: player.isPlaying)
                BreathingAvatar(isPlaying: player.isPlaying, delay: 0.6) {
                    DuoAvatar(raw: Session.shared.avatar,
                              personaID: nil,
                              initial: Session.shared.email,
                              size: 54)
                }
            }

            Text(togetherLine)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    /// 「<角色名> 在等你按下播放，你们一共听了 X」——沿用原一起听主页的文案
    private var togetherLine: String {
        let total = store.totalListenSeconds
        if player.isPlaying {
            return total >= 60
                ? "和 \(personaName) 一起听着，累计 \(store.listenSummary)"
                : "和 \(personaName) 一起听着，才刚刚开始"
        }
        if total >= 60 {
            return "\(personaName) 在等你按下播放，你们一共听了 \(store.listenSummary)"
        }
        return "\(personaName) 在等你按下播放，今天还没一起听过歌"
    }

    // MARK: 三种形态（占满剩余高度，尺寸随屏幕算）

    private var content: some View {
        GeometryReader { geo in
            let side = coverSide(geo.size)
            Group {
                switch mode {
                case .cover: coverState(side)
                case .lyrics: lyricState
                case .single: singleState(side)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            // 形态切换：只在**竖向**滑动时切，且歌词态交给 ScrollView 自己滚（不然歌词滚不动）
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        guard mode != .lyrics else { return }
                        let dy = value.translation.height
                        let dx = value.translation.width
                        guard abs(dy) > abs(dx) * 1.5 else { return }
                        if dy < -44 {
                            withAnimation(.easeInOut(duration: 0.22)) { mode = .lyrics }
                        } else if dy > 44 {
                            withAnimation(.easeInOut(duration: 0.22)) { mode = .cover }
                        }
                    }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 封面边长：可用宽 − 96、可用高 − 84、硬上限 320 三者取小（再夹一个 120 的下限）。
    /// 这是「不再按平板尺寸排」的核心：SE 上封面自己缩，不会把控制条顶出屏幕。
    private func coverSide(_ size: CGSize) -> CGFloat {
        let byWidth = size.width - 96
        let byHeight = size.height - 84
        let value = min(byWidth, byHeight, 320)
        return max(value.isFinite ? value : 160, 120)
    }

    private func coverState(_ side: CGFloat) -> some View {
        VStack(spacing: 12) {
            Spacer(minLength: 4)
            CoverImage(url: player.song?.cover, size: side, radius: 18,
                       cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })
                .shadow(color: Color.black.opacity(0.35), radius: 24, y: 12)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.22)) { mode = .lyrics }
                }
            VStack(spacing: 3) {
                Text(player.song?.name ?? "还没有选歌")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(player.song?.artist ?? "未知歌手")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            if !creditLine.isEmpty {
                Text(creditLine)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 32)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    /// `作词：X　作曲：X`：**只显示网易云 LRC 里真实解析到的**。
    /// 解析不到就不显示这一行（绝不拿歌手名糊），退回专辑名。
    private var creditLine: String {
        if let doc, !doc.writerLine.isEmpty { return doc.writerLine }
        if let doc, !doc.creditSummary.isEmpty { return doc.creditSummary }
        guard let song = player.song else { return "" }
        return song.album.isEmpty ? "" : "专辑：\(song.album)"
    }

    private var lyricState: some View {
        ZStack {
            if lines.isEmpty {
                VStack(spacing: 8) {
                    Text("暂无歌词")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("网易云这首没有给歌词（纯音乐 / 未收录）。点下面「绑定歌词」可以自己贴 LRC。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 40)
                    Button { showLyricBind = true } label: {
                        Text("绑定歌词")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                VStack(spacing: 0) {
                    // 词曲信息放在歌词顶部（有才显示；没有就不占高度）
                    if let doc, !doc.creditSummary.isEmpty {
                        Text(doc.creditSummary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.white.opacity(0.35))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.bottom, 4)
                    }

                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 18) {
                                ForEach(lines.indices, id: \.self) { index in
                                    lyricRow(index: index, line: lines[index])
                                        .id(index)
                                }
                            }
                            .padding(.vertical, 80)
                            .padding(.horizontal, 24)
                        }
                        .onAppear { scroll(proxy, animated: false) }
                        .onChange(of: currentIndex) { _ in scroll(proxy, animated: true) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func lyricRow(index: Int, line: MusicLyricLine) -> some View {
        let distance = currentIndex.map { abs($0 - index) } ?? 99
        let active = distance == 0
        return Text(line.text)
            .font(.system(size: active ? 17 : 15, weight: active ? .bold : .regular))
            .foregroundStyle(active ? Color.white : Color.white.opacity(0.45))
            .blur(radius: min(CGFloat(distance) * 1.1, 3))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            // 点歌词 = 跳到这句（**不是**跳另一个播放页：全 App 只有这一页）
            .onTapGesture { player.seek(to: line.time) }
            .onLongPressGesture { collect(line.text) }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let index = currentIndex else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
        } else {
            proxy.scrollTo(index, anchor: .center)
        }
    }

    private func singleState(_ side: CGFloat) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 4)
            CoverImage(url: player.song?.cover, size: min(side, 260), radius: 18,
                       cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })
                .shadow(color: Color.black.opacity(0.35), radius: 24, y: 12)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.22)) { mode = .lyrics }
                }
            Text(singleLine)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 32)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private var singleLine: String {
        guard let i = currentIndex, lines.indices.contains(i) else {
            return lines.isEmpty ? (player.song?.name ?? "") : ""
        }
        return lines[i].text
    }

    // MARK: 底部控制条（三态共用）

    private var bottomBar: some View {
        VStack(spacing: 12) {
            if !player.errorText.isEmpty {
                Text(player.errorText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.hex(0xF0B36B))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }

            progressBar
            mainControls
            secondaryRow

            // 形态切换：封面 / 歌词 / 单句（截图里没有显式按钮，但没它用户切不回去）
            HStack(spacing: 22) {
                modeButton("封面", .cover)
                modeButton("歌词", .lyrics)
                modeButton("单句", .single)
            }

            entriesRow
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private func modeButton(_ title: String, _ target: Mode) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { mode = target }
        } label: {
            Text(title)
                .font(.system(size: 11, weight: mode == target ? .semibold : .regular))
                .foregroundStyle(Color.white.opacity(mode == target ? 0.9 : 0.4))
                .frame(minWidth: 44, minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var progressBar: some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.25))
                        .frame(height: 3)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(geo.size.width * fraction, fraction > 0 ? 3 : 0), height: 3)
                    Circle()
                        .fill(Color.white)
                        .frame(width: dragging ? 10 : 0, height: dragging ? 10 : 0)
                        .offset(x: max(geo.size.width * fraction - 5, 0))
                }
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = true
                            dragFraction = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        }
                        .onEnded { _ in
                            player.seek(to: dragFraction * total)
                            dragging = false
                        }
                )
            }
            .frame(height: 14)

            HStack(spacing: 0) {
                Text(MusicTime.full(showSeconds))
                Spacer(minLength: 0)
                Text("-" + MusicTime.full(max(total - showSeconds, 0)))
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.62))
            .monospacedDigit()
        }
    }

    private var mainControls: some View {
        HStack(spacing: 0) {
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatSymbol)
                    .font(.system(size: 18))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("循环模式")

            Spacer(minLength: 0)

            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一首")

            Spacer(minLength: 0)

            Button { player.toggle() } label: {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 62, height: 62)
                    if player.isLoading {
                        ProgressView().tint(Color.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Color.black)
                            // play.fill 视觉重心偏左，补 2pt
                            .offset(x: player.isPlaying ? 0 : 2)
                    }
                }
                .frame(width: 70, height: 70)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Spacer(minLength: 0)

            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下一首")

            Spacer(minLength: 0)

            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放队列")
        }
    }

    private var secondaryRow: some View {
        HStack(spacing: 0) {
            Button { toggleLike() } label: {
                Image(systemName: store.isLiked(player.song?.id) ? "heart.fill" : "heart")
                    .font(.system(size: 20))
                    .foregroundStyle(store.isLiked(player.song?.id) ? Color.hex(0xE15C6B) : Color.white.opacity(0.85))
                    .frame(width: 44, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("喜欢")

            Spacer(minLength: 0)

            Button { showAnnotations = true } label: {
                Image(systemName: "bubble.left")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 44, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("评论与批注")

            Spacer(minLength: 0)

            Button { showToast("一起听已经开着：TA 就在 ∞ 的另一头") } label: {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 44, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("一起听")

            Spacer(minLength: 0)

            // MV：v1 不做（spec §14），按要求的置灰
            Image(systemName: "play.rectangle")
                .font(.system(size: 20))
                .foregroundStyle(Color.white.opacity(0.25))
                .frame(width: 44, height: 36)

            Spacer(minLength: 0)

            ShareLink(item: shareText) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 44, height: 36)
                    .contentShape(Rectangle())
            }
        }
    }

    // MARK: 两个入口（网易云 / 我的音乐库）—— 合并后不能丢

    private var entriesRow: some View {
        HStack(spacing: 10) {
            entryPill(title: "网易云", note: "排行榜 · 搜索", icon: "cloud") { showBrowser = true }
            entryPill(title: "我的音乐库",
                      note: store.localTracks.isEmpty ? "还没有导入本地音乐" : "本机导入 · \(store.localTracks.count) 首",
                      icon: "music.note.list") {
                showLibrary = true
            }
        }
    }

    private func entryPill(title: String, note: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.9))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    Text(note)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    private var shareText: String {
        let name = player.song?.name ?? "一首歌"
        let artist = player.song?.artist ?? ""
        return artist.isEmpty ? "我在 Aevis 里听《\(name)》" : "我在 Aevis 里听《\(name)》- \(artist)"
    }

    private var toastView: some View {
        Group {
            if toast.isEmpty {
                EmptyView()
            } else {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(.bottom, 200)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - 动作

    /// 读本地角色列表；没选过就默认第一个（同一个 `@AppStorage` 两个入口共用）
    @MainActor
    private func loadPersonas() async {
        personas = PersonaStore.all()
        if personaID.isEmpty { personaID = personas.first?.id ?? "" }
    }

    /// 首次进页面：只摆好队列（不出声），让「在等你按下播放」这句话成立。
    /// （原来是 `MusicView` 干的活，合并后归这一页）
    @MainActor
    private func prepareIfNeeded() async {
        guard player.song == nil, !preparing else { return }
        preparing = true
        defer { preparing = false }
        do {
            let lists = try await NeteaseAPI.recommendPlaylists(limit: 3)
            guard let first = lists.first else { return }
            let songs = try await NeteaseAPI.playlistSongs(id: first.id)
            player.prepare(songs)
        } catch {
            // 没网 / 接口变了：照样能进页，只是没有预置的歌
        }
    }

    /// 拉一次歌词文档 + 背景大图。两者都走本地缓存，第二次进来是**同步命中**，不再发请求。
    @MainActor
    private func loadLyricsAndArtwork() async {
        doc = nil
        backdropImage = nil
        guard let song = player.song else { return }

        // 封面：内存 → 磁盘 → 网络（失败保留纯色底）
        if song.id != 0 {
            let key = MusicArtworkCache.songKey(song.id)
            if let memory = MusicArtworkCache.shared.memoryImage(for: key) {
                backdropImage = memory
            } else {
                backdropImage = await MusicArtworkCache.shared.image(for: key, url: song.cover)
            }
        }

        // 本地导入的音频没有网易云歌词：只用本机绑定的那份
        guard song.id > 0 else { return }

        // 先让 MusicStore 也拉一份（全局字幕浮层都读 store）
        await store.fetchRemoteLyricsIfNeeded(for: song)
        if let fetched = try? await NeteaseAPI.lyricDocument(id: song.id) {
            doc = fetched
            // 解析到的逐行歌词回填给本机：字幕浮层 / 迷你条也能立刻用
            if !fetched.lines.isEmpty {
                store.adoptParsedLyrics(fetched.lines, for: song.id)
            }
        }
    }

    @MainActor
    private func collect(_ text: String) {
        guard let id = player.song?.id else { return }
        let added = store.addLikedLine(text, for: id)
        showToast(added ? "已收进喜欢的句子" : "这句已经在批注本里了")
    }

    @MainActor
    private func toggleLike() {
        guard let id = player.song?.id else { return }
        store.toggleLike(id)
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.18)) { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { toast = "" }
            }
        }
    }
}
