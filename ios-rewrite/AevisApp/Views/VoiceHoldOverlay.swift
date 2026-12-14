import SwiftUI

/// 微信式「按住 说话」浮层（2026-12-14 晚，按零砚两张参考图）。
///
/// 只在 `VoiceRecorder.isRecording == true` 时由 `ChatView` 盖在整页上：
///   · 半透明黑遮罩把页面压暗；
///   · 屏幕中间浮出绿色圆角气泡（带朝下的小尾巴），里面是随录音电平跳动的白色声波条；
///   · 气泡下方白字「松手 发语音」；
///   · 底部浅灰玻璃圆角面板托着两枚斜角大胶囊：左「取消」、右「滑到这里 转文字」。
///
/// **不碰手势**：整层 `.allowsHitTesting(false)`。按住/滑动/松手仍由下面输入栏那颗
/// 「按住 说话」胶囊上的 `DragGesture`（全局坐标）接管；本文件只把两枚区按钮的全局坐标
/// 通过 `VoiceHoldZoneFrameKey` 上报给 `ChatView`，由它判断手指落在哪个区并驱动高亮。
struct VoiceHoldOverlay: View {
    /// 录音电平采样（0…1，来自 `VoiceRecorder.levels`，26 根）。
    let levels: [CGFloat]
    /// 手指当前所在区（决定提示文案与哪枚按钮高亮）。
    let zone: VoiceHoldZone

    // ⚠️ 颜色一律写成**计算属性**，不要写成 `private let` 存储属性：
    //    结构体只要有 private 存储属性，编译器合成的 memberwise init 也会变 private，
    //    ChatView 那边 `VoiceHoldOverlay(levels:zone:)` 就调不到了。

    /// 微信式语音绿（气泡 / 「转文字」高亮）。
    private var holdGreen: Color { Color(red: 0.20, green: 0.80, blue: 0.40) }
    private var holdGreenTop: Color { Color(red: 0.40, green: 0.90, blue: 0.52) }
    /// 「取消」高亮红。
    private var cancelRed: Color { Color(red: 0.92, green: 0.27, blue: 0.24) }

    var body: some View {
        ZStack {
            // 遮罩：压暗整页（含安全区）
            Color.black.opacity(0.56)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 0)

                VStack(spacing: 0) {
                    waveBubble
                    Text(hint)
                        .font(.ae(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.top, 22)
                        .animation(.easeOut(duration: 0.15), value: zone)
                }

                Spacer(minLength: 0)

                bottomPanel
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 手势在下面的输入栏胶囊上：浮层只负责显示，绝不抢触摸
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hint)
    }

    // MARK: - 中间：绿色气泡 + 声波 + 文字

    /// 气泡下方提示（随手指所在区变化；默认就是参考图里的「松手 发语音」）。
    private var hint: String {
        switch zone {
        case .send: return "松手 发语音"
        case .cancel: return "松手 取消"
        case .toText: return "松手 转文字"
        }
    }

