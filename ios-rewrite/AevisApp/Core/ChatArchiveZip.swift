import Foundation
import Compression
import CryptoKit

/// 聊天记录归档的最小 ZIP 读写器（2026-12-11）。
///
/// 为什么自己写：工程是零依赖 + `--offline` 构建，不能引第三方 ZIP 库。
/// 需求只有「打包几十个文件、解自己打的包、顺带读安卓打的包」，用不着完整实现：
///
/// - **写**：一律 store（method 0，不压缩）。聊天文本几百 KB、图片本来就是 JPEG/PNG，
///   压不动多少，换来的是「字节可控 + 无第三方 + 出错好查」。
/// - **读**：按中央目录解析（不信 local header 里的 size —— 安卓 `ZipOutputStream`
///   走 data descriptor，local header 里 size 是 0）。method 0 原样取，method 8 用
///   `Compression`（raw deflate）解；其它 method 直接抛错，**不静默返回空数据**。
/// - 文件名一律 UTF-8，通用标志位置 bit 11（`0x0800`），否则 Windows/老工具按 CP437 解，
///   中文名会变乱码。
///
/// 包结构（三端统一，见 `ChatArchiveManifest`）：
/// ```
/// manifest.json
/// chat.json                 iOS 结构（`ChatArchive`），`i` 是原始 URL
/// chats.json                安卓 `ChatArchive` 认的文件名，`i` 改写成 "images/<file>"
/// images/index.json         {"<原始URL>": "<sha256>.img"}
/// images/<sha256(url)>.img
/// personas.json
/// settings.json
/// ```

// MARK: - CRC32

