import Foundation
import AVFoundation
import Combine

// MARK: - 歌词行（spec §4.3 / §9.4）

/// 一行 LRC 歌词。`id` 只是渲染用的下标（解析后重建，不跨进程持久化）。
struct MusicLyricLine: Identifiable, Equatable {
    let id: Int
    /// 这一句开始唱的秒数
    let time: Double
    let text: String
}

/// LRC 解析。网易云回的 LRC 头里有 `[by:xxx]` / `[ti:xxx]`，这些标签不是时间，
/// 解析时自然被丢掉（`seconds()` 只认 `mm:ss.xx`）。
///
/// 2026-12-14：网易云的交出歌词里还有**带时间轴的制作名单**，例如
/// `[00:00.00]原唱 : 雷智皓(大能人)` / `[00:01.00]监制 : L…` —— 这些不是歌词，
/// 以前会被当成歌词塞进聊天上下文，模型读到的「正在唱的一句」成了工作人员名字。
/// 现在按 `制作名单字段 + 冒号` 的形态丢弃（见 `isMetadata`），**时间轴逻辑一个字没改**。
enum MusicLRC {
    /// 制作名单字段（小写比较；中文与英文两套都要）。
    private static let metadataKeys: Set<String> = [
        "作词", "作曲", "编曲", "原唱", "监制", "制作人", "出品", "发行",
        "混音", "母带", "和声", "录音", "统筹", "企划",
        "lyrics", "composed", "arranged", "produced", "mixed", "mastered",
    ]

    /// 这一行的正文是不是「制作名单」。
    ///
    /// 只认 `字段: 值`（中英文冒号、前后空格都容忍），字段必须**整个**命中词表；
    /// 英文再容忍一个 `xxx by` 的写法（`lyrics by` → `lyrics`）。
    /// 不做前缀匹配 —— 宁可能漏掉一个生僻字段，也不能把「作曲家的猫叫了一声」这类歌词丢掉。
    private static func isMetadata(_ text: String) -> Bool {
        guard let sep = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        var key = String(text[text.startIndex..<sep])
            .filter { !$0.isWhitespace }
            .lowercased()
        guard !key.isEmpty, key.count <= 16 else { return false }
        if key.hasSuffix("by"), key.count > 2 { key.removeLast(2) }
        return metadataKeys.contains(key)
    }

    static func parse(_ raw: String) -> [MusicLyricLine] {
        var rows: [(Double, String)] = []
        for line in raw.components(separatedBy: .newlines) {
            var rest = line.trimmingCharacters(in: .whitespaces)
            var stamps: [Double] = []
            // 一行可能挂多个时间标签（`[00:12.00][01:20.00]词`）
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                rest = String(rest[rest.index(after: close)...])
                if let t = seconds(tag) { stamps.append(t) }
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            guard !stamps.isEmpty, !text.isEmpty else { continue }
            // 制作名单不是歌词：整行丢掉（含一行挂多个时间标签的形态）
            guard !isMetadata(text) else { continue }
            for s in stamps { rows.append((s, text)) }
        }
        rows.sort { $0.0 < $1.0 }

        var out: [MusicLyricLine] = []
        for row in rows {
            // 同一秒的重复行（翻译轨常见）只留一条，免得歌词区出现两条一模一样的
            if let last = out.last, last.text == row.1, abs(last.time - row.0) < 0.01 { continue }
            out.append(MusicLyricLine(id: out.count, time: row.0, text: row.1))
        }
        return out
    }

    /// 歌词高亮的**提前量**（秒）。
    ///
    /// 用户 2026-12 原话：「歌词高亮慢半拍，听到的时候字还没到位置」。
    /// 这不是时间轴错了，是**动效本身要时间**：滚到下一行 + 字号从 15 变 18、
    /// 再叠一层「离当前行越远越糊」（见 `MusicPlayerView.lyricBlur`），
    /// 等眼睛看见的时候已经唱过去半个字了。
    /// ⇒ 比较时用 `秒数 + lyricLookAhead`，等于把整条歌词轴**整体提前**一点点。
    ///
    /// 0.25 秒是「刚好跟手」的那一档（沿用旧工程 `MusicPlayer.lyricLookAhead` 的实测值）：
    /// 再小还是慢，再大就会在上一句还没唱完时抢先跳到下一句。
    /// 要调只改这一个常量，合理区间 0.1~0.5。
    static let lyricLookAhead: Double = 0.25

    /// 当前唱到第几行：最后一条 `time <= 当前秒数 + 提前量` 的行。
    static func index(in lines: [MusicLyricLine], at seconds: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var found: Int?
        for (i, line) in lines.enumerated() {
            if line.time <= seconds + lyricLookAhead { found = i } else { break }
        }
        return found
    }

