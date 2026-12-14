import SwiftUI

// MARK: - 自绘线条图标库（AEIcon）
//
// 为什么自己画（用户 2026-12-13 原话：「是要自绘线条的知道吧，我真服了。」）：
// SF Symbols 的字形细节跟着 iOS 版本走（iOS 17、iOS 18 各改过一批），同一个
// `Image(systemName:)` 在用户的机器上和我们截图里的样子对不上；而且 SF 里没有
// 「∞ 光带」「双人头像」「一起听」这类图标，混用之后整页的笔画粗细、圆角、
// 视觉重量全是三套。这里全部改成**一条画笔**画出来的线条：统一 24×24 画布、
// 统一 2.5 画线宽、端点与转角全 `.round`，放大到任意尺寸都不糊，也不占包体。
//
// 约定（改这里之前先看一眼）：
// - 坐标一律按 **24×24 画布**写（和 SVG viewBox 同一套），绘制时统一乘 `size / 24`；
// - **只描边不填色**：把原始轮廓 `strokedPath` 成一条封闭外形，再交给 Shape 用
//   当前 `foregroundStyle` 填充 —— 所以**图标内部没有一处颜色**，
//   调用方 `.foregroundStyle(.white)` / `.foregroundStyle(gradient)` 直接生效；
// - 线宽默认 2.5 单位，需要更细/更粗时由调用方传 `lineWidth`（px，内部换算成单位）；
// - `filled: true` 只对**有实心外形**的图标有意义（play / heart），其余图标忽略它。

/// 自绘图标的种类。名字和 iOS 那套 SF Symbol 一一对应，换图标时按语义找，别按形状找。
enum AEIconName {
    case close              // ✕ 退出
    case chevronDown        // 收起 / 下滑
    case chevronLeft        // 返回（左上角）
    case chevronUpDown      // 展开选择（人物胶囊右侧）
    case comment            // 评论气泡
    case play               // ▶︎
    case pause              // ⏸
    case heart              // ♡ 空心
    case heartFilled        // ♥ 实心
    case airplay            // 投屏
    case videoSquare        // 视频（方框里一个三角）
    case share              // 分享（开口方框 + 上箭头）
    case musicList          // 我的音乐库（三横线 + 音符）
    case musicNote          // 网易云（单音符）
    case gear               // 设置
    case person             // 单人
    case personDouble       // 双人（一起听）
    case prev               // 上一首
    case next               // 下一首
    case queue              // 播放队列
    case repeatAll          // 列表循环
    case repeatOne          // 单曲循环
    case shuffle            // 随机
    case infinity           // ∞
    case ellipsis           // 三点（横排）
    case more               // 更多 / 三横线
}

/// 一个自绘线条图标。颜色完全由调用方的 `.foregroundStyle` 决定。
///
/// ```swift
/// AEIcon(name: .close, size: 15).foregroundStyle(.white)
/// AEIcon(name: .play, size: 22, filled: true).foregroundStyle(Color.black)
/// ```
struct AEIcon: View {
    let name: AEIconName
    var size: CGFloat = 22
    /// 线宽（目标像素）。nil = 默认 2.5 单位（即 24 画布上的 2.5，随 size 等比缩放）
    var lineWidth: CGFloat? = nil
    /// 有实心外形的图标（play / heart）画实心
    var filled: Bool = false

    /// 换算成 24 画布上的单位线宽：调用方传的是「最终像素」，这里除回缩放比
    private var unitWidth: CGFloat {
        guard let lineWidth, size > 0 else { return AEGlyph.weight }
        return lineWidth * 24 / size
    }

