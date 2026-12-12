import SwiftUI

// MARK: - 小狗矢量图标（DogIcon / DogIconView）
//
// 参照品牌 logo `aevis-miniprogram/assets/logo-correct.png` 的垂耳狗重画：
// 两只垂耳 + 圆角方脸 + 闭眼笑 + 小鼻子 + 腮红。全部用 SwiftUI `Path` / `Canvas` 画，
// 不依赖任何图片资源（App 体积不涨，任意尺寸放大都不糊）。
//
// 统一口径（改这里之前先跟设计对齐）：
// - 画布按 96×96 写（等价 SVG viewBox），绘制时统一乘 `size / 96`；
// - 描边 #2B3345、线宽 4.2、端点/转角都 `.round`，默认不填充（除指定的实心件）；
// - 腮红 #F6B8C4；点缀色只有墨紫 #7C6BD6 / 藕粉 #E7A6C4 / 薄荷 #9FD8CE；皇冠 #F5C86B。
//
// 明暗两套（2026-12-12 深色返工，用户反馈「白脸黑窟窿像戴头套」）：
// - 浅色：白脸 + 墨蓝描边 #2B3345（品牌 logo 原样）；
// - 深色：**亮描边 + 暗脸** —— 描边 #E9ECF5，脸只叠 10% 白（别填纯白！），
//   五官跟描边同色，腮红 55%，点缀色提亮一档，皇冠 90%。
//   对比度（卡片 #1E2028 底）：描边 13.7:1、脸 1.35:1、五官 vs 脸 10.2:1。
//
// ⚠️ 安卓 `ui/DogIcons.kt` 用的是同一套坐标，改动请两边同步（否则两端图标会走形）。
// ⚠️ 九个图标共用同一张狗脸（`DogPainter.face(...)`），别在单个图标里复制一份。

/// 图标种类：与主页宫格 / 账户页入口一一对应。
enum DogIcon: String, CaseIterable {
    case music           // 音乐：耳机
    case emoji           // 表情包：吐舌 + 星
    case plaza           // 人设广场：三颗星
    case shop            // 商城：购物袋
    case member          // 会员：皇冠
    case tools           // 工具：扳手
    case qq              // QQ：对话气泡里的小狗
    case importDeepSeek  // 导入 DeepSeek：下箭头
    case invite          // 邀请：信封
    case avatar          // 头像占位：渐变圆底
}

/// 用法：`DogIconView(icon: .music)`，默认 26pt；宫格/列表里改 `size` 即可。
/// 明暗两套色走 `DogInk` 里的 `Color.adaptive`，这里读 `colorScheme` 只为
/// `avatar` 那张渐变（Gradient 不吃动态色，必须显式分支）。
struct DogIconView: View {
    let icon: DogIcon
    var size: CGFloat = 26

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height) / DogMetrics.canvas
            DogPainter.paint(icon, into: &ctx, s: s, dark: scheme == .dark)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 常量

private enum DogMetrics {
    /// 设计画布边长（相当于 SVG viewBox 的 96）
    static let canvas: CGFloat = 96
    /// 统一描边线宽（96 画布下）
    static let lineWidth: CGFloat = 4.2
    /// 狗脸缩放/旋转的中心点
    static let faceCenter = CGPoint(x: 48, y: 48)
}

