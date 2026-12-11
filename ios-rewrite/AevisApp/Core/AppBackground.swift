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
    static let customFileName = "aevis-bg.jpg"

    /// Documents 目录下的绝对路径。
    static var customFileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent(customFileName)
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
        guard let img = UIImage(contentsOfFile: BackgroundKeys.customFileURL.path) else { return nil }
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
        .task(id: signature) { reload() }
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
    ///   - 基准值 = 0（现在默认）：`dim` 直接当**绝对强度**（0…0.6），否则乘出来永远是 0，
    ///     用户拖滑杆就没反应了 —— 这正是「默认原图、想压暗得自己调」的落点；
    /// - 深色模式封顶 0.55 —— 黑膜再厚照片就彻底看不见了。
    private var veilOpacity: Double {
        let base = min(max(intensity, 0), 0.95)
        let value: Double
        if dimOverride >= 0 {
            let userScale = min(max(dimOverride, 0), 0.6) / 0.6      // 0…1
            value = base > 0.001 ? base * userScale : userScale * 0.6
        } else {
            value = base
        }
        return scheme == .dark ? min(value, 0.55) : value
    }

    // MARK: - 图层

    /// 自定义图：按位置模式铺满，模糊直接作用在图上。
    /// `.blur` 会让边缘半透明，所以先按模糊量放大一点再裁掉，避免四周出现一圈灰边。
    private func imageLayer(_ img: UIImage) -> some View {
        GeometryReader { geo in
            imageContent(img)
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(1 + CGFloat(blurAmount) * 0.02)
                .blur(radius: CGFloat(blurAmount), opaque: true)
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
    private var gradientLayer: some View {
        let preset = Preset(rawValue: style) ?? .cream
        return LinearGradient(
            colors: preset.colors(dark: scheme == .dark),
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .blur(radius: CGFloat(blurAmount))
        .scaleEffect(1 + CGFloat(blurAmount) * 0.02)
    }

    // MARK: - 读图

    private func reload() {
        // 新键优先：按文件名拼路径（重装后路径 UUID 变化，文件名固定）
        if let img = BackgroundImageStore.image(name: imageName, revision: revision) {
            customImage = img
            return
        }

        // 兼容旧数据：绝对路径迁移到文件名
        if !legacyImagePath.isEmpty, let img = UIImage(contentsOfFile: legacyImagePath) {
            // 文件还在：搬到固定文件名，再切到新键
            if let jpg = img.jpegData(compressionQuality: 0.88) {
                try? jpg.write(to: BackgroundKeys.customFileURL, options: .atomic)
            }
            imageName = BackgroundKeys.customFileName
            legacyImagePath = ""
            BackgroundImageStore.clear()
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