    var body: some View {
        ZStack {
            AEPartShape(name: name, part: 0, filled: filled, unitWidth: unitWidth)
            AEPartShape(name: name, part: 1, filled: filled, unitWidth: unitWidth)
                .opacity(AEGlyph.opacity(name, part: 1))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 形状层
//
// 直接拿 Shape 当 View 用：SwiftUI 会用**当前 foregroundStyle** 填这个形状。
// 所以这里拿到的 `path(in:)` 已经是「描好边、可以整块填」的外形（见 AEGlyph.stroke）。

private struct AEPartShape: Shape {
    let name: AEIconName
    let part: Int
    let filled: Bool
    let unitWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        let parts = AEGlyph.parts(name, filled: filled, width: unitWidth)
        guard parts.indices.contains(part) else { return Path() }
        let scale = min(rect.width, rect.height) / AEGlyph.canvas
        guard scale > 0 else { return Path() }
        let transform = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: scale, y: scale)
        return parts[part].applying(transform)
    }
}

// MARK: - 笔画几何（24×24 画布）

private enum AEGlyph {
    /// 画布边长：所有坐标都按这个数写
    static let canvas: CGFloat = 24
    /// 默认线宽（画布单位）
    static let weight: CGFloat = 2.5

    /// 第 `part` 块的透明度：只有「双人」的第二个头肩要淡一档
    static func opacity(_ name: AEIconName, part: Int) -> Double {
        (name == .personDouble && part == 1) ? 0.7 : 1
    }

    /// 描边：把一条开放/闭合轮廓变成「可以整块填」的外形
    static func stroke(_ path: Path, _ width: CGFloat) -> Path {
        path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private static func line(_ a: CGPoint, _ b: CGPoint) -> Path {
        var p = Path()
        p.move(to: a)
        p.addLine(to: b)
        return p
    }

    private static func polyline(_ points: [CGPoint], closed: Bool = false) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        p.move(to: first)
        for point in points.dropFirst() { p.addLine(to: point) }
        if closed { p.closeSubpath() }
        return p
    }

