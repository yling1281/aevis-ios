import SwiftUI

/// 全 App 图标。
///
/// 为什么不用 SF Symbols：不同 iOS 版本的字形细节会变（iOS 18 把一批图标重画过），
/// 而且和 Android 那套 Canvas 图标对不上。这里全部用 Path 手画，
/// 归一化坐标（0~1）和 Android 的 `MusicIcons.kt` 一一对应，
/// 两端在同一个视觉语言里，且不依赖任何图标资源。
///
/// 用法：`IcChat(color: Paper.inkMuted, size: 20)`
enum Ic {
    /// 统一画布：把 0~1 的坐标映射到实际尺寸
    static func canvas(_ size: CGFloat, _ draw: (inout Path, CGFloat) -> Void) -> Path {
        var p = Path()
        draw(&p, size)
        return p
    }
}

// MARK: - 会话（对话气泡）
struct IcChat: View {
    var color: Color = Paper.ink
    var size: CGFloat = 20

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            var p = Path()
            p.move(to: CGPoint(x: w * 0.14, y: h * 0.20))
            p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.20))
            p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.68))
            p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.68))
            p.addLine(to: CGPoint(x: w * 0.24, y: h * 0.86))
            p.addLine(to: CGPoint(x: w * 0.24, y: h * 0.68))
            p.addLine(to: CGPoint(x: w * 0.14, y: h * 0.68))
            p.closeSubpath()
            ctx.stroke(p, with: .color(color),
                       style: StrokeStyle(lineWidth: w * 0.075, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 发现（罗盘）
struct IcCompass: View {
    var color: Color = Paper.ink
    var size: CGFloat = 20

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.075
            let circle = Path(ellipseIn: CGRect(x: w * 0.14, y: h * 0.14, width: w * 0.72, height: h * 0.72))
            ctx.stroke(circle, with: .color(color), style: StrokeStyle(lineWidth: sw))

            var p = Path()
            p.move(to: CGPoint(x: w * 0.62, y: h * 0.36))
            p.addLine(to: CGPoint(x: w * 0.54, y: h * 0.54))
            p.addLine(to: CGPoint(x: w * 0.36, y: h * 0.62))
            p.addLine(to: CGPoint(x: w * 0.46, y: h * 0.46))
            p.closeSubpath()
            ctx.fill(p, with: .color(color))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 联系人（两个人）
struct IcPeople: View {
    var color: Color = Paper.ink
    var size: CGFloat = 20

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.07

            ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.225, y: h * 0.225, width: w * 0.23, height: h * 0.23)),
                       with: .color(color), style: StrokeStyle(lineWidth: sw))
            ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.605, y: h * 0.285, width: w * 0.19, height: h * 0.19)),
                       with: .color(color), style: StrokeStyle(lineWidth: sw))

            var b1 = Path()
            b1.move(to: CGPoint(x: w * 0.14, y: h * 0.80))
            b1.addCurve(to: CGPoint(x: w * 0.54, y: h * 0.80),
                        control1: CGPoint(x: w * 0.14, y: h * 0.60),
                        control2: CGPoint(x: w * 0.54, y: h * 0.60))
            ctx.stroke(b1, with: .color(color), style: StrokeStyle(lineWidth: sw, lineCap: .round))

            var b2 = Path()
            b2.move(to: CGPoint(x: w * 0.62, y: h * 0.78))
            b2.addCurve(to: CGPoint(x: w * 0.88, y: h * 0.78),
                        control1: CGPoint(x: w * 0.63, y: h * 0.64),
                        control2: CGPoint(x: w * 0.88, y: h * 0.64))
            ctx.stroke(b2, with: .color(color), style: StrokeStyle(lineWidth: sw, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 我的（单个人）
struct IcPerson: View {
    var color: Color = Paper.ink
    var size: CGFloat = 20

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.075
            ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.36, y: h * 0.20, width: w * 0.28, height: h * 0.28)),
                       with: .color(color), style: StrokeStyle(lineWidth: sw))

            var p = Path()
            p.move(to: CGPoint(x: w * 0.22, y: h * 0.84))
            p.addCurve(to: CGPoint(x: w * 0.78, y: h * 0.84),
                       control1: CGPoint(x: w * 0.22, y: h * 0.58),
                       control2: CGPoint(x: w * 0.78, y: h * 0.58))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: sw, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 加号
