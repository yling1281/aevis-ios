import SwiftUI
import AVFoundation
import UserNotifications
import CoreLocation
import EventKit
import HealthKit
import UniformTypeIdentifiers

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
                    .multilineTextAlignment(.center)
                    .foregroundStyle(call.errorText.isEmpty ? Color.white.opacity(0.65) : Color(red: 1.0, green: 0.78, blue: 0.36))
                    .padding(.top, 2)
                    .padding(.horizontal, 8)
                if !call.voiceNotice.isEmpty {
                    // 2026-12-30：MiniMax 未配置/失败改用系统中文语音时告知用户（不是错误）。
                    Text(call.voiceNotice)
                        .font(.caption2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color.white.opacity(0.55))
                        .padding(.horizontal, 8)
                }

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
                        // 2026-12-30：小气泡看不到整页状态，出问题时在这里显示原因（点气泡回到整页可看详情）。
                        if !call.errorText.isEmpty {
                            Text(call.errorText)
                                .font(.system(size: 9))
                                .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.36))
                                .lineLimit(1)
                                .frame(maxWidth: 110, alignment: .leading)
                        } else {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.7))
                            }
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
    @Environment(\.dismiss) private var dismiss
    @State private var key = MiniMaxVoice.apiKey
    @State private var group = MiniMaxVoice.groupId
    @State private var model = MiniMaxVoice.model
    @State private var voice = MiniMaxVoice.voiceId
    @State private var voices: [(id: String, name: String, tag: String)] = []
    @State private var loadingVoices = false
    @State private var toast = ""
    @State private var cloneURL: URL?
    @State private var cloneText = ""
    @State private var cloneVoiceID = ""
    @State private var cloning = false
    @State private var previewing = false
    @State private var demoAudioURL = ""
    @State private var previewPlayer: AVAudioPlayer?
    @State private var showAudioPicker = false
    /// 原生语音模式开关（2026-12-30）：打开后通话只用系统原生中文语音，不碰 MiniMax。
    @State private var nativeMode = MiniMaxVoice.nativeMode

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    AEBackPill(title: "语音通话 · MiniMax") { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)

                nativeModeCard
                apiCard
                cloneCard
                voiceListCard
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .appBackground()
        .toolbar(.hidden, for: .navigationBar)
        .hidesCapsuleDock()
        .fileImporter(isPresented: $showAudioPicker, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { pickAudio(url) }
        }
    }

    /// 原生语音模式卡片（2026-12-30）：系统原生语音 = 不依赖 MiniMax、免费、离线也能说。
    private var nativeModeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("通话语音")
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Toggle(isOn: $nativeMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("原生语音模式")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Text("用系统原生语音（中文）回复：不需要 MiniMax Key，不消耗额度。")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .tint(AE.accentDeep)
            .onChange(of: nativeMode) { on in
                MiniMaxVoice.nativeMode = on
            }
            Text(nativeMode
                 ? "当前：原生语音模式（系统原生语音）"
                 : (MiniMaxVoice.directConfigured
                    ? "当前：MiniMax 音色（失败时自动改用系统原生语音）"
                    : "当前：未填 MiniMax Key，自动使用系统原生语音"))
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textSecondary)
        }
        .padding(14).glassCard(cornerRadius: 16, tintOpacity: 0.12)
    }

    private var apiCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MiniMax 配置")
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            SecureField("MiniMax API Key", text: $key)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(10).background(Color.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            TextField("GroupId", text: $group)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(10).background(Color.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            TextField("模型（默认 speech-02-hd）", text: $model)
                .padding(10).background(Color.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            Text("打电话的语音优先用你自己的 MiniMax Key 和角色音色（不再用服务端 key，省我们的费用）。没填 Key、合成或播放失败时，会自动改用系统原生中文语音，照样能回话。不想用 MiniMax 可以打开上面的「原生语音模式」，全程用系统原生语音。")
                .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
            Button {
                MiniMaxVoice.apiKey = key; MiniMaxVoice.groupId = group
                MiniMaxVoice.model = model
                toast = "已保存"
            } label: {
                Text("保存").font(.ae(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(AE.accentDeep))
            }.buttonStyle(.plain)
        }
        .padding(14).glassCard(cornerRadius: 16, tintOpacity: 0.12)
    }

    private var voiceListCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的音色")
                    .font(.ae(size: 15, weight: .semibold)).foregroundStyle(AE.textPrimary)
                Spacer()
                Button { loadVoices() } label: {
                    Text(loadingVoices ? "获取中…" : "获取音色")
                        .font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.accent)
                }.buttonStyle(.plain)
            }
            if voices.isEmpty {
                Text("点「获取音色」拉取 MiniMax 系统音色；点一个就选中并保存。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
            }
            ForEach(voices, id: \.id) { v in
                Button {
                    voice = v.id; MiniMaxVoice.voiceId = v.id
                } label: {
                    HStack {
                        Text(v.name).font(.ae(size: 14)).foregroundStyle(AE.textPrimary)
                        if !v.tag.isEmpty {
                            Text(v.tag).font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                        }
                        Spacer()
                        if voice == v.id {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(AE.accent)
                        }
                    }
                    .padding(.vertical, 6)
                }.buttonStyle(.plain)
            }
            if !toast.isEmpty {
                Text(toast).font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
            }
        }
        .padding(14).glassCard(cornerRadius: 16, tintOpacity: 0.12)
    }

    private var cloneCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("克隆音色")
                .font(.ae(size: 15, weight: .semibold)).foregroundStyle(AE.textPrimary)
            Button {
                showAudioPicker = true
            } label: {
                Text(cloneURL == nil ? "选择音频样本" : "重新选择音频")
                    .font(.ae(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(AE.accentDeep))
            }.buttonStyle(.plain)
            if !cloneText.isEmpty {
                Text("识别到的文字（可改）")
                    .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                TextField("音频里的文字", text: $cloneText)
                    .padding(10).background(Color.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                Text("点「克隆并试听」：MiniMax 先生成一个试听音频（只按字数计费，不扣 9.9）。试听满意后再点「使用」——那时 MiniMax 才扣 ¥9.9，我们另收 ¥1 手续费。")
                    .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                Button {
                    startClone()
                } label: {
                    Text(cloning ? "克隆中…" : "克隆并试听")
                        .font(.ae(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(AE.accentDeep))
                }.buttonStyle(.plain).disabled(cloning)
            }
            if !cloneVoiceID.isEmpty {
                Button {
                    playDemo()
                } label: {
                    Text(previewing ? "播放中…" : "试听克隆音色")
                        .font(.ae(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(AE.accentDeep))
                }.buttonStyle(.plain).disabled(previewing)
                Text("试听不扣 9.9。满意后点「使用」：先扣 1 元手续费（100 墨点），再用这个音色首次合成（MiniMax 这时才扣 ¥9.9）。")
                    .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                Button {
                    activateClonedVoice()
                } label: {
                    Text("使用这个音色（¥1 手续费 + MiniMax ¥9.9）")
                        .font(.ae(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.hex(0x2F3A56)))
                }.buttonStyle(.plain).disabled(cloning)
            }
            if !toast.isEmpty { Text(toast).font(.ae(size: 12)).foregroundStyle(AE.textSecondary) }
        }
        .padding(14).glassCard(cornerRadius: 16, tintOpacity: 0.12)
    }

    private func loadVoices() {
        guard !loadingVoices else { return }
        loadingVoices = true
        Task {
            defer { Task { @MainActor in loadingVoices = false } }
            do {
                let d = try await APIClient.request("/v1/tts/voices")
                let data = (d["data"] as? [String: Any]) ?? d
                let arr = (data["voices"] as? [[String: Any]]) ?? []
                let list = arr.compactMap { x -> (String, String, String)? in
                    guard let id = x["id"] as? String, let n = x["name"] as? String else { return nil }
                    return (id, n, (x["tag"] as? String) ?? "")
                }
                await MainActor.run { voices = list }
            } catch {
                await MainActor.run { toast = "获取音色失败：\(error.localizedDescription)" }
            }
        }
    }

    private func pickAudio(_ url: URL) {
        cloneURL = url
        cloneText = ""
        cloneVoiceID = ""
        let token = Session.shared.token
        Task {
            let text = await VoiceTranscriber.transcribe(url: url, token: token)
            await MainActor.run { cloneText = text }
        }
    }

    private func startClone() {
        guard let url = cloneURL, !cloneText.isEmpty, !cloning else { return }
        guard MiniMaxVoice.directConfigured else {
            toast = "先填 MiniMax API Key 和 GroupId"
            return
        }
        cloning = true
        let sample = cloneText
        Task {
            do {
                let fileID = try await MiniMaxVoice.uploadSample(fileURL: url)
                let vid = "aevis_clone_" + String(Int(Date().timeIntervalSince1970))
                let res = try await MiniMaxVoice.cloneVoice(fileID: fileID, voiceID: vid, sampleText: sample)
                await MainActor.run {
                    cloneVoiceID = vid
                    demoAudioURL = res.demoAudio
                    toast = res.demoAudio.isEmpty ? "已克隆，可点「试听克隆音色」" : "克隆成功，正在试听…"
                    cloning = false
                }
                if !res.demoAudio.isEmpty {
                    playDemo()
                }
            } catch {
                await MainActor.run { toast = "克隆失败：\(error.localizedDescription)"; cloning = false }
            }
        }
    }

    /// 试听克隆音色：播放 MiniMax 返回的 demo_audio（不触发 9.9 克隆费）。
    private func playDemo() {
        guard !demoAudioURL.isEmpty else {
            // 没有 demo 链接才退回：用克隆音色合成一句（注意会触发 MiniMax 首次 T2A = 9.9）
            previewSound(action: "试听")
            return
        }
        guard let url = URL(string: demoAudioURL) else { return }
        previewing = true
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, let player = try? AVAudioPlayer(data: data) else { return }
            DispatchQueue.main.async {
                previewPlayer = player
                player.play()
                previewing = false
            }
        }.resume()
    }

    /// 「使用」：先扣 ¥1 手续费（100 墨点）→ 用克隆音色做一次 T2A（触发 MiniMax 9.9）→ 保存为当前音色。
    private func activateClonedVoice() {
        guard !cloneVoiceID.isEmpty, !cloning else { return }
        cloning = true
        let token = Session.shared.token
        let vid = cloneVoiceID
        Task {
            do {
                _ = try await APIClient.request("/v1/voice/clone/fee", method: "POST", body: [:], token: token)
            } catch {
                await MainActor.run { toast = "手续费扣款失败：\(error.localizedDescription)"; cloning = false }
                return
            }
            do {
                _ = try await MiniMaxVoice.synth(text: "你好呀，我是你的伙伴。", voice: vid, token: token)
                await MainActor.run {
                    voice = vid
                    MiniMaxVoice.voiceId = vid
                    MiniMaxVoice.addClonedVoice(vid)
                    toast = "已启用克隆音色"
                    cloning = false
                }
            } catch {
                await MainActor.run { toast = "启用失败：\(error.localizedDescription)"; cloning = false }
            }
        }
    }

    private func previewSound(action: String) {
        guard !cloneVoiceID.isEmpty, !previewing else { return }
        previewing = true
        Task {
            do {
                let data = try await MiniMaxVoice.synth(text: "你好呀，我是你的伙伴。今天想聊点什么？",
                                                        voice: cloneVoiceID, token: Session.shared.token)
                await MainActor.run {
                    previewPlayer = try? AVAudioPlayer(data: data)
                    previewPlayer?.play()
                    previewing = false
                }
            } catch {
                await MainActor.run { toast = "试听失败：\(error.localizedDescription)"; previewing = false }
            }
        }
    }
}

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
        .hidesCapsuleDock()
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

