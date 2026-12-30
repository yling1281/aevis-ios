import SwiftUI
import UIKit
import CoreImage

/// 设置 → 连接器中心：统一查看与连接 Aevis 用到的各项外部能力。
/// 原则：只列真实可用的入口；尚未实现的能力明确标「暂不可连接」，不放死链。
struct ConnectorCenterView: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var health = HealthDataCenter.shared
    @ObservedObject private var bt = BluetoothCenter.shared
    @ObservedObject private var xiaomi = XiaomiCloudCenter.shared
    @ObservedObject private var netease = NeteaseSession.shared

    @AppStorage("aevisProactiveOn") private var proactiveOn = true
    @State private var notificationAuthorized = false
    @State private var notificationAsked = false
    @State private var hongguo = HongguoOfficialSession.load()
    @State private var showNeteaseLogin = false
    @State private var showHongguoLogin = false

    // MARK: 状态文案

    private var healthState: String {
        if !health.isAvailable { return "暂不可用" }
        switch health.authState {
        case "requested": return "已授权读取"
        case "notDetermined": return "未授权"
        case "unavailable": return "暂不可用"
        default: return "查看详情"
        }
    }

    private var bluetoothState: String {
        let text = bt.authorizationText
        if text.contains("允许") || text.contains("已授权") || text.contains("authorized") { return "已授权" }
        if text.contains("没有") || text.contains("拒绝") { return "未授权" }
        return "查看详情"
    }

    private var xiaomiState: String {
        if xiaomi.isLoggedIn { return "已登录 · \(xiaomi.devices.count) 台设备" }
        return "未登录"
    }

    private var neteaseState: String {
        if netease.loggedIn { return netease.nickname.isEmpty ? "已登录" : "已登录 · \(netease.nickname)" }
        return "未登录"
    }

    private var hongguoState: String {
        if hongguo.loggedIn { return hongguo.nickname.isEmpty ? "已登录" : "已登录 · \(hongguo.nickname)" }
        return "未登录"
    }

    // MARK: 页面

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("统一管理 Aevis 用到的系统权限与外部账号。账号凭据只保存在这台手机上（米家凭据存 Keychain），不经过 Aevis 服务器。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                proactiveCard

                sectionTitle("已接入")
                VStack(spacing: 0) {
                    NavigationLink { HealthDataView() } label: {
                        connectorRow(icon: "heart.text.square", title: "健康数据", detail: "Apple 健康 · 本机 HealthKit", state: healthState, stateOK: health.authState == "requested")
                    }.buttonStyle(.plain)
                    hairline
                    NavigationLink { BluetoothDevicesView() } label: {
                        connectorRow(icon: "antenna.radiowaves.left.and.right", title: "蓝牙设备", detail: "CoreBluetooth · BLE 扫描与读写", state: bluetoothState, stateOK: bluetoothState == "已授权")
                    }.buttonStyle(.plain)
                    hairline
                    NavigationLink { MijiaDevicesView() } label: {
                        connectorRow(icon: "house", title: "米家局域网设备", detail: "miIO / MIoT · 同 Wi-Fi 直连", state: "查看详情", stateOK: false)
                    }.buttonStyle(.plain)
                }
                .glassCard(cornerRadius: 16, tintOpacity: 0.10)

                sectionTitle("账号")
                VStack(spacing: 0) {
                    NavigationLink { XiaomiCloudView() } label: {
                        connectorRow(icon: "qrcode.viewfinder", title: "米家账号（云端）", detail: "米家 App 扫码登录 · 云端设备列表与属性读写", state: xiaomiState, stateOK: xiaomi.isLoggedIn)
                    }.buttonStyle(.plain)
                    hairline
                    if netease.loggedIn {
                        NavigationLink { NeteaseAccountView(onSignedOut: {}) } label: {
                            connectorRow(icon: "music.note", title: "网易云音乐", detail: "App 内登录 · 歌单、播放与每日推荐", state: neteaseState, stateOK: true)
                        }.buttonStyle(.plain)
                    } else {
                        Button { showNeteaseLogin = true } label: {
                            connectorRow(icon: "music.note", title: "网易云音乐", detail: "App 内网页登录", state: "未登录 · 去登录", stateOK: false)
                        }.buttonStyle(.plain)
                    }
                    hairline
                    Button { showHongguoLogin = true } label: {
                        connectorRow(icon: "play.rectangle", title: "红果短剧", detail: "官方扫码登录 · 观看记录与列表", state: hongguoState, stateOK: hongguo.loggedIn)
                    }.buttonStyle(.plain)
                }
                .glassCard(cornerRadius: 16, tintOpacity: 0.10)

                sectionTitle("系统权限")
                VStack(spacing: 0) {
                    Button { openNotification() } label: {
                        connectorRow(icon: "bell.badge", title: "通知", detail: "回复与主动消息的系统通知、声音和角标", state: notificationAuthorized ? "已开启" : (notificationAsked ? "未开启 · 去设置" : "未开启 · 点此开启"), stateOK: notificationAuthorized)
                    }.buttonStyle(.plain)
                    hairline
                    Button { openSettings() } label: {
                        connectorRow(icon: "location", title: "定位与系统设置", detail: "定位、日历、提醒、相机、麦克风等在系统设置里管理", state: "去系统设置", stateOK: false)
                    }.buttonStyle(.plain)
                }
                .glassCard(cornerRadius: 16, tintOpacity: 0.10)

                sectionTitle("暂不可连接")
                VStack(spacing: 0) {
                    disabledRow(icon: "waveform.path.ecg", title: "手环 / 运动健康", detail: "小米运动健康、华为健康的云端数据同步暂未实现；目前健康数据只来自 Apple 健康")
                    hairline
                    disabledRow(icon: "message", title: "信息 / 通讯录 / 邮件", detail: "暂未接入")
                    hairline
                    disabledRow(icon: "calendar", title: "日历 / 提醒事项 / 照片", detail: "AI 工具里可按需读取日历与提醒事项，这里暂不单独管理")
                }
                .glassCard(cornerRadius: 16, tintOpacity: 0.10)

                Text("说明：读取小米、华为手环的云端健康数据需要对应账号的登录 Cookie，目前没有实现，所以列表里不会显示成可用。")
                    .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 44)
        }
        .appBackground()
        .aetopBackPill(title: "连接器中心", subtitle: "权限 · 账号 · 设备", accessibilityText: "返回设置")
        .hidesCapsuleDock()
        .onAppear {
            hongguo = HongguoOfficialSession.load()
            if xiaomi.isLoggedIn { Task { await xiaomi.refresh(force: false) } }
        }
        .task {
            await refreshNotificationState()
        }
        .sheet(isPresented: $showNeteaseLogin) {
            NeteaseLoginSheet()
        }
        .sheet(isPresented: $showHongguoLogin) {
            HongguoLoginSheet { s in hongguo = s }
        }
    }

    // MARK: 主动感知

    private var proactiveCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 16, weight: .medium)).foregroundStyle(AE.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("主动感知").font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                Text(proactiveOn ? "开启：留意你的状态，适时主动找你并提醒" : "已关闭：不再主动发消息，只在用户问起时才查看")
                    .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(get: { proactiveOn }, set: { setProactive($0) }))
                .labelsHidden().tint(AE.accentDeep).scaleEffect(0.85)
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, tintOpacity: 0.10)
    }

    private func setProactive(_ on: Bool) {
        proactiveOn = on
        NotificationCenter.default.post(name: ProactiveCenter.enabledChanged, object: nil)
    }

    // MARK: 权限

    @MainActor
    private func refreshNotificationState() async {
        PushCenter.shared.refreshAuthorization()
        notificationAsked = UserDefaults.standard.bool(forKey: "aevisPushAsked")
        // refreshAuthorization 内部异步取系统设置，稍等后读取
        try? await Task.sleep(nanoseconds: 400_000_000)
        notificationAuthorized = PushCenter.shared.authorized
    }

    private func openNotification() {
        if notificationAsked {
            openSettings()
        } else {
            Task { @MainActor in
                UserDefaults.standard.set(true, forKey: "aevisPushAsked")
                PushCenter.shared.requestAuthorizationIfNeeded()
                try? await Task.sleep(nanoseconds: 700_000_000)
                notificationAsked = true
                notificationAuthorized = PushCenter.shared.authorized
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    // MARK: 小组件

    private func sectionTitle(_ s: String) -> some View {
        Text(s).font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.textSecondary)
            .padding(.top, 6).padding(.leading, 2)
    }

    private var hairline: some View {
        Rectangle().fill(AE.textSecondary.opacity(0.14)).frame(height: 0.6).padding(.leading, 46)
    }

    private func connectorRow(icon: String, title: String, detail: String, state: String, stateOK: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AE.accent)
                .frame(width: 26, height: 26)
                .background(AE.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                Text(detail).font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Text(state)
                .font(.ae(size: 11.5, weight: .medium))
                .foregroundStyle(stateOK ? AE.accent : AE.textSecondary)
                .lineLimit(1)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(AE.textSecondary.opacity(0.7))
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func disabledRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .frame(width: 26, height: 26)
                .background(AE.textSecondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textSecondary)
                Text(detail).font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Text("暂不可连接").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
    }
}

// MARK: - 米家云端页面

struct XiaomiCloudView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = XiaomiCloudCenter.shared
    @State private var showLogin = false
    @State private var confirmLogout = false
    @State private var propDevice: XiaomiCloudDevice?

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("用米家 App 扫码登录后，在本机直连小米云端读取你的家庭与设备；支持查看设备列表、在线状态与 MIoT 属性读写。凭据只存在本机 Keychain，不经过 Aevis 服务器。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !center.isLoggedIn {
                    card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("米家云端账号").font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                            Text("还没有登录。点「扫码登录」后会出现一个二维码，用米家 App 扫一扫并确认即可。")
                                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button { showLogin = true } label: {
                                Text("扫码登录").font(.ae(size: 14, weight: .semibold))
                                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                                    .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
                            }.buttonStyle(.plain)
                        }
                    }
                } else {
                    card {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "checkmark.seal.fill").foregroundStyle(AE.accent)
                                Text("已登录米家云端").font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                                Spacer()
                            }
                            Text("共 \(center.homes.count) 个家庭 · \(center.devices.count) 台设备\(center.skippedHomes > 0 ? "（\(center.skippedHomes) 个家庭未读到，可能无权限）" : "")")
                                .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let t = center.lastSync {
                                Text("上次同步：\(t.formatted(date: .omitted, time: .shortened))").font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                            }
                            HStack(spacing: 10) {
                                Button {
                                    Task { await center.refresh(force: true) }
                                } label: {
                                    Text(center.loading ? "同步中…" : "刷新设备").font(.ae(size: 13, weight: .semibold))
                                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                                        .background(AE.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11)).foregroundStyle(AE.accent)
                                }.buttonStyle(.plain).disabled(center.loading)
                                Button { confirmLogout = true } label: {
                                    Text("退出登录").font(.ae(size: 13, weight: .semibold))
                                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 11)).foregroundStyle(Color.red.opacity(0.85))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    if !center.lastError.isEmpty {
                        Text(center.lastError).font(.ae(size: 12)).foregroundStyle(Color.red.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("设备（\(center.devices.count)）").font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.textSecondary).padding(.top, 4)
                    if center.devices.isEmpty && !center.loading {
                        Text("这个账号下没有读到家中的设备；如果设备在共享家庭里，可能是该家庭没有开放给第三方。")
                            .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(center.devices) { d in
                        deviceCard(d)
                    }
                    Text("提示：云端属性读写按公开的 MIoT 规范实现，不同型号的属性编号（siid/piid）与取值不同；写属性前请先确认对象和取值。设备离线时读取/写入会失败。")
                        .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                }
            }
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 44)
        }
        .appBackground()
        .aetopBackPill(title: "米家账号", subtitle: "扫码登录 · 云端设备", accessibilityText: "返回")
        .hidesCapsuleDock()
        .task {
            if center.isLoggedIn { await center.refresh(force: false) }
        }
        .sheet(isPresented: $showLogin) {
            XiaomiQrLoginView()
        }
        .sheet(item: $propDevice) { d in
            XiaomiPropSheet(device: d)
        }
        .confirmationDialog("退出米家云端账号？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { center.logout() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机会删除保存的登录凭据，之后需要重新扫码。")
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 12).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16, tintOpacity: 0.10)
    }

    private func deviceCard(_ d: XiaomiCloudDevice) -> some View {
        card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle().fill(d.isOnline ? Color.green.opacity(0.8) : Color.gray.opacity(0.5)).frame(width: 7, height: 7)
                    Text(d.name).font(.ae(size: 14.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 4)
                    Text(d.isOnline ? "在线" : "离线").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                }
                Text("\(d.model.isEmpty ? "未知型号" : d.model) · \(d.homeName)\(d.roomName.isEmpty ? "" : " · \(d.roomName)")")
                    .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                HStack(spacing: 8) {
                    Button { propDevice = d } label: {
                        Text("属性读写").font(.ae(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(AE.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 10)).foregroundStyle(AE.accent)
                    }.buttonStyle(.plain)
                    Spacer()
                }
            }
        }
    }
}