    private static func seconds(_ tag: String) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2,
              let m = Double(parts[0]),
              let s = Double(parts[1]) else { return nil }
        return m * 60 + s
    }
}

// MARK: - 本地音频

/// 从「文件」导入的音频（拷进沙盒 `Documents/AevisMusic`）。
/// `id` 取负值，和网易云的歌曲 id 天然不冲突。
struct LocalAudioTrack: Codable, Equatable, Identifiable {
    var id: Int64
    var name: String
    var artist: String
    var durationMs: Int64
    var fileName: String
}

// MARK: - 本机音乐数据

/// 音乐模块的本机数据（spec §7 / §10 / §14）：
/// 批注本、喜欢的句子、听过次数、绑定的歌词、累计共听时长、本地导入音频。
///
/// **全部只存本机**（`UserDefaults` 一份 JSON + 沙盒文件），不上云 —— 这是文案里给用户的承诺。
@MainActor
final class MusicStore: ObservableObject {
    static let shared = MusicStore()

    /// 对这首歌的感受（批注本第一行）
    @Published private(set) var feelings: [Int64: String] = [:]
    /// 批注正文
    @Published private(set) var notes: [Int64: String] = [:]
    /// 长按歌词收进来的句子（按 songId）
    @Published private(set) var likedLines: [Int64: [String]] = [:]
    /// 点过心的歌
    @Published private(set) var likedSongs: [Int64] = []
    /// 完整播放次数（播完 +1）
    @Published private(set) var playCounts: [Int64: Int] = [:]
    /// 歌词原文（手动绑定 / 从网易云拉到的一次），LRC 文本
    @Published private(set) var lyricText: [Int64: String] = [:]
    /// 累计共听秒数（播放时按秒累加）
    @Published private(set) var totalListenSeconds: Double = 0
    /// 本地导入的音频
    @Published private(set) var localTracks: [LocalAudioTrack] = []
    /// 启动时自愈剔掉的「文件已不在」条目数（只给界面提示一次，不写盘）
    @Published private(set) var prunedCount: Int = 0

    /// 解析缓存（不进 @Published：避免每 0.5 秒 tick 都把整页刷一遍）
    private var parsedLyrics: [Int64: [MusicLyricLine]] = [:]
    /// 已经向网易云要过歌词的歌，失败也别反复重试
    private var remoteRequested = Set<Int64>()
    private var saveTask: Task<Void, Never>?
    /// 2026-12-13：这份数据（批注 / 喜欢的歌 / 播放次数 / 本地导入）是**按账号**的，
    /// 键里带当前账号短标识 —— 换账号不能看到上一个人的歌单和批注。
    private var storageKey: String { AccountScope.key("aevisMusicStoreV1") }
    /// 换账号通知的订阅句柄（单例常驻，不需要移除）。
    private var scopeObserver: NSObjectProtocol?
    /// 当前内存里这份数据是从哪个账号的键读出来的（用来识别「同账号重登」）。
    private var loadedForKey = ""