/// ZIP 用的 CRC-32（IEEE 802.3，多项式 0xEDB88320）。查表实现，几十 MB 也是毫秒级。
enum ZipCRC32 {
    static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        let t = table
        data.withUnsafeBytes { raw in
            for byte in raw.bindMemory(to: UInt8.self) {
                crc = t[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - 错误

enum ChatArchiveZipError: LocalizedError {
    case notZip
    case truncated(String)
    case noCentralDirectory
    case unsupportedMethod(entry: String, method: UInt16)
    case inflateFailed(entry: String)
    case badEntryName(String)
    /// ZIP64（条目数 >65535 或单文件/整包 >4GB）：32 位字段读不了，**必须明说**，
    /// 不能报「目录越界」让用户以为文件坏了。
    case zip64Unsupported
    /// 单个条目解压后超过 `ZipReader.maxEntryBytes`。中央目录写坏时
    /// （比如 uncompressedSize = 0xFFFFFFFF）会在这里拦住，而不是申请几个 GB 被系统杀掉。
    case entryTooLarge(entry: String, size: Int)
    /// 解出来的字节和中央目录里的 CRC 不一致 —— 文件在传输中坏了。
    case crcMismatch(entry: String)

    var errorDescription: String? {
        switch self {
        case .notZip:
            return "这个文件不是 ZIP 压缩包"
        case .truncated(let where_):
            return "压缩包不完整（\(where_)）"
        case .noCentralDirectory:
            return "压缩包缺少目录信息，文件可能损坏"
        case .unsupportedMethod(let entry, let method):
            return "压缩包里的 \(entry) 用了不支持的压缩方式（\(method)）"
        case .inflateFailed(let entry):
            return "压缩包里的 \(entry) 解压失败"
        case .badEntryName(let name):
            return "压缩包里有一个不合法的文件名（\(name)）"
        case .zip64Unsupported:
            return "这是 ZIP64 格式的大包（超过 65535 个文件或单个文件超过 4GB），当前版本还不支持，"
                + "先在 DeepSeek 网页版分批导出小一点的包"
        case .entryTooLarge(let entry, let size):
            let mb = String(format: "%.1fMB", Double(size) / 1_048_576.0)
            return "压缩包里的 \(entry) 解压后有 \(mb)，超过单文件上限 "
                + "\(ZipReader.maxEntryBytes / 1_048_576)MB"
        case .crcMismatch(let entry):
            return "压缩包里的 \(entry) 数据校验失败（文件可能没下载完整或在传输中坏了）"
        }
    }
}

// MARK: - 写

/// 顺序写 ZIP（store 模式）。用法：`add` 若干次，最后一次 `finish()` 拿整包字节。
///
/// 内存：只在 `body` / `central` 两个 Data 里追加，不反复整体复制；
/// 单条目直接 `append(data)`，峰值 ≈ 包大小 × 1（外加调用方持有的图片字节）。
struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var entryCount: UInt16 = 0
    private let dosTime: UInt16
    private let dosDate: UInt16

    init(date: Date = Date()) {
        // DOS 时间格式：日期最小 1980 年，秒只有 2 秒精度
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max(c.year ?? 1980, 1980), 2107)
        let month = min(max(c.month ?? 1, 1), 12)
        let day = min(max(c.day ?? 1, 1), 31)
        let hour = min(max(c.hour ?? 0, 0), 23)
        let minute = min(max(c.minute ?? 0, 0), 59)
        let second = min(max(c.second ?? 0, 0), 59)
        dosTime = UInt16(hour << 11 | minute << 5 | (second / 2))
        dosDate = UInt16((year - 1980) << 9 | month << 5 | day)
    }

    var count: Int { Int(entryCount) }

    /// 加一个文件。同名的后者会覆盖前者（ZIP 允许重名，解包按顺序取最后一个）。
    mutating func add(name: String, data: Data) {
        guard !name.isEmpty, entryCount < UInt16.max else { return }
        let nameBytes = Data(name.utf8)
        let crc = ZipCRC32.checksum(data)
        let size = UInt32(truncatingIfNeeded: data.count)
        let offset = UInt32(truncatingIfNeeded: body.count)

        // —— local file header
        appendU32(0x0403_4B50, to: &body)   // 签名
        appendU16(20, to: &body)            // 解压所需版本 2.0
        appendU16(0x0800, to: &body)        // 通用标志：文件名 UTF-8
        appendU16(0, to: &body)             // method 0 = store
        appendU16(dosTime, to: &body)
        appendU16(dosDate, to: &body)
        appendU32(crc, to: &body)
        appendU32(size, to: &body)          // 压缩后大小（store = 原大小）
        appendU32(size, to: &body)
        appendU16(UInt16(nameBytes.count), to: &body)
        appendU16(0, to: &body)             // extra 长度
        body.append(nameBytes)
        body.append(data)

        // —— central directory header
        appendU32(0x0201_4B50, to: &central)
        appendU16(20, to: &central)         // version made by
        appendU16(20, to: &central)         // version needed
        appendU16(0x0800, to: &central)
        appendU16(0, to: &central)
        appendU16(dosTime, to: &central)
        appendU16(dosDate, to: &central)
        appendU32(crc, to: &central)
        appendU32(size, to: &central)
        appendU32(size, to: &central)
        appendU16(UInt16(nameBytes.count), to: &central)
        appendU16(0, to: &central)          // extra
        appendU16(0, to: &central)          // comment
        appendU16(0, to: &central)          // 起始磁盘号
        appendU16(0, to: &central)          // 内部属性
        appendU32(0, to: &central)          // 外部属性
        appendU32(offset, to: &central)     // local header 偏移
        central.append(nameBytes)

        entryCount += 1
    }

    /// 收尾：拼中央目录 + EOCD，返回完整字节。
    func finish() -> Data {
        var out = Data()
        out.reserveCapacity(body.count + central.count + 64)
        out.append(body)
        let cdOffset = UInt32(truncatingIfNeeded: body.count)
        out.append(central)

        appendU32(0x0605_4B50, to: &out)    // EOCD 签名
        appendU16(0, to: &out)              // 本磁盘号
        appendU16(0, to: &out)              // 中央目录起始磁盘号
        appendU16(entryCount, to: &out)     // 本磁盘条目数
        appendU16(entryCount, to: &out)     // 总条目数
        appendU32(UInt32(truncatingIfNeeded: central.count), to: &out)
        appendU32(cdOffset, to: &out)
        appendU16(0, to: &out)              // 注释长度
        return out
    }
}

private func appendU16(_ v: UInt16, to data: inout Data) {
    data.append(UInt8(v & 0xFF))
    data.append(UInt8((v >> 8) & 0xFF))
}

private func appendU32(_ v: UInt32, to data: inout Data) {
    data.append(UInt8(v & 0xFF))
    data.append(UInt8((v >> 8) & 0xFF))
    data.append(UInt8((v >> 16) & 0xFF))
    data.append(UInt8((v >> 24) & 0xFF))
}

// MARK: - 读

/// 中央目录里的一条记录（**只定位，不解压**）。
///
/// 2026-12-12 新增：DeepSeek 官方导出包实测 45MB / 582 个 entry，
/// 用 `ZipReader.entries` 一次性解全会产生几百 MB 峰值，iOS 必然被杀；
/// 所以拆出 `entryNames` / `entryData` 两个按需接口，只解当前要用的那一个 entry。
struct ZipEntryMeta {
    let name: String
    let method: UInt16
    let compressedSize: Int
    let uncompressedSize: Int
    let localOffset: Int
    /// 中央目录里的 CRC-32。0 = 写入方没写（空文件也是 0），此时跳过校验。
    let crc: UInt32
}

enum ZipReader {
    /// 单个条目解压后的上限（64MB）。
    ///
    /// 为什么必须有：`inflate` 会按中央目录里的 `uncompressedSize` 一次性 `Data(count:)`。
    /// 目录被写坏（0xFFFFFFFF）时等于申请 4GB，iOS 会直接把这个进程杀掉 ——
    /// 用户看到的是「选完包 App 闪退」。卡在这里给一句能看懂的话。
    static let maxEntryBytes = 64 * 1024 * 1024

    /// 解出全部文件（顺序 = 中央目录顺序）。
    ///
    /// 只信中央目录：local header 的 size / crc 在 data descriptor 模式下是 0，
    /// 安卓 `ZipOutputStream` 出的包就是这样。
    ///
    /// 2026-12-13：改成「中央目录 + 单条 payload」两步，和按需接口共用同一套规则
    /// （CRC 校验 / 单条上限 / ZIP64 提示），避免两条路径的行为悄悄分叉。
    static func entries(_ data: Data) throws -> [(name: String, data: Data)] {
        let metas = try centralDirectory(data)
        var out: [(name: String, data: Data)] = []
        out.reserveCapacity(metas.count)
        for meta in metas {
            out.append((name: meta.name, data: try payload(data, meta: meta)))
        }
        return out
    }

    // MARK: 按需读（大包用这两个，别调 `entries`）

    /// 只读中央目录拿全部条目名，**不解压任何 entry**。
    ///
    /// 开销 ≈ 条目名总量（几百个名字，几 KB），与包大小基本无关。
    static func entryNames(_ data: Data) throws -> [String] {
        try centralDirectory(data).map { $0.name }
    }

    /// 只解压**指定名字**的那一个 entry（名字不命中返回 nil）。
    ///
    /// 调用方建议先 `entryNames` 拿名单，再逐个 `entryData`；每个 entry 用完就释放。
    static func entryData(_ data: Data, name: String) throws -> Data? {
        let all = try centralDirectory(data)
        guard let meta = all.first(where: { $0.name == name })
                ?? all.first(where: { $0.name.lowercased() == name.lowercased() })
        else { return nil }
        return try payload(data, meta: meta)
    }

    /// 中央目录解析（只定位，不解压）。`entries` 与按需接口共用同一套偏移规则：
    /// 只信中央目录里的 compSize / local 偏移，local header 的 size 在 data descriptor
    /// 模式下是 0，不能用来切数据。
    private static func centralDirectory(_ data: Data) throws -> [ZipEntryMeta] {
        guard data.count >= 22 else { throw ChatArchiveZipError.notZip }
        guard let eocd = findEOCD(data) else { throw ChatArchiveZipError.noCentralDirectory }

        let totalRaw = u16(data, eocd + 10)
        let cdOffsetRaw = u32(data, eocd + 16)
        // ZIP64：条目数 >65535 或目录偏移 >4GB 时，这两个 32 位字段都被写成哨兵值，
        // 真值在 ZIP64 EOCD 里。当前实现只读 32 位 —— 与其按哨兵值瞎算（以前会报
        // 「目录越界」，用户以为是文件坏了），不如明确告诉他这是 ZIP64。
        guard totalRaw != 0xFFFF, cdOffsetRaw != 0xFFFF_FFFF else {
            throw ChatArchiveZipError.zip64Unsupported
        }
        let total = Int(totalRaw)
        let cdOffset = Int(cdOffsetRaw)
        guard cdOffset <= data.count else {
            throw ChatArchiveZipError.truncated("目录越界")
        }

        var out: [ZipEntryMeta] = []
        out.reserveCapacity(total)
        var p = cdOffset
        for _ in 0..<total {
            guard p + 46 <= data.count else { throw ChatArchiveZipError.truncated("中央目录") }
            guard u32(data, p) == 0x0201_4B50 else { throw ChatArchiveZipError.noCentralDirectory }
            let method = u16(data, p + 10)
            let crc = u32(data, p + 16)
            let compSize = Int(u32(data, p + 20))
            let uncompSize = Int(u32(data, p + 24))
            let nameLen = Int(u16(data, p + 28))
            let extraLen = Int(u16(data, p + 30))
            let commentLen = Int(u16(data, p + 32))
            let localOffset = Int(u32(data, p + 42))
            guard p + 46 + nameLen <= data.count else { throw ChatArchiveZipError.truncated("条目名") }
            let nameStart = p + 46
            let name = String(
                decoding: data[(data.startIndex + nameStart)..<(data.startIndex + nameStart + nameLen)],
                as: UTF8.self)
            p += 46 + nameLen + extraLen + commentLen
            out.append(ZipEntryMeta(name: name,
                                    method: method,
                                    compressedSize: compSize,
                                    uncompressedSize: uncompSize,
                                    localOffset: localOffset,
                                    crc: crc))
        }
        return out
    }

    /// 按中央目录里记的偏移解一个 entry。
    ///
    /// 2026-12-13 加固（三处都是「真能让人以为整个导入坏了」的坑）：
    /// · 解压前卡单条上限 → 目录写坏时不申请 4GB、不闪退；
    /// · 解完比 CRC → 传输中坏掉的包不会再被当成「导入成功但内容乱的」；
    /// · 不支持的方法照旧抛错，不静默返回空数据。
    private static func payload(_ data: Data, meta: ZipEntryMeta) throws -> Data {
        let lo = meta.localOffset
        guard lo + 30 <= data.count else { throw ChatArchiveZipError.truncated("local header") }
        guard u32(data, lo) == 0x0403_4B50 else { throw ChatArchiveZipError.truncated("local 签名") }
        let lNameLen = Int(u16(data, lo + 26))
        let lExtraLen = Int(u16(data, lo + 28))
        let dataStart = lo + 30 + lNameLen + lExtraLen
        guard dataStart + meta.compressedSize <= data.count else {
            throw ChatArchiveZipError.truncated("条目数据")
        }
        let raw = Data(data[(data.startIndex + dataStart)..<(data.startIndex + dataStart + meta.compressedSize)])

        let out: Data
        switch meta.method {
        case 0:
            out = raw
        case 8:
            guard meta.uncompressedSize <= maxEntryBytes else {
                throw ChatArchiveZipError.entryTooLarge(entry: meta.name, size: meta.uncompressedSize)
            }
            out = try inflate(raw, expected: meta.uncompressedSize, name: meta.name)
        default:
            throw ChatArchiveZipError.unsupportedMethod(entry: meta.name, method: meta.method)
        }
        // store 模式的包没有「解压大小 == 记录大小」这道天然校验，CRC 是唯一的兜底。
        // crc == 0 视为写入方没填（空文件的 crc 也是 0），不拦。
        if meta.crc != 0, ZipCRC32.checksum(out) != meta.crc {
            throw ChatArchiveZipError.crcMismatch(entry: meta.name)
        }
        return out
    }

    /// deflate（raw，无 zlib 头）解压。`Compression` 的 `.zlib` 算法就是 raw deflate。
    static func inflate(_ input: Data, expected: Int, name: String) throws -> Data {
        guard expected > 0 else { return Data() }
        var out = Data(count: expected)
        let produced: Int = out.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, expected, s, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard produced == expected else { throw ChatArchiveZipError.inflateFailed(entry: name) }
        return out
    }

    /// 从尾部往前找 EOCD（注释最长 64KB）。
    private static func findEOCD(_ data: Data) -> Int? {
        let count = data.count
        guard count >= 22 else { return nil }
        let lower = max(0, count - 22 - 65535)
        var i = count - 22
        while i >= lower {
            if u32(data, i) == 0x0605_4B50 { return i }
            i -= 1
        }
        return nil
    }

    private static func u16(_ d: Data, _ offset: Int) -> UInt16 {
        let base = d.startIndex + offset
        guard offset >= 0, base + 1 < d.endIndex else { return 0 }
        return UInt16(d[base]) | (UInt16(d[base + 1]) << 8)
    }

    private static func u32(_ d: Data, _ offset: Int) -> UInt32 {
        let base = d.startIndex + offset
        guard offset >= 0, base + 3 < d.endIndex else { return 0 }
        return UInt32(d[base])
            | (UInt32(d[base + 1]) << 8)
            | (UInt32(d[base + 2]) << 16)
            | (UInt32(d[base + 3]) << 24)
    }
}

// MARK: - 顶层便捷 API

enum ChatArchiveZip {
    /// 包内文件名（三端统一，别自创）。
    enum Path {
        static let manifest = "manifest.json"
        static let chat = "chat.json"
        /// 安卓 `ChatArchive` 只认这个名字，`i` 必须是 `images/<file>` 相对路径。
        static let legacyChat = "chats.json"
        static let imageIndex = "images/index.json"
        static let personas = "personas.json"
        static let settings = "settings.json"
        static let imageDir = "images/"
    }

    /// 文件头是不是 ZIP（`PK\x03\x04`）。
    static func isZip(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b = [UInt8](data.prefix(4))
        return b[0] == 0x50 && b[1] == 0x4B && b[2] == 0x03 && b[3] == 0x04
    }

    /// 图片进包用的文件名：`<sha256(原始URL)>.img`（跨端稳定，不依赖本地缓存命名）。
    static func imageName(for url: String) -> String {
        SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined() + ".img"
    }

    /// 打包。`manifest` 由调用方给（含 convCount / msgCount / imageCount / imageMissing）。
    static func build(json: Data,
                      images: [(url: String, filename: String, data: Data)],
                      personas: Data?,
                      settings: Data?,
                      manifest: [String: Any] = [:]) -> Data {
        var writer = ZipWriter()
        let head: [String: Any] = manifest.isEmpty ? ["app": "aevis"] : manifest
        if let m = try? JSONSerialization.data(withJSONObject: head,
                                               options: [.sortedKeys, .withoutEscapingSlashes]) {
            writer.add(name: Path.manifest, data: m)
        }
        writer.add(name: Path.chat, data: json)
        writer.add(name: Path.legacyChat, data: legacyChat(from: json, images: images))

        var index: [String: String] = [:]
        for img in images { index[img.url] = img.filename }
        if let indexData = try? JSONSerialization.data(withJSONObject: index,
                                                       options: [.sortedKeys, .withoutEscapingSlashes]) {
            writer.add(name: Path.imageIndex, data: indexData)
        }
        for img in images where !img.filename.isEmpty {
            writer.add(name: Path.imageDir + img.filename, data: img.data)
        }
        if let personas { writer.add(name: Path.personas, data: personas) }
        if let settings { writer.add(name: Path.settings, data: settings) }
        return writer.finish()
    }

    /// 安卓兼容层：把 `i` 从原始 URL 改写成 `images/<file>`（安卓导入后按这个名字落地）。
    private static func legacyChat(from json: Data, images: [(url: String, filename: String, data: Data)]) -> Data {
        guard !images.isEmpty,
              var root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              var convs = root["convs"] as? [String: Any] else { return json }
        var byURL: [String: String] = [:]
        for img in images { byURL[img.url] = Path.imageDir + img.filename }
        for (pid, value) in convs {
            guard let rows = value as? [[String: Any]] else { continue }
            var fixed: [[String: Any]] = []
            fixed.reserveCapacity(rows.count)
            for original in rows {
                var row = original
                if let i = row["i"] as? String, let rel = byURL[i] { row["i"] = rel }
                fixed.append(row)
            }
            convs[pid] = fixed
        }
        root["convs"] = convs
        return (try? JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes])) ?? json
    }

