import SwiftUI

/// 语音通话整页（通话中全屏显示）。
///
/// 布局：角色头像（大圆）+ 名字 / 时长 → 中部字幕（我方 / 对方交替）→ 底部三颗按钮
/// （麦克风 / 挂断 / 最小化）。`CallSession.minimized == true` 时由外层换成 `CallBubbleView`。
struct CallView: View {
    @ObservedObject private var call = CallSession.shared

    private var elapsed: Int {
        guard let at = call.connectedAt else { return 0 }
        return max(0, Int(Date().timeIntervalSince(at)))
    }

    private func timeText(_ s: Int) -> String {
        String(format: "%02d:%02d", s / 60, s % 60)
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.black.opacity(0.92), Color.black.opacity(0.78),
                                    Color(red: 0.09, green: 0.10, blue: 0.16)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                Spacer(minLength: 44)
                PersonaAvatar(persona: call.persona, size: 132)
                    .overlay(Circle().stroke(Color.white.opacity(0.30), lineWidth: 3))
                    .shadow(color: .black.opacity(0.5), radius: 18, y: 6)
                Text(call.persona.name.isEmpty ? "Aevis" : call.persona.name)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(timeText(elapsed))
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.72))
                }
                Text(statusText)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.top, 2)

                subtitles
                Spacer(minLength: 8)
                controls
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 26)
        }
    }

    private var statusText: String {
        if !call.errorText.isEmpty { return call.errorText }
        if !call.stage.isEmpty { return call.stage }
        if call.speaking { return "对方正在说话…" }
        if call.listening { return "正在听你说…" }
        if call.muted { return "已静音" }
        return "通话中"
    }

    private var subtitles: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(call.captions) { c in
                        HStack(alignment: .top, spacing: 6) {
                            Text(c.speaker == .me ? "我" : call.persona.name)
                                .font(.caption2.bold())
                                .foregroundStyle(c.speaker == .me
                                                 ? Color.white.opacity(0.55)
                                                 : Color.accentColor)
                                .frame(width: 34, alignment: .leading)
                            Text(c.text)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.92))
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .id(c.id)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
            }
            .frame(maxHeight: 170)
            .onChange(of: call.captions.count) { _ in
                if let last = call.captions.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.06)))
    }

    private var controls: some View {
        HStack(spacing: 34) {
            controlButton(symbol: call.muted ? "mic.slash.fill" : "mic.fill",
                          label: call.muted ? "取消静音" : "静音",
                          tint: call.muted ? .white : .white.opacity(0.92),
                          bg: Color.white.opacity(0.14)) {
                call.toggleMute()
            }
            controlButton(symbol: "phone.down.fill", label: "挂断",
                          tint: .white, bg: Color(red: 0.90, green: 0.26, blue: 0.26), big: true) {
                call.end()
            }
            controlButton(symbol: "arrow.down.right.and.arrow.up.left",
                          label: "小气泡", tint: .white.opacity(0.92),
                          bg: Color.white.opacity(0.14)) {
                call.toggleMinimized()
            }
        }
    }

    private func controlButton(symbol: String, label: String, tint: Color,
                               bg: Color, big: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: big ? 24 : 20, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: big ? 68 : 56, height: big ? 68 : 56)
                    .background(Circle().fill(bg))
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .buttonStyle(.plain)
    }
}

/// 通话小气泡（最小化时浮在页面上方，点一下回到整页）。
struct CallBubbleView: View {
    @ObservedObject private var call = CallSession.shared

    private var elapsed: Int {
        guard let at = call.connectedAt else { return 0 }
        return max(0, Int(Date().timeIntervalSince(at)))
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                call.toggleMinimized()
            } label: {
                HStack(spacing: 8) {
                    PersonaAvatar(persona: call.persona, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(call.persona.name.isEmpty ? "Aevis" : call.persona.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            Button {
                call.end()
            } label: {
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color(red: 0.90, green: 0.26, blue: 0.26)))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.72))
                .overlay(Capsule(style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1))
        )
    }
}

/// 设置页里的「语音通话 · MiniMax」配置区（API Key / GroupId / 音色 ID + 克隆）。
struct MiniMaxVoiceSettingsView: View {
    @State private var key = MiniMaxVoice.apiKey
    @State private var group = MiniMaxVoice.groupId
    @State private var model = MiniMaxVoice.model
    @State private var voice = MiniMaxVoice.voiceId
    @State private var toast = ""
    @State private var cloning = false