/// 角色设置 → 声音：给这个人设选一个音色（MiniMax 系统音色 + 已克隆音色），旁边有试听。
/// 每人设单独存 `aevisVoice_<personaID>`；通话时 `CallSession.speak` 用这个音色。
struct VoicePickView: View {
    let personaID: String
    let personaName: String
    @Environment(\.dismiss) private var dismiss
    @State private var voices: [(id: String, name: String, tag: String)] = []
    @State private var selected = ""
    @State private var loading = false
    @State private var tip = ""
    @State private var previewPlayer: AVAudioPlayer?
    @State private var playingVoice = ""

    private static let previewCache = NSMutableDictionary()

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    AEBackPill(title: "声音 · \(personaName.isEmpty ? "角色" : personaName)") { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)

                Text("这个人设打电话时用的声音。点一行选中；右边「试听」听一下。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)

                if loading && voices.isEmpty {
                    HStack { ProgressView(); Text("正在获取音色…").font(.ae(size: 13)).foregroundStyle(AE.textSecondary) }
                }
                ForEach(voices, id: \.id) { v in
                    HStack(spacing: 10) {
                        Button {
                            selected = v.id
                            MiniMaxVoice.setVoice(v.id, forPersona: personaID)
                            tip = "已为「\(personaName.isEmpty ? "角色" : personaName)」选择：\(v.name)"
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.name).font(.ae(size: 14, weight: .semibold))
                                        .foregroundStyle(AE.textPrimary)
                                    if !v.tag.isEmpty {
                                        Text(v.tag).font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                                    }
                                }
                                Spacer(minLength: 6)
                                if selected == v.id {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(AE.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button {
                            preview(v.id)
                        } label: {
                            Text(playingVoice == v.id ? "播放中" : "试听")
                                .font(.ae(size: 12, weight: .semibold))
                                .foregroundStyle(AE.accent)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.35)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 8).padding(.horizontal, 12)
                    .glassCard(cornerRadius: 14, tintOpacity: 0.10)
                }
                if !tip.isEmpty {
                    Text(tip).font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .appBackground()
        .toolbar(.hidden, for: .navigationBar)
        .hidesCapsuleDock()
        .task { await load() }
    }

    @MainActor
    private func load() async {
        selected = MiniMaxVoice.voice(forPersona: personaID)
        loading = true
        defer { loading = false }
        var list: [(String, String, String)] = []
        if let d = try? await APIClient.request("/v1/tts/voices") {
            let data = (d["data"] as? [String: Any]) ?? d
            let arr = (data["voices"] as? [[String: Any]]) ?? []
            list = arr.compactMap { x in
                guard let id = x["id"] as? String, let n = x["name"] as? String else { return nil }
                return (id, n, (x["tag"] as? String) ?? "")
            }
        }
        for cid in MiniMaxVoice.clonedVoices where !cid.isEmpty {
            if !list.contains(where: { $0.0 == cid }) { list.append((cid, "我的克隆音色", "克隆")) }
        }
        voices = list
    }

    private func preview(_ voiceID: String) {
        guard !voiceID.isEmpty else { return }
        if let cached = Self.previewCache[voiceID] as? Data {
            play(cached, id: voiceID); return
        }
        guard let url = URL(string: APIClient.activeLine.base + "/v1/tts/preview/\(voiceID).mp3") else { return }
        playingVoice = voiceID
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, !data.isEmpty else { return }
            DispatchQueue.main.async {
                Self.previewCache[voiceID] = data
                play(data, id: voiceID)
            }
        }.resume()
    }

    private func play(_ data: Data, id: String) {
        previewPlayer?.stop()
        previewPlayer = try? AVAudioPlayer(data: data)
        previewPlayer?.play()
        playingVoice = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if playingVoice == id { playingVoice = "" }
        }
    }
}

