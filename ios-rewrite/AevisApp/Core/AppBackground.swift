import SwiftUI
import UIKit

/// 背景相关的 UserDefaults 键 —— **全工程只此一份**（2026-11-25）。
///
/// 之前 `ThemeSettingsView` 和 `AppBackground` 各自手写一遍字符串键，
/// 少一个字母、多一个空格就变成"写进去但没人读"，表现正是用户报的
/// 「主题里选了背景图，主界面没变」。所以键名收敛到这里，两边都引用常量。
enum BackgroundKeys {
    static let style = "aevisBgStyle"          // 预设索引 0...3
    static let blur = "aevisBgBlur"            // 模糊半径 pt（0...20）
    static let imageName = "aevisBgImageName"  // 自定义图文件名（固定 aevis-bg.jpg）
    static let legacyImagePath = "aevisBgImagePath" // 旧键（绝对路径），迁移后清掉
    static let imagePos = "aevisBgPos"         // 0 填充 / 1 居中 / 2 拉伸
    static let revision = "aevisBgRev"         // 写入计数器：换图后自增，驱动重新读盘
    static let dim = "aevisBgDim"              // 自定义图上压暗强度（保证文字可读）

    /// 自定义图的固定文件名：换图覆盖同一个文件，路径不变，重装后路径 UUID 也无关。
    ///
    /// ⚠️ 2026-12-12：**这不是唯一的名字了**。原来只存 JPEG，而 JPEG 没有 alpha 通道 ——
    /// 用户选一张带透明底的 PNG（角色立绘、贴纸图）存进来，透明区域会被填成不透明白，
    /// 于是表现成「你的背景这个不是透明底的」。现在按是否含 alpha 分流：
    /// 有透明通道存 `aevis-bg.png`（无损、保 alpha），普通照片仍存 `aevis-bg.jpg`。
    static let customFileName = "aevis-bg.jpg"
    /// 带透明通道的图存这里（PNG 无损，alpha 不丢）。
    static let customFileNamePNG = "aevis-bg.png"

    /// Documents 目录。
    static var docsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// 按文件名取绝对路径。
    static func url(for name: String) -> URL {
        docsDir.appendingPathComponent(name)
    }

    /// 兼容旧调用点：优先 PNG（新格式），没有再回落 JPG（老图）。
    static var customFileURL: URL {
        let png = url(for: customFileNamePNG)
        if FileManager.default.fileExists(atPath: png.path) { return png }
        return url(for: customFileName)
    }

    /// `UIImage` 是否带真正的透明通道（`.none*` 三种都不带）。
    static func hasAlpha(_ img: UIImage) -> Bool {
        guard let cg = img.cgImage else { return false }
        switch cg.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst: return false
        default: return true
        }
    }

    /// 落盘并返回实际文件名（写失败返回 nil）。
    ///
    /// 有 alpha → PNG；没 alpha → JPEG 0.88。写完顺手删掉另一格式的旧文件，
    /// 避免 `customFileURL` 的「优先 PNG」规则把上一次的老图读回来。
    ///
    /// - Parameter forceAlpha: 覆盖 alpha 判断。**必须由调用方传原图的判断结果**：
    ///   `UIGraphicsImageRenderer` 缩图出来的 `UIImage` 永远带 alpha（`opaque = false`），
    ///   直接问它会让每张普通照片都被存成几 MB 的 PNG。
    @discardableResult
    static func writeBackground(_ img: UIImage, forceAlpha: Bool? = nil) -> String? {
        let usePNG = forceAlpha ?? hasAlpha(img)
        let name = usePNG ? customFileNamePNG : customFileName
        let data = usePNG ? img.pngData() : img.jpegData(compressionQuality: 0.88)
        guard let data else { return nil }
        let target = url(for: name)
        do {
            try data.write(to: target, options: .atomic)
        } catch {
            return nil
        }
        // 清掉另一种格式，别让旧图凭「优先 PNG」被读回来
        let other = url(for: usePNG ? customFileName : customFileNamePNG)
        if FileManager.default.fileExists(atPath: other.path) {
            try? FileManager.default.removeItem(at: other)
        }
        return name
    }

    /// 删除自定义背景（两种格式都删）。
    static func removeBackground() {
        for n in [customFileName, customFileNamePNG] {
            let u = url(for: n)
            if FileManager.default.fileExists(atPath: u.path) {
                try? FileManager.default.removeItem(at: u)
            }
        }
    }
}