/// 调色板（2026-12-12 深色返工）：**深色靠「亮描边 + 暗脸」出层次，绝不填死白**。
/// 浅色是「白脸 + 墨蓝描边」；深色是「10% 白叠在卡片上 + 浅雾白描边」。
/// 之前深色填纯白 + 五官纯黑，在深色卡片上像白色头套戴黑面具（用户原话「吓人」），已修。
private enum DogInk {
    /// 描边：浅色深墨靛 #2B3345；深色浅雾白 #E9ECF5（不要纯白 #FFFFFF，纯白会刺眼）
    static let stroke = Color.adaptive(dark: Color.hex(0xE9ECF5), light: Color.hex(0x2B3345))
    /// 狗脸 / 气泡 / 袋子 / 信封底色：浅色纯白（logo 就是白脸）；
    /// 深色只叠 10% 白，透出底下的深色块面（对比度 1.35:1，能看出块面又不抢描边）
    static let face = Color.adaptive(dark: Color.white.opacity(0.10), light: .white)
    /// 腮红：深色降到 55%，降饱和不发光
    static let blush = Color.adaptive(dark: Color.hex(0xF6B8C4, alpha: 0.55), light: Color.hex(0xF6B8C4))
    /// 点缀色：深色整体提亮一档（只用这三个）
    static let purple = Color.adaptive(dark: Color.hex(0xA99BF0), light: Color.hex(0x7C6BD6))
    static let rose = Color.adaptive(dark: Color.hex(0xF0B6D0), light: Color.hex(0xE7A6C4))
    static let mint = Color.adaptive(dark: Color.hex(0x8FE0D2), light: Color.hex(0x9FD8CE))
    /// 皇冠：深色 90% 不抢镜
    static let crown = Color.adaptive(dark: Color.hex(0xF5C86B, alpha: 0.9), light: Color.hex(0xF5C86B))
}

// MARK: - 狗脸（九个图标共用的公共部分）

/// 一张狗脸拆成几组子路径：笔画粗细一样，但填充/描边方式不同，所以要分开存。
private struct DogFaceShape {
    var ears = Path()   // 垂耳：只描边（在头后面）
    var head = Path()   // 头：圆角矩形，白底 + 描边
    var eyes = Path()   // 闭眼笑：两条小弧
    var nose = Path()   // 鼻：小椭圆，实心
    var mouth = Path()  // 嘴：人中一竖 + 两道嘴角
    var blush = Path()  // 腮红：两个扁椭圆，实心
    var tongue = Path() // 吐舌表情才有的实心舌头（为空则不画）

    /// 整体位移 / 缩放（qq 缩在气泡里、avatar 缩在圆里都要用）
    func mapped(_ t: CGAffineTransform) -> DogFaceShape {
        DogFaceShape(ears: ears.applying(t),
                     head: head.applying(t),
                     eyes: eyes.applying(t),
                     nose: nose.applying(t),
                     mouth: mouth.applying(t),
                     blush: blush.applying(t),
                     tongue: tongue.applying(t))
    }
}

// MARK: - 绘制

private enum DogPainter {

    // MARK: 入口