/// 聊天里的通话记录气泡（微信那种）：文字「已取消 / 通话时长 mm:ss」+ 电话图标。
/// 点一下 = 直接再打一通（`CallSession.start`）。
/// 2026-12-31：
///   - 方向：`info.direction == .outbound`（我拨出）时靠右（右上角，我方一侧）；
///     `.inbound`（对方打来）时靠左（左上角，对方一侧）；老记录缺省为 outbound。
///   - 底色：拨出用「我的气泡颜色」；来电用对方/角色的浅底色（`peerColorHex`），
///     文字颜色按底色深浅自动选白/深色，保证两种方向都看得清。
struct CallRecordBubble: View {
    let info: CallRecordInfo
    var onTap: () -> Void = {}

    @AppStorage(ChatCfgKey.myColor) private var myColorHex = ChatCfgKey.myColorDefault
    @AppStorage(ChatCfgKey.peerColor) private var peerColorHex = ChatCfgKey.peerColorDefault

    private var isOutgoing: Bool { info.direction == .outbound }

    private var bgHex: String { isOutgoing ? myColorHex : peerColorHex }

    private var bg: Color { Color(aevisHex: bgHex) }

    private var fg: Color {
        ChatView.isDarkHex(bgHex) ? .white : Color.hex(0x1E2D45)
    }