    var body: some View {
        Form {
            Section {
                SecureField("MiniMax API Key", text: $key)
                TextField("GroupId", text: $group)
                TextField("模型（默认 speech-02-hd）", text: $model)
                TextField("音色 ID（默认 female-shaonv）", text: $voice)
            } header: {
                Text("MiniMax（打电话发语音用）")
            } footer: {
                Text("填了 Key + GroupId 就走你自己的 MiniMax 额度；不填走服务端默认音色。")
            }
            Section {
                Button {
                    MiniMaxVoice.apiKey = key
                    MiniMaxVoice.groupId = group
                    MiniMaxVoice.model = model
                    MiniMaxVoice.voiceId = voice
                    toast = "已保存"
                } label: {
                    Text("保存").frame(maxWidth: .infinity)
                }
            }
            if !toast.isEmpty {
                Section { Text(toast).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("语音通话")
    }
}

/// 聊天里的通话记录气泡（微信那种）：绿色气泡 + 文字「已取消 / 通话时长 mm:ss」+ 电话图标。
/// 点一下 = 直接再打一通（`CallSession.start`）。
struct CallRecordBubble: View {
    let info: CallRecordInfo
    let mine: Bool
    var onTap: () -> Void

    /// 2026-12-18：跟着用户的「我的气泡颜色」，不再写死绿色（用户：「气泡让用户自由选颜色」）。
    private var bg: Color {
        let hex = UserDefaults.standard.string(forKey: ChatCfgKey.myColor) ?? ChatCfgKey.myColorDefault
        return Color(aevisHex: hex)
    }

    private var fg: Color {
        let hex = UserDefaults.standard.string(forKey: ChatCfgKey.myColor) ?? ChatCfgKey.myColorDefault
        return ChatView.isDarkHex(hex) ? .white : Color(hex: 0x1E2D45)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Text(info.status)
                    .font(.ae(size: 15, weight: .medium))
                    .foregroundStyle(fg)
                Image(systemName: "phone.fill")
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(fg.opacity(0.8))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(bg))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("通话记录，点按重拨")
    }
}

/// 角色设置 → 不定时打电话：开关 + 频率（最短/最长间隔）+ 时间段。
/// 读写 `GET/POST /v1/push/autocall/self`（按登录账号存）。
struct AutoCallSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var enabled = false
    @State private var minMinutes = 60
    @State private var maxMinutes = 240
    @State private var windowStart = 9
    @State private var windowEnd = 22
    @State private var loaded = false
    @State private var saving = false
    @State private var tip = ""

    private let freqChoices = [15, 30, 60, 120, 240, 480, 720, 1440]

    private func minuteText(_ m: Int) -> String {
        if m < 60 { return "\(m) 分钟" }
        if m % 60 == 0 { return "\(m / 60) 小时" }
        return String(format: "%.1f 小时", Double(m) / 60.0)
    }

    private func hourText(_ h: Int) -> String { String(format: "%02d:00", h) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    AEBackPill(title: "不定时打电话") { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 14) {
                    Toggle(isOn: $enabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开启不定时打电话")
                                .font(.ae(size: 15, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                            Text("AI 会在这个时间段里，按频率随机打给你")
                                .font(.ae(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                        }
                    }
                    .tint(AE.accentDeep)
                }
                .padding(14)
                .glassCard(cornerRadius: 16, tintOpacity: 0.12)

                VStack(alignment: .leading, spacing: 10) {
                    Text("频率")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Picker("最短间隔", selection: $minMinutes) {
                        ForEach(freqChoices, id: \.self) { Text(minuteText($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Picker("最长间隔", selection: $maxMinutes) {
                        ForEach(freqChoices, id: \.self) { Text(minuteText($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Text("每次在你选的区间里随机挑一个时间")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
                .padding(14)
                .glassCard(cornerRadius: 16, tintOpacity: 0.12)

                VStack(alignment: .leading, spacing: 10) {
                    Text("时间段")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Picker("开始", selection: $windowStart) {
                        ForEach(0..<24, id: \.self) { Text(hourText($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Picker("结束", selection: $windowEnd) {
                        ForEach(0..<25, id: \.self) { Text(hourText($0 % 24)).tag($0 % 24) }
                    }
                    .pickerStyle(.menu)
                    Text("按北京时间（UTC+8）")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
                .padding(14)
                .glassCard(cornerRadius: 16, tintOpacity: 0.12)

                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        if saving { ProgressView().controlSize(.small) }
                        Text(saving ? "保存中…" : "保存")
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AE.accentDeep))
                }
                .buttonStyle(.plain)
                .disabled(saving)

                if !tip.isEmpty {
                    Text(tip)
                        .font(.ae(size: 12.5))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .appBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
    }

    @MainActor
    private func load() async {
        guard !loaded else { return }
        loaded = true
        guard let token = Session.shared.token else { return }
        if let d = try? await APIClient.request("/v1/push/autocall/self", token: token) {
            let x = (d["data"] as? [String: Any]) ?? d
            enabled = (x["enabled"] as? Bool) ?? false
            minMinutes = (x["minMinutes"] as? Int) ?? 60
            maxMinutes = (x["maxMinutes"] as? Int) ?? 240
            windowStart = (x["windowStart"] as? Int) ?? 9
            windowEnd = (x["windowEnd"] as? Int) ?? 22
        }
    }

    @MainActor
    private func save() async {
        guard let token = Session.shared.token else { tip = "请先登录"; return }
        saving = true
        defer { saving = false }
        do {
            _ = try await APIClient.request(
                "/v1/push/autocall/self", method: "POST",
                body: ["enabled": enabled, "minMinutes": minMinutes,
                       "maxMinutes": maxMinutes, "windowStart": windowStart,
                       "windowEnd": windowEnd],
                token: token)
            tip = enabled ? "已保存：AI 会按这个频率不定时打给你" : "已保存：不定时来电已关闭"
        } catch {
            tip = "保存失败：\(error.localizedDescription)"
        }
    }
}
