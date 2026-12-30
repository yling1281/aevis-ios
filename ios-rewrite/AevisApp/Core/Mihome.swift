import Foundation
import CommonCrypto
import Darwin

// MARK: - 数据模型

struct MihomeDevice: Codable, Identifiable, Equatable {
    var name: String
    var ip: String
    var token: String
    var model: String = ""
    var id: String { name }
}

struct MihomeDiscovered: Identifiable, Equatable {
    var id: String { ip }
    let ip: String
    let deviceID: String
}

private struct MihomeFailure: Error {
    let message: String
}

// MARK: - 加解密（miIO：MD5 派生 key/iv，AES-128-CBC + PKCS7，CC_MD5/CCCrypt 来自 CommonCrypto）

enum MiCrypto {
    static func md5(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { buf in
            _ = CC_MD5(buf.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest)
    }

    static func keyIV(token: Data) -> (Data, Data) {
        let key = md5(token)
        let iv = md5(key + token)
        return (key, iv)
    }

    static func aes(_ data: Data, key: Data, iv: Data, encrypt: Bool) -> Data? {
        guard !data.isEmpty else { return nil }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var moved: size_t = 0
        let status: CCCryptorStatus = out.withUnsafeMutableBytes { outBuf in
            data.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress, key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress, data.count,
                            outBuf.baseAddress, outBuf.count,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(out.prefix(moved))
    }

    static func hexString(_ data: Data) -> String {
        return data.map { String(format: "%02x", $0) }.joined()
    }

    /// 32 位 hex → 16 字节 token；格式不对返回 nil。
    static func tokenData(_ hex: String) -> Data? {
        let t = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.count == 32, t.allSatisfy({ $0.isHexDigit }) else { return nil }
        var d = Data(capacity: 16)
        var i = t.startIndex
        while i < t.endIndex {
            let j = t.index(i, offsetBy: 2)
            guard let b = UInt8(t[i..<j], radix: 16) else { return nil }
            d.append(b)
            i = j
        }
        return d
    }
}

// MARK: - UDP

private final class MiUDP {
    private let fd: Int32
    private let port: UInt16 = 54321

    init?() {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        if s < 0 { return nil }
        fd = s
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { close(fd) }

    func send(_ data: Data, to ip: String) -> Bool {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr(ip)
        let r: Int = data.withUnsafeBytes { buf in
            withUnsafePointer(to: &addr) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                    sendto(fd, buf.baseAddress, data.count, 0, sp, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return r == data.count
    }

    /// 等一个数据包，最多等 timeoutMs 毫秒。返回 (数据, 来源 IP)。
    func recv(timeoutMs: Int) -> (Data, String)? {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let pr = poll(&pfd, 1, Int32(timeoutMs))
        guard pr > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 4096)
        var from = sockaddr_in()
        var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n: Int = withUnsafeMutablePointer(to: &from) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                recvfrom(fd, &buf, buf.count, 0, sp, &fromLen)
            }
        }
        guard n > 0 else { return nil }
        var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var a = from.sin_addr
        _ = inet_ntop(AF_INET, &a, &ipBuf, socklen_t(INET_ADDRSTRLEN))
        let ip = String(cString: ipBuf)
        return (Data(buf[0..<n]), ip)
    }
}

// MARK: - miIO 客户端（对应 python-miio 0.5.x 的协议实现）

final class MihomeSession {
    static let hello: Data = {
        var d = Data([0x21, 0x31, 0x00, 0x20])
        d.append(Data(repeating: 0xFF, count: 28))
        return d
    }()

    let ip: String
    let token: Data
    private var deviceID: UInt32 = 0
    private var deviceTS: UInt32 = 0
    private var discovered = false
    private var seq: Int = 0
    private let timeoutMs: Int

    init(ip: String, tokenHex: String, timeoutMs: Int = 3000) throws {
        guard let t = MiCrypto.tokenData(tokenHex) else {
            throw MihomeFailure(message: "token 格式不对：需要 32 位十六进制的设备 token（16 字节）。")
        }
        self.ip = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        self.token = t
        self.timeoutMs = timeoutMs
    }

    private static func u32(_ d: Data, _ offset: Int) -> UInt32 {
        guard d.count >= offset + 4 else { return 0 }
        let s = d.startIndex + offset
        return (UInt32(d[s]) << 24) | (UInt32(d[s + 1]) << 16) | (UInt32(d[s + 2]) << 8) | UInt32(d[s + 3])
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        return [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    /// 发送 hello 握手，拿设备号与设备时间戳。失败抛错。
    func handshake() throws {
        guard let udp = MiUDP() else { throw MihomeFailure(message: "无法创建本地 UDP 套接字。") }
        // 握手包很小，UDP 可能丢包：先连发 3 个 hello（局域网 miIO 常见做法），再等回应。
        if !udp.send(MihomeSession.hello, to: ip) {
            throw MihomeFailure(message: "握手包发送失败（IP 地址格式不对或网络不可用）：\(ip)。请检查设备 IP 是否填写正确。")
        }
        _ = udp.send(MihomeSession.hello, to: ip)
        _ = udp.send(MihomeSession.hello, to: ip)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while true {
            let remain = Int(deadline.timeIntervalSinceNow * 1000)
            if remain <= 0 { break }
            guard let (data, _) = udp.recv(timeoutMs: remain) else { break }
            guard data.count >= 32, data[data.startIndex] == 0x21, data[data.startIndex + 1] == 0x31 else { continue }
            let len = (Int(data[data.startIndex + 2]) << 8) | Int(data[data.startIndex + 3])
            if len == 32 {
                deviceID = MihomeSession.u32(data, 8)
                deviceTS = MihomeSession.u32(data, 12)
                discovered = true
                return
            }
        }
        throw MihomeFailure(message: "设备没有回应握手（\(ip):54321）。可能原因：手机和米家设备不在同一个局域网、设备 IP 变了、设备已离线。请确认 IP 后重试。")
    }

    private func buildPacket(id: Int, method: String, params: Any) throws -> Data {
        guard JSONSerialization.isValidJSONObject(params) else {
            throw MihomeFailure(message: "params 不是合法的 JSON 值（应为数组或对象）。")
        }
        let req: [String: Any] = ["id": id, "method": method, "params": params]
        guard var payload = try? JSONSerialization.data(withJSONObject: req, options: []) else {
            throw MihomeFailure(message: "请求 JSON 序列化失败。")
        }
        payload.append(0)
        let (key, iv) = MiCrypto.keyIV(token: token)
        guard let cipher = MiCrypto.aes(payload, key: key, iv: iv, encrypt: true) else {
            throw MihomeFailure(message: "请求加密失败。")
        }
        let total = 32 + cipher.count
        guard total <= 65535 else { throw MihomeFailure(message: "请求过长。") }
        var header = Data([0x21, 0x31, UInt8((total >> 8) & 0xFF), UInt8(total & 0xFF), 0, 0, 0, 0])
        header.append(contentsOf: MihomeSession.be32(deviceID))
        header.append(contentsOf: MihomeSession.be32(deviceTS &+ 1))
        let check = MiCrypto.md5(header + token + cipher)
        var packet = Data()
        packet.append(header)
        packet.append(check)
        packet.append(cipher)
        return packet
    }

    /// 解析设备回复：校验魔术/长度/校验和 → 解密 → JSON。hello 回复或错误抛 MihomeFailure。
    private func parse(_ data: Data) throws -> [String: Any] {
        guard data.count >= 32 else { throw MihomeFailure(message: "回复包太短。") }
        guard data[data.startIndex] == 0x21, data[data.startIndex + 1] == 0x31 else {
            throw MihomeFailure(message: "收到的不是 miIO 回复包。")
        }
        let len = (Int(data[data.startIndex + 2]) << 8) | Int(data[data.startIndex + 3])
        guard len >= 32, len <= data.count else { throw MihomeFailure(message: "回复包长度异常（\(len)）。") }
        if len == 32 { throw MihomeFailure(message: "设备只回了 hello 握手包，没有回应命令。") }
        let header = data.subdata(in: data.startIndex..<(data.startIndex + 16))
        let checksum = data.subdata(in: (data.startIndex + 16)..<(data.startIndex + 32))
        let cipher = data.subdata(in: (data.startIndex + 32)..<(data.startIndex + len))
        let expect = MiCrypto.md5(header + token + cipher)
        guard expect == checksum else {
            throw MihomeFailure(message: "回复校验失败：设备 token 和这个设备不匹配的可能性最大。请到米家 App 里重新查看该设备的局域网 token（32 位十六进制）后再试。")
        }
        deviceTS = MihomeSession.u32(data, 12)
        let (key, iv) = MiCrypto.keyIV(token: token)
        guard let plain = MiCrypto.aes(cipher, key: key, iv: iv, encrypt: false) else {
            throw MihomeFailure(message: "回复解密失败。")
        }
        var bytes = plain
        while let last = bytes.last, last == 0 { bytes.removeLast() }
        guard let obj = try? JSONSerialization.jsonObject(with: bytes), let dict = obj as? [String: Any] else {
            throw MihomeFailure(message: "设备回复的内容不是合法 JSON。")
        }
        return dict
    }

    /// 发送一条命令并返回 result（或整个 payload）。
    func send(method: String, params: Any, retry: Int = 3) throws -> Any {
        if !discovered {
            try handshake()
        }
        seq += 1
        if seq >= 9999 { seq = 1 }
        let packet = try buildPacket(id: seq, method: method, params: params)
        guard let udp = MiUDP() else { throw MihomeFailure(message: "无法创建本地 UDP 套接字。") }
        guard udp.send(packet, to: ip) else {
            throw MihomeFailure(message: "指令发送失败（IP 地址可能不对，或本地网络不可用）。")
        }
        // 持续读包，跳过不属于本命令的包，直到超时
        var reply: Data?
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while true {
            let remain = Int(deadline.timeIntervalSinceNow * 1000)
            if remain <= 0 { break }
            guard let (data, _) = udp.recv(timeoutMs: remain) else { break }
            if data.count >= 32 {
                reply = data
                break
            }
        }
        guard let reply else {
            if retry > 0 {
                // 与 python-miio 一致：重试时 id +100 并重新握手
                seq += 100
                discovered = false
                return try send(method: method, params: params, retry: retry - 1)
            }
            throw MihomeFailure(message: "设备没有回应（\(ip):54321）。设备可能离线、IP 已变化，或被路由器隔离了局域网互访。")
        }
        // parse 抛错：是校验/解密/格式问题（不是超时），直接上报（校验失败多半是 token 不对）
        let payload = try parse(reply)
        if let idNum = payload["id"] as? NSNumber { seq = idNum.intValue }
        if let err = payload["error"] as? [String: Any] {
            let code = (err["code"] as? NSNumber)?.intValue ?? 0
            let msg = (err["message"] as? String) ?? ""
            if (code == -30001 || code == -9999) && retry > 0 {
                return try send(method: method, params: params, retry: retry - 1)
            }
            throw MihomeFailure(message: "设备返回错误 code=\(code)\(msg.isEmpty ? "" : " message=\(msg)")。")
        }
        if let result = payload["result"] { return result }
        return payload
    }
}

// MARK: - 米家设备表 + 工具（本地网络直连，不经服务器）

enum MihomeTools {
    private static let storeKey = "aevisMihomeDevices"

    static func loadDevices() -> [MihomeDevice] {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let list = try? JSONDecoder().decode([MihomeDevice].self, from: data) else { return [] }
        return list
    }

    static func saveDevices(_ list: [MihomeDevice]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: storeKey)
        }
    }

    static func addDevice(name: String, ip: String, token: String, model: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return "请填写设备名称（例如：客厅吸顶灯）。" }
        if n.count > 40 { return "设备名称太长（最多 40 个字）。" }
        if !isValidIPv4(a) { return "IP 地址格式不对，应为局域网 IPv4，例如 192.168.1.23。" }
        if MiCrypto.tokenData(t) == nil { return "token 格式不对：应为 32 位十六进制字符（0-9、a-f）。" }
        var list = loadDevices()
        guard !list.contains(where: { $0.name == n }) else { return "已经有叫「\(n)」的设备了，换个名称。" }
        list.append(MihomeDevice(name: n, ip: a, token: t, model: m))
        saveDevices(list)
        return nil
    }

    static func removeDevice(name: String) {
        var list = loadDevices()
        list.removeAll { $0.name == name }
        saveDevices(list)
    }

    private static func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for p in parts {
            guard let v = Int(p), v >= 0, v <= 255, String(v) == String(p) else { return false }
        }
        return true
    }

