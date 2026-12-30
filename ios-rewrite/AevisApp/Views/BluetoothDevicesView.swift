import SwiftUI

/// 设置 → 蓝牙设备：扫描附近的 BLE 设备、查看服务/特征、读值与 AI 工具总开关。
struct BluetoothDevicesView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var hub = BluetoothCenter.shared
    @AppStorage("aevisAITool_bluetooth") private var aiToolOn = true
    @State private var busyName = ""
    @State private var readResult = ""

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    AEBackPill(title: "蓝牙设备") { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)

                Text("用 Apple 官方 CoreBluetooth 在本机直连蓝牙低功耗（BLE）设备，不经过服务器。只能控制 BLE GATT 设备；经典蓝牙耳机等音频设备不受第三方 App 控制。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)

                card {
                    HStack(spacing: 12) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 17)).foregroundStyle(AE.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hub.stateText).font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                            Text(hub.authorizationText).font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                        }
                        Spacer(minLength: 6)
                        if hub.stateText == "蓝牙未开启，请打开系统蓝牙" || hub.authorizationText == "没有蓝牙权限，请到系统设置 → Aevis 里打开蓝牙" {
                            Button("去设置") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }
                            .font(.ae(size: 13, weight: .semibold)).buttonStyle(.plain).foregroundStyle(AE.accent)
                        }
                    }
                }

                card {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").foregroundStyle(AE.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("允许 AI 控制蓝牙设备").font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                            Text("开启后 AI 可扫描、连接、读写你附近的 BLE 设备（例如 BLE 灯、智能锁、心率带）。")
                                .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                        }
                        Spacer(minLength: 6)
                        Toggle("", isOn: $aiToolOn).labelsHidden().tint(AE.accentDeep).scaleEffect(0.85)
                    }
                }

                Button {
                    if hub.isScanning { hub.stopScan() } else { hub.startScan(seconds: 10) }
                } label: {
                    Text(hub.isScanning ? "正在扫描… 点按停止" : "扫描附近的蓝牙设备")
                        .font(.ae(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                if !hub.connectError.isEmpty {
                    Text(hub.connectError).font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                }

                if hub.isScanning || !hub.devices.isEmpty {
                    HStack {
                        Text("附近设备（\(hub.devices.count)）").font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.textSecondary)
                        Spacer()
                        if hub.isScanning { ProgressView().scaleEffect(0.7) }
                    }
                    if hub.devices.isEmpty && !hub.isScanning {
                        Text("没有发现 BLE 设备。请确认设备已开机并处于可发现状态，再点扫描。")
                            .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    }
                    ForEach(hub.devices) { d in
                        deviceRow(d)
                    }
                }

                if !hub.connectedName.isEmpty {
                    HStack {
                        Image(systemName: "link").foregroundStyle(AE.accent)
                        Text("已连接：\(hub.connectedName)").font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                        Spacer()
                        Button("断开") { hub.disconnect() }.font(.ae(size: 12.5)).foregroundStyle(AE.accent).buttonStyle(.plain)
                    }
                    card {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("服务与特征（\(hub.services.count) 个服务）")
                                .font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.textPrimary)
                            if hub.services.isEmpty {
                                Text("正在读取服务…").font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                            }
                            ForEach(hub.services) { s in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("服务 \(s.uuid)\(s.name.isEmpty ? "" : " · \(s.name)")")
                                        .font(.ae(size: 11.5, weight: .semibold)).foregroundStyle(AE.textSecondary)
                                        .textSelection(.enabled)
                                    ForEach(s.characteristics) { c in
                                        HStack(alignment: .top, spacing: 8) {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text("\(c.uuid)\(c.name.isEmpty ? "" : " · \(c.name)")")
                                                    .font(.ae(size: 12)).foregroundStyle(AE.textPrimary)
                                                Text("属性：\(c.properties.isEmpty ? "无" : c.properties)")
                                                    .font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary)
                                            }
                                            Spacer(minLength: 4)
                                            if c.canRead {
                                                Button(busyName == c.uuid ? "读取中" : "读取") {
                                                    busyName = c.uuid
                                                    readResult = ""
                                                    Task {
                                                        let text = await hub.toolRead(id: hub.connectedID?.uuidString ?? "", service: s.uuid, characteristic: c.uuid)
                                                        await MainActor.run {
                                                            readResult = text
                                                            busyName = ""
                                                        }
                                                    }
                                                }
                                                .font(.ae(size: 12, weight: .semibold)).foregroundStyle(AE.accent).buttonStyle(.plain)
                                                .disabled(busyName != "")
                                            }
                                        }
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                            if !readResult.isEmpty {
                                Text(readResult).font(.ae(size: 11.5)).foregroundStyle(AE.textPrimary).textSelection(.enabled)
                            }
                            if !hub.lastNotifyHex.isEmpty {
                                Text("最近通知：\(hub.lastNotifyHex)").font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("聊天里可以让 AI 读特征或写特征（例如向 BLE 灯的自定义特征写 01 开灯 / 00 关灯，具体协议取决于设备）。")
                        .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 40)
        }
        .appBackground()
        .toolbar(.hidden, for: .navigationBar)
        .hidesCapsuleDock()
    }

    private func deviceRow(_ d: BLEDevice) -> some View {
        let connected = hub.connectedID == d.id
        return HStack(spacing: 12) {
            Image(systemName: connected ? "dot.radiowaves.left.and.right" : "wave.3.right")
                .font(.system(size: 15, weight: .medium)).foregroundStyle(connected ? AE.accentDeep : AE.accent)
                .frame(width: 30, height: 30)
                .background(AE.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary).lineLimit(1)
                Text("信号 \(d.rssi) dBm · \(d.id.uuidString.prefix(8))…").font(.ae(size: 11)).foregroundStyle(AE.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if connected {
                Text("已连接").font(.ae(size: 12, weight: .semibold)).foregroundStyle(AE.accentDeep)
            } else {
                Button("连接") { hub.connect(d) }
                    .font(.ae(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(AE.accent.opacity(0.14), in: Capsule())
                    .foregroundStyle(AE.accentDeep).buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .glassCard(cornerRadius: 14, tintOpacity: 0.10)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(.horizontal, 12).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16, tintOpacity: 0.10)
    }
}