    var body: some View {
        HStack(spacing: 0) {
            if isOutgoing { Spacer(minLength: 0) }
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
            if !isOutgoing { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, alignment: isOutgoing ? .trailing : .leading)
        .accessibilityLabel(isOutgoing ? "拨出的通话记录，点按重拨" : "来电的通话记录，点按重拨")
    }
}

/// 角色设置 → AI 工具权限：给 AI 的各项能力单独开关（build 177 起全部默认开启，用户可逐项关掉）。
struct AIToolsSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var permTip = ""

    private struct Tool: Identifiable {
        let key: String
        let title: String
        let detail: String
        let icon: String
        var id: String { key }
    }

    private let tools: [Tool] = [
        Tool(key: "device", title: "设备信息", detail: "型号、系统版本、电量（只读）", icon: "iphone"),
        Tool(key: "clipboard", title: "剪贴板", detail: "读取你复制的文字 / 写入剪贴板", icon: "doc.on.clipboard"),
        Tool(key: "calculator", title: "计算器", detail: "让 AI 帮你算数", icon: "plus.forwardslash.minus"),
        Tool(key: "calendarRead", title: "查询日历", detail: "读取日历事件：今天 / 未来 N 天 / 指定某天", icon: "calendar"),
        Tool(key: "calendarWrite", title: "创建日历", detail: "往系统日历里加日程（标题、时间、地点、备注）", icon: "calendar.badge.plus"),
        Tool(key: "location", title: "当前位置", detail: "获取经纬度（约百米级，需定位权限）", icon: "location"),
        Tool(key: "weather", title: "天气", detail: "查当前所在地的实时天气（定位 → wttr.in 估算）", icon: "cloud.sun"),
        Tool(key: "remindersRead", title: "查询提醒", detail: "读取系统提醒事项（未完成 / 含已完成）", icon: "checklist"),
        Tool(key: "remindersWrite", title: "创建提醒", detail: "往提醒事项里加一条（可带到期时间）", icon: "plus.circle"),
        Tool(key: "localNotify", title: "本地提醒", detail: "让 AI 帮你设定时本地通知（即时 / 延时，最多 7 天）", icon: "bell"),
        Tool(key: "speak", title: "朗读", detail: "用系统语音把一段文字念出来（本机 TTS）", icon: "speaker.wave.2"),
        Tool(key: "health", title: "健康摘要", detail: "本机 Apple 健康读取：步数 / 心率 / 睡眠 / 运动摘要", icon: "heart.text.square"),
        // 2026-12-30（build 176）：苹果蓝牙（CoreBluetooth）与米家（局域网 miIO/MIoT）
        Tool(key: "bluetooth", title: "蓝牙设备", detail: "用 Apple 官方 CoreBluetooth 扫描、连接附近的 BLE 设备并读写特征", icon: "antenna.radiowaves.left.and.right"),
        Tool(key: "mihome", title: "米家设备", detail: "本机局域网直连已添加的米家设备，读取传感器 / 开关灯等", icon: "house"),
        // 2026-12-31（build 182）：米家云端（扫码登录后经小米云端控制，不要求同局域网）
        Tool(key: "mihomeCloud", title: "米家云端", detail: "用米家 App 扫码登录后，经小米云端列出设备、读写属性、执行动作", icon: "cloud"),
    ]