/// 已解码背景图的进程内缓存。
///
/// 为什么需要：`AppBackground()` 在主界面、商城、会员页、广场各挂了一份（fullScreenCover
/// 会盖住根视图，所以每页都得自己有一份背景）。1600px 的 JPEG 解一次约 6 MB 位图，
/// 四个页面各解一次就是 24 MB，而且每次切换都重新读盘 —— 手感是"点了背景图要等一下才变"。
/// 用 `NSCache` 按（文件名 + revision）缓存，换图时 revision 变，自动换 key。
enum BackgroundImageStore {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 4
        return c
    }()

    static func image(name: String, revision: Int) -> UIImage? {
        guard !name.isEmpty else { return nil }
        let key = "\(name)#\(revision)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let path = BackgroundKeys.url(for: name).path
        guard let img = UIImage(contentsOfFile: path) else {
            // 名字是老的 jpg、实际已经迁到 png：回落一次，别让背景凭空消失
            guard let alt = UIImage(contentsOfFile: BackgroundKeys.customFileURL.path) else { return nil }
            cache.setObject(alt, forKey: key)
            return alt
        }
        cache.setObject(img, forKey: key)
        return img
    }

    /// 换图/重置后清空，避免旧图靠 revision 撞 key 留下残影。
    static func clear() {
        cache.removeAllObjects()
    }
}

/// 可自定义背景：预设渐变（奶油 / 柔紫 / 海盐 / 深空）或用户自选的相册图片。
///
/// 存储键见 `BackgroundKeys`（`ThemeSettingsView` 写入，这里只读）。
///
/// 2026-11-25 修「选了背景图但不生效」，三个原因一起修掉：
/// 1. **权限**：`PhotosPicker(photoLibrary: .shared())` 需要 `NSPhotoLibraryUsageDescription`，
///    Info.plist 里原先没有这个键 → 相册根本弹不出来，图从来没写进沙盒（已在 Info.plist 补上）；
/// 2. **全局**：背景原先只在 `MainTabView` 挂了一份，登录页没有；现在根视图
///    （`AevisApp.root`）就垫了一层，登录前/登录后/所有 fullScreenCover 都是同一张；
/// 3. **刷新**：原来靠 `.onAppear` + 两个 `onChange` 三处触发，同一次写入里
///    `imageName` 和 `revision` 同时变，SwiftUI 可能只跑一次、读到的是旧状态。
///    现在统一成 `.task(id: signature)` —— 签名变了必然重新读盘，只触发一次。
struct AppBackground: View {
    /// 页面级薄膜强度（2026-11-25 定妆，2026-12-11 两次调薄后**归零**）。
    ///
    /// 用户的原话：「透透的一张图就相当于原图」—— 所以默认 `AEGlass.veil*` 全是 0：
    /// 背景就是他选的那张照片本身，不盖白膜、不模糊、不压暗。可读性由卡片 / 气泡
    /// 自己的半透明底承担，不靠给背景盖膜。
    /// 想压暗得用户自己去主题页拖「压暗」（`aevisBgDim`），默认 `-1` = 不压。
    ///
    /// 层级（严格从底到顶）：预设渐变 → 自定义照片 → 薄膜（用户调了才有） → 页面内容。
    /// 照片上的模糊**只**来自 `BackgroundKeys.blur`（0…20，默认 0 = 不模糊）。
    var intensity: Double = AEGlass.veilDefault

    @AppStorage(BackgroundKeys.style) private var style: Int = 0
    @AppStorage(BackgroundKeys.blur) private var blurAmount: Double = 0
    @AppStorage(BackgroundKeys.imageName) private var imageName = ""
    @AppStorage(BackgroundKeys.legacyImagePath) private var legacyImagePath = ""
    @AppStorage(BackgroundKeys.imagePos) private var imagePos = 0
    @AppStorage(BackgroundKeys.revision) private var revision = 0
    @AppStorage(BackgroundKeys.dim) private var dimOverride: Double = -1
    @Environment(\.colorScheme) private var scheme

    /// 已解码的自定义图（nil = 没有自定义图 / 文件丢失 → 回落预设渐变）
    @State private var customImage: UIImage?