    static func paint(_ icon: DogIcon, into ctx: inout GraphicsContext, s: CGFloat, dark: Bool = false) {
        switch icon {
        case .music:
            drawFace(&ctx, face(), s: s)
            // 耳机：跨过头顶的一道弧（墨紫）+ 两端实心耳罩
            var band = Path()
            band.move(to: P(30, 32))
            band.addQuadCurve(to: P(66, 32), control: P(48, 21))
            stroke(&ctx, band, s: s, color: DogInk.purple)
            fill(&ctx, Path(ellipseIn: R(24.6, 26.6, 10.8, 10.8)), s: s, color: DogInk.purple)
            fill(&ctx, Path(ellipseIn: R(60.6, 26.6, 10.8, 10.8)), s: s, color: DogInk.purple)

        case .emoji:
            // 嘴换成吐舌，右上角一颗星
            drawFace(&ctx, face(tongue: true), s: s)
            fill(&ctx, star(at: CGPoint(x: 78, y: 14), k: 0.8), s: s, color: DogInk.purple)

        case .plaza:
            drawFace(&ctx, face(), s: s)
            fill(&ctx, star(at: CGPoint(x: 13, y: 14), k: 0.8), s: s, color: DogInk.purple)
            fill(&ctx, star(at: CGPoint(x: 82, y: 15), k: 0.62), s: s, color: DogInk.rose)
            fill(&ctx, star(at: CGPoint(x: 83, y: 79), k: 0.7), s: s, color: DogInk.mint)

        case .shop:
            drawFace(&ctx, face(), s: s)
            // 右下购物袋：白底 + 墨紫提手（画在脸上面，像挂在右下角）
            var bag = Path()
            bag.move(to: P(60, 62))
            bag.addLine(to: P(86, 62))
            bag.addLine(to: P(83, 84))
            bag.addLine(to: P(63, 84))
            bag.closeSubpath()
            fill(&ctx, bag, s: s, color: DogInk.face)
            stroke(&ctx, bag, s: s)
            var handle = Path()
            handle.move(to: P(67, 62))
            handle.addLine(to: P(67, 58))
            handle.addCurve(to: P(79, 58), control1: P(67, 50), control2: P(79, 50))
            handle.addLine(to: P(79, 62))
            stroke(&ctx, handle, s: s, color: DogInk.purple)

        case .member:
            // 皇冠要露出来，脸整体往下挪一点（头 31..67、眼睛 48、鼻 55、腮红 56）
            drawFace(&ctx, face(headY: 31, headH: 36, eyeY: 48, noseY: 55, blushY: 56), s: s)
            var crown = Path()
            crown.move(to: P(32, 26))
            crown.addLine(to: P(38, 34))
            crown.addLine(to: P(48, 23))
            crown.addLine(to: P(58, 34))
            crown.addLine(to: P(64, 26))
            crown.addLine(to: P(62, 38))
            crown.addLine(to: P(34, 38))
            crown.closeSubpath()
            fill(&ctx, crown, s: s, color: DogInk.crown)

        case .tools:
            drawFace(&ctx, face(), s: s)
            // 右下扳手：薄荷扳手头 + 一道墨色柄
            // 2026-12-12 调整：原 `M66 70a9 9 0 1012-12l-7 7-5 5z` 的 r=9 相对弦长 16.97 太大，
            // 主弧接近 340°，26pt 下糊成一个薄荷圆点。现改成 r=6.5、扳手头圆心 (64,68)：
            // 即把原图绕头心 (74.12,66.12) 缩 0.7222（=6.5/9）再挪到 (64,68)，整体避开右耳。
            // 坐标与 Android `ui/DogIcons.kt` 逐位一致，改请两边同步。
            var wrench = Path()
            wrench.move(to: P(58.14, 70.8))                    // 弧起点：头心左下方
            wrench.addPath(arc(from: P(58.14, 70.8), to: P(66.8, 62.14),
                               r: 6.5, largeArc: true, sweep: false))
            wrench.addLine(to: P(61.5, 67.5))                  // 缺口 V（原 l-7 7 缩放后）
            wrench.addLine(to: P(58.14, 70.8))
            wrench.closeSubpath()
            fill(&ctx, wrench, s: s, color: DogInk.mint)
            var shaft = Path()
            shaft.move(to: P(52.3, 76.6))                      // 柄：从头心往左下
            shaft.addLine(to: P(58.14, 70.8))
            stroke(&ctx, shaft, s: s, width: 5)

        case .qq:
            // 白色对话气泡（描边 + 底），小狗缩到 0.72 坐在中间
            var bubble = Path()
            bubble.move(to: P(18, 26))
            bubble.addLine(to: P(78, 26))
            bubble.addPath(arc(from: P(78, 26), to: P(86, 34), r: 8, largeArc: false, sweep: true))
            bubble.addLine(to: P(86, 62))
            bubble.addPath(arc(from: P(86, 62), to: P(78, 70), r: 8, largeArc: false, sweep: true))
            bubble.addLine(to: P(44, 70))
            bubble.addLine(to: P(30, 82))
            bubble.addLine(to: P(30, 70))
            bubble.addLine(to: P(18, 70))
            bubble.addPath(arc(from: P(18, 70), to: P(10, 62), r: 8, largeArc: false, sweep: true))
            bubble.addLine(to: P(10, 34))
            bubble.addPath(arc(from: P(10, 34), to: P(18, 26), r: 8, largeArc: false, sweep: true))
            bubble.closeSubpath()
            fill(&ctx, bubble, s: s, color: DogInk.face)
            stroke(&ctx, bubble, s: s)
            drawFace(&ctx, face(), s: s, k: 0.72)

        case .importDeepSeek:
            drawFace(&ctx, face(), s: s)
            // 脸下方一支墨紫下箭头
            var arrow = Path()
            arrow.move(to: P(48, 68))
            arrow.addLine(to: P(48, 84))
            stroke(&ctx, arrow, s: s, color: DogInk.purple)
            var head = Path()
            head.move(to: P(41, 78))
            head.addLine(to: P(48, 85))
            head.addLine(to: P(55, 78))
            stroke(&ctx, head, s: s, color: DogInk.purple)

        case .invite:
            drawFace(&ctx, face(), s: s)
            // 脸下方信封：白底 + 墨紫折线
            // 2026-12-12：顶边 62 → 64（封口三角同步 +2），把嘴下沿让开 ——
            // 原来信封上边压住嘴 1~2px，小尺寸下读成「下巴被啃了一块」，宁可留白。
            let envelope = Path(roundedRect: R(24, 64, 48, 26), cornerRadius: 6)
            fill(&ctx, envelope, s: s, color: DogInk.face)
            stroke(&ctx, envelope, s: s)
            var flap = Path()
            flap.move(to: P(24, 68))
            flap.addLine(to: P(48, 83))
            flap.addLine(to: P(72, 68))
            stroke(&ctx, flap, s: s, color: DogInk.purple)

        case .avatar:
            // 头像占位：圆底渐变 + 等比缩小的狗脸
            // 浅色：丁香 → 藕粉 → 暖白（品牌原值）；深色：深紫 → 深藕（不能再用浅色渐变，太亮）
            let circle = Path(ellipseIn: R(6, 6, 84, 84))
            let stops: [Color] = dark
                ? [Color.hex(0x2A2438), Color.hex(0x3A2C3E)]
                : [Color.hex(0xEFE6FF), Color.hex(0xFBE8F1), Color.hex(0xFFF2E6)]
            let gradient = Gradient(colors: stops)
            ctx.fill(circle.applying(T(s)),
                     with: .linearGradient(gradient,
                                           startPoint: CGPoint(x: 6 * s, y: 6 * s),
                                           endPoint: CGPoint(x: 90 * s, y: 90 * s)))
            // 狗脸跟其它图标同一套规范：深色 = 10% 白叠在渐变上 + 浅雾白描边
            drawFace(&ctx, face(), s: s, k: 0.86)
        }
    }