    // build 177：所有已真正实现的工具默认开启（与 DeviceTools.defaultOnCategories 一致），用户可逐项关闭。
    // 注意：「日志 / 日记」原先只有开关、没有实现，也没有本地日记存储，build 177 已从列表移除，避免假开关。
    @AppStorage("aevisAITool_device") private var t_device = true
    @AppStorage("aevisAITool_clipboard") private var t_clipboard = true
    @AppStorage("aevisAITool_calculator") private var t_calculator = true
    @AppStorage("aevisAITool_calendarRead") private var t_calendarRead = true
    @AppStorage("aevisAITool_calendarWrite") private var t_calendarWrite = true
    @AppStorage("aevisAITool_location") private var t_location = true
    @AppStorage("aevisAITool_weather") private var t_weather = true
    @AppStorage("aevisAITool_remindersRead") private var t_remindersRead = true
    @AppStorage("aevisAITool_remindersWrite") private var t_remindersWrite = true
    @AppStorage("aevisAITool_localNotify") private var t_localNotify = true
    @AppStorage("aevisAITool_speak") private var t_speak = true
    @AppStorage("aevisAITool_health") private var t_health = true
    @AppStorage("aevisAITool_bluetooth") private var t_bluetooth = true
    @AppStorage("aevisAITool_mihome") private var t_mihome = true
    @AppStorage("aevisAITool_mihomeCloud") private var t_mihomeCloud = true