struct IcPlus: View {
    var color: Color = Paper.ink
    var size: CGFloat = 18

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.09
            var p = Path()
            p.move(to: CGPoint(x: w * 0.5, y: h * 0.22))
            p.addLine(to: CGPoint(x: w * 0.5, y: h * 0.78))
            p.move(to: CGPoint(x: w * 0.22, y: h * 0.5))
            p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.5))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: sw, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 顶栏用的小箭头（自绘，不依赖 SF Symbols）
//
// 2026-12：顶栏全部改成自绘（`AevisTopBar`），返回箭头 / 关闭 / 电话 / 设置
// 这些都得有对应字形。字号细，线宽跟着边长走，换屏幕/换字号都不会变形。
struct IcChevron: View {
    enum Direction { case left, right, down, up }

    var color: Color = Paper.ink
    var size: CGFloat = 13
    var direction: Direction = .left

    private var rotation: Angle {
        switch direction {
        case .left: return .degrees(0)
        case .right: return .degrees(180)
        case .down: return .degrees(-90)
        case .up: return .degrees(90)
        }
    }

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = max(1.4, w * 0.17)
            var p = Path()
            // 朝左的「‹」：上点到左下点，再到下点
            p.move(to: CGPoint(x: w * 0.66, y: h * 0.16))
            p.addLine(to: CGPoint(x: w * 0.30, y: h * 0.5))
            p.addLine(to: CGPoint(x: w * 0.66, y: h * 0.84))
            ctx.stroke(p, with: .color(color),
                       style: StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .rotationEffect(rotation)
    }
}

// MARK: - 电话（听筒）
struct IcPhone: View {
    var color: Color = Paper.ink
    var size: CGFloat = 17

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.085
            // 听筒：一条弯钩 + 两头的小方块，像老式话筒
            var p = Path()
            p.move(to: CGPoint(x: w * 0.26, y: h * 0.20))
            p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.26))
            p.addLine(to: CGPoint(x: w * 0.36, y: h * 0.48))
            p.addCurve(to: CGPoint(x: w * 0.54, y: h * 0.74),
                       control1: CGPoint(x: w * 0.38, y: h * 0.62),
                       control2: CGPoint(x: w * 0.46, y: h * 0.70))
            p.addLine(to: CGPoint(x: w * 0.74, y: h * 0.62))
            p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.80))
            p.addCurve(to: CGPoint(x: w * 0.26, y: h * 0.20),
                       control1: CGPoint(x: w * 0.62, y: h * 0.86),
                       control2: CGPoint(x: w * 0.36, y: h * 0.44))
            p.closeSubpath()
            ctx.fill(p, with: .color(color))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 更多（三个点）