    struct Package {
        var manifest: [String: Any]?
        var chat: Data?
        var images: [(filename: String, data: Data)]
        var imageIndex: [String: String]
        var personas: Data?
        var settings: Data?
    }

    static func unpack(_ data: Data) throws -> Package {
        let entries = try ZipReader.entries(data)
        var pkg = Package(manifest: nil, chat: nil, images: [], imageIndex: [:], personas: nil, settings: nil)
        // 先拿 images/index.json，再按名字归位（index 一定在 images/ 下，顺序不保证）
        for e in entries where e.name == Path.imageIndex {
            pkg.imageIndex = (try? JSONSerialization.jsonObject(with: e.data)) as? [String: String] ?? [:]
        }
        for e in entries {
            switch e.name {
            case Path.manifest:
                pkg.manifest = (try? JSONSerialization.jsonObject(with: e.data)) as? [String: Any]
            case Path.chat, Path.legacyChat:
                // chat.json 优先；只有 chats.json（安卓包）时也认，里面 `i` 是相对路径
                if e.name == Path.chat || pkg.chat == nil { pkg.chat = e.data }
            case Path.imageIndex:
                break
            case Path.personas:
                pkg.personas = e.data
            case Path.settings:
                pkg.settings = e.data
            default:
                guard e.name.hasPrefix(Path.imageDir) else { continue }
                let file = String(e.name.dropFirst(Path.imageDir.count))
                guard !file.isEmpty, !file.contains("/"), file != ".", file != ".." else {
                    throw ChatArchiveZipError.badEntryName(e.name)
                }
                pkg.images.append((filename: file, data: e.data))
            }
        }
        return pkg
    }
}
