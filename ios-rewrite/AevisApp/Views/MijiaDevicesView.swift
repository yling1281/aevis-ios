import SwiftUI

/// 设置 → 米家设备：添加/管理本地局域网 miIO / MIoT 设备（IP + token），并可测试连接。
struct MijiaDevicesView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("aevisAITool_mihome") private var aiToolOn = true
    @State private var devices: [MihomeDevice] = MihomeTools.loadDevices()
    @State private var newName = ""
    @State private var newIP = ""
    @State private var newToken = ""
    @State private var newModel = ""
    @State private var tip = ""
    @State private var tipIsError = false
    @State private var testing = ""
    @State private var discovering = false
    @State private var discovered: [MihomeDiscovered] = []

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    AEBackPill(title: "米家设备") { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)

                Text("在本地局域网直连米家设备（miIO / MIoT 协议，UDP 54321），数据只在这台手机和设备之间传输，不经过 Aevis 服务器。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)

                card {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").foregroundStyle(AE.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("允许 AI 控制米家设备").font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                            Text("开启后 AI 可以列出、读取、设置这里添加的设备（开关灯、亮度、色温、传感器读数等）。AI 只能操作下面已添加的设备。")
                                .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                        }
                        Spacer(minLength: 6)
                        Toggle("", isOn: $aiToolOn).labelsHidden().tint(AE.accentDeep).scaleEffect(0.85)
                    }
                }

                if !tip.isEmpty {
                    Text(tip).font(.ae(size: 12)).foregroundStyle(tipIsError ? Color.red.opacity(0.85) : AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 添加设备
                card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("添加设备").font(.ae(size: 14, weight: .semibold)).foregroundStyle(AE.textPrimary)
                        Text("需要设备的局域网 IP 和 32 位 token（米家 App 里的设备信息 / 路由器里可看到 IP；token 可用小米官方账号工具或既有备份获取，每台设备不同，重连 Wi-Fi 后可能变化）。手机与设备需连同一个局域网，首次使用请允许 Aevis 访问本地网络。")
                            .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        field("设备名称（给 AI 用的名字，如 客厅吸顶灯）", text: $newName, secure: false)
                        field("局域网 IP（如 192.168.1.23）", text: $newIP, secure: false, keyboard: .numbersAndPunctuation)
                        field("token（32 位十六进制）", text: $newToken, secure: true)
                        field("型号备注（可选，如 yeelink.light.color3）", text: $newModel, secure: false)
                        Button {
                            add()
                        } label: {
                            Text("添加到本机").font(.ae(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 已添加
                HStack {
                    Text("已添加的设备（\(devices.count)）").font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.textSecondary)
                    Spacer()
                }
                if devices.isEmpty {
                    Text("还没有添加设备。添加后 AI 就能在聊天里控制它（例如「把客厅吸顶灯调暗一点」）。")
                        .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                }
                ForEach(devices) { d in
                    card {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Image(systemName: "lightbulb.led").foregroundStyle(AE.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.name).font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                                    Text("\(d.ip)\(d.model.isEmpty ? "" : " · \(d.model)")").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                                }
                                Spacer(minLength: 6)
                                Button(testing == d.name ? "测试中…" : "测试连接") { test(d) }
                                    .font(.ae(size: 12.5, weight: .semibold)).buttonStyle(.plain).foregroundStyle(AE.accentDeep)
                                    .disabled(testing != "")
                                Button(role: .destructive) {
                                    MihomeTools.removeDevice(name: d.name)
                                    devices = MihomeTools.loadDevices()
                                } label: {
                                    Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(AE.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }
                            Text("token：\(masked(d.token))").font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                        }
                    }
                }

                // 发现
                Button {
                    discover()
                } label: {
                    Text(discovering ? "正在局域网广播发现…" : "发现局域网里回应 miIO 的设备（可选）")
                        .font(.ae(size: 13.5, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(AE.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(AE.accentDeep)
                }
                .buttonStyle(.plain)
                .disabled(discovering)
                ForEach(discovered) { item in
                    HStack {
                        Text("IP \(item.ip) · 设备号 \(item.deviceID)").font(.ae(size: 12)).foregroundStyle(AE.textPrimary)
                        Spacer()
                        Button("填入 IP") { newIP = item.ip }.font(.ae(size: 12, weight: .semibold)).foregroundStyle(AE.accent).buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .glassCard(cornerRadius: 12, tintOpacity: 0.08)
                }
                Text("说明：iOS 不允许读取其他 App（米家）的数据，所以 Aevis 无法直接读取米家 App 里的设备列表和 token，需要在这里手动填写一次。发现功能只对回应通用发现包的设备有效，填好 IP 和 token 后即可用。")
                    .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18).padding(.bottom, 40)
        }
        .appBackground()
        .toolbar(.hidden, for: .navigationBar)
        .hidesCapsuleDock()
    }

    private func masked(_ token: String) -> String {
        guard token.count > 8 else { return "••••" }
        return "\(token.prefix(4))••••••••\(token.suffix(4))"
    }

    private func field(_ placeholder: String, text: Binding<String>, secure: Bool, keyboard: UIKeyboardType = .default) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if secure {
                SecureField("", text: text, prompt: Text(placeholder).foregroundColor(AE.textSecondary.opacity(0.8)))
                    .font(.ae(size: 13.5)).foregroundStyle(AE.textPrimary)
                    .textInputAutocapitalization(.never).autocorrectionDisabled(true)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(AE.textPrimary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            } else {
                TextField("", text: text, prompt: Text(placeholder).foregroundColor(AE.textSecondary.opacity(0.8)))
                    .font(.ae(size: 13.5)).foregroundStyle(AE.textPrimary)
                    .keyboardType(keyboard).textInputAutocapitalization(.never).autocorrectionDisabled(true)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(AE.textPrimary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func add() {
        tipIsError = true
        if let err = MihomeTools.addDevice(name: newName, ip: newIP, token: newToken, model: newModel) {
            tip = err
            return
        }
        tipIsError = false
        tip = "已添加「\(newName)」，点「测试连接」验证能否连通。"
        newName = ""
        newIP = ""
        newToken = ""
        newModel = ""
        devices = MihomeTools.loadDevices()
    }

    private func discover() {
        discovering = true
        discovered = []
        tip = ""
        Task {
            let found = await Task.detached(priority: .userInitiated) { MihomeTools.discoverList(seconds: 3.0) }.value
            await MainActor.run {
                discovering = false
                discovered = found
                tip = found.isEmpty ? "没有设备回应通用发现包（很多米家设备默认不回应，可在路由器里查看设备 IP 后手动填写）。" : "发现到 \(found.count) 台设备，点「填入 IP」再补上名称和 token。"
                tipIsError = false
            }
        }
    }

    private func test(_ d: MihomeDevice) {
        testing = d.name
        tip = ""
        Task {
            let result = await Task.detached(priority: .userInitiated) { MihomeTools.testConnection(ip: d.ip, token: d.token) }.value
            await MainActor.run {
                testing = ""
                tip = result.ok ? "连接成功：\(d.name)（\(d.ip)）在线并响应握手。现在可以在聊天里让 AI 控制它。" : "连接失败：\(result.text)"
                tipIsError = !result.ok
            }
        }
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(.horizontal, 12).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16, tintOpacity: 0.10)
    }
}