    /// 小圆点（三点菜单 / 队列左侧的点）：半径给得很小，描边之后就变成一个实心圆点
    private static func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat = 0.55) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    /// 返回每一块的「可填外形」。绝大多数图标只有 1 块，双人有 2 块。
    static func parts(_ name: AEIconName, filled: Bool, width: CGFloat) -> [Path] {
        let w = width

        switch name {
        case .close:
            var p = line(CGPoint(x: 6.8, y: 6.8), CGPoint(x: 17.2, y: 17.2))
            p.addPath(line(CGPoint(x: 17.2, y: 6.8), CGPoint(x: 6.8, y: 17.2)))
            return [stroke(p, w)]

        case .chevronDown:
            let p = polyline([CGPoint(x: 7, y: 9.5),
                              CGPoint(x: 12, y: 15),
                              CGPoint(x: 17, y: 9.5)])
            return [stroke(p, w)]

        case .chevronLeft:
            // 就是 `.chevronDown` 绕 (12,12) 逆时针转 90°：顶点 (12,15) → (9,12)，
            // 两端 (7,9.5)/(17,9.5) → (14.5,7)/(14.5,17)。深度 5.5 / 开口 10 全部不变，
            // 不另画一套顶点 —— 两个 chevron 的笔画重量必须一模一样。
            let p = polyline([CGPoint(x: 14.5, y: 7),
                              CGPoint(x: 9, y: 12),
                              CGPoint(x: 14.5, y: 17)])
            return [stroke(p, w)]

        case .chevronUpDown:
            var p = polyline([CGPoint(x: 7.5, y: 9), CGPoint(x: 12, y: 4.5), CGPoint(x: 16.5, y: 9)])
            p.addPath(polyline([CGPoint(x: 7.5, y: 15), CGPoint(x: 12, y: 19.5), CGPoint(x: 16.5, y: 15)]))
            return [stroke(p, w)]

        case .comment:
            // 圆角气泡（下面留个口），再补一笔尾巴
            var p = Path(roundedRect: CGRect(x: 4, y: 4.4, width: 16, height: 12.2), cornerRadius: 4.2)
            p.addPath(line(CGPoint(x: 9.2, y: 16.2), CGPoint(x: 7.2, y: 20.2)))
            return [stroke(p, w)]

        case .play:
            let tri = polyline([CGPoint(x: 8.6, y: 5.2),
                                CGPoint(x: 18.8, y: 12),
                                CGPoint(x: 8.6, y: 18.8)], closed: true)
            return [filled ? tri : stroke(tri, w)]

        case .pause:
            var p = line(CGPoint(x: 9.2, y: 5.6), CGPoint(x: 9.2, y: 18.4))
            p.addPath(line(CGPoint(x: 14.8, y: 5.6), CGPoint(x: 14.8, y: 18.4)))
            return [stroke(p, w)]

        case .heart, .heartFilled:
            let heart = heartPath()
            let solid = filled || name == .heartFilled
            return [solid ? heart : stroke(heart, w)]

        case .airplay:
            // 缺下口的矩形（屏幕）+ 下面一个小三角（投到的那块屏）
            let screen = polyline([CGPoint(x: 8.6, y: 15.8),
                                   CGPoint(x: 4.6, y: 15.8),
                                   CGPoint(x: 4.6, y: 5.4),
                                   CGPoint(x: 19.4, y: 5.4),
                                   CGPoint(x: 19.4, y: 15.8),
                                   CGPoint(x: 15.4, y: 15.8)])
            var p = screen
            p.addPath(polyline([CGPoint(x: 12, y: 11.4),
                                CGPoint(x: 15.2, y: 18.2),
                                CGPoint(x: 8.8, y: 18.2)], closed: true))
            return [stroke(p, w)]

        case .videoSquare:
            var p = Path(roundedRect: CGRect(x: 4.2, y: 5, width: 15.6, height: 14), cornerRadius: 3)
            p.addPath(polyline([CGPoint(x: 10.2, y: 9.2),
                                CGPoint(x: 15.4, y: 12),
                                CGPoint(x: 10.2, y: 14.8)], closed: true))
            return [stroke(p, w)]

        case .share:
            // 开口方框（上面留口，箭头穿过去）
            let box = polyline([CGPoint(x: 8.4, y: 12.6),
                                CGPoint(x: 4.6, y: 12.6),
                                CGPoint(x: 4.6, y: 19.6),
                                CGPoint(x: 19.4, y: 19.6),
                                CGPoint(x: 19.4, y: 12.6),
                                CGPoint(x: 15.6, y: 12.6)])
            var p = box
            p.addPath(line(CGPoint(x: 12, y: 14.6), CGPoint(x: 12, y: 4.2)))
            p.addPath(polyline([CGPoint(x: 8.4, y: 7.8), CGPoint(x: 12, y: 4.2), CGPoint(x: 15.6, y: 7.8)]))
            return [stroke(p, w)]

        case .musicNote:
            var p = Path(ellipseIn: CGRect(x: 4.2, y: 14.8, width: 7, height: 5.4))
            p.addPath(line(CGPoint(x: 11.2, y: 17.5), CGPoint(x: 11.2, y: 5.2)))
            var flag = Path()
            flag.move(to: CGPoint(x: 11.2, y: 5.2))
            flag.addQuadCurve(to: CGPoint(x: 18, y: 8.2), control: CGPoint(x: 15.6, y: 4.6))
            p.addPath(flag)
            return [stroke(p, w)]

        case .musicList:
            var p = line(CGPoint(x: 4.2, y: 7), CGPoint(x: 14.8, y: 7))
            p.addPath(line(CGPoint(x: 4.2, y: 12), CGPoint(x: 14.8, y: 12)))
            p.addPath(line(CGPoint(x: 4.2, y: 17), CGPoint(x: 11.6, y: 17)))
            p.addPath(Path(ellipseIn: CGRect(x: 13.4, y: 15.6, width: 4.6, height: 3.8)))
            p.addPath(line(CGPoint(x: 18, y: 17.4), CGPoint(x: 18, y: 9.4)))
            var flag = Path()
            flag.move(to: CGPoint(x: 18, y: 9.4))
            flag.addQuadCurve(to: CGPoint(x: 20.4, y: 11.8), control: CGPoint(x: 20.2, y: 9.6))
            p.addPath(flag)
            return [stroke(p, w)]

        case .gear:
            // 8 齿：32 个采样点，每 4 个点一组（内 - 外 - 外 - 内），齿顶和齿谷都是平的
            var points: [CGPoint] = []
            for i in 0..<32 {
                let phase = i % 4
                let radius: CGFloat = (phase == 1 || phase == 2) ? 9.7 : 7.2
                let angle = (CGFloat(i) * 11.25 - 90) * .pi / 180
                points.append(CGPoint(x: 12 + CGFloat(cos(angle)) * radius,
                                      y: 12 + CGFloat(sin(angle)) * radius))
            }
            var p = polyline(points, closed: true)
            p.addPath(Path(ellipseIn: CGRect(x: 8.5, y: 8.5, width: 7, height: 7)))
            return [stroke(p, w)]

        case .person:
            var p = Path(ellipseIn: CGRect(x: 8.1, y: 4.1, width: 7.8, height: 7.8))
            var shoulders = Path()
            shoulders.move(to: CGPoint(x: 4.8, y: 19.8))
            shoulders.addCurve(to: CGPoint(x: 19.2, y: 19.8),
                               control1: CGPoint(x: 4.8, y: 14.2),
                               control2: CGPoint(x: 19.2, y: 14.2))
            p.addPath(shoulders)
            return [stroke(p, w)]

        case .personDouble:
            var front = Path(ellipseIn: CGRect(x: 5.6, y: 5.0, width: 7, height: 7))
            var frontBody = Path()
            frontBody.move(to: CGPoint(x: 3.4, y: 19.6))
            frontBody.addCurve(to: CGPoint(x: 14.6, y: 19.6),
                               control1: CGPoint(x: 3.4, y: 14.4),
                               control2: CGPoint(x: 14.6, y: 14.4))
            front.addPath(frontBody)
            var back = Path(ellipseIn: CGRect(x: 14.4, y: 6.2, width: 6.2, height: 6.2))
            var backBody = Path()
            backBody.move(to: CGPoint(x: 13.2, y: 19.6))
            backBody.addCurve(to: CGPoint(x: 20.8, y: 19.6),
                              control1: CGPoint(x: 13.6, y: 15.0),
                              control2: CGPoint(x: 20.8, y: 15.0))
            back.addPath(backBody)
            return [stroke(front, w), stroke(back, w)]

        case .prev:
            var p = line(CGPoint(x: 5.8, y: 5.8), CGPoint(x: 5.8, y: 18.2))
            p.addPath(polyline([CGPoint(x: 18.4, y: 5.8),
                                CGPoint(x: 8.8, y: 12),
                                CGPoint(x: 18.4, y: 18.2)], closed: true))
            return [stroke(p, w)]

        case .next:
            var p = polyline([CGPoint(x: 5.6, y: 5.8),
                              CGPoint(x: 15.2, y: 12),
                              CGPoint(x: 5.6, y: 18.2)], closed: true)
            p.addPath(line(CGPoint(x: 18.2, y: 5.8), CGPoint(x: 18.2, y: 18.2)))
            return [stroke(p, w)]

        case .queue:
            var p = line(CGPoint(x: 8.4, y: 7), CGPoint(x: 19.6, y: 7))
            p.addPath(line(CGPoint(x: 8.4, y: 12), CGPoint(x: 19.6, y: 12)))
            p.addPath(line(CGPoint(x: 8.4, y: 17), CGPoint(x: 19.6, y: 17)))
            p.addPath(dot(4.6, 7))
            p.addPath(dot(4.6, 12))
            p.addPath(dot(4.6, 17))
            return [stroke(p, w)]

        case .repeatAll:
            // 环形跑道 + 右上 / 左下两个箭头
            var p = Path(roundedRect: CGRect(x: 5.2, y: 6.8, width: 13.6, height: 10.4), cornerRadius: 3.6)
            p.addPath(polyline([CGPoint(x: 15.8, y: 4.6),
                                CGPoint(x: 18.6, y: 6.8),
                                CGPoint(x: 15.8, y: 9.0)]))
            p.addPath(polyline([CGPoint(x: 8.2, y: 19.4),
                                CGPoint(x: 5.4, y: 17.2),
                                CGPoint(x: 8.2, y: 15.0)]))
            return [stroke(p, w)]

        case .repeatOne:
            var p = Path(roundedRect: CGRect(x: 5.2, y: 6.8, width: 13.6, height: 10.4), cornerRadius: 3.6)
            p.addPath(polyline([CGPoint(x: 15.8, y: 4.6),
                                CGPoint(x: 18.6, y: 6.8),
                                CGPoint(x: 15.8, y: 9.0)]))
            p.addPath(polyline([CGPoint(x: 8.2, y: 19.4),
                                CGPoint(x: 5.4, y: 17.2),
                                CGPoint(x: 8.2, y: 15.0)]))
            // 中间那个「1」
            p.addPath(line(CGPoint(x: 12.2, y: 9.9), CGPoint(x: 12.2, y: 14.2)))
            p.addPath(line(CGPoint(x: 10.8, y: 11.2), CGPoint(x: 12.2, y: 9.9)))
            return [stroke(p, w)]

        case .shuffle:
            var p = Path()
            p.move(to: CGPoint(x: 4.6, y: 7.0))
            p.addLine(to: CGPoint(x: 7.4, y: 7.0))
            p.addCurve(to: CGPoint(x: 16.6, y: 16.8),
                       control1: CGPoint(x: 10.6, y: 7.0),
                       control2: CGPoint(x: 12.6, y: 16.8))
            p.move(to: CGPoint(x: 4.6, y: 16.8))
            p.addLine(to: CGPoint(x: 7.4, y: 16.8))
            p.addCurve(to: CGPoint(x: 16.6, y: 7.0),
                       control1: CGPoint(x: 10.6, y: 16.8),
                       control2: CGPoint(x: 12.6, y: 7.0))
            p.addPath(polyline([CGPoint(x: 14.2, y: 4.8),
                                CGPoint(x: 18.8, y: 7.0),
                                CGPoint(x: 14.2, y: 9.2)]))
            p.addPath(polyline([CGPoint(x: 14.2, y: 14.6),
                                CGPoint(x: 18.8, y: 16.8),
                                CGPoint(x: 14.2, y: 19.0)]))
            return [stroke(p, w)]

        case .infinity:
            // 一笔 ∞：按双纽线参数式采样（`x = a·cosθ/(1+sin²θ)`，`y = a·sinθcosθ/(1+sin²θ)`）。
            // 之前用四段贝塞尔接，交叉点会糊成一个粗 X —— 采样点描边出来的 ∞ 交叉处才干净。
            var p = Path()
            let a: CGFloat = 8.6
            let steps = 72
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
                let s = CGFloat(sin(t))
                let c = CGFloat(cos(t))
                let d = 1 + s * s
                let point = CGPoint(x: 12 + a * c / d, y: 12 + a * s * c / d)
                if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
            }
            return [stroke(p, w)]

        case .ellipsis:
            var p = dot(6.2, 12, 0.7)
            p.addPath(dot(12, 12, 0.7))
            p.addPath(dot(17.8, 12, 0.7))
            return [stroke(p, w * 0.9)]

        case .more:
            var p = line(CGPoint(x: 4.6, y: 7.2), CGPoint(x: 19.4, y: 7.2))
            p.addPath(line(CGPoint(x: 4.6, y: 12), CGPoint(x: 19.4, y: 12)))
            p.addPath(line(CGPoint(x: 4.6, y: 16.8), CGPoint(x: 19.4, y: 16.8)))
            return [stroke(p, w)]
        }
    }

    /// 心形：底部尖角在 (12,20.5)，两段贝塞尔合成一个对称的 ♡
    private static func heartPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 12, y: 20.3))
        p.addCurve(to: CGPoint(x: 3.6, y: 9.6),
                   control1: CGPoint(x: 8.4, y: 17.2),
                   control2: CGPoint(x: 3.6, y: 13.8))
        p.addCurve(to: CGPoint(x: 12, y: 7.2),
                   control1: CGPoint(x: 3.6, y: 4.4),
                   control2: CGPoint(x: 8.8, y: 3.6))
        p.addCurve(to: CGPoint(x: 20.4, y: 9.6),
                   control1: CGPoint(x: 15.2, y: 3.6),
                   control2: CGPoint(x: 20.4, y: 4.4))
        p.addCurve(to: CGPoint(x: 12, y: 20.3),
                   control1: CGPoint(x: 20.4, y: 13.8),
                   control2: CGPoint(x: 15.6, y: 17.2))
        p.closeSubpath()
        return p
    }
}