    /// 读盘签名：文件名或版本号任一变化都算"换了张图"。
    private var signature: String { "\(imageName)#\(revision)" }

    private enum Preset: Int, CaseIterable {
        case cream = 0, lilac, seaSalt, deepSpace

        /// 按深浅模式返回渐变色组。
        func colors(dark: Bool) -> [Color] {
            switch (self, dark) {
            case (.cream, false):     return [Color.hex(0xFFF8EC), Color.hex(0xFFF1DC)]
            case (.cream, true):      return [Color.hex(0x1E1B24), Color.hex(0x272230)]
            case (.lilac, false):     return [Color.hex(0xF3EEFF), Color.hex(0xE7DEFF)]
            case (.lilac, true):      return [Color.hex(0x241E33), Color.hex(0x2E2642)]
            case (.seaSalt, false):   return [Color.hex(0xEAF4F4), Color.hex(0xDCEDEF)]
            case (.seaSalt, true):    return [Color.hex(0x18282B), Color.hex(0x1F3236)]
            case (.deepSpace, false): return [Color.hex(0xD9DCE6), Color.hex(0xC2C7D4)]
            case (.deepSpace, true):  return [Color.hex(0x101218), Color.hex(0x191C26)]
            }
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // 底层永远是预设渐变：自定义图读不到时自然回落，不会露出纯黑/透明底
            gradientLayer

            if let img = customImage {
                imageLayer(img)
                // 薄膜（深色模式换黑膜）：**默认不渲染**。
                //
                // 2026-12-11：这里原来还硬编码了一层系统重度模糊材质
                // （`Rectangle().fill(...)` 填一个系统材质，不论用户把模糊设成多少都会盖上去），
                // 它把整张照片糊成一片灰 —— 用户原话「我都没有开模糊，它应该是比较透透的一张图，
                // 结果跟模糊了一样」。已删除：模糊**只**允许由 `blurAmount` 驱动（见 `imageLayer`
                // 里的 `.blur`）。
                // 薄膜同理归零（`AEGlass.veil* = 0`）：`Color.white.opacity(0)` 虽然看不见，
                // 仍会多一层合成、个别机型上还有轻微色偏 —— 所以 0 就干脆不画，原图直出。
                // 只有用户自己去主题页拖了「压暗」（`aevisBgDim`）才会出现这层膜。
                if veilOpacity > 0.001 { veilColor }
            } else {
                // 顶部一点柔光，层次靠材质不靠边框
                RadialGradient(
                    gradient: Gradient(colors: [AE.brandLilac.opacity(0.35), Color.clear]),
                    center: .top, startRadius: 0, endRadius: 320
                )
                .frame(height: 360)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        // 统一成一个触发点：签名变了才重新读盘（只跑一次，不会三处抢）
        //
        // 2026-12-12：读盘 + 解码挪到后台线程。`UIImage(contentsOfFile:)` 是**惰性解码**，
        // 真正的解压发生在第一次绘制时（主线程），1600px 的图那一下就是用户说的「会卡一下」。
        // 现在在 detached task 里解一遍再回主线程赋值，首帧不再掉。
        .task(id: signature) { await reloadAsync() }
    }

    /// 后台解码版本（`reload()` 的异步外壳）。
    private func reloadAsync() async {
        let name = imageName
        let rev = revision
        let legacy = legacyImagePath
        if !name.isEmpty {
            let hit = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                let img = BackgroundImageStore.image(name: name, revision: rev)
                // 强制解压成位图，把解码开销留在后台线程
                return img?.preparingForDisplay() ?? img
            }.value
            if let hit {
                customImage = hit
                return
            }
        }
        if !legacy.isEmpty {
            reload()          // 迁移分支留在主线程（只跑一次，写完就结束）
            return
        }
        customImage = nil
    }

    /// 覆盖在照片上的那层膜：浅色用白、深色用黑。
    private var veilColor: Color {
        scheme == .dark
            ? Color.black.opacity(veilOpacity)
            : Color.white.opacity(veilOpacity)
    }