    // MARK: 公共狗脸

    /// 96 画布下的狗脸。默认尺寸就是品牌口径；`member` 传自己的头/五官高度。
    /// - Parameters:
    ///   - dy: 整体上下位移（一般用不到，留给以后微调）
    ///   - tongue: 表情包那颗换成吐舌
    private static func face(shiftY dy: CGFloat = 0,
                             headY: CGFloat = 29,
                             headH: CGFloat = 38,
                             eyeY: CGFloat = 47,
                             noseY: CGFloat = 54,
                             blushY: CGFloat = 55,
                             tongue: Bool = false) -> DogFaceShape {
        var f = DogFaceShape()

        // 左耳（垂耳）：M30 35c-8 2-14 10-14 20v5c0 5 4 8 8 7
        f.ears.move(to: P(30, 35))
        f.ears.addCurve(to: P(16, 55), control1: P(22, 37), control2: P(16, 45))
        f.ears.addLine(to: P(16, 60))
        f.ears.addCurve(to: P(24, 67), control1: P(16, 65), control2: P(20, 68))
        // 右耳（镜像）：M66 35c8 2 14 10 14 20v5c0 5-4 8-8 7
        f.ears.move(to: P(66, 35))
        f.ears.addCurve(to: P(80, 55), control1: P(74, 37), control2: P(80, 45))
        f.ears.addLine(to: P(80, 60))
        f.ears.addCurve(to: P(72, 67), control1: P(80, 65), control2: P(76, 68))

        // 头：圆角矩形 26,29,44,38 r14
        f.head = Path(roundedRect: R(26, headY, 44, headH), cornerRadius: 14)

        // 闭眼笑：M37 47q3.6-5 7.2 0 / M52 47q3.6-5 7.2 0
        f.eyes.move(to: P(37, eyeY))
        f.eyes.addQuadCurve(to: P(44.2, eyeY), control: P(40.6, eyeY - 5))
        f.eyes.move(to: P(52, eyeY))
        f.eyes.addQuadCurve(to: P(59.2, eyeY), control: P(55.6, eyeY - 5))

        // 鼻：椭圆 cx48 cy54 rx3 ry3.6（实心）
        f.nose = Path(ellipseIn: R(45, noseY - 3.6, 6, 7.2))

        // 嘴：人中一竖 + 两道嘴角
        let m = noseY + 6.6
        f.mouth.move(to: P(48, noseY + 4))
        f.mouth.addLine(to: P(48, m))
        if tongue {
            // 表情包：M42 60q6 7 12 0，填腮红
            var t = Path()
            t.move(to: P(42, m - 0.6))
            t.addQuadCurve(to: P(54, m - 0.6), control: P(48, m + 6.4))
            t.closeSubpath()
            f.tongue = t
        } else {
            f.mouth.move(to: P(48, m))
            f.mouth.addQuadCurve(to: P(41.6, m - 0.4), control: P(44, m + 3.4))
            f.mouth.move(to: P(48, m))
            f.mouth.addQuadCurve(to: P(54.4, m - 0.4), control: P(52, m + 3.4))
        }

        // 腮红：cx31 / cx65，cy55，rx4.4 ry2.9（实心）
        f.blush = Path(ellipseIn: R(26.6, blushY - 2.9, 8.8, 5.8))
        f.blush.addPath(Path(ellipseIn: R(60.6, blushY - 2.9, 8.8, 5.8)))

        return dy == 0 ? f : f.mapped(CGAffineTransform(translationX: 0, y: dy))
    }

