import SwiftUI
import UIKit
import PhotosUI

// MARK: - 聊天配置（2026-12-11 新建，照用户给的竞品截图逐项落地）
//
// 结构（顺序与截图一致）：
//   上下文（自动压缩/固定上下文 → 省钱包/均衡/长记忆/自定义 → 输入/回复上限 → 最多带原文+滑杆）
//   聊天气泡（实时预览 → 显示/不显示气泡 → 对方气泡颜色 / 我的气泡颜色）
//   显示（括号内容变浅 → 头像显示）
//   主动消息（后台接收主动消息 + 说明）
//
// 数据来源分两类：
// 1) **上下文四项接真接口**：`GET/POST /v1/context/config`（scope=user），
//    与「上下文与记忆」二级页同一套字段，改完立刻保存；保存失败**明确提示**，不假装成功。
// 2) **外观类全存本机 `@AppStorage`**（气泡样式 / 颜色 / 括号变浅 / 头像显示 / 主动消息）。
//    ⚠️ 其中 `aevisChatParenDim` / `aevisChatAvatarMode` 会同步写一份 ChatView 正在读的旧键
//    （`annotDim` / `avatarMode`），所以这两个开关**现在就是生效的**；
//    气泡样式与气泡颜色目前只有本页预览在消费，ChatView 侧尚未读取（不在本次可改范围）。
struct ChatConfigView: View {
    @EnvironmentObject private var session: Session
    /// 返回用（左上角磨砂返回胶囊）。本页 2026-12-14 起不再走系统导航栏。
    @Environment(\.dismiss) private var dismiss

    // MARK: 上下文（服务端）
    @State private var cfg = ContextConfigData()
    @State private var saving = false
    @State private var tip = ""
    /// 滑杆的本地值（松手才 POST，避免拖一下就发一堆请求）。
    @State private var rawSlider: Double = 100

    // MARK: 聊天气泡 / 显示 / 主动消息（本机）
    @AppStorage(ChatCfgKey.bubbleStyle) private var bubbleStyle = 0
    @AppStorage(ChatCfgKey.peerColor) private var peerColorHex = ChatCfgKey.peerColorDefault
    @AppStorage(ChatCfgKey.myColor) private var myColorHex = ChatCfgKey.myColorDefault
    @AppStorage(ChatCfgKey.parenDim) private var parenDim = true
    @AppStorage(ChatCfgKey.avatarMode) private var avatarMode = 0
    /// 复用全局保活键 `aevisKeepAlive`：真正被 `BackgroundKeepAlive` / ProactiveCenter 读取的就是它，
    /// 和设置页「后台保持在线」是同一个开关（两边操作互相可见）。
    @AppStorage("aevisKeepAlive") private var keepAlive = true
    @AppStorage(ChatCfgKey.bubbleBgImage) private var bubbleBgImage = ""
    @AppStorage(ChatCfgKey.bubbleAccessory) private var bubbleAccessory = ""
    @State private var bgPickerItem: PhotosPickerItem?

    /// 正在选颜色的行（nil = 不弹）。
    @State private var colorTarget: ColorTarget?

    private let memoryTabs = ["自动压缩", "固定上下文"]
    private let tierTabs = ["省钱", "均衡", "长记忆", "自定义"]
    private let bubbleTabs = ["显示气泡", "不显示气泡"]
    private let avatarTabs = ["双方都显示", "只显示角色", "都不显示"]
    private let presets: [(String, String)] = [
        ("#F1EFF4", "浅灰"), ("#F3E7DA", "奶油"), ("#E7EEF9", "天蓝"), ("#E9F3E6", "薄荷"),
        ("#FBEAEF", "樱粉"), ("#EFE9FB", "薰衣草"), ("#2F3A56", "墨蓝"), ("#3A4256", "石墨")
    ]

    private enum ColorTarget: String, Identifiable {
        case peer, mine
        var id: String { rawValue }
    }

