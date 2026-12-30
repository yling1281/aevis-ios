import Foundation
import CoreBluetooth

/// 蓝牙设备（BLE）信息。
struct BLEDevice: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
    var connectable: Bool
}

struct BLECharacteristicInfo: Identifiable, Equatable {
    let id: String
    let uuid: String
    let name: String
    let properties: String
    let canRead: Bool
    let canWrite: Bool
    let canNotify: Bool
}

struct BLEServiceInfo: Identifiable, Equatable {
    let id: String
    let uuid: String
    let name: String
    var characteristics: [BLECharacteristicInfo]
}

/// 本机蓝牙中心：基于 Apple 官方 CoreBluetooth 框架的 BLE（低功耗蓝牙 GATT）扫描、连接、读写、通知。
/// 所有委托回调与内部状态都在主队列上；@Published 状态供 SwiftUI 页面使用。
/// 限制：只能控制 BLE GATT 设备；经典蓝牙（A2DP 音频耳机、HFP 等）系统不向第三方 App 开放控制通道。
final class BluetoothCenter: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = BluetoothCenter()

    private var central: CBCentralManager!

    @Published var stateText: String = "正在初始化蓝牙…"
    @Published var authorizationText: String = "未决定"
    @Published var isScanning: Bool = false
    @Published var devices: [BLEDevice] = []
    @Published var connectedID: UUID?
    @Published var connectedName: String = ""
    @Published var connectError: String = ""
    @Published var services: [BLEServiceInfo] = []

    // 最近一次通知推送
    @Published var lastNotifyHex: String = ""
    @Published var lastNotifyText: String = ""
    @Published var lastNotifyAt: Date?
    @Published var lastNotifySource: String = ""

    private var peripheralMap: [UUID: CBPeripheral] = [:]
    private var deviceNames: [UUID: String] = [:]
    private var rssiMap: [UUID: Int] = [:]
    private var connectableMap: [UUID: Bool] = [:]

    // 等待中的回调（全部在主队列访问）
    private var powerWaiters: [UUID: (Bool) -> Void] = [:]
    private var connectWaiters: [UUID: (Bool) -> Void] = [:]
    private var scanWaiters: [(Bool) -> Void] = []
    private var discoverWaiter: ((Bool) -> Void)?
    private var discoverTimer: DispatchWorkItem?
    private var scanTimer: DispatchWorkItem?
    private var scanGeneration: Int = 0
    private var pendingCharDiscoveries: Int = 0
    private var charsReady: Bool = false

    // 读写/订阅的回执等待（key = "peripheralUUID|charUUID"）
    private var readWaiters: [String: (Data?) -> Void] = [:]
    private var writeWaiters: [String: (Bool) -> Void] = [:]
    private var notifyWaiters: [String: (Bool) -> Void] = [:]

    private override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: - 状态

    private var stateDescription: String {
        switch central.state {
        case .poweredOn: return "蓝牙已开启"
        case .poweredOff: return "蓝牙未开启，请打开系统蓝牙"
        case .unauthorized: return "没有蓝牙权限，请到系统设置 → Aevis 里打开蓝牙"
        case .unsupported: return "这台设备不支持蓝牙低功耗"
        case .resetting: return "蓝牙正在重置…"
        case .unknown: return "正在初始化蓝牙…"
        @unknown default: return "蓝牙状态未知"
        }
    }

    private static func authorizationDescription() -> String {
        switch CBManager.authorization {
        case .allowedAlways: return "已允许"
        case .denied: return "已拒绝"
        case .restricted: return "受限制"
        case .notDetermined: return "未决定"
        @unknown default: return "未知"
        }
    }

    /// 申请/检查蓝牙系统权限（创建中心实例时系统会弹授权窗）。
    @MainActor
    static func requestPermission() async -> Bool {
        let hub = BluetoothCenter.shared
        let allowed: Bool = await hub.waitMain { done in
            DispatchQueue.main.async {
                hub.waitPowered(timeout: 12) { ok in done(ok) }
            }
        }
        if allowed { return true }
        // 蓝牙开着但没授权 / 已授权但蓝牙关着，分开判断
        if CBManager.authorization == .allowedAlways { return true }
        return false
    }

    // MARK: - 回调等待工具（主队列）

    private func waitPowered(timeout: TimeInterval, _ done: @escaping (Bool) -> Void) {
        if central.state == .poweredOn { done(true); return }
        if central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported {
            done(false)
            return
        }
        let token = UUID()
        powerWaiters[token] = done
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.resumePower(token, false)
        }
    }

    private func resumePower(_ token: UUID, _ ok: Bool) {
        if let w = powerWaiters.removeValue(forKey: token) { w(ok) }
    }

    private func resumeAllPower(_ ok: Bool) {
        let ws = powerWaiters
        powerWaiters.removeAll()
        for (_, w) in ws { w(ok) }
    }

    private func resumeScan(_ ok: Bool) {
        let ws = scanWaiters
        scanWaiters.removeAll()
        scanGeneration += 1
        scanTimer?.cancel()
        scanTimer = nil
        for w in ws { w(ok) }
    }

    private func finishConnect(_ id: UUID, _ ok: Bool) {
        if let w = connectWaiters.removeValue(forKey: id) { w(ok) }
    }

    private func finishDiscover(_ ok: Bool) {
        charsReady = ok
        discoverTimer?.cancel()
        discoverTimer = nil
        if let w = discoverWaiter {
            discoverWaiter = nil
            w(ok)
        }
    }

    private func finishRead(_ key: String, _ data: Data?) {
        if let w = readWaiters.removeValue(forKey: key) { w(data) }
    }

    private func finishWrite(_ key: String, _ ok: Bool) {
        if let w = writeWaiters.removeValue(forKey: key) { w(ok) }
    }

    private func finishNotify(_ key: String, _ ok: Bool) {
        if let w = notifyWaiters.removeValue(forKey: key) { w(ok) }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        stateText = stateDescription
        authorizationText = BluetoothCenter.authorizationDescription()
        if central.state == .poweredOn {
            resumeAllPower(true)
        } else if central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported {
            resumeAllPower(false)
            if isScanning { endScan() }
            if connectedID != nil {
                connectedID = nil
                connectedName = ""
                services = []
                charsReady = false
                finishDiscover(false)
                let ws = connectWaiters
                connectWaiters.removeAll()
                for (_, w) in ws { w(false) }
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        peripheralMap[id] = peripheral
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        if let n = peripheral.name, !n.isEmpty {
            deviceNames[id] = n
        } else if !advName.isEmpty {
            deviceNames[id] = advName
        } else if deviceNames[id] == nil {
            deviceNames[id] = "未命名设备"
        }
        let r = RSSI.intValue
        if r != 127 && r < 0 { rssiMap[id] = r }
        if let c = advertisementData[CBAdvertisementDataIsConnectable] as? Bool { connectableMap[id] = c }
        refreshDeviceList()
    }

    private func refreshDeviceList() {
        var list: [BLEDevice] = []
        for (id, _) in peripheralMap {
            list.append(BLEDevice(id: id, name: deviceNames[id] ?? "未命名设备", rssi: rssiMap[id] ?? -127, connectable: connectableMap[id] ?? true))
        }
        list.sort { a, b in
            if a.rssi != b.rssi { return a.rssi > b.rssi }
            return a.name.localizedCompare(b.name) == .orderedAscending
        }
        devices = list
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let id = peripheral.identifier
        connectedID = id
        connectedName = deviceNames[id] ?? peripheral.name ?? "未命名设备"
        connectError = ""
        services = []
        charsReady = false
        pendingCharDiscoveries = 0
        lastNotifyHex = ""
        lastNotifyText = ""
        lastNotifyAt = nil
        lastNotifySource = ""
        finishConnect(id, true)
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        connectError = "连接失败：\(error?.localizedDescription ?? "未知原因")"
        finishConnect(id, false)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        if connectedID == id {
            connectedID = nil
            connectedName = ""
            services = []
            charsReady = false
            pendingCharDiscoveries = 0
            finishDiscover(false)
            let prefix = id.uuidString + "|"
            let rk = readWaiters.keys.filter { $0.hasPrefix(prefix) }
            for k in rk { finishRead(k, nil) }
            let wk = writeWaiters.keys.filter { $0.hasPrefix(prefix) }
            for k in wk { finishWrite(k, false) }
            let nk = notifyWaiters.keys.filter { $0.hasPrefix(prefix) }
            for k in nk { finishNotify(k, false) }
        }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if error != nil {
            finishDiscover(false)
            return
        }
        let list = peripheral.services ?? []
        services = list.map { s in
            BLEServiceInfo(id: s.uuid.uuidString, uuid: s.uuid.uuidString, name: BluetoothCenter.serviceName(s.uuid.uuidString), characteristics: [])
        }
        pendingCharDiscoveries = list.count
        if list.isEmpty {
            finishDiscover(true)
            return
        }
        for s in list { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let idx = services.firstIndex(where: { $0.uuid == service.uuid.uuidString }) {
            let chars = (service.characteristics ?? []).map { c -> BLECharacteristicInfo in
                let p = c.properties
                var props: [String] = []
                if p.contains(.read) { props.append("read") }
                if p.contains(.write) { props.append("write") }
                if p.contains(.writeWithoutResponse) { props.append("writeNoResp") }
                if p.contains(.notify) { props.append("notify") }
                if p.contains(.indicate) { props.append("indicate") }
                return BLECharacteristicInfo(
                    id: c.uuid.uuidString,
                    uuid: c.uuid.uuidString,
                    name: BluetoothCenter.characteristicName(c.uuid.uuidString),
                    properties: props.joined(separator: "/"),
                    canRead: p.contains(.read),
                    canWrite: p.contains(.write) || p.contains(.writeWithoutResponse),
                    canNotify: p.contains(.notify) || p.contains(.indicate)
                )
            }.sorted { $0.uuid < $1.uuid }
            services[idx].characteristics = chars
        }
        if pendingCharDiscoveries > 0 { pendingCharDiscoveries -= 1 }
        if pendingCharDiscoveries == 0 { finishDiscover(true) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let key = peripheral.identifier.uuidString + "|" + characteristic.uuid.uuidString
        if error == nil, let data = characteristic.value {
            if readWaiters[key] != nil { finishRead(key, data) }
            if characteristic.isNotifying {
                lastNotifyHex = BluetoothCenter.hex(data)
                lastNotifyText = BluetoothCenter.readableText(data)
                lastNotifyAt = Date()
                lastNotifySource = peripheral.identifier.uuidString + " / " + characteristic.uuid.uuidString
            }
        } else {
            finishRead(key, nil)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let key = peripheral.identifier.uuidString + "|" + characteristic.uuid.uuidString
        finishWrite(key, error == nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let key = peripheral.identifier.uuidString + "|" + characteristic.uuid.uuidString
        finishNotify(key, error == nil)
    }

    // MARK: - 扫描（页面与工具共用）

    func startScan(seconds: Double = 10) {
        DispatchQueue.main.async { [weak self] in self?.beginScan(seconds: seconds) }
    }

    private func beginScan(seconds: Double) {
        guard central.state == .poweredOn else {
            stateText = stateDescription
            return
        }
        if isScanning {
            central.stopScan()
            resumeScan(true)
        }
        scanGeneration += 1
        let gen = scanGeneration
        peripheralMap.removeAll()
        deviceNames.removeAll()
        rssiMap.removeAll()
        connectableMap.removeAll()
        devices = []
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        isScanning = true
        let secs = max(1, min(30, seconds))
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.scanGeneration == gen else { return }
            self.endScan()
        }
        scanTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: item)
    }

    /// 页面「停止扫描」。
    func stopScan() {
        DispatchQueue.main.async { [weak self] in self?.endScan() }
    }

    private func endScan() {
        scanTimer?.cancel()
        scanTimer = nil
        if central.state == .poweredOn && isScanning { central.stopScan() }
        isScanning = false
        resumeScan(true)
    }

    private func scanAndWait(seconds: Double, _ done: @escaping ([BLEDevice]) -> Void) {
        guard central.state == .poweredOn else {
            done([])
            return
        }
        if isScanning { central.stopScan(); resumeScan(true) }
        scanGeneration += 1
        let gen = scanGeneration
        peripheralMap.removeAll()
        deviceNames.removeAll()
        rssiMap.removeAll()
        connectableMap.removeAll()
        devices = []
        scanWaiters.append { _ in
            done(self.devices)
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        isScanning = true
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.scanGeneration == gen else { return }
            self.endScan()
        }
        scanTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // MARK: - 页面操作

    func connect(_ device: BLEDevice) {
        DispatchQueue.main.async { [weak self] in self?.connectNow(device.id) }
    }

    private func connectNow(_ id: UUID) {
        guard let p = peripheralMap[id] else { return }
        if p.state == .connected {
            connectedID = id
            connectedName = deviceNames[id] ?? p.name ?? "未命名设备"
            return
        }
        guard central.state == .poweredOn else {
            stateText = stateDescription
            return
        }
        connectError = ""
        if let cur = connectedID, cur != id { disconnectNow() }
        connectWaiters[id] = { _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.connectWaiters[id] != nil else { return }
            self.connectWaiters[id] = nil
            if p.state != .connected {
                self.connectError = "连接超时，请确认设备在附近并处于可连接状态"
                self.central.cancelPeripheralConnection(p)
            }
        }
        central.connect(p, options: nil)
    }

    func disconnect() {
        DispatchQueue.main.async { [weak self] in self?.disconnectNow() }
    }

    private func disconnectNow() {
        guard let id = connectedID, let p = peripheralMap[id] else {
            connectedID = nil
            connectedName = ""
            services = []
            return
        }
        central.cancelPeripheralConnection(p)
    }

    /// 连接并等待发现完成。返回 (peripheral?, 错误说明?)。
    private func connectAndWait(_ id: UUID, timeout: TimeInterval, _ done: @escaping (CBPeripheral?, String?) -> Void) {
        guard let p = peripheralMap[id] else {
            done(nil, "找不到这个设备，请重新 bluetooth_scan。")
            return
        }
        if p.state == .connected && connectedID == id && charsReady {
            done(p, nil)
            return
        }
        guard central.state == .poweredOn else {
            done(nil, "蓝牙现在不可用：\(stateDescription)（权限：\(authorizationText)）。")
            return
        }
        if let cur = connectedID, cur != id, let old = peripheralMap[cur] {
            central.cancelPeripheralConnection(old)
        }
        if p.state == .connected {
            // 已连接但服务列表尚未就绪：重新发现
            waitDiscover(timeout: 8) { _ in done(p, nil) }
            return
        }
        guard connectWaiters[id] == nil else {
            done(nil, "上一次连接还在进行中，请稍后再试。")
            return
        }
        connectWaiters[id] = { [weak self] ok in
            guard let self else { return }
            if ok {
                self.waitDiscover(timeout: 8) { _ in done(p, nil) }
            } else {
                done(nil, self.connectError.isEmpty ? "连接设备失败或超时（设备可能不在附近、已被其他手机连接，或广播称不可连接）。" : self.connectError)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.connectWaiters[id] != nil else { return }
            self.connectWaiters[id] = nil
            if p.state != .connected { self.central.cancelPeripheralConnection(p) }
            done(nil, "连接设备超时（\(Int(timeout)) 秒内没有连上）。设备可能不在附近、已被其他手机连接，或广播称不可连接。")
        }
        central.connect(p, options: nil)
    }

    private func waitDiscover(timeout: TimeInterval, _ done: @escaping (Bool) -> Void) {
        if charsReady {
            done(true)
            return
        }
        guard let id = connectedID, let p = peripheralMap[id] else {
            done(false)
            return
        }
        if discoverWaiter != nil {
            // 已有等待者：排队（正常情况下不会发生）
            done(false)
            return
        }
        discoverWaiter = done
        discoverTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let w = self.discoverWaiter {
                self.discoverWaiter = nil
                w(false)
            }
        }
        discoverTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: item)
        if p.services == nil || p.services?.isEmpty == true {
            p.delegate = self
            p.discoverServices(nil)
        }
    }

    /// 在后台回调里统一切到主队列执行一段可逃逸闭包。
    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// 把「回调式」工具实现包成 async 返回值（回调可能来自任意线程，CheckedContinuation 可跨线程 resume）。
    private func waitMain<T>(_ work: @escaping (@escaping (T) -> Void) -> Void) async -> T {
        return await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            work { value in c.resume(returning: value) }
        }
    }

    /// 在主队列上找到设备（必要时现场扫描几秒）并建立连接。回调在主队列。
    private func withPeripheral(_ raw: String, scanIfNeeded: Bool, _ done: @escaping (CBPeripheral?, String?) -> Void) {
        onMain { [weak self] in
            guard let self else { return }
            self.waitPowered(timeout: 5) { ok in
                guard ok else {
                    done(nil, "蓝牙现在不可用：\(self.stateDescription)（权限：\(self.authorizationText)）。请如实告诉用户需要打开蓝牙并在系统设置里允许 Aevis 使用蓝牙。")
                    return
                }
                let go: (CBPeripheral?) -> Void = { p in
                    guard let p else {
                        done(nil, "没有找到匹配「\(raw)」的 BLE 设备。请先调用 bluetooth_scan 获取设备的 identifier（UUID）。")
                        return
                    }
                    self.connectAndWait(p.identifier, timeout: 10) { target, err in
                        done(target, err)
                    }
                }
                if !raw.isEmpty, let d = self.findDevice(raw), let p = self.peripheralMap[d.id] {
                    go(p)
                } else if scanIfNeeded {
                    self.scanAndWait(seconds: 4) { _ in
                        if let d = self.findDevice(raw), let p = self.peripheralMap[d.id] {
                            go(p)
                        } else {
                            go(nil)
                        }
                    }
                } else {
                    go(nil)
                }
            }
        }
    }

    private func findDevice(_ raw: String) -> BLEDevice? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            if let id = connectedID, let d = devices.first(where: { $0.id == id }) { return d }
            return nil
        }
        if let u = UUID(uuidString: q) { return devices.first(where: { $0.id == u }) }
        let lower = q.lowercased()
        return devices.first(where: { $0.name.lowercased() == lower }) ?? devices.first(where: { $0.name.lowercased().contains(lower) })
    }

    private func lookup(serviceRaw: String, charRaw: String) -> (CBPeripheral?, CBCharacteristic?, String?) {
        guard let id = connectedID, let p = peripheralMap[id] else {
            return (nil, nil, "当前没有已连接的蓝牙设备，请先 bluetooth_connect。")
        }
        let sName = serviceRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cName = charRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sName.isEmpty, !cName.isEmpty else {
            return (p, nil, "缺少 service 或 characteristic 参数。可先调用 bluetooth_services 查看。")
        }
        let s = CBUUID(string: sName)
        let c = CBUUID(string: cName)
        guard let svc = p.services?.first(where: { $0.uuid == s }) else {
            return (p, nil, "这个设备没有服务 \(sName)。可用服务：\((p.services ?? []).map { $0.uuid.uuidString }.joined(separator: ", "))")
        }
        guard let ch = svc.characteristics?.first(where: { $0.uuid == c }) else {
            return (p, nil, "服务 \(sName) 下没有特征 \(cName)。可用特征：\((svc.characteristics ?? []).map { $0.uuid.uuidString }.joined(separator: ", "))")
        }
        return (p, ch, nil)
    }

    // MARK: - AI 工具实现

    func toolScan(seconds: Double) async -> String {
        let secs = max(1, min(12, seconds))
        let text: String = await waitMain { [weak self] done in
            guard let self else { done("蓝牙中心不可用。"); return }
            self.onMain { [weak self] in
                guard let self else { done("蓝牙中心不可用。"); return }
                self.waitPowered(timeout: 5) { ok in
                    guard ok else {
                        done("蓝牙现在不可用：\(self.stateDescription)（权限：\(self.authorizationText)）。请如实告诉用户需要打开蓝牙并在系统设置里允许 Aevis 使用蓝牙。")
                        return
                    }
                    self.scanAndWait(seconds: secs) { list in
                        if list.isEmpty {
                            done("扫描了 \(Int(secs)) 秒，附近没有发现 BLE 设备（可能设备没被唤醒、不在范围内，或它只是经典蓝牙设备——经典蓝牙耳机等不会出现在 BLE 扫描结果里）。")
                            return
                        }
                        var lines: [String] = ["扫描到 \(list.count) 台 BLE 设备（identifier 用于后续 bluetooth_connect / bluetooth_services 等）："]
                        for d in list.prefix(20) {
                            lines.append("- \(d.name)｜identifier=\(d.id.uuidString)｜信号 \(d.rssi) dBm\(d.connectable ? "" : "（广播称不可连接）")")
                        }
                        if list.count > 20 { lines.append("（只列出信号最强的 20 台）") }
                        done(lines.joined(separator: "\n"))
                    }
                }
            }
        }
        return text
    }

    func toolConnect(id: String) async -> String {
        guard !id.isEmpty else { return "缺少 identifier 参数。请先调用 bluetooth_scan 获取设备的 identifier。" }
        let text: String = await waitMain { [weak self] done in
            guard let self else { done("蓝牙中心不可用。"); return }
            self.withPeripheral(id, scanIfNeeded: true) { p, err in
                if let err { done(err); return }
                guard let p else { done("连接失败。"); return }
                let name = self.deviceNames[p.identifier] ?? p.name ?? self.connectedName
                let (sCount, cCount) = self.serviceStats()
                if sCount == 0 {
                    done("已连接「\(name)」（identifier=\(p.identifier.uuidString)），但这个设备没有暴露可用的 GATT 服务或发现服务超时，无法继续读写。")
                } else {
                    done("已连接「\(name)」（identifier=\(p.identifier.uuidString)），发现 \(sCount) 个服务、\(cCount) 个特征。可调用 bluetooth_services 查看详情，或直接 bluetooth_read / bluetooth_write。")
                }
            }
        }
        return text
    }

    private func serviceStats() -> (Int, Int) {
        return (services.count, services.reduce(0) { $0 + $1.characteristics.count })
    }

    func toolServices(id: String) async -> String {
        let text: String = await waitMain { [weak self] done in
            guard let self else { done("蓝牙中心不可用。"); return }
            self.resolve(id) { p, ch, err in
                if let err { done(err); return }
                guard let p, ch == nil else { done("内部错误：未指定特征。"); return }
                let list = self.services
                if list.isEmpty {
                    done("没有从此设备读取到 GATT 服务（\(p.state == .connected ? "设备未提供可发现的服务" : "连接已断开")）。")
                    return
                }
                var lines: [String] = ["设备「\(self.connectedName)」的服务与特征（共 \(list.count) 个服务）："]
                for s in list {
                    lines.append("服务 \(s.uuid)\(s.name.isEmpty ? "" : "（\(s.name)）")")
                    if s.characteristics.isEmpty { lines.append("  （没有特征）") }
                    for c in s.characteristics {
                        lines.append("  - 特征 \(c.uuid)\(c.name.isEmpty ? "" : "（\(c.name)）") 属性[\(c.properties.isEmpty ? "无" : c.properties)]")
                    }
                }
                lines.append("读写时 service / characteristic 可传上面完整的 UUID，也可传 16 位短 UUID（如 180D / 2A37）。")
                done(lines.joined(separator: "\n"))
            }
        }
        return text
    }

    /// 解析目标设备并连通；不需要特征时传空字符串。回调在主队列。
    private func resolve(_ id: String, _ done: @escaping (CBPeripheral?, CBCharacteristic?, String?) -> Void) {
        let target = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.isEmpty {
            onMain { [weak self] in
                guard let self else { return }
                if let cid = self.connectedID, let p = self.peripheralMap[cid] {
                    done(p, nil, nil)
                } else {
                    done(nil, nil, "当前没有已连接的蓝牙设备。请先 bluetooth_connect（连接后其它工具可以省略 identifier）。")
                }
            }
            return
        }
        withPeripheral(target, scanIfNeeded: false) { p, err in
            done(p, nil, err)
        }
    }

    private func charOp(_ id: String, service: String, characteristic: String, _ done: @escaping (CBPeripheral?, CBCharacteristic?, String?) -> Void) {
        resolve(id) { [weak self] p, _, err in
            guard let self else { return }
            if let err { done(nil, nil, err); return }
            guard let p else { done(nil, nil, "找不到设备。"); return }
            let (_, ch, lookupErr) = self.lookup(serviceRaw: service, charRaw: characteristic)
            done(p, ch, lookupErr)
        }
    }

    func toolRead(id: String, service: String, characteristic: String) async -> String {
        let text: String = await waitMain { [weak self] done in
            guard let self else { done("蓝牙中心不可用。"); return }
            self.charOp(id, service: service, characteristic: characteristic) { target, ch, err in
                if let err { done(err); return }
                guard let target, let ch else { done("找不到设备或特征。"); return }
                guard ch.properties.contains(.read) else {
                    let canNotify = ch.properties.contains(.notify) || ch.properties.contains(.indicate)
                    done("特征 \(ch.uuid.uuidString) 不支持直接读取（属性：\(self.propsText(ch.properties))）。" + (canNotify ? "它支持通知：可以用 bluetooth_notify 开启订阅，等一会儿再用 bluetooth_last_notification 读取推送值。" : "该特征不支持 read。"))
                    return
                }
                let key = target.identifier.uuidString + "|" + ch.uuid.uuidString
                if self.readWaiters[key] != nil { done("上一次读取还没结束，请稍等再试。"); return }
                self.readWaiters[key] = { [weak self] data in
                    guard let self else { return }
                    guard let data else {
                        done("读取特征 \(ch.uuid.uuidString) 超时或失败（设备未返回值）。")
                        return
                    }
                    var s = "特征 \(ch.uuid.uuidString) 当前值（\(data.count) 字节）：hex=\(BluetoothCenter.hex(data))"
                    let txt = BluetoothCenter.readableText(data)
                    if !txt.isEmpty { s += "；UTF-8 文本=\(txt)" }
                    done(s)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.finishRead(key, nil) }
                target.readValue(for: ch)
            }
        }
        return text
    }

    func toolWrite(id: String, service: String, characteristic: String, text writeText: String, hex: String) async -> String {
        let payload: Data?
        if !hex.isEmpty {
            payload = BluetoothCenter.dataFromHex(hex)
            if payload == nil { return "hex 参数格式不对：需要偶数个十六进制字符，如 01A0（可带空格或 0x 前缀）。" }
        } else if !writeText.isEmpty {
            payload = writeText.data(using: .utf8)
        } else {
            return "没有要写入的内容：请提供 text（按 UTF-8 文本写入）或 hex（按十六进制字节写入）。"
        }
        guard let data = payload, !data.isEmpty else { return "写入内容为空。" }
        let hexText = BluetoothCenter.hex(data)
        let text: String = await waitMain { [weak self] done in
            guard let self else { done("蓝牙中心不可用。"); return }
            self.charOp(id, service: service, characteristic: characteristic) { target, ch, err in
                if let err { done(err); return }
                guard let target, let ch else { done("找不到设备或特征。"); return }
                let canWrite = ch.properties.contains(.write)
                let canWriteNoResp = ch.properties.contains(.writeWithoutResponse)
                guard canWrite || canWriteNoResp else {
                    done("特征 \(ch.uuid.uuidString) 不支持写入（属性：\(self.propsText(ch.properties))）。")
                    return
                }
                let key = target.identifier.uuidString + "|" + ch.uuid.uuidString
                if self.writeWaiters[key] != nil { done("上一次写入还没结束，请稍等再试。"); return }
                if canWrite {
                    self.writeWaiters[key] = { ok in
                        done(ok ? "已向特征 \(ch.uuid.uuidString) 写入 \(data.count) 字节：hex=\(hexText)（设备已确认收到；设备是否按预期执行要结合其返回值再确认）。" : "写入特征 \(ch.uuid.uuidString) 超时或设备返回失败。")
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.finishWrite(key, false) }
                    target.writeValue(data, for: ch, type: .withResponse)
                } else {
                    target.writeValue(data, for: ch, type: .withoutResponse)
                    done("已向特征 \(ch.uuid.uuidString) 发送 \(data.count) 字节：hex=\(hexText)（无响应写入：设备不会回执，无法确认是否执行）。")
                }
            }
        }
        return text
    }

    func toolNotify(id: String, service: String, characteristic: String, enabled: Bool) async -> String {
        let text: String = await waitMain { [weak self] done in
            guard let self else { done("蓝牙中心不可用。"); return }
            self.charOp(id, service: service, characteristic: characteristic) { target, ch, err in
                if let err { done(err); return }
                guard target != nil, let ch else { done("找不到设备或特征。"); return }
                guard ch.properties.contains(.notify) || ch.properties.contains(.indicate) else {
                    done("特征 \(ch.uuid.uuidString) 不支持通知/指示（属性：\(self.propsText(ch.properties))）。")
                    return
                }
                let key = (target?.identifier.uuidString ?? "") + "|" + ch.uuid.uuidString
                if self.notifyWaiters[key] != nil { done("上一次订阅操作还没结束，请稍等再试。"); return }
                self.notifyWaiters[key] = { ok in
                    if ok {
                        done(enabled ? "已开启特征 \(ch.uuid.uuidString) 的通知订阅。稍等片刻（1–2 秒）后用 bluetooth_last_notification 读取推送值。" : "已关闭特征 \(ch.uuid.uuidString) 的通知订阅。")
                    } else {
                        done("开启/关闭特征 \(ch.uuid.uuidString) 的通知失败或超时。")
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.finishNotify(key, false) }
                target?.setNotifyValue(enabled, for: ch)
            }
        }
        return text
    }

    func toolLastNotification(id: String) async -> String {
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let text: String = await waitMain { [weak self] done in
            guard let self else { done("蓝牙中心不可用。"); return }
            self.onMain { [weak self] in
                guard let self else { done("蓝牙中心不可用。"); return }
                if let at = self.lastNotifyAt, !self.lastNotifyHex.isEmpty {
                    let age = Date().timeIntervalSince(at)
                    var s = "最近一次通知（\(String(format: "%.1f", age)) 秒前，来自 \(self.lastNotifySource)）：hex=\(self.lastNotifyHex)"
                    if !self.lastNotifyText.isEmpty { s += "；UTF-8 文本=\(self.lastNotifyText)" }
                    s += "。这是最近一次推送值；部分是心率等低功耗设备的周期性测量，可隔一两秒再次调用获取更新值。"
                    done(s)
                    return
                }
                if self.connectedID == nil {
                    done("当前没有已连接的蓝牙设备。请先 bluetooth_connect，再用 bluetooth_notify 开启通知。")
                } else {
                    done("还没有收到通知推送。请确认已用 bluetooth_notify 开启某个支持 notify/indicate 的特征，等 1–2 秒再读取；部分设备需要先写入指令才会推送数据。")
                }
            }
        }
        return text
    }

    func toolDisconnect(id: String) async -> String {
        let text: String = await waitMain { [weak self] done in
            guard let self else { done("蓝牙中心不可用。"); return }
            self.onMain { [weak self] in
                guard let self else { done("蓝牙中心不可用。"); return }
                let q = id.trimmingCharacters(in: .whitespacesAndNewlines)
                if q.isEmpty {
                    guard let cid = self.connectedID, let p = self.peripheralMap[cid] else {
                        done("当前没有已连接的蓝牙设备。")
                        return
                    }
                    let nm = self.connectedName
                    self.central.cancelPeripheralConnection(p)
                    done("已断开「\(nm)」。")
                    return
                }
                if let d = self.findDevice(q), let p = self.peripheralMap[d.id] {
                    if p.state == .connected || self.connectedID == d.id {
                        self.central.cancelPeripheralConnection(p)
                        done("已断开「\(d.name)」。")
                    } else {
                        done("设备「\(d.name)」本来就没有连接。")
                    }
                } else {
                    done("没有找到匹配「\(q)」的设备（不在最近一次扫描列表里）。")
                }
            }
        }
        return text
    }

    // MARK: - 工具函数

    private func propsText(_ p: CBCharacteristicProperties) -> String {
        var a: [String] = []
        if p.contains(.read) { a.append("read") }
        if p.contains(.write) { a.append("write") }
        if p.contains(.writeWithoutResponse) { a.append("writeNoResp") }
        if p.contains(.notify) { a.append("notify") }
        if p.contains(.indicate) { a.append("indicate") }
        return a.isEmpty ? "无" : a.joined(separator: "/")
    }

    static func hex(_ data: Data) -> String {
        return data.map { String(format: "%02X", $0) }.joined()
    }

    static func readableText(_ data: Data) -> String {
        guard !data.isEmpty, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return "" }
        let scalars = s.unicodeScalars
        var printable = 0
        for u in scalars {
            if u.value >= 0x20 || u.value == 0x0A || u.value == 0x0D || u.value == 0x09 { printable += 1 }
        }
        guard printable * 10 >= scalars.count * 9 else { return "" }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func dataFromHex(_ raw: String) -> Data? {
        var t = raw.replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
        for junk in [" ", ",", "-", "\n", "\r", "\t"] { t = t.replacingOccurrences(of: junk, with: "") }
        guard !t.isEmpty, t.count % 2 == 0 else { return nil }
        var d = Data(capacity: t.count / 2)
        var i = t.startIndex
        while i < t.endIndex {
            let j = t.index(i, offsetBy: 2)
            guard let b = UInt8(t[i..<j], radix: 16) else { return nil }
            d.append(b)
            i = j
        }
        return d
    }

    private static let serviceNames: [String: String] = [
        "1800": "通用访问", "1801": "通用属性", "180A": "设备信息", "180F": "电量服务",
        "1809": "健康体温计", "180D": "心率", "1810": "血压", "1812": "人体成分",
        "1816": "骑行功率", "1818": "骑行速度与踏频", "181A": "环境感知", "181B": "体重秤",
        "1826": "健身器材", "FFF0": "厂商自定义服务", "FFE0": "厂商自定义服务", "FF00": "厂商自定义服务",
    ]

    private static let charNames: [String: String] = [
        "2A00": "设备名称", "2A01": "外观", "2A04": "外围设备首选连接参数", "2A05": "服务变更",
        "2A19": "电量", "2A23": "系统 ID", "2A24": "型号", "2A25": "序列号", "2A26": "固件版本",
        "2A27": "硬件版本", "2A28": "软件版本", "2A29": "厂商名称", "2A37": "心率测量值",
        "2A38": "身体位置", "2A39": "心率控制点", "2A6D": "压力", "2A6E": "温度", "2A6F": "湿度",
        "2A9D": "体重", "2A9E": "体重测量", "2A9F": "用户控制点", "2AB3": "骑行踏频",
        "2ACC": "健身器材功能", "2AD2": "健身器材状态", "2A63": "骑行测量", "FFF1": "厂商自定义特征", "FFE1": "厂商自定义特征",
    ]

    static func serviceName(_ uuid: String) -> String {
        return serviceNames[shortUUID(uuid)] ?? ""
    }

    static func characteristicName(_ uuid: String) -> String {
        return charNames[shortUUID(uuid)] ?? ""
    }

    private static func shortUUID(_ uuid: String) -> String {
        let u = uuid.uppercased()
        if u.hasPrefix("0000") && u.hasSuffix("-0000-1000-8000-00805F9B34FB") {
            let start = u.index(u.startIndex, offsetBy: 4)
            let end = u.index(u.startIndex, offsetBy: 8)
            return String(u[start..<end])
        }
        return u
    }
}