struct IcEllipsis: View {
    var color: Color = Paper.ink
    var size: CGFloat = 17

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let r = w * 0.085
            for x in [0.24, 0.50, 0.76] {
                ctx.fill(Path(ellipseIn: CGRect(x: w * x - r, y: h * 0.5 - r,
                                                width: r * 2, height: r * 2)),
                         with: .color(color))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 齿轮（聊天配置）
struct IcGear: View {
    var color: Color = Paper.ink
    var size: CGFloat = 17

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.075
            ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.34, y: h * 0.34,
                                              width: w * 0.32, height: h * 0.32)),
                       with: .color(color), style: StrokeStyle(lineWidth: sw))

            // 六根齿：坐标事先算好（不在 Canvas 里调 cos/sin ——
            // `PaperIcons` 只 import 了 SwiftUI，别赌 Darwin 的符号可见性）
            let teeth: [(CGPoint, CGPoint)] = [
                (CGPoint(x: w * 0.50, y: h * 0.20), CGPoint(x: w * 0.50, y: h * 0.08)),
                (CGPoint(x: w * 0.76, y: h * 0.35), CGPoint(x: w * 0.86, y: h * 0.29)),
                (CGPoint(x: w * 0.76, y: h * 0.65), CGPoint(x: w * 0.86, y: h * 0.71)),
                (CGPoint(x: w * 0.50, y: h * 0.80), CGPoint(x: w * 0.50, y: h * 0.92)),
                (CGPoint(x: w * 0.24, y: h * 0.65), CGPoint(x: w * 0.14, y: h * 0.71)),
                (CGPoint(x: w * 0.24, y: h * 0.35), CGPoint(x: w * 0.14, y: h * 0.29))
            ]
            for (inner, outer) in teeth {
                var p = Path()
                p.move(to: inner)
                p.addLine(to: outer)
                ctx.stroke(p, with: .color(color),
                           style: StrokeStyle(lineWidth: sw, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 加人（一个人 + 一个加号）
struct IcPersonAdd: View {
    var color: Color = Paper.ink
    var size: CGFloat = 20

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.075
            ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.22, y: h * 0.18,
                                              width: w * 0.30, height: h * 0.30)),
                       with: .color(color), style: StrokeStyle(lineWidth: sw))
            var shoulders = Path()
            shoulders.move(to: CGPoint(x: w * 0.10, y: h * 0.84))
            shoulders.addCurve(to: CGPoint(x: w * 0.64, y: h * 0.84),
                               control1: CGPoint(x: w * 0.10, y: h * 0.56),
                               control2: CGPoint(x: w * 0.64, y: h * 0.56))
            ctx.stroke(shoulders, with: .color(color),
                       style: StrokeStyle(lineWidth: sw, lineCap: .round))

            var plus = Path()
            plus.move(to: CGPoint(x: w * 0.78, y: h * 0.44))
            plus.addLine(to: CGPoint(x: w * 0.78, y: h * 0.74))
            plus.move(to: CGPoint(x: w * 0.63, y: h * 0.59))
            plus.addLine(to: CGPoint(x: w * 0.93, y: h * 0.59))
            ctx.stroke(plus, with: .color(color),
                       style: StrokeStyle(lineWidth: sw, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 垃圾桶
struct IcTrash: View {
    var color: Color = Paper.ink
    var size: CGFloat = 18

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.08
            var lid = Path()
            lid.move(to: CGPoint(x: w * 0.18, y: h * 0.28))
            lid.addLine(to: CGPoint(x: w * 0.82, y: h * 0.28))
            lid.move(to: CGPoint(x: w * 0.40, y: h * 0.28))
            lid.addLine(to: CGPoint(x: w * 0.40, y: h * 0.18))
            lid.addLine(to: CGPoint(x: w * 0.60, y: h * 0.18))
            lid.addLine(to: CGPoint(x: w * 0.60, y: h * 0.28))
            ctx.stroke(lid, with: .color(color),
                       style: StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round))

            var bin = Path()
            bin.move(to: CGPoint(x: w * 0.26, y: h * 0.34))
            bin.addLine(to: CGPoint(x: w * 0.31, y: h * 0.84))
            bin.addLine(to: CGPoint(x: w * 0.69, y: h * 0.84))
            bin.addLine(to: CGPoint(x: w * 0.74, y: h * 0.34))
            ctx.stroke(bin, with: .color(color),
                       style: StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 扫一扫（四角取景框）
struct IcScan: View {
    var color: Color = Paper.ink
    var size: CGFloat = 18

    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let sw = w * 0.08
            let len = w * 0.22
            let pad = w * 0.16
            let style = StrokeStyle(lineWidth: sw, lineCap: .round)

            // 左上
            var p1 = Path()
            p1.move(to: CGPoint(x: pad, y: h * 0.38))
            p1.addLine(to: CGPoint(x: pad, y: pad))
            p1.addLine(to: CGPoint(x: w * 0.38, y: pad))
            ctx.stroke(p1, with: .color(color), style: style)

            // 右上
            var p2 = Path()
            p2.move(to: CGPoint(x: w - pad, y: h * 0.38))
            p2.addLine(to: CGPoint(x: w - pad, y: pad))
            p2.addLine(to: CGPoint(x: w * 0.62, y: pad))
            ctx.stroke(p2, with: .color(color), style: style)

            // 左下
            var p3 = Path()
            p3.move(to: CGPoint(x: pad, y: h * 0.62))
            p3.addLine(to: CGPoint(x: pad, y: h - pad))
            p3.addLine(to: CGPoint(x: w * 0.38, y: h - pad))
            ctx.stroke(p3, with: .color(color), style: style)

            // 右下
            var p4 = Path()
            p4.move(to: CGPoint(x: w - pad, y: h * 0.62))
            p4.addLine(to: CGPoint(x: w - pad, y: h - pad))
            p4.addLine(to: CGPoint(x: w * 0.62, y: h - pad))
            ctx.stroke(p4, with: .color(color), style: style)
        }
        .frame(width: size, height: size)
    }
}