    /// 画一张狗脸。顺序：耳朵（在头后面）→ 头底+头描边 → 腮红 → 鼻 → 眼 → 舌 → 嘴。
    /// - Parameters:
    ///   - k: 整脸等比缩放（qq 0.72、avatar 0.86），以 `DogMetrics.faceCenter` 为心
    private static func drawFace(_ ctx: inout GraphicsContext,
                                 _ f: DogFaceShape,
                                 s: CGFloat,
                                 k: CGFloat = 1,
                                 fill fillColor: Color = DogInk.face,
                                 ink: Color = DogInk.stroke) {
        // 耳朵先画，头的白底会把耳根盖住，视觉上才是「耳朵在头后面」
        stroke(&ctx, f.ears, s: s, k: k, color: ink)
        ctx.fill(f.head.applying(T(s, k: k)), with: .color(fillColor))
        stroke(&ctx, f.head, s: s, k: k, color: ink)
        ctx.fill(f.blush.applying(T(s, k: k)), with: .color(DogInk.blush))
        ctx.fill(f.nose.applying(T(s, k: k)), with: .color(ink))
        stroke(&ctx, f.eyes, s: s, k: k, color: ink)
        if !f.tongue.isEmpty {
            // 舌头是「实心件」：只填腮红不描边（描边会把这个 12×3.5 的小舌头顶成一坨墨）
            ctx.fill(f.tongue.applying(T(s, k: k)), with: .color(DogInk.blush))
        }
        stroke(&ctx, f.mouth, s: s, k: k, color: ink)
    }

    // MARK: 小工具