    var body: some View {
        // 2026-12-14：顶栏换成 `AEBackPill`（用户参考图里那颗「‹ 聊天配置」磨砂胶囊），
        // 导航栏整条藏掉 —— 和 ToolsView / CharacterSettingsView 同一套做法。
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(spacing: AE.groupGap) {
                    groupTitle("上下文")
                    contextCard

                    groupTitle("聊天气泡")
                    bubbleCard

                    groupTitle("显示")
                    displayCard

                    groupTitle("主动消息")
                    proactiveCard

                    if !tip.isEmpty {
                        Text(tip)
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 40)
            }
        }
        // 整页透明：背景由全局 AppBackground 提供
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .hidesCapsuleDock()
        .task { await load() }
        .onAppear { importLegacyKeysOnce() }
        .onChange(of: parenDim) { v in
            // ChatView 读的是 annotDim，这里同步一份，开关立刻生效
            UserDefaults.standard.set(v, forKey: ChatCfgKey.legacyParenDim)
        }
        .onChange(of: avatarMode) { v in
            UserDefaults.standard.set(v, forKey: ChatCfgKey.legacyAvatarMode)
        }
        .onChange(of: keepAlive) { on in
            // 关掉立刻停静音音频，跟设置页「后台保持在线」的行为一致
            if !on { BackgroundKeepAlive.shared.stop() }
        }
        .sheet(item: $colorTarget) { target in
            colorPickerSheet(target)
        }
    }

    // MARK: - 顶栏（2026-12-14）

    /// 左上角磨砂返回胶囊：「‹ 聊天配置」（用户参考图里那颗就是它）。
    private var topBar: some View {
        HStack(spacing: 0) {
            AEBackPill(title: "聊天配置") { dismiss() }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    // MARK: - 上下文

    private var contextCard: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                SegmentedTabs(tabs: memoryTabs,
                              selected: Binding(
                                get: { cfg.memoryMode == "recent" ? 1 : 0 },
                                set: { idx in
                                    cfg.memoryMode = idx == 1 ? "recent" : "auto"
                                    Task { await save() }
                                }),
                              height: 34, fontSize: 12.5)
                SegmentedTabs(tabs: tierTabs,
                              selected: Binding(
                                get: { Self.tierIndex(cfg.tier) },
                                set: { idx in
                                    cfg.tier = Self.tierValue(idx)
                                    Task { await save() }
                                }),
                              height: 34, fontSize: 12.5)
            }

            divider

            valueRow(title: "输入 / 回复上限", value: "\(charText(cfg.maxContextChars)) / \(numberText(cfg.maxReplyChars))")

            divider

            VStack(alignment: .leading, spacing: 6) {
                valueRow(title: "最多带原文", value: "\(Int(rawSlider)) 条")
                Slider(value: $rawSlider, in: 0...200, step: 10,
                       onEditingChanged: { editing in
                           guard !editing else { return }
                           cfg.maxRawMsgs = Int(rawSlider)
                           Task { await save() }
                       })
                .tint(AE.accent)
            }

            divider

            NavigationLink {
                ContextMemoryView()
                    .environmentObject(session)
            } label: {
                HStack(spacing: 0) {
                    Text("更多上下文设置")
                        .font(.ae(size: 14.5))
                        .foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 8)
                    Text("记忆与摘要")
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                    chevron
                }
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            hint("自动压缩会把较早的聊天整理成前提摘要；固定上下文则原样带上最近的消息。")
        }
    }

    // MARK: - 聊天气泡

    private var bubbleCard: some View {
        card {
            bubblePreview

            SegmentedTabs(tabs: bubbleTabs,
                          selected: $bubbleStyle,
                          height: 34, fontSize: 12.5)

            divider

            Button { colorTarget = .peer } label: {
                HStack(spacing: 8) {
                    Text("对方气泡颜色")
                        .font(.ae(size: 14.5))
                        .foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 8)
                    Circle()
                        .fill(Color(aevisHex: peerColorHex))
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(AE.textSecondary.opacity(0.28), lineWidth: 1))
                    chevron
                }
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            divider

            Button { colorTarget = .mine } label: {
                HStack(spacing: 8) {
                    Text("我的气泡颜色")
                        .font(.ae(size: 14.5))
                        .foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 8)
                    Circle()
                        .fill(Color(aevisHex: myColorHex))
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(AE.textSecondary.opacity(0.28), lineWidth: 1))
                    chevron
                }
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            divider

            // 2026-12-18：气泡模板（一套 = 对方色 + 我方色）+ 自定义底图 + 小配件
            VStack(alignment: .leading, spacing: 8) {
                Text("气泡模板")
                    .font(.ae(size: 13.5))
                    .foregroundStyle(AE.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Self.templates, id: \.name) { tp in
                            Button {
                                peerColorHex = tp.peer
                                myColorHex = tp.mine
                            } label: {
                                VStack(spacing: 4) {
                                    HStack(spacing: 2) {
                                        Circle().fill(Color(aevisHex: tp.peer)).frame(width: 16, height: 16)
                                        Circle().fill(Color(aevisHex: tp.mine)).frame(width: 16, height: 16)
                                    }
                                    Text(tp.name).font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.35)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            divider

            PhotosPicker(selection: $bgPickerItem, matching: .images) {
                HStack(spacing: 8) {
                    Text("自定义气泡底图")
                        .font(.ae(size: 14.5)).foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 8)
                    Text(bubbleBgImage.isEmpty ? "未设置" : "已设置")
                        .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    chevron
                }
                .frame(height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onChange(of: bgPickerItem) { _ in saveBubbleBg() }

            if !bubbleBgImage.isEmpty {
                divider
                Button {
                    bubbleBgImage = ""
                    bubbleBgImageFile().map { try? FileManager.default.removeItem(at: $0) }
                } label: {
                    HStack { Text("清除气泡底图").font(.ae(size: 14.5)).foregroundStyle(.red); Spacer() }
                        .frame(height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            divider

            VStack(alignment: .leading, spacing: 8) {
                Text("小配件（气泡角上的小装饰）")
                    .font(.ae(size: 13.5)).foregroundStyle(AE.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Button { bubbleAccessory = "" } label: {
                            Text("无").font(.ae(size: 13)).foregroundStyle(
                                bubbleAccessory.isEmpty ? AE.accent : AE.textSecondary)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 10)
                                    .fill(Color.white.opacity(bubbleAccessory.isEmpty ? 0.6 : 0.3)))
                        }.buttonStyle(.plain)
                        ForEach(Self.accessories, id: \.self) { e in
                            Button { bubbleAccessory = e } label: {
                                Text(e).font(.system(size: 22))
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 10)
                                        .fill(Color.white.opacity(bubbleAccessory == e ? 0.6 : 0.3)))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    static let templates: [(name: String, peer: String, mine: String)] = [
        ("默认", "#F1EFF4", "#2F3A56"),
        ("奶油", "#F3E7DA", "#E8913F"),
        ("薄荷", "#E9F3E6", "#3E8E6E"),
        ("樱粉", "#FBEAEF", "#E05C86"),
        ("天蓝", "#E7EEF9", "#3E6BB5"),
        ("暗夜", "#2B2F3A", "#5B4B8A"),
    ]

    static let accessories: [String] = ["✨", "💗", "🐾", "🎀", "⭐", "🌸"]

    /// 保存照片选择器的底图到 Documents/aevis-bubble-bg.jpg。
    private func saveBubbleBg() {
        guard let item = bgPickerItem else { return }
        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let img = UIImage(data: data),
                      let jpg = img.jpegData(compressionQuality: 0.8) else { return }
                let url = bubbleBgImageFile()
                if let url { try? jpg.write(to: url) }
                await MainActor.run { bubbleBgImage = "aevis-bubble-bg.jpg" }
            } catch { }
        }
    }

    private func bubbleBgImageFile() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("aevis-bubble-bg.jpg")
    }

    /// 实时预览：浅色对方气泡 + 深色我方气泡，颜色/样式跟着上面的选择走。
    private var bubblePreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                previewAvatar
                bubble(text: "今天的晚霞好好看（托着下巴看窗外）\n你看到了吗？",
                       fill: Color(aevisHex: peerColorHex),
                       textColor: previewTextColor(peerColorHex),
                       alignedTrailing: false)
                Spacer(minLength: 24)
            }
            HStack(alignment: .top, spacing: 8) {
                Spacer(minLength: 24)
                bubble(text: "看到啦！整片天都变成粉紫色了",
                       fill: Color(aevisHex: myColorHex),
                       textColor: previewTextColor(myColorHex),
                       alignedTrailing: true)
                previewAvatar
            }
        }
        .padding(.vertical, 4)
    }

    private var previewAvatar: some View {
        ZStack {
            Circle().fill(
                LinearGradient(colors: [AE.accentLift, AE.accentDeep],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            Text(previewInitial)
                .font(.ae(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: 26, height: 26)
        .opacity(avatarMode == 2 ? 0.25 : 1)
    }

    /// 预览头像上的字：取当前账号首字（不写死任何人名）。
    private var previewInitial: String {
        for ch in session.email where !ch.isWhitespace && ch != "@" {
            return String(ch).uppercased()
        }
        return "A"
    }

    @ViewBuilder
    private func bubble(text: String, fill: Color, textColor: Color,
                        alignedTrailing: Bool) -> some View {
        if bubbleStyle == 0 {
            Text(text)
                .font(.ae(size: 13))
                .foregroundStyle(textColor)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: 240, alignment: alignedTrailing ? .trailing : .leading)
        } else {
            Text(text)
                .font(.ae(size: 13))
                .foregroundStyle(AE.textPrimary)
                .padding(.vertical, 2)
                .frame(maxWidth: 240, alignment: alignedTrailing ? .trailing : .leading)
        }
    }

    /// 浅底配深字、深底配白字：按亮度粗判一下，预览不会出现「白字白底」。
    private func previewTextColor(_ hex: String) -> Color {
        let lum = Color(aevisHex: hex).aevisLuminance
        return lum > 0.65 ? AE.textPrimary : Color.white
    }

    // MARK: - 显示

    private var displayCard: some View {
        card {
            HStack(spacing: 8) {
                Text("括号内容变浅")
                    .font(.ae(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Toggle("", isOn: $parenDim)
                    .labelsHidden()
                    .tint(AE.accent)
            }
            .frame(height: 44)

            hint("聊天里（这样）的括号内容会用更浅的灰显示，读起来更像旁白。")

            divider

            Text("头像显示")
                .font(.ae(size: 14.5))
                .foregroundStyle(AE.textPrimary)

            SegmentedTabs(tabs: avatarTabs, selected: $avatarMode,
                          height: 34, fontSize: 12)
        }
    }

    // MARK: - 主动消息

    private var proactiveCard: some View {
        card {
            HStack(spacing: 8) {
                Text("后台接收主动消息")
                    .font(.ae(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Toggle("", isOn: $keepAlive)
                    .labelsHidden()
                    .tint(AE.accent)
            }
            .frame(height: 44)

            hint("角色定了唤醒器时保持后台运行，到点及时收到，略耗电量。")
        }
    }

    // MARK: - 颜色选择

    private func colorPickerSheet(_ target: ColorTarget) -> some View {
        let current = target == .peer ? peerColorHex : myColorHex
        return VStack(alignment: .leading, spacing: 16) {
            Text(target == .peer ? "对方气泡颜色" : "我的气泡颜色")
                .font(.ae(size: AE.sectionTitle, weight: .semibold))
                .foregroundStyle(AE.textPrimary)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4),
                      spacing: 12) {
                ForEach(presets, id: \.0) { hex, name in
                    Button {
                        if target == .peer { peerColorHex = hex } else { myColorHex = hex }
                        colorTarget = nil
                    } label: {
                        VStack(spacing: 6) {
                            Circle()
                                .fill(Color(aevisHex: hex))
                                .frame(width: 44, height: 44)
                                .overlay(
                                    Circle().stroke(current.lowercased() == hex.lowercased()
                                                    ? AE.accent : AE.textSecondary.opacity(0.22),
                                                    lineWidth: current.lowercased() == hex.lowercased() ? 2 : 1)
                                )
                            Text(name)
                                .font(.ae(size: 11))
                                .foregroundStyle(AE.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        // iPad 自适应：取色 sheet 内容封顶 560pt；iPhone 不受影响。
        .frame(maxWidth: 560)
        .presentationDetents([.height(260)])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 组件

    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11.5, weight: .medium))
            .foregroundStyle(AE.textSecondary.opacity(0.75))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
            .padding(.top, 4)
    }

    /// 卡片：白底（磨砂玻璃）+ 圆角 16，照截图。
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .glassCard(cornerRadius: 16, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    /// 行：左标题 + 右值（无箭头）。
    private func valueRow(title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.ae(size: 14.5))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.ae(size: 13.5))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
        }
        .frame(height: 30)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.ae(size: 11.5, weight: .semibold))
            .foregroundStyle(AE.textSecondary.opacity(0.45))
            .padding(.leading, 8)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
    }

    // MARK: - 数字显示

    private func numberText(_ v: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    /// 65536 → "64K"；1024 以下原样。
    private func charText(_ v: Int) -> String {
        if v >= 1024 { return "\(v / 1024)K" }
        return "\(v)"
    }

    private static func tierIndex(_ tier: String) -> Int {
        switch tier {
        case "economy": return 0
        case "balanced": return 1
        case "custom": return 3
        default: return 2
        }
    }

    private static func tierValue(_ idx: Int) -> String {
        switch idx {
        case 0: return "economy"
        case 1: return "balanced"
        case 3: return "custom"
        default: return "long"
        }
    }

    // MARK: - 数据

    private func load() async {
        do {
            let json = try await APIClient.contextConfig(token: session.token)
            let d = (json["data"] as? [String: Any]) ?? json
            let parsed = ContextConfigData.parse((d["effective"] as? [String: Any]) ?? d)
            await MainActor.run {
                cfg = parsed
                rawSlider = Double(min(max(parsed.maxRawMsgs, 0), 200))
                tip = ""
            }
        } catch {
            // 读不到就保持默认值，但**明确说明**，不假装是服务端配置
            await MainActor.run {
                rawSlider = Double(min(max(cfg.maxRawMsgs, 0), 200))
                tip = "上下文配置读取失败：\(error.localizedDescription)。当前显示默认值，改动仍会尝试保存。"
            }
        }
    }

    private func save() async {
        guard let token = session.token, !token.isEmpty else {
            await MainActor.run { tip = "未登录：上下文设置没保存到服务器" }
            return
        }
        await MainActor.run { saving = true }
        do {
            _ = try await APIClient.contextSaveConfig(token: token, scope: "user", body: cfg.body)
            await MainActor.run { saving = false; tip = "" }
        } catch {
            await MainActor.run {
                saving = false
                tip = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    /// 首次进来把 ChatView 的旧键值带进来（只在本地还没这个键时做，绝不覆盖用户已有选择）。
    private func importLegacyKeysOnce() {
        let d = UserDefaults.standard
        if d.object(forKey: ChatCfgKey.parenDim) == nil,
           let v = d.object(forKey: ChatCfgKey.legacyParenDim) as? Bool {
            parenDim = v
        }
        if d.object(forKey: ChatCfgKey.avatarMode) == nil,
           let v = d.object(forKey: ChatCfgKey.legacyAvatarMode) as? Int {
            avatarMode = v
        }
    }
}

// MARK: - 键名（集中在这里，报告与其它页面都以这份为准）

enum ChatCfgKey {
    /// 0 显示气泡 / 1 不显示气泡
    static let bubbleStyle = "aevisChatBubbleStyle"
    /// 对方气泡颜色（hex 字符串）
    static let peerColor = "aevisChatPeerBubbleColor"
    static let peerColorDefault = "#F1EFF4"
    /// 我的气泡颜色（hex 字符串）
    static let myColor = "aevisChatMyBubbleColor"
    static let myColorDefault = "#2F3A56"
    /// 括号内容变浅（Bool，默认开）
    static let parenDim = "aevisChatParenDim"
    /// 头像显示 0 双方 / 1 只角色 / 2 都不显示
    static let avatarMode = "aevisChatAvatarMode"
    /// 自定义气泡底图文件名（存 Documents/ 下）；空 = 不用底图
    static let bubbleBgImage = "aevisChatBubbleBgImage"
    /// 气泡小配件（emoji 字符串）；空 = 不加
    static let bubbleAccessory = "aevisChatBubbleAccessory"

    /// ChatView 现存旧键：同步写入，保证上面两个开关**当前就生效**。
    static let legacyParenDim = "annotDim"
    static let legacyAvatarMode = "avatarMode"
}

// MARK: - hex 字符串 ⇄ Color（本文件私有能力，不动全局 Color 扩展）

extension Color {
    /// `"#F1EFF4"` → Color；解析失败回落次要文字色（不崩）。
    init(aevisHex: String) {
        var s = aevisHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else {
            self = AE.textSecondary
            return
        }
        self = Color.hex(v)
    }

    /// 粗略亮度（0…1），只用于「浅底深字 / 深底白字」判断。
    var aevisLuminance: Double {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)
    }
}