    /// 绿色圆角气泡（尾巴朝下）+ 声波条。声波直接吃 `levels`：录音时每 0.05 秒刷新一次。
    private var waveBubble: some View {
        VStack(spacing: -1) {
            HStack(alignment: .center, spacing: 3) {
                ForEach(Array(levels.enumerated()), id: \.offset) { pair in
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.95))
                        .frame(width: 3, height: 5 + min(1, max(0.08, pair.element)) * 36)
                }
            }
            .frame(width: 184, height: 80)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LinearGradient(colors: [holdGreenTop, holdGreen],
                                         startPoint: .top, endPoint: .bottom))
            )
            .shadow(color: holdGreen.opacity(0.30), radius: 20, x: 0, y: 8)

            VoiceBubbleTail()
                .fill(holdGreen)
                .frame(width: 22, height: 12)
        }
        .animation(.linear(duration: 0.05), value: levels)
        // 手指滑到「取消」区时气泡轻轻缩一下，给一点"要丢了"的直觉
        .scaleEffect(zone == .cancel ? 0.94 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.72), value: zone)
    }

    // MARK: - 底部：浅灰玻璃面板 + 两枚斜角大胶囊

    private var bottomPanel: some View {
        HStack(spacing: 10) {
            zoneButton(.cancel, title: "取消", icon: "xmark")
            zoneButton(.toText, title: "滑到这里 转文字", icon: "text.bubble")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        // 浅灰玻璃面板：和被压暗的页面之间用同一套玻璃 token，只是膜是白雾
        .glassSurface(
            in: RoundedRectangle(cornerRadius: 32, style: .continuous),
            material: .ultraThinMaterial,
            tint: Color.white,
            fillOpacity: 0.20,
            darkFillOpacity: 0.20,
            strokeOpacity: 0.30,
            strokeColor: .white)
    }

    /// 单枚区按钮：默认半透明白；手指进到该区 → 实色高亮 + 轻微放大（移动反馈）。
    private func zoneButton(_ z: VoiceHoldZone, title: String, icon: String) -> some View {
        let on = zone == z
        let fill: Color = on ? (z == .cancel ? cancelRed : holdGreen) : Color.white.opacity(0.16)
        let flex: CGFloat? = z == .toText ? CGFloat.infinity : nil
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.ae(size: 14, weight: .semibold))
            Text(title)
                .font(.ae(size: 15, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(Color.white.opacity(on ? 1 : 0.92))
        .padding(.horizontal, z == .toText ? 16 : 22)
        .frame(maxWidth: flex)
        .frame(height: 54)
        .background(SlantedCapsule(slant: 12).fill(fill))
        .overlay(SlantedCapsule(slant: 12).stroke(Color.white.opacity(on ? 0 : 0.20), lineWidth: 1))
        .scaleEffect(on ? 1.05 : 1)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: zone)
        .background(
            GeometryReader { g in
                Color.clear.preference(key: VoiceHoldZoneFrameKey.self,
                                       value: [z: g.frame(in: .global)])
            }
        )
    }
}

// MARK: - 区 / 坐标上报

/// 按住说话时手指落在哪个功能区。
enum VoiceHoldZone: String, Hashable, CaseIterable {
    /// 默认区：松手发送语音（走现有 `deliverVoice` 链路）。
    case send
    /// 左侧「取消」：松手丢弃这一段（删文件）。
    case cancel
    /// 右侧「滑到这里 转文字」：松手转文字**填进输入框**，不直接发。
    case toText
}

/// 两枚区按钮的全局坐标（`[VoiceHoldZone: CGRect]`）。
/// `ChatView` 的 `DragGesture(coordinateSpace: .global)` 拿它做命中判定。
struct VoiceHoldZoneFrameKey: PreferenceKey {
    static var defaultValue: [VoiceHoldZone: CGRect] = [:]
    static func reduce(value: inout [VoiceHoldZone: CGRect],
                       nextValue: () -> [VoiceHoldZone: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - 形状

/// 斜角大胶囊：两端半圆、整体向右斜（"/" 方向，类似斜体）。
/// 用平行四边形思路：先画内缩的胶囊，再按 `x' = x - (s / h) * y` 做切变，重心仍在 rect 内。
struct SlantedCapsule: Shape {
    var slant: CGFloat = 12

    func path(in rect: CGRect) -> Path {
        let s = min(slant, max(0, rect.width * 0.2))
        let h = max(1, rect.height)
        let body = CGRect(x: rect.minX + s / 2, y: rect.minY,
                          width: max(0, rect.width - s), height: rect.height)
        let rounded = Path(roundedRect: body, cornerRadius: rect.height / 2, style: .continuous)
        let k = s / h
        // y = minY 时 x 右移 +s/2（顶边偏右）；y = maxY 时 x 左移 -s/2（底边偏左）
        let t = CGAffineTransform(a: 1, b: 0, c: -k, d: 1, tx: k * rect.minY + s / 2, ty: 0)
        return rounded.applying(t)
    }
}

/// 绿色气泡朝下的小尾巴。
struct VoiceBubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.maxY),
                       control: CGPoint(x: rect.midX + rect.width * 0.22, y: rect.maxY * 0.45))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY),
                       control: CGPoint(x: rect.midX - rect.width * 0.22, y: rect.maxY * 0.45))
        p.closeSubpath()
        return p
    }
}