    /// 膜的强度。
    /// - 基准值来自 `intensity`（`AEGlass.veil*`，2026-12-11 起**全部为 0** = 原图直出，不盖膜）；
    /// - 用户在主题页手动设的 `aevisBgDim`（0…0.6，默认 -1 = 自动）仍要能压暗：
    ///   - 基准值 > 0 的老语义：`dim` 的 0…0.6 当倍率乘上去（保持原有手感）；
    ///   - 基准值 = 0（现在默认）：`dim` 直接当**绝对强度**，否则乘出来永远是 0，
    ///     用户拖滑杆就没反应了 —— 这正是「默认原图、想压暗得自己调」的落点；
    /// - 深色模式封顶 0.55 —— 黑膜再厚照片就彻底看不见了。
    /// - 深色模式下限 **0.22**（2026-12-12 暗色修复的遗留；原为 0.28）：基准全为 0 + 默认不压暗时，
    ///   用户换成亮照片后卡面上的 `textPrimary` 实测只有 **1.24:1**（白字完全看不见）。
    ///   兜底 ≠ 关掉用户的调节：`aevisBgDim` 拖得更大就取更大的值（上限 0.45），
    ///   浅色模式这条下限不生效，一个像素都不变。
    ///
    /// ⚠️ 2026-12-12 第三次修（用户：「主页直接连背景都那个都被你弄了」/「比较透透的一张图」）：
    /// 滑杆上限从 **0.60 收到 0.28**。0.6 的白膜（深色 0.6 黑膜）压在照片上就是「一片灰糊」——
    /// 图还在，但只剩一团明暗，用户读成「背景被弄没了」。0.28 是「能压住花底、又不会把照片压成灰」
    /// 的量级（用户此前的可接受值是 0 = 原图，这里取一个明显小于 0.6 的折中）。
    /// 用户把滑杆拖满也只到 0.28，**默认（-1）依旧是 0 = 原图直出、一个像素不改**。
    private var veilOpacity: Double {
        let base = min(max(intensity, 0), 0.95)
        let cap: Double = 0.28
        let value: Double
        if dimOverride >= 0 {
            let userScale = min(max(dimOverride, 0), 0.6) / 0.6      // 0…1
            value = base > 0.001 ? min(base * userScale, cap) : userScale * cap
        } else {
            value = min(base, cap)
        }
        guard scheme == .dark else { return value }
        let floor: Double = 0.22
        return min(max(value, floor), 0.45)
    }

    // MARK: - 图层

    /// 用户实际设置的模糊半径（pt）。非法值 / 旧版本残留一律夹到 0…20：
    /// 之前有用户库里留着老版本写进去的大数值，表现就是「我根本没开模糊，图却糊成一片灰」。
    private var blurRadius: CGFloat {
        let v = blurAmount.isFinite ? blurAmount : 0
        return CGFloat(min(max(v, 0), 20))
    }