    /// 96 画布坐标 → 点
    private static func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x, y: y)
    }

    /// 96 画布坐标 → 矩形
    private static func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    /// 96 画布 → 实际像素：整体乘 `s`，再按 `k` 以脸中心缩放
    private static func T(_ s: CGFloat, k: CGFloat = 1) -> CGAffineTransform {
        let c = DogMetrics.faceCenter
        return CGAffineTransform(translationX: s * (1 - k) * c.x, y: s * (1 - k) * c.y)
            .scaledBy(x: s * k, y: s * k)
    }

    private static func stroke(_ ctx: inout GraphicsContext,
                              _ p: Path,
                              s: CGFloat,
                              k: CGFloat = 1,
                              width: CGFloat = DogMetrics.lineWidth,
                              color: Color = DogInk.stroke) {
        ctx.stroke(p.applying(T(s, k: k)),
                   with: .color(color),
                   style: StrokeStyle(lineWidth: width * s * k, lineCap: .round, lineJoin: .round))
    }

    private static func fill(_ ctx: inout GraphicsContext,
                             _ p: Path,
                             s: CGFloat,
                             k: CGFloat = 1,
                             color: Color) {
        ctx.fill(p.applying(T(s, k: k)), with: .color(color))
    }

    /// 四角星（点缀用），基准路径直径约 18，中心在 (14, 29)。
    /// 原写法：`M14 20l3 6 6 3-6 3-3 6-3-6-6-3 6-3z`
    private static func star(at target: CGPoint, k: CGFloat) -> Path {
        var p = Path()
        p.move(to: P(14, 20))
        p.addLine(to: P(17, 26))
        p.addLine(to: P(23, 29))
        p.addLine(to: P(17, 32))
        p.addLine(to: P(14, 38))
        p.addLine(to: P(11, 32))
        p.addLine(to: P(5, 29))
        p.addLine(to: P(11, 26))
        p.closeSubpath()
        // 把基准中心 (14,29) 搬到 target
        let t = CGAffineTransform(translationX: target.x - 14 * k, y: target.y - 29 * k)
            .scaledBy(x: k, y: k)
        return p.applying(t)
    }

    /// SVG 的 `A/a`（椭圆弧）→ 折线 Path。
    /// 为什么手写：SwiftUI `Path.addArc` 的 `clockwise` 在 y 轴向下时方向反直觉，
    /// 直接按 SVG 的 largeArc / sweep 语义算（规范 F.6.5），才能和设计稿、安卓 `Canvas` 完全对齐。
    private static func arc(from p0: CGPoint,
                            to p1: CGPoint,
                            r: CGFloat,
                            largeArc: Bool,
                            sweep: Bool,
                            steps: Int = 48) -> Path {
        var p = Path()
        p.move(to: p0)
        let hx = (p0.x - p1.x) / 2
        let hy = (p0.y - p1.y) / 2
        var rx = abs(r)
        var ry = abs(r)
        let lambda = hx * hx / (rx * rx) + hy * hy / (ry * ry)
        if lambda > 1 {
            let f = sqrt(lambda)
            rx *= f
            ry *= f
        }
        let sign: CGFloat = (largeArc != sweep) ? 1 : -1
        let num = rx * rx * ry * ry - rx * rx * hy * hy - ry * ry * hx * hx
        let den = rx * rx * hy * hy + ry * ry * hx * hx
        let coef = sign * sqrt(max(0, num / max(den, 0.000001)))
        let cx1 = coef * (rx * hy / ry)
        let cy1 = coef * (-ry * hx / rx)
        let cx = cx1 + (p0.x + p1.x) / 2
        let cy = cy1 + (p0.y + p1.y) / 2
        let ux = (hx - cx1) / rx
        let uy = (hy - cy1) / ry
        let vx = (-hx - cx1) / rx
        let vy = (-hy - cy1) / ry
        let theta1 = atan2(uy, ux)
        var delta = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        if !sweep && delta > 0 { delta -= 2 * CGFloat.pi }
        if sweep && delta < 0 { delta += 2 * CGFloat.pi }
        for i in 1...steps {
            let t = theta1 + delta * CGFloat(i) / CGFloat(steps)
            p.addLine(to: CGPoint(x: cx + rx * cos(t), y: cy + ry * sin(t)))
        }
        return p
    }
}