    static func device(named raw: String) -> MihomeDevice? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = loadDevices()
        if let exact = list.first(where: { $0.name == q }) { return exact }
        let lower = q.lowercased()
        if let ci = list.first(where: { $0.name.lowercased() == lower }) { return ci }
        return list.first(where: { $0.name.lowercased().contains(lower) })
    }

    private static func jsonText(_ value: Any, pretty: Bool = false) -> String {
        guard JSONSerialization.isValidJSONObject(value) else {
            if let s = value as? String { return s }
            if let n = value as? NSNumber { return n.stringValue }
            return String(describing: value)
        }
        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: opts), let s = String(data: data, encoding: .utf8) else {
            return String(describing: value)
        }
        return s
    }

    private static func truncated(_ s: String, _ max: Int = 1800) -> String {
        if s.count <= max { return s }
        return String(s.prefix(max)) + "…（输出过长已截断）"
    }

    private static func missingDevice(_ raw: String) -> String {
        let list = loadDevices()
        if list.isEmpty {
            return "还没有添加任何米家设备。请如实告诉用户：打开 Aevis「设置 → 米家设备」，填写设备的局域网 IP 和 token 添加后再控制。"
        }
        let names = list.map { $0.name }.joined(separator: "、")
        return "没有找到名为「\(raw)」的米家设备。已添加的设备有：\(names)。请用这些名称之一。"
    }

    private static func errorText(_ error: Error) -> String {
        if let f = error as? MihomeFailure { return f.message }
        return "米家通信失败：\(error.localizedDescription)"
    }

    // MARK: 工具实现

    static func devices() async -> String {
        let list = loadDevices()
        if list.isEmpty {
            return "还没有添加任何米家设备。请如实告诉用户：打开 Aevis「设置 → 米家设备」，填写设备的局域网 IP 和 token 添加后再控制。"
        }
        var lines = ["已添加的米家设备（均在本地局域网直连，不经过服务器）："]
        for d in list {
            lines.append("- \(d.name)｜IP \(d.ip)｜\(d.model.isEmpty ? "未填型号" : d.model)")
        }
        lines.append("控制/读取时 device 参数传上面的设备名称。")
        return lines.joined(separator: "\n")
    }

    /// 广播发现局域网里回应 hello 的 miIO 设备（只返回 IP 与设备号，不含 token）。
    static func discoverList(seconds: Double) -> [MihomeDiscovered] {
        guard let udp = MiUDP() else { return [] }
        for _ in 0..<3 { _ = udp.send(MihomeSession.hello, to: "255.255.255.255") }
        var found: [MihomeDiscovered] = []
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            let remain = Int(deadline.timeIntervalSinceNow * 1000)
            if remain <= 0 { break }
            guard let (data, src) = udp.recv(timeoutMs: remain) else { break }
            guard data.count >= 32 else { continue }
            let len = (Int(data[data.startIndex + 2]) << 8) | Int(data[data.startIndex + 3])
            guard len == 32 else { continue }
            let dev = String(format: "%08x", MihomeSessionU32(data, 8))
            if !found.contains(where: { $0.ip == src }) {
                found.append(MihomeDiscovered(ip: src, deviceID: dev))
            }
        }
        return found.sorted { $0.ip < $1.ip }
    }

    /// 测试连接：能否与这台设备完成握手。
    static func testConnection(ip: String, token: String, timeoutMs: Int = 2500) -> (ok: Bool, text: String) {
        do {
            let s = try MihomeSession(ip: ip, tokenHex: token, timeoutMs: timeoutMs)
            try s.handshake()
            return (true, "握手成功")
        } catch {
            if let f = error as? MihomeFailure { return (false, f.message) }
            return (false, error.localizedDescription)
        }
    }

    static func discoverText(seconds: Double) async -> String {
        let secs = max(1, min(8, seconds))
        let found = discoverList(seconds: secs)
        if found.isEmpty {
            return "在局域网里广播了 \(Int(secs)) 秒，没有设备回应发现包（很多米家设备默认不回应通用发现，这不代表设备不在线）。可以让用户在米家 App 或路由器里查看设备 IP 后手动添加。"
        }
        var lines = ["发现到 \(found.count) 台回应 miIO 发现的设备（只有 IP 和设备号，添加设备还需要用户提供 token）："]
        for item in found {
            lines.append("- IP \(item.ip)｜device_id \(item.deviceID)")
        }
        return lines.joined(separator: "\n")
    }

    private static func describeResult(_ result: Any, method: String) -> String {
        var note = ""
        if let arr = result as? [[String: Any]] {
            // MIoT get_properties / set_properties 的返回：每项带 code（0 = 成功）
            var bad: [String] = []
            for item in arr {
                if let c = (item["code"] as? NSNumber)?.intValue, c != 0 { bad.append("code \(c)") }
            }
            if bad.isEmpty && method.hasPrefix("get_properties") { note = "\n说明：返回项里 code=0 表示成功，value 就是属性值。若 code 非 0 表示失败。" }
            else if bad.isEmpty && method.hasPrefix("set_properties") { note = "\n说明：返回项里 code=0 表示设置成功。" }
            else if !bad.isEmpty { note = "\n说明：返回里有非 0 的 code，表示设备拒绝了该操作（属性编号/取值可能不对，或设备不支持）。" }
        }
        if let dict = result as? [String: Any], let code = (dict["code"] as? NSNumber)?.intValue {
            note = code == 0 ? "\n说明：动作返回 code=0 表示调用成功。" : "\n说明：动作返回非 0 的 code，表示调用失败。"
        }
        return "设备返回（\(method)）：\(truncated(jsonText(result)))\(note)"
    }

    static func get(device: String, siid: Int?, piid: Int?) async -> String {
        guard let d = self.device(named: device) else { return missingDevice(device) }
        guard let siid, let piid else { return "缺少 siid 或 piid 参数（都应为整数）。" }
        do {
            let session = try MihomeSession(ip: d.ip, tokenHex: d.token)
            let params: [[String: Any]] = [["did": "\(siid)-\(piid)", "siid": siid, "piid": piid]]
            let result = try session.send(method: "get_properties", params: params)
            return "已从「\(d.name)」读取属性 siid=\(siid), piid=\(piid)。\n" + describeResult(result, method: "get_properties")
        } catch {
            return "读取「\(d.name)」失败：\(errorText(error))"
        }
    }

    static func set(device: String, siid: Int?, piid: Int?, value: Any?) async -> String {
        guard let d = self.device(named: device) else { return missingDevice(device) }
        guard let siid, let piid else { return "缺少 siid 或 piid 参数（都应为整数）。" }
        guard let value, !(value is NSNull) else { return "缺少 value 参数（要写入的值）。" }
        do {
            let session = try MihomeSession(ip: d.ip, tokenHex: d.token)
            let params: [[String: Any]] = [["did": "set-\(siid)-\(piid)", "siid": siid, "piid": piid, "value": value]]
            let result = try session.send(method: "set_properties", params: params)
            return "已向「\(d.name)」发送设置：siid=\(siid), piid=\(piid), value=\(jsonText(value))。\n" + describeResult(result, method: "set_properties") + "\n（建议再用 mihome_get 读一次确认实际状态。）"
        } catch {
            return "设置「\(d.name)」失败：\(errorText(error))"
        }
    }

    static func action(device: String, siid: Int?, aiid: Int?, input: Any?) async -> String {
        guard let d = self.device(named: device) else { return missingDevice(device) }
        guard let siid, let aiid else { return "缺少 siid 或 aiid 参数（都应为整数）。" }
        let arr: [Any]
        if let a = input as? [Any] { arr = a } else if input == nil || input is NSNull { arr = [] } else { arr = [input as Any] }
        let params: [String: Any] = ["did": "call-\(siid)-\(aiid)", "siid": siid, "aiid": aiid, "in": arr]
        do {
            let session = try MihomeSession(ip: d.ip, tokenHex: d.token)
            let result = try session.send(method: "action", params: params)
            return "已向「\(d.name)」调用动作 siid=\(siid), aiid=\(aiid)。\n" + describeResult(result, method: "action")
        } catch {
            return "调用「\(d.name)」动作失败：\(errorText(error))"
        }
    }

    static func raw(device: String, method: String, paramsJSON: String) async -> String {
        guard let d = self.device(named: device) else { return missingDevice(device) }
        let m = method.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return "缺少 method 参数（如 get_prop、set_power）。" }
        var params: Any = []
        let p = paramsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty {
            guard let data = p.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                return "params_json 不是合法 JSON，例如应为 [\"on\"] 或 [\"power\",\"bright\"]。"
            }
            params = obj
        }
        do {
            let session = try MihomeSession(ip: d.ip, tokenHex: d.token)
            let result = try session.send(method: m, params: params)
            return "「\(d.name)」执行 \(m) 的返回：\(truncated(jsonText(result)))"
        } catch {
            return "向「\(d.name)」发送 \(m) 失败：\(errorText(error))"
        }
    }
}

private func MihomeSessionU32(_ d: Data, _ offset: Int) -> UInt32 {
    guard d.count >= offset + 4 else { return 0 }
    let s = d.startIndex + offset
    return (UInt32(d[s]) << 24) | (UInt32(d[s + 1]) << 16) | (UInt32(d[s + 2]) << 8) | UInt32(d[s + 3])
}