    /// 自定义图：按位置模式铺满，模糊直接作用在图上。
    /// `.blur` 会让边缘半透明，所以先按模糊量放大一点再裁掉，避免四周出现一圈灰边。
    ///
    /// 2026-12-12：`blurRadius == 0`（默认）时**完全不加模糊、也不放大**，
    /// 就是用户选的那张原图 —— 用户原话「我都没有开模糊，它应该是比较透透的一张图」。
    private func imageLayer(_ img: UIImage) -> some View {
        GeometryReader { geo in
            Group {
                if blurRadius < 0.05 {
                    imageContent(img)
                } else {
                    imageContent(img)
                        .scaleEffect(1 + blurRadius * 0.02)
                        .blur(radius: blurRadius, opaque: true)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    @ViewBuilder
    private func imageContent(_ img: UIImage) -> some View {
        switch imagePos {
        case 1:
            Image(uiImage: img).resizable().scaledToFit()
        case 2:
            Image(uiImage: img).resizable()
        default:
            Image(uiImage: img).resizable().scaledToFill()
        }
    }

    /// 预设渐变（原逻辑不变，模糊仍整层生效）。
    /// 先模糊再放大一点，把模糊产生的透明边缘推到屏幕外，避免四周出现一圈暗角。
    /// 2026-12-12：`blurRadius == 0` 时不进模糊分支（渐变本来就没有细节，省一次离屏渲染）。
    private var gradientLayer: some View {
        let preset = Preset(rawValue: style) ?? .cream
        let base = LinearGradient(
            colors: preset.colors(dark: scheme == .dark),
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        return Group {
            if blurRadius < 0.05 {
                base
            } else {
                base
                    .blur(radius: blurRadius)
                    .scaleEffect(1 + blurRadius * 0.02)
            }
        }
    }

    // MARK: - 读图

    private func reload() {
        // 新键优先：按文件名拼路径（重装后路径 UUID 变化，文件名固定）
        if let img = BackgroundImageStore.image(name: imageName, revision: revision) {
            customImage = img
            return
        }

        // 兼容旧数据：绝对路径迁移到固定文件名
        // 2026-12-12：迁移也走 `writeBackground`（按 alpha 选 PNG/JPG），
        // 否则带透明底的老用户一辈子都是被压成 JPEG 的白底图。
        if !legacyImagePath.isEmpty, let img = UIImage(contentsOfFile: legacyImagePath) {
            BackgroundImageStore.clear()
            if let saved = BackgroundKeys.writeBackground(img) {
                imageName = saved
            }
            legacyImagePath = ""
            revision += 1          // 触发下一轮 task(id:) 用新 key 重新读
            customImage = img
            return
        }

        // imageName 有值但文件没了（用户清过缓存 / 重装）：清掉键，回落预设，避免一直白底
        if !imageName.isEmpty {
            imageName = ""
        }
        customImage = nil
    }
}

/// 全局背景宿主（2026-11-25）：把背景和内容分两层，保证**任何页面**都透出同一张图。
///
/// 用法（`AevisApp.root` 最外层）：`AppBackgroundHost { 真正的页面 }`
/// 内容层不加任何底色，页内卡片一律用 `glassCard` 之类的半透明材质。
///
/// 页面级白膜强度靠 `PreferenceKey` 往上冒（页面写 `.appBackgroundIntensity(0.60)`），
/// 这样背景不用知道当前是哪一页，也不会把页面结构耦合进来。
struct AppBackgroundHost<Content: View>: View {
    @State private var intensity: Double = AEGlass.veilDefault
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            AppBackground(intensity: intensity)
            content()
        }
        .onPreferenceChange(BackgroundIntensityKey.self) { value in
            // 防御：页面传了非法值不要炸，夹到合法区间并回落默认
            let clamped = value.isFinite ? min(max(value, 0), 0.95) : AEGlass.veilDefault
            if abs(clamped - intensity) > 0.001 { intensity = clamped }
        }
    }
}

/// 页面 → 背景的白膜强度传递通道。默认 `AEGlass.veilDefault`。
private struct BackgroundIntensityKey: PreferenceKey {
    static var defaultValue: Double = AEGlass.veilDefault
    static func reduce(value: inout Double, nextValue: () -> Double) {
        value = nextValue()
    }
}

extension View {
    /// 告诉全局背景「这一页该压多重」：首页 `AEGlass.veilHome`、聊天页 `AEGlass.veilChat`。
    func appBackgroundIntensity(_ value: Double) -> some View {
        preference(key: BackgroundIntensityKey.self, value: value)
    }
}

/// 聊天页背景（2026-12-11 收敛）。
///
/// 历史：这里曾有一套「聊天背景单独设置」的独立背景（一个独立开关 + 一个预设索引），
/// 打开后聊天页不再用全局那张图 —— 用户的原话是
/// 「背景它是不止的，就是主页聊天设置背景它也是一样更改的」，即**主页和聊天页必须是同一张**。
/// 现在固定返回同一套 `AppBackground`，读的仍然是 `BackgroundKeys`
/// （同一张图、同一个 blur、同一个 dim），只是膜更薄（`AEGlass.veilChat`）。
/// 两个独立键及其设置 UI 已于 2026-12-11 一并删除，全工程 0 处引用。
struct ChatBackground: View {
    var body: some View {
        AppBackground(intensity: AEGlass.veilChat)
    }
}

extension View {
    /// 给 push 进来的二级页铺同一张全局背景（2026-12-12）。
    ///
    /// `NavigationStack` 的 destination 会被系统套一层**不透明**的宿主背景，
    /// 根视图 `AppBackgroundHost` 那张图透不上来 —— 表现就是用户说的
    /// 「点工具它的背景是没有的，点商城这些它是有背景的」（商城自己写了一份
    /// `.background(AppBackground())`，工具页没写）。所以每个 push 页要自己垫一份。
    /// 图片走 `BackgroundImageStore` 的进程内缓存，不会重复解码。
    func appBackground() -> some View {
        background(AppBackground())
    }
}