    private func binding(for key: String) -> Binding<Bool> {
        switch key {
        case "device": return $t_device
        case "clipboard": return $t_clipboard
        case "calculator": return $t_calculator
        case "calendarRead": return $t_calendarRead
        case "calendarWrite": return $t_calendarWrite
        case "location": return $t_location
        case "weather": return $t_weather
        case "remindersRead": return $t_remindersRead
        case "remindersWrite": return $t_remindersWrite
        case "localNotify": return $t_localNotify
        case "speak": return $t_speak
        case "health": return $t_health
        case "bluetooth": return $t_bluetooth
        case "mihome": return $t_mihome
        case "mihomeCloud": return $t_mihomeCloud
        default: return .constant(false)
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("每个权限单独开关；开了 AI 才能用对应的工具，没开的会被拒绝。所有工具都默认开启、全部在本机执行；涉及系统数据（健康、日历、提醒、定位、通知、蓝牙）的工具第一次使用时会弹出系统授权。关掉某个开关后，AI 会如实告诉你需要来这里打开。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)

                ForEach(tools) { tool in
                    HStack(spacing: 12) {
                        Image(systemName: tool.icon)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(AE.accent)
                            .frame(width: 30, height: 30)
                            .background(AE.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.title)
                                .font(.ae(size: 14.5, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                            Text(tool.detail)
                                .font(.ae(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 6)
                        Toggle("", isOn: toggleBinding(for: tool.key))
                            .labelsHidden()
                            .tint(AE.accentDeep)
                            .scaleEffect(0.85)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .glassCard(cornerRadius: 14, tintOpacity: 0.10)
                }
                if !permTip.isEmpty {
                    Text(permTip)
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .appBackground()
        .aetopBackPill(title: "AI 工具权限", subtitle: "逐项授权 · 本机执行",
                       accessibilityText: "返回")
        .hidesCapsuleDock()
    }

    private func title(for key: String) -> String {
        tools.first(where: { $0.key == key })?.title ?? key
    }

    private func setTool(_ key: String, _ on: Bool) {
        if !on {
            binding(for: key).wrappedValue = false
            permTip = ""
            return
        }
        Task { @MainActor in
            let ok = await AIToolPermission.request(key)
            if ok {
                binding(for: key).wrappedValue = true
                permTip = ""
            } else {
                binding(for: key).wrappedValue = false
                permTip = "「\(title(for: key))」系统权限未开启，请到系统设置里允许后重试。"
            }
        }
    }

    private func toggleBinding(for key: String) -> Binding<Bool> {
        Binding(get: { binding(for: key).wrappedValue },
                set: { v in setTool(key, v) })
    }
}

/// 2026-12-18：AI 工具开关打开时真正去申请系统权限（HealthKit / 日历 / 提醒 / 定位 / 通知）。
enum AIToolPermission {
    @MainActor
    static func request(_ key: String) async -> Bool {
        switch key {
        case "health":
            // 2026-12-30（build 176）：健康数据改为本机 HealthKit 读取，统一走 HealthDataCenter。
            return await HealthDataCenter.shared.requestAuthorization()

        case "bluetooth":
            // 申请蓝牙权限（系统弹窗）并等蓝牙就绪。
            return await BluetoothCenter.requestPermission()

        case "mihome":
            // 米家走本机局域网直连，没有额外的系统权限；首次发包时系统会询问本地网络权限。
            return true

        case "mihomeCloud":
            // 米家云端走小米账号扫码登录（在连接器中心里），没有 iOS 系统权限要申请。
            return true

        case "calendarRead", "calendarWrite":
            let s = EKEventStore()
            if #available(iOS 17.0, *) {
                do { return try await s.requestFullAccessToEvents() } catch { return false }
            }
            return await withCheckedContinuation { c in
                s.requestAccess(to: .event) { ok, _ in c.resume(returning: ok) }
            }

        case "remindersRead", "remindersWrite":
            let s = EKEventStore()
            if #available(iOS 17.0, *) {
                do { return try await s.requestFullAccessToReminders() } catch { return false }
            }
            return await withCheckedContinuation { c in
                s.requestAccess(to: .reminder) { ok, _ in c.resume(returning: ok) }
            }

        case "location", "weather":
            return await LocationPermission.request()

        case "localNotify":
            do {
                return try await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound, .badge])
            } catch { return false }

        default:
                // 设备信息 / 剪贴板 / 计算器 / 朗读 没有单独的 iOS 系统权限
                return true
        }
    }
}

/// 定位权限（系统弹窗）的 async 包装。
final class LocationPermission: NSObject, CLLocationManagerDelegate {
    static let shared = LocationPermission()
    private let lm = CLLocationManager()
    private var cont: CheckedContinuation<Bool, Never>?

    private override init() {
        super.init()
        lm.delegate = self
    }

    @MainActor
    static func request() async -> Bool {
        let st = shared.lm.authorizationStatus
        if st == .authorizedWhenInUse || st == .authorizedAlways { return true }
        if st == .denied || st == .restricted { return false }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            shared.cont = c
            shared.lm.requestWhenInUseAuthorization()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let st = manager.authorizationStatus
        guard st != .notDetermined else { return }
        cont?.resume(returning: st == .authorizedWhenInUse || st == .authorizedAlways)
        cont = nil
    }
}