// MARK: - 扫码登录页

struct XiaomiQrLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var login = XiaomiQrLogin()
    @State private var qrImage: UIImage?
    @State private var qrFailed = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("1. 打开手机上的「米家」App\n2. 点右上角「+」→「扫一扫」扫描下面的二维码\n3. 在米家 App 里点确认登录，这里会自动完成")
                    .font(.ae(size: 13)).foregroundStyle(AE.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
                qrArea
                stateView
                if case .failed(let msg) = login.state {
                    Text(msg).font(.ae(size: 12)).foregroundStyle(Color.red.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                }
                if login.state == .expired || isFailed {
                    Button { login.start() } label: {
                        Text("重新获取二维码").font(.ae(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
                    }.buttonStyle(.plain)
                }
                if login.state == .success {
                    Button { dismiss() } label: {
                        Text("完成").font(.ae(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
                    }.buttonStyle(.plain)
                }
                Button { login.cancel(); dismiss() } label: {
                    Text("取消").font(.ae(size: 13)).foregroundStyle(AE.textSecondary).frame(maxWidth: .infinity)
                }.buttonStyle(.plain)
                Text("二维码只用于这次登录，不会被 Aevis 上传或保存。登录凭据仅保存在本机 Keychain。")
                    .font(.ae(size: 11)).foregroundStyle(AE.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 30)
        }
        .appBackground()
        .onAppear { login.start() }
        .onDisappear { login.cancel() }
        .onChange(of: login.state) { s in
            if s == .waiting { loadQR() }
            if s == .success {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { dismiss() }
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = login.state { return true }
        return false
    }

    @ViewBuilder private var qrArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18).fill(Color.white).frame(width: 240, height: 240)
            if let img = qrImage {
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(width: 216, height: 216)
            } else if qrFailed {
                Text("二维码图片加载失败\n请点下方重试").multilineTextAlignment(.center).font(.ae(size: 12)).foregroundStyle(AE.textSecondary).frame(width: 200)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    @ViewBuilder private var stateView: some View {
        switch login.state {
        case .idle: Text("准备中…").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary)
        case .starting: Text("正在获取登录二维码…").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary)
        case .waiting: Text("请用米家 App 扫描上面的二维码").font(.ae(size: 13, weight: .medium)).foregroundStyle(AE.textPrimary)
        case .scanned: Text("已扫码，请在米家 App 里确认登录").font(.ae(size: 13, weight: .medium)).foregroundStyle(AE.textPrimary)
        case .exchanging: Text("已确认，正在获取登录凭据…").font(.ae(size: 13, weight: .medium)).foregroundStyle(AE.textPrimary)
        case .success: Text("登录成功，正在同步设备列表…").font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.accent)
        case .expired: Text("二维码已过期").font(.ae(size: 13, weight: .medium)).foregroundStyle(AE.textPrimary)
        case .failed(let msg): Text("获取失败：\(msg)").font(.ae(size: 12.5)).foregroundStyle(Color.red.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func loadQR() {
        qrImage = nil
        qrFailed = false
        // 优先用 loginUrl 文本在本地生成二维码（不依赖米家图片服务器），失败再加载远程 qr 图片。
        if let local = Self.makeQR(login.loginURL) {
            qrImage = local
            return
        }
        guard let u = URL(string: login.qrImageURL) else { qrFailed = true; return }
        URLSession.shared.dataTask(with: u) { data, _, _ in
            DispatchQueue.main.async {
                if let data, let img = UIImage(data: data) { qrImage = img } else { qrFailed = true }
            }
        }.resume()
    }

    static func makeQR(_ text: String) -> UIImage? {
        guard !text.isEmpty, let data = text.data(using: .utf8), let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = filter.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - 属性读写小页（针对单台设备的 MIoT siid/piid 操作）

struct XiaomiPropSheet: View {
    @Environment(\.dismiss) private var dismiss
    let device: XiaomiCloudDevice
    @State private var siid = "2"
    @State private var piid = "1"
    @State private var value = ""
    @State private var result = ""
    @State private var busy = false
    @State private var mode = 0

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                Text(device.name).font(.ae(size: 16, weight: .semibold)).foregroundStyle(AE.textPrimary)
                Text("\(device.model) · 在线状态：\(device.isOnline ? "在线" : "离线")").font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                Picker("", selection: $mode) {
                    Text("读取属性").tag(0)
                    Text("写入属性").tag(1)
                }.pickerStyle(.segmented)
                HStack(spacing: 10) {
                    input("siid", text: $siid)
                    input("piid", text: $piid)
                }
                if mode == 1 {
                    input("写入值（true / false / 数字 / 文本）", text: $value)
                }
                Button {
                    Task { await run() }
                } label: {
                    Text(busy ? "执行中…" : (mode == 0 ? "读取" : "写入")).font(.ae(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 13)).foregroundStyle(.white)
                }.buttonStyle(.plain).disabled(busy)
                if !result.isEmpty {
                    Text(result).font(.ae(size: 12.5)).foregroundStyle(AE.textPrimary).fixedSize(horizontal: false, vertical: true)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(AE.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                Text("MIoT 属性编号因型号而异，需要先知道该型号的 siid/piid（例如多数灯的开关是 siid=2, piid=1）。结果以设备返回为准。")
                    .font(.ae(size: 11)).foregroundStyle(AE.textSecondary).fixedSize(horizontal: false, vertical: true)
                Button { dismiss() } label: { Text("关闭").font(.ae(size: 13)).foregroundStyle(AE.textSecondary).frame(maxWidth: .infinity) }.buttonStyle(.plain)
            }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 30)
        }
        .appBackground()
    }

    private func input(_ ph: String, text: Binding<String>) -> some View {
        TextField(ph, text: text)
            .keyboardType(.numbersAndPunctuation)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.ae(size: 14)).foregroundStyle(AE.textPrimary)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(AE.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    @MainActor
    private func run() async {
        guard let s = Int(siid.trimmingCharacters(in: .whitespaces)), let p = Int(piid.trimmingCharacters(in: .whitespaces)) else {
            result = "siid / piid 需要是整数"; return
        }
        busy = true
        defer { busy = false }
        if mode == 0 {
            let r = await XiaomiCloudCenter.shared.readProp(did: device.did, siid: s, piid: p)
            result = r.ok ? "读取成功：\(r.text)" : r.text
        } else {
            let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let r = await XiaomiCloudCenter.shared.writeProp(did: device.did, siid: s, piid: p, value: parseValue(raw))
            result = r.ok ? "\(r.text)（写入值：\(raw)）" : r.text
        }
    }

    private func parseValue(_ raw: String) -> Any {
        let low = raw.lowercased()
        if low == "true" { return true }
        if low == "false" { return false }
        if let i = Int(raw) { return i }
        if let d = Double(raw) { return d }
        return raw
    }
}