    private init() {
        load()
        loadedForKey = storageKey
        // 换账号：内存里这份是上一个人的，必须整份换成新账号的（重新读盘，不是清空了事）。
        scopeObserver = NotificationCenter.default.addObserver(
            forName: .aevisAccountScopeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadForAccountScope() }
        }
    }

    /// 换账号后重新加载本机那份（`AccountScope` 已经把键换成新账号的了）。
    ///
    /// 先把内存里上一个人的东西全扔掉再读盘 —— `load()` 在「新账号没有文件」时是直接
    /// return 的，不复位就会留着 A 的批注和喜欢的歌。
    func reloadForAccountScope() {
        let k = storageKey
        guard k != loadedForKey else {
            // 同一账号重登（token 刷新）：内存里就是这份数据，别清空；
            // 只把防抖里还没落盘的那点改动先写掉，免得丢用户刚敲的字。
            saveTask?.cancel()
            saveTask = nil
            saveNow()
            return
        }
        saveTask?.cancel()
        saveTask = nil
        feelings = [:]
        notes = [:]
        likedLines = [:]
        likedSongs = []
        playCounts = [:]
        lyricText = [:]
        parsedLyrics = [:]
        remoteRequested = []
        totalListenSeconds = 0
        localTracks = []
        prunedCount = 0
        load()
        loadedForKey = k
    }

    // MARK: 歌词

    func lines(for songID: Int64?) -> [MusicLyricLine] {
        guard let id = songID else { return [] }
        if let hit = parsedLyrics[id] { return hit }
        guard let raw = lyricText[id] else { return [] }
        let rows = MusicLRC.parse(raw)
        parsedLyrics[id] = rows
        return rows
    }

    func hasLyrics(_ songID: Int64?) -> Bool { !lines(for: songID).isEmpty }

    /// 播放页已经解析好的逐行歌词，直接交给本机一份（不重复请求、不重复解析）。
    ///
    /// 背景：网易云歌词有两条通道（eapi / 普通 GET），播放页自己拿到后就该让
    /// 首页三行区、全局字幕浮层、灵动岛都立刻能用 —— 否则会出现
    /// 「播放页有歌词，退出到首页就没了」。
    func adoptParsedLyrics(_ rows: [MusicLyricLine], for songID: Int64) {
        guard songID > 0, !rows.isEmpty, parsedLyrics[songID] == nil else { return }
        parsedLyrics[songID] = rows
        // `parsedLyrics` 故意不是 @Published（0.5s tick 会把整页刷崩），这里手动通知一次
        objectWillChange.send()
    }

    /// 手动绑定 LRC（粘贴文本）
    func bindLyrics(_ raw: String, for songID: Int64) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lyricText[songID] = text
        parsedLyrics[songID] = MusicLRC.parse(text)
        saveSoon()
    }

    /// 本机没有歌词时向网易云要一次；失败静默（歌词不是硬需求，界面走「还没有歌词」）。
    func fetchRemoteLyricsIfNeeded(for song: NeteaseSong) async {
        let id = song.id
        guard id > 0, lyricText[id] == nil, parsedLyrics[id] == nil,
              !remoteRequested.contains(id) else { return }
        remoteRequested.insert(id)
        do {
            let raw = try await NeteaseAPI.lyric(id: id)
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            lyricText[id] = raw
            parsedLyrics[id] = MusicLRC.parse(raw)
            saveSoon()
        } catch {
            // 纯音乐 / 无版权 / 接口变了 —— 都不弹错，界面自己显示空状态。
            // 但**失败不能永久拉黑这首歌**：旧版把 id 提前塞进 `remoteRequested`，
            // 一次网络抖动之后这首歌就再也不会有歌词了（用户报「歌词你也没有搞」）。
            remoteRequested.remove(id)
        }
    }

    // MARK: 批注本

    func feeling(for songID: Int64) -> String { feelings[songID] ?? "" }
    func note(for songID: Int64) -> String { notes[songID] ?? "" }

    func setFeeling(_ text: String, for songID: Int64) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { feelings[songID] = nil } else { feelings[songID] = t }
        saveSoon()
    }

    func setNote(_ text: String, for songID: Int64) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { notes[songID] = nil } else { notes[songID] = t }
        saveSoon()
    }

    // MARK: 喜欢的句子 / 喜欢的歌

    func liked(_ songID: Int64) -> [String] { likedLines[songID] ?? [] }

    /// 长按歌词「收进喜欢的句子」。同一句只留一次，新的放最前。
    @discardableResult
    func addLikedLine(_ text: String, for songID: Int64) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        var rows = likedLines[songID] ?? []
        if rows.contains(t) { return false }
        rows.insert(t, at: 0)
        likedLines[songID] = rows
        saveSoon()
        return true
    }

    func removeLikedLine(at index: Int, for songID: Int64) {
        guard var rows = likedLines[songID], rows.indices.contains(index) else { return }
        rows.remove(at: index)
        likedLines[songID] = rows.isEmpty ? nil : rows
        saveSoon()
    }

    func isLiked(_ songID: Int64?) -> Bool {
        guard let id = songID else { return false }
        return likedSongs.contains(id)
    }

    func toggleLike(_ songID: Int64) {
        if let i = likedSongs.firstIndex(of: songID) {
            likedSongs.remove(at: i)
        } else {
            likedSongs.insert(songID, at: 0)
        }
        saveSoon()
    }

    // MARK: 听过次数 / 共听时长

    func playCount(for songID: Int64) -> Int { playCounts[songID] ?? 0 }

    func recordPlay(for songID: Int64) {
        playCounts[songID] = (playCounts[songID] ?? 0) + 1
        saveSoon()
    }

    func addListenSeconds(_ delta: Double) {
        guard delta.isFinite, delta > 0 else { return }
        totalListenSeconds += min(delta, 5)
        // 每 30 秒才落一次盘：tick 是 0.5 秒一次，不能每次都写 UserDefaults
        if Int(totalListenSeconds) % 30 == 0 { saveSoon() }
    }

    /// `1 小时 48 分钟` / `6 分钟` / `刚开始`
    var listenSummary: String {
        let total = Int(totalListenSeconds)
        guard total >= 60 else { return "刚开始" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return "\(hours) 小时 \(minutes) 分钟" }
        return "\(max(minutes, 1)) 分钟"
    }

    // MARK: 本地音频

    private var folder: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("AevisMusic", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func url(for track: LocalAudioTrack) -> URL? {
        let u = folder.appendingPathComponent(track.fileName)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// 从 `.fileImporter` 拿到的 URL 导入一首本地音频（m4a / mp3 / aac / wav / flac）。
    /// 时长用 `AVURLAsset` 异步读；读不到就记 0（列表显示 `--:--`）。
    func importAudio(from raw: URL) async -> LocalAudioTrack? {
        let ext = raw.pathExtension.lowercased()
        guard ["m4a", "mp3", "aac", "wav", "flac"].contains(ext) else { return nil }

        let scoped = raw.startAccessingSecurityScopedResource()
        defer { if scoped { raw.stopAccessingSecurityScopedResource() } }

        let fileName = String(UUID().uuidString.prefix(8)) + "." + ext
        let dest = folder.appendingPathComponent(fileName)
        do {
            try FileManager.default.copyItem(at: raw, to: dest)
        } catch {
            return nil
        }

        var ms: Int64 = 0
        let asset = AVURLAsset(url: dest)
        if let duration = try? await asset.load(.duration), duration.isNumeric {
            ms = Int64(CMTimeGetSeconds(duration) * 1000)
        }

        let track = LocalAudioTrack(
            // 同一毫秒连点两次导入会撞 id（旧版就是纯毫秒时间戳）：末尾再乘 1000 加随机尾数
            id: -(Int64(Date().timeIntervalSince1970 * 1000) * 1000 + Int64.random(in: 0..<1000)),
            name: raw.deletingPathExtension().lastPathComponent,
            artist: "本地音频",
            durationMs: ms,
            fileName: fileName
        )
        localTracks.insert(track, at: 0)
        saveSoon()
        return track
    }

    func removeLocal(_ track: LocalAudioTrack) {
        let u = folder.appendingPathComponent(track.fileName)
        try? FileManager.default.removeItem(at: u)
        localTracks.removeAll { $0.id == track.id }
        saveSoon()
    }

    // MARK: 持久化

    private struct Snapshot: Codable {
        var feelings: [String: String] = [:]
        var notes: [String: String] = [:]
        var likedLines: [String: [String]] = [:]
        var likedSongs: [Int64] = []
        var playCounts: [String: Int] = [:]
        var lyricText: [String: String] = [:]
        var totalListenSeconds: Double = 0
        var localTracks: [LocalAudioTrack] = []
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        feelings = Self.map(snap.feelings)
        notes = Self.map(snap.notes)
        likedLines = Self.map(snap.likedLines)
        likedSongs = snap.likedSongs
        playCounts = Self.map(snap.playCounts)
        lyricText = Self.map(snap.lyricText)
        totalListenSeconds = snap.totalListenSeconds.isFinite ? max(snap.totalListenSeconds, 0) : 0

        // 自愈：磁盘上找不到文件的条目直接丢弃。
        //
        // 用户报障：「我本地明明没有音乐，它直接给我硬塞了 180 个。」
        // 那 180 条就是**文件早已不在的历史残留**（旧版本迁移 / 沙盒被清 / 手动删过文件），
        // 旧版这里 `localTracks = snap.localTracks` 原样信任 UserDefaults，列表照列不误，
        // 点进去还播不了。现在加载即剔除，并立刻回写，别让脏数据留在盘上。
        let dir = folder
        let alive = snap.localTracks.filter { track in
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(track.fileName).path)
        }
        let dropped = snap.localTracks.count - alive.count
        localTracks = alive
        prunedCount = dropped
        if dropped > 0 {
            print("[music] pruned \(dropped) missing local tracks")
            saveNow()   // 立刻回写（这里不是防抖路径，别用 saveSoon）
        }
    }

    /// 合并写盘（0.6 秒防抖）：批注输入时每个字都会调一次，不能每次都序列化整包。
    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.saveNow() }
        }
    }

    private func saveNow() {
        var snap = Snapshot()
        snap.feelings = Self.map(feelings)
        snap.notes = Self.map(notes)
        snap.likedLines = Self.map(likedLines)
        snap.likedSongs = likedSongs
        snap.playCounts = Self.map(playCounts)
        snap.lyricText = Self.map(lyricText)
        snap.totalListenSeconds = totalListenSeconds
        snap.localTracks = localTracks
        guard let data = try? JSONEncoder().encode(snap) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private static func map<V>(_ dict: [String: V]) -> [Int64: V] {
        var out: [Int64: V] = [:]
        for (k, v) in dict {
            if let id = Int64(k) { out[id] = v }
        }
        return out
    }

    private static func map<V>(_ dict: [Int64: V]) -> [String: V] {
        var out: [String: V] = [:]
        for (k, v) in dict { out[String(k)] = v }
        return out
    }
}
