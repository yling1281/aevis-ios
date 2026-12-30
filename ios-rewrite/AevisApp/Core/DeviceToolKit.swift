import Foundation

/// 一个可以在聊天里被模型调用的本地工具。
/// 只在用户打开了对应分类的开关（设置 → AI 工具权限）时才交给模型。
struct DeviceTool {
    let name: String
    let title: String
    let description: String
    let parameters: [String: Any]
    /// health / bluetooth / mihome
    let category: String
    let run: ([String: Any]) async -> String
}

/// 工具参数解析：模型给的 arguments 可能是 JSON 字符串，也可能已经是字典。
enum ToolArgs {
    static func dictionary(_ raw: Any?) -> [String: Any] {
        if let d = raw as? [String: Any] { return d }
        if let s = raw as? String, let data = s.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data), let d = obj as? [String: Any] {
            return d
        }
        return [:]
    }

    static func string(_ a: [String: Any], _ k: String) -> String {
        if let s = a[k] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = a[k] as? NSNumber { return n.stringValue }
        return ""
    }

    static func int(_ a: [String: Any], _ k: String) -> Int? {
        if let n = a[k] as? NSNumber { return n.intValue }
        if let s = a[k] as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let v = Int(t) { return v }
            if let d = Double(t) { return Int(d) }
        }
        return nil
    }

    static func double(_ a: [String: Any], _ k: String) -> Double? {
        if let n = a[k] as? NSNumber { return n.doubleValue }
        if let s = a[k] as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func bool(_ a: [String: Any], _ k: String) -> Bool? {
        if let b = a[k] as? Bool { return b }
        if let n = a[k] as? NSNumber { return n.boolValue }
        if let s = a[k] as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["true", "1", "yes", "on"].contains(t) { return true }
            if ["false", "0", "no", "off"].contains(t) { return false }
        }
        return nil
    }
}

/// 本地工具总控：健康数据（Apple 健康 / HealthKit）、蓝牙（CoreBluetooth）、米家（局域网 miIO），
/// 以及 build 177 补齐的系统工具包 `DeviceToolPack`（计算器 / 设备信息 / 剪贴板 / 日历 / 提醒 / 本地通知 / 定位 / 天气 / 朗读）。
/// 开关存 UserDefaults 的 `aevisAITool_<分类>`；全部默认开启，用户可以在设置里单独关掉。
enum DeviceTools {
    static let defaultOnCategories: Set<String> = [
        "health", "bluetooth", "mihome",
        "device", "clipboard", "calculator", "calendarRead", "calendarWrite",
        "location", "weather", "remindersRead", "remindersWrite", "localNotify", "speak",
    ]

    static func isEnabled(_ category: String) -> Bool {
        let key = "aevisAITool_\(category)"
        if UserDefaults.standard.object(forKey: key) == nil {
            return defaultOnCategories.contains(category)
        }
        return UserDefaults.standard.bool(forKey: key)
    }

    static func all(includeDisabled: Bool = false) -> [DeviceTool] {
        let groups: [(String, [DeviceTool])] = [
            ("health", healthTools()),
            ("bluetooth", bluetoothTools()),
            ("mihome", mihomeTools()),
            ("calculator", DeviceToolPack.tools()),
        ]
        var out: [DeviceTool] = []
        for (category, list) in groups {
            for t in list where includeDisabled || isEnabled(t.category) {
                out.append(t)
            }
        }
        return out
    }

    /// OpenAI 兼容的 tools 定义数组，直接放进请求体。
    static func definitions() -> [[String: Any]] {
        return all().map { t -> [String: Any] in
            return [
                "type": "function",
                "function": [
                    "name": t.name,
                    "description": t.description,
                    "parameters": t.parameters,
                ],
            ]
        }
    }

    static func title(for name: String) -> String {
        return all(includeDisabled: true).first(where: { $0.name == name })?.title ?? name
    }

    static func run(name: String, arguments: [String: Any]) async -> String {
        if let t = all().first(where: { $0.name == name }) {
            return await t.run(arguments)
        }
        if let t = all(includeDisabled: true).first(where: { $0.name == name }) {
            return "「\(t.title)」这项能力被用户在设置里关掉了，现在不能用。请如实告诉用户：需要去 Aevis「设置 → AI 工具权限」（或角色设置 → AI 工具权限）里打开「\(t.title)」。不要尝试用别的工具绕过。"
        }
        return "没有叫「\(name)」的工具。"
    }

    private static func obj(_ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        return ["type": "object", "properties": properties, "required": required]
    }

    private static func prop(_ type: String, _ description: String) -> [String: Any] {
        return ["type": type, "description": description]
    }

    // MARK: - 健康数据（Apple 健康官方接口，只在本机读取）

    private static func healthTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "get_health_summary",
                title: "健康摘要",
                description: "通过 Apple 健康（HealthKit）在本机读取用户今天的健康摘要：步数、步行+跑步距离、活动能量、最近一次心率、最近静息心率、昨晚睡眠时长、最近一次运动。用户问「我昨天睡得好吗」「我今天走了多少步」「我心跳多少」等健康相关问题时调用。只能拿到真实记录，没有记录的项要如实说没有记录，不要编造。",
                parameters: obj(),
                category: "health",
                run: DeviceTools.tool_get_health_summary
            ),
            DeviceTool(
                name: "get_health_workouts",
                title: "运动记录",
                description: "读取用户最近若干天在 Apple 健康里记录的运动/锻炼（类型、开始时间、时长）。用户问最近运动情况时调用。",
                parameters: obj([
                    "days": prop("integer", "往回查多少天，默认 14，范围 1–90"),
                ]),
                category: "health",
                run: DeviceTools.tool_get_health_workouts
            ),
        ]
    }

    // MARK: - 蓝牙（CoreBluetooth，BLE GATT）

    private static func bluetoothTools() -> [DeviceTool] {
        let idProp = prop("string", "设备的 identifier（bluetooth_scan 返回的那串 UUID）")
        return [
            DeviceTool(
                name: "bluetooth_scan",
                title: "扫描蓝牙设备",
                description: "扫描附近的蓝牙低功耗（BLE）设备几秒钟，返回每台设备的名称、identifier（UUID）和信号强度 RSSI。想找或连接蓝牙设备时先调用它。经典蓝牙设备（如大多数蓝牙耳机）不会出现在列表里。",
                parameters: obj([
                    "seconds": prop("number", "扫描几秒，默认 6，范围 1–12"),
                ]),
                category: "bluetooth",
                run: DeviceTools.tool_bluetooth_scan
            ),
            DeviceTool(
                name: "bluetooth_connect",
                title: "连接蓝牙设备",
                description: "根据 identifier 连接一台 BLE 设备。连接成功后可以查询服务、读特征、写特征。",
                parameters: obj(["identifier": idProp], required: ["identifier"]),
                category: "bluetooth",
                run: DeviceTools.tool_bluetooth_connect
            ),
            DeviceTool(
                name: "bluetooth_services",
                title: "查询蓝牙服务",
                description: "列出已连接 BLE 设备的全部 GATT 服务（service UUID）和特征（characteristic UUID 及属性：read / write / notify 等）。读写某个特征前先用它确认 UUID。",
                parameters: obj(["identifier": idProp], required: ["identifier"]),
                category: "bluetooth",
                run: DeviceTools.tool_bluetooth_services
            ),
            DeviceTool(
                name: "bluetooth_read",
                title: "读取蓝牙特征",
                description: "读取已连接 BLE 设备某个特征的当前值（要求该特征带 read 属性）。返回十六进制内容，能按 UTF-8 读成文字时也一并返回。",
                parameters: obj([
                    "identifier": idProp,
                    "service": prop("string", "服务 UUID，可写 16 位短 UUID（如 180D）或完整 UUID"),
                    "characteristic": prop("string", "特征 UUID，例如 2A37"),
                ], required: ["identifier", "service", "characteristic"]),
                category: "bluetooth",
                run: DeviceTools.tool_bluetooth_read
            ),
            DeviceTool(
                name: "bluetooth_write",
                title: "写入蓝牙特征",
                description: "向已连接 BLE 设备某个支持写入的特征发送数据。两种给值方式：text 按 UTF-8 文本写入；hex 按十六进制字节写入（如 01A0；空格、0x 前缀会被忽略）。两者都提供时以 hex 为准。不同设备的指令格式不同（常见如开灯 [0x01]、关灯 [0x00]）；不确定协议时先读或问用户，不要盲目乱写。",
                parameters: obj([
                    "identifier": idProp,
                    "service": prop("string", "服务 UUID"),
                    "characteristic": prop("string", "特征 UUID"),
                    "text": prop("string", "要按 UTF-8 文本写入的内容"),
                    "hex": prop("string", "要按十六进制字节写入的内容，如 01A0"),
                ], required: ["identifier", "service", "characteristic"]),
                category: "bluetooth",
                run: DeviceTools.tool_bluetooth_write
            ),
            DeviceTool(
                name: "bluetooth_notify",
                title: "订阅蓝牙通知",
                description: "开启或关闭某个特征的通知/指示（notify / indicate）。有些设备只通过通知推送数据（例如心率值），不能直接 read；开启后用 bluetooth_last_notification 读取最新推送值。",
                parameters: obj([
                    "identifier": idProp,
                    "service": prop("string", "服务 UUID"),
                    "characteristic": prop("string", "特征 UUID"),
                    "enable": prop("boolean", "true 开启（默认），false 关闭"),
                ], required: ["identifier", "service", "characteristic"]),
                category: "bluetooth",
                run: DeviceTools.tool_bluetooth_notify
            ),
            DeviceTool(
                name: "bluetooth_last_notification",
                title: "蓝牙通知数据",
                description: "读取最近一次从已订阅通知的特征推送过来的数据（十六进制，及可读时的 UTF-8 文本）。通常在 bluetooth_notify 开启通知后过一两秒再调用。",
                parameters: obj(["identifier": prop("string", "设备 identifier（可选，便于确认是哪台设备）")]),
                category: "bluetooth",
                run: DeviceTools.tool_bluetooth_last_notification
            ),
            DeviceTool(
                name: "bluetooth_disconnect",
                title: "断开蓝牙设备",
                description: "断开当前已连接的 BLE 设备。",
                parameters: obj(["identifier": prop("string", "设备 identifier，可省略表示当前连接的设备")]),
                category: "bluetooth",
                run: DeviceTools.tool_bluetooth_disconnect
            ),
        ]
    }

    // MARK: - 米家（局域网 miIO / MIoT）

    private static func mihomeTools() -> [DeviceTool] {
        let devProp = prop("string", "设备名称（与用户在 Aevis 米家设备页添加时的名称一致）")
        return [
            DeviceTool(
                name: "mihome_devices",
                title: "米家设备列表",
                description: "列出用户已经在 Aevis「设置 → 米家设备」里添加的局域网米家设备（名称、IP、型号）。控制或读取米家设备前先调用它确认可用设备与名称。",
                parameters: obj(),
                category: "mihome",
                run: DeviceTools.tool_mihome_devices
            ),
            DeviceTool(
                name: "mihome_discover",
                title: "发现米家设备",
                description: "在局域网内广播 miIO 发现包，返回回应了发现的米家设备 IP 与设备号（用于帮用户确认设备的局域网 IP；添加设备还需要用户提供 token）。很多米家设备不回应通用发现，没有结果不代表设备不在。",
                parameters: obj(["seconds": prop("number", "监听几秒，默认 3，范围 1–8")]),
                category: "mihome",
                run: DeviceTools.tool_mihome_discover
            ),
            DeviceTool(
                name: "mihome_get",
                title: "读取米家属性",
                description: "读取米家 MIoT 设备的一个属性（siid + piid）。例如大多数灯的开关是 siid=2、piid=1；灯的亮度常是 2.2，色温 2.3；温湿度传感器的温度/湿度常在 siid=3。不同型号属性编号不同，不确定时先查该型号的 MIoT 属性或先读常见属性确认，不要凭猜测下结论。",
                parameters: obj([
                    "device": devProp,
                    "siid": prop("integer", "服务 ID（siid）"),
                    "piid": prop("integer", "属性 ID（piid）"),
                ], required: ["device", "siid", "piid"]),
                category: "mihome",
                run: DeviceTools.tool_mihome_get
            ),
            DeviceTool(
                name: "mihome_set",
                title: "设置米家属性",
                description: "写入米家 MIoT 设备的一个属性（siid + piid + value）。常见：灯的开关 siid=2、piid=1、value=true/false；亮度 siid=2、piid=2、value=1–100；色温 siid=2、piid=3、value=整数。不同型号属性编号/取值范围不同，执行后应以设备返回为准；写入前确认对象是用户要求的设备。",
                parameters: obj([
                    "device": devProp,
                    "siid": prop("integer", "服务 ID（siid）"),
                    "piid": prop("integer", "属性 ID（piid）"),
                    "value": ["description": "要写入的值，如 true、false、数字或字符串"],
                ], required: ["device", "siid", "piid", "value"]),
                category: "mihome",
                run: DeviceTools.tool_mihome_set
            ),
            DeviceTool(
                name: "mihome_action",
                title: "调用米家动作",
                description: "调用米家 MIoT 设备的一个动作（siid + aiid），input 为参数数组（没有参数传空数组）。例如部分风扇、扫地机、窗帘的专用动作通过它执行。",
                parameters: obj([
                    "device": devProp,
                    "siid": prop("integer", "服务 ID（siid）"),
                    "aiid": prop("integer", "动作 ID（aiid）"),
                    "input": prop("array", "动作的输入参数数组，没有就省略或传 []"),
                ], required: ["device", "siid", "aiid"]),
                category: "mihome",
                run: DeviceTools.tool_mihome_action
            ),
            DeviceTool(
                name: "mihome_raw",
                title: "米家原始指令",
                description: "高级能力：向已添加的米家设备发送一条原始 miIO 指令（method + JSON 参数），用于 MIoT 之外的旧型号/特殊功能，例如 method=get_prop、params_json=[\"power\",\"bright\"]，或 method=set_power、params_json=[\"on\"]，或 method=get_properties 等。优先用 mihome_get/mihome_set/mihome_action；只有它们不支持时才用它。",
                parameters: obj([
                    "device": devProp,
                    "method": prop("string", "miIO 方法名，如 get_prop、set_power、toggle、set_bright"),
                    "params_json": prop("string", "JSON 格式的参数，如 [\"on\"] 或 [\"power\",\"bright\"]，没有参数可省略"),
                ], required: ["device", "method"]),
                category: "mihome",
                run: DeviceTools.tool_mihome_raw
            ),
        ]
    }

    private static func tool_get_health_summary(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("get_health_summary", arguments: args)
    }

    private static func tool_get_health_workouts(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("get_health_workouts", arguments: args)
    }

    private static func tool_bluetooth_scan(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("bluetooth_scan", arguments: args)
    }

    private static func tool_bluetooth_connect(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("bluetooth_connect", arguments: args)
    }

    private static func tool_bluetooth_services(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("bluetooth_services", arguments: args)
    }

    private static func tool_bluetooth_read(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("bluetooth_read", arguments: args)
    }

    private static func tool_bluetooth_write(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("bluetooth_write", arguments: args)
    }

    private static func tool_bluetooth_notify(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("bluetooth_notify", arguments: args)
    }

    private static func tool_bluetooth_last_notification(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("bluetooth_last_notification", arguments: args)
    }

    private static func tool_bluetooth_disconnect(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("bluetooth_disconnect", arguments: args)
    }

    private static func tool_mihome_devices(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("mihome_devices", arguments: args)
    }

    private static func tool_mihome_discover(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("mihome_discover", arguments: args)
    }

    private static func tool_mihome_get(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("mihome_get", arguments: args)
    }

    private static func tool_mihome_set(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("mihome_set", arguments: args)
    }

    private static func tool_mihome_action(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("mihome_action", arguments: args)
    }

    private static func tool_mihome_raw(_ args: [String: Any]) async -> String {
        return await DeviceTools.execute("mihome_raw", arguments: args)
    }

    /// 真正执行某个工具（在 async 上下文里按名字分发，供 `run` 调用）。
    private static func execute(_ name: String, arguments args: [String: Any]) async -> String {
        switch name {
    case "get_health_summary":
            return await HealthDataCenter.shared.toolSummary()
    case "get_health_workouts":
            let days = ToolArgs.int(args, "days") ?? 14
            return await HealthDataCenter.shared.toolWorkouts(days: days)
    case "bluetooth_scan":
            let secs = ToolArgs.double(args, "seconds") ?? 6
            return await BluetoothCenter.shared.toolScan(seconds: secs)
    case "bluetooth_connect":
            return await BluetoothCenter.shared.toolConnect(id: ToolArgs.string(args, "identifier"))
    case "bluetooth_services":
            return await BluetoothCenter.shared.toolServices(id: ToolArgs.string(args, "identifier"))
    case "bluetooth_read":
            return await BluetoothCenter.shared.toolRead(id: ToolArgs.string(args, "identifier"), service: ToolArgs.string(args, "service"), characteristic: ToolArgs.string(args, "characteristic"))
    case "bluetooth_write":
            return await BluetoothCenter.shared.toolWrite(id: ToolArgs.string(args, "identifier"), service: ToolArgs.string(args, "service"), characteristic: ToolArgs.string(args, "characteristic"), text: ToolArgs.string(args, "text"), hex: ToolArgs.string(args, "hex"))
    case "bluetooth_notify":
            let enabled = ToolArgs.bool(args, "enable") ?? true
            return await BluetoothCenter.shared.toolNotify(id: ToolArgs.string(args, "identifier"), service: ToolArgs.string(args, "service"), characteristic: ToolArgs.string(args, "characteristic"), enabled: enabled)
    case "bluetooth_last_notification":
            return await BluetoothCenter.shared.toolLastNotification(id: ToolArgs.string(args, "identifier"))
    case "bluetooth_disconnect":
            return await BluetoothCenter.shared.toolDisconnect(id: ToolArgs.string(args, "identifier"))
    case "mihome_devices":
            return await MihomeTools.devices()
    case "mihome_discover":
            let secs = ToolArgs.double(args, "seconds") ?? 3
            return await MihomeTools.discoverText(seconds: secs)
    case "mihome_get":
            return await MihomeTools.get(device: ToolArgs.string(args, "device"), siid: ToolArgs.int(args, "siid"), piid: ToolArgs.int(args, "piid"))
    case "mihome_set":
            return await MihomeTools.set(device: ToolArgs.string(args, "device"), siid: ToolArgs.int(args, "siid"), piid: ToolArgs.int(args, "piid"), value: args["value"])
    case "mihome_action":
            return await MihomeTools.action(device: ToolArgs.string(args, "device"), siid: ToolArgs.int(args, "siid"), aiid: ToolArgs.int(args, "aiid"), input: args["input"])
    case "mihome_raw":
            return await MihomeTools.raw(device: ToolArgs.string(args, "device"), method: ToolArgs.string(args, "method"), paramsJSON: ToolArgs.string(args, "params_json"))
        default:
            if let pack = await DeviceToolPack.run(name, args) {
                return pack
            }
            return "没有叫「\(name)」的工具。"
        }
    }
}

// MARK: - 带工具调用的对话循环

extension APIClient {
    /// 与 `sendChatTurn` 相同的入参/返回值，但会带上已开启的本地工具：
    /// 反复请求 `/v1/llm/chat`，模型返回 `tool_calls` 时在本机执行工具，把结果按 OpenAI 格式
    /// （assistant.tool_calls → role=tool + tool_call_id）追加到对话里再问，直到模型给出正文或轮数用完。
    static func sendChatTurnWithTools(
        token: String,
        model: String,
        messages: [[String: String]],
        temperature: Double? = nil,
        persona: ChatPersona? = nil,
        env: EnvSnapshot? = nil,
        extra: [String: Any]? = nil,
        systemExtra: String? = nil,
        maxToolRounds: Int = 6
    ) async throws -> ChatTurn {
        let tools = DeviceTools.definitions()
        guard !tools.isEmpty else {
            return try await sendChatTurn(token: token, model: model, messages: messages, temperature: temperature, persona: persona, env: env, extra: extra, systemExtra: systemExtra)
        }
        var conv: [[String: Any]] = messagesWithPersona(messages, persona: persona, env: env, extra: systemExtra).map { m -> [String: Any] in
            return ["role": m["role"] ?? "user", "content": m["content"] ?? ""]
        }
        let totalRounds = max(1, maxToolRounds)
        var lastStatus = ""
        var doneTitles: [String] = []
        for round in 0...totalRounds {
            let allowTools = round < totalRounds
            var body: [String: Any] = [
                "model": model,
                "messages": conv,
                "stream": false,
                "output_style": outputStyle(for: persona),
            ]
            if let persona, persona.isUsable { body["persona"] = persona.json }
            if let persona, !persona.id.isEmpty { body["persona_id"] = persona.id }
            if let temperature { body["temperature"] = temperature }
            if let extra { for (k, v) in extra { body[k] = v } }
            if allowTools {
                body["tools"] = tools
                body["tool_choice"] = "auto"
            }
            let json = try await request("/v1/llm/chat", method: "POST", body: body, token: token)
            let d = (json["data"] as? [String: Any]) ?? json
            let status = (d["status"] as? String) ?? (json["status"] as? String) ?? ""
            lastStatus = status
            let reply = replyText(d: d, json: json)
            let calls = allowTools ? toolCalls(d: d, json: json) : []
            if !calls.isEmpty {
                let contentAny: Any = reply.isEmpty ? NSNull() : reply
                var assistant: [String: Any] = [
                    "role": "assistant",
                    "content": contentAny,
                    "tool_calls": calls,
                ]
                if let r = d["reasoning"] as? String, !r.isEmpty { assistant["reasoning_content"] = r }
                conv.append(assistant)
                for c in calls {
                    let cid = (c["id"] as? String) ?? ""
                    let fn = (c["function"] as? [String: Any]) ?? [:]
                    let name = (fn["name"] as? String) ?? ""
                    let args = ToolArgs.dictionary(fn["arguments"])
                    let output = await DeviceTools.run(name: name, arguments: args)
                    let title = DeviceTools.title(for: name)
                    if !doneTitles.contains(title) { doneTitles.append(title) }
                    conv.append(["role": "tool", "tool_call_id": cid, "content": output])
                }
                continue
            }
            let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return ChatTurn(reply: reply, status: status) }
            if !status.isEmpty { return ChatTurn(reply: "", status: status) }
            break
        }
        if !doneTitles.isEmpty {
            return ChatTurn(
                reply: "（已在本机执行：\(doneTitles.joined(separator: "、"))，但模型这一轮没有返回正文。可以再发一句「结果怎么样」让我转述结果。）",
                status: lastStatus
            )
        }
        throw APIError.decode("没有回复正文")
    }

    /// 从响应里取正文（与 sendChatTurn 的优先级一致）。
    private static func replyText(d: [String: Any], json: [String: Any]) -> String {
        if let t = d["reply"] as? String { return t }
        if let t = d["content"] as? String { return t }
        if let choices = json["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any],
           let t = msg["content"] as? String { return t }
        if let choices = d["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any],
           let t = msg["content"] as? String { return t }
        return ""
    }

    /// 归一化模型返回的 tool_calls：保证有 id、type=function、name、arguments(JSON 字符串)。
    private static func toolCalls(d: [String: Any], json: [String: Any]) -> [[String: Any]] {
        var raw: [[String: Any]] = []
        if let arr = d["tool_calls"] as? [[String: Any]] { raw = arr }
        else if let arr = json["tool_calls"] as? [[String: Any]] { raw = arr }
        else if let choices = d["choices"] as? [[String: Any]],
                let msg = choices.first?["message"] as? [String: Any],
                let arr = msg["tool_calls"] as? [[String: Any]] { raw = arr }
        else if let choices = json["choices"] as? [[String: Any]],
                let msg = choices.first?["message"] as? [String: Any],
                let arr = msg["tool_calls"] as? [[String: Any]] { raw = arr }
        var out: [[String: Any]] = []
        for c in raw {
            guard let fn = c["function"] as? [String: Any] else { continue }
            let name = (fn["name"] as? String) ?? ""
            if name.isEmpty { continue }
            var argsText = "{}"
            if let s = fn["arguments"] as? String {
                if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { argsText = s }
            } else if let obj = fn["arguments"], JSONSerialization.isValidJSONObject(obj),
                      let data = try? JSONSerialization.data(withJSONObject: obj),
                      let s = String(data: data, encoding: .utf8) {
                argsText = s
            }
            let rawID = (c["id"] as? String) ?? ""
            let cid: String
            if rawID.isEmpty {
                cid = "call_aevis_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
            } else {
                cid = rawID
            }
            out.append([
                "id": cid,
                "type": "function",
                "function": ["name": name, "arguments": argsText],
            ])
        }
        return out
    }

    // MARK: - 流式 + 深度思考 + 本地工具（2026-12-30，build 178）
    //
    // 旧的流式实现只在「没有工具」时可用（sendChatStream 已被弃用），带工具的循环是整包非流式。
    // 这里把两者合一：**每一轮**请求都 `stream:true`，按 SSE 增量解析
    //   · choices[0].delta.reasoning_content（兼容 reasoning）→ onReasoning，实时显示思考过程；
    //   · choices[0].delta.content → onContent，实时显示正文；
    //   · choices[0].delta.tool_calls（按 index 聚合 name / arguments 碎片）→ 收满后在本机执行工具，
    //     把 assistant(tool_calls + reasoning_content) 与 role=tool 结果追加进对话再请求下一轮。
    // 服务端只保证透传上游 delta（不保证每个模型都会给 reasoning_content，也没有思考强度开关），
    // 所以客户端对「没有思考」和「没有 [DONE]」都做了兼容。
    // 所有回调都在主线程（@MainActor）同步调用，调用方可以直接写 @State。

    /// 一轮流式请求的聚合结果（单次上游请求）。
    private struct StreamRound {
        var content = ""
        var reasoning = ""
        var calls: [[String: Any]] = []
        var status = ""
        var finishReason: String?
        var sawDone = false
        /// 是否已经给界面吐过正文/思考增量（决定中途断线后还能不能静默换线路重试）。
        var emitted = false
    }

    /// 流式版 `sendChatTurnWithTools`：同样的入参/返回值，但每个增量实时回调。
    /// - onContent / onReasoning：本轮正文 / 思考的增量（片段），调用方自行累积；
    /// - onRoundReset：工具执行完、开始下一轮模型请求前调用（调用方清空本轮正文，思考可保留并分段）；
    /// - 返回的 `ChatTurn.reasoning` 是全部轮次思考过程的拼接（轮与轮之间空一行）。
    @MainActor
    static func sendChatStreamWithTools(
        token: String,
        model: String,
        messages: [[String: String]],
        temperature: Double? = nil,
        persona: ChatPersona? = nil,
        env: EnvSnapshot? = nil,
        extra: [String: Any]? = nil,
        systemExtra: String? = nil,
        maxToolRounds: Int = 6,
        onContent: @escaping (String) -> Void,
        onReasoning: @escaping (String) -> Void,
        onRoundReset: @escaping () -> Void
    ) async throws -> ChatTurn {
        let tools = DeviceTools.definitions()
        var conv: [[String: Any]] = messagesWithPersona(messages, persona: persona, env: env, extra: systemExtra).map { m -> [String: Any] in
            return ["role": m["role"] ?? "user", "content": m["content"] ?? ""]
        }
        // 没有任何可用工具时只跑一轮（不带 tools，也不解析 tool_calls）。
        let totalRounds = tools.isEmpty ? 0 : max(1, maxToolRounds)
        var lastStatus = ""
        var doneTitles: [String] = []
        var accumulatedReasoning = ""
        for round in 0...totalRounds {
            let allowTools = !tools.isEmpty && round < totalRounds
            var body: [String: Any] = [
                "model": model,
                "messages": conv,
                "stream": true,
                "output_style": outputStyle(for: persona),
            ]
            if let persona, persona.isUsable { body["persona"] = persona.json }
            if let persona, !persona.id.isEmpty { body["persona_id"] = persona.id }
            if let temperature { body["temperature"] = temperature }
            if let extra { for (k, v) in extra { body[k] = v } }
            if allowTools {
                body["tools"] = tools
                body["tool_choice"] = "auto"
            }
            if round > 0 { onRoundReset() }
            let result = try await streamRoundWithFailover(
                body: body, token: token, allowTools: allowTools,
                onContent: onContent, onReasoning: onReasoning)
            if !result.status.isEmpty { lastStatus = result.status }
            if !result.reasoning.isEmpty {
                if !accumulatedReasoning.isEmpty { accumulatedReasoning += "\n\n" }
                accumulatedReasoning += result.reasoning
            }
            let calls = allowTools ? result.calls : []
            if !calls.isEmpty {
                let contentAny: Any = result.content.isEmpty ? NSNull() : result.content
                var assistant: [String: Any] = [
                    "role": "assistant",
                    "content": contentAny,
                    "tool_calls": calls,
                ]
                // 思考模型要求在带 tool_calls 的 assistant 消息里原样回传 reasoning_content，
                // 否则上游可能 400 或丢失上一轮推理上下文（服务端已透传该字段）。
                if !result.reasoning.isEmpty { assistant["reasoning_content"] = result.reasoning }
                conv.append(assistant)
                for c in calls {
                    let cid = (c["id"] as? String) ?? ""
                    let fn = (c["function"] as? [String: Any]) ?? [:]
                    let name = (fn["name"] as? String) ?? ""
                    let args = ToolArgs.dictionary(fn["arguments"])
                    let output = await DeviceTools.run(name: name, arguments: args)
                    let title = DeviceTools.title(for: name)
                    if !doneTitles.contains(title) { doneTitles.append(title) }
                    conv.append(["role": "tool", "tool_call_id": cid, "content": output])
                }
                continue
            }
            let text = result.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                return ChatTurn(reply: result.content, status: lastStatus, reasoning: accumulatedReasoning)
            }
            if !lastStatus.isEmpty {
                return ChatTurn(reply: "", status: lastStatus, reasoning: accumulatedReasoning)
            }
            break
        }
        if !doneTitles.isEmpty {
            return ChatTurn(
                reply: "（已在本机执行：\(doneTitles.joined(separator: "、"))，但模型这一轮没有返回正文。可以再发一句「结果怎么样」让我转述结果。）",
                status: lastStatus,
                reasoning: accumulatedReasoning
            )
        }
        throw APIError.decode("没有回复正文")
    }

    /// 单轮流式请求：按 `orderedLines` 依次尝试；只有「还没给界面吐过任何增量」且是线路级错误时才换下一条
    /// （已经显示半段再换线重放会重复吐字）。4xx 业务错误（401/402/403…）不换线、直接抛给上层。
    @MainActor
    private static func streamRoundWithFailover(
        body: [String: Any],
        token: String,
        allowTools: Bool,
        onContent: @escaping (String) -> Void,
        onReasoning: @escaping (String) -> Void
    ) async throws -> StreamRound {
        let encoded = try JSONSerialization.data(withJSONObject: body)
        var lastError: Error = APIError.http(0, "线路暂不可用")
        let lines = APIClient.orderedLines
        for line in lines {
            let host = line.base
            guard !host.isEmpty, let url = URL(string: host + "/v1/llm/chat") else { continue }
            // 流式专用长超时会话：首包/片间最多等 120s，整个资源最多 600s（普通接口只有 20/30s）。
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 120
            cfg.timeoutIntervalForResource = 600
            cfg.waitsForConnectivity = false
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.urlCache = nil
            let pin: PinDelegate? = line.pinning ? PinDelegate() : nil
            let sess = URLSession(configuration: cfg, delegate: pin, delegateQueue: nil)
            defer { sess.invalidateAndCancel() }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let acc = storedAccountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
               !acc.isEmpty, !acc.contains("*") {
                req.setValue(acc, forHTTPHeaderField: "X-Account")
            }
            req.httpBody = encoded

            // 已吐出的增量标记：用闭包共享的引用盒（主线程内同步读写，不需要锁）。
            let flag = StreamEmitFlag()
            do {
                let (bytes, resp) = try await sess.bytes(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                guard (200..<300).contains(code) else {
                    var text = ""
                    for try await s in bytes.lines { text += s }
                    let raw = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
                    let msg = (raw["msg"] as? String) ?? ""
                    Self.notifyIfAccountStatusBlocked(code)
                    throw APIError.http(code, msg)
                }
                let out = try await consumeChatStream(
                    bytes: bytes, allowTools: allowTools, flag: flag,
                    onContent: onContent, onReasoning: onReasoning)
                clearLineFailed(line.id)
                UserDefaults.standard.set(line.id, forKey: "apiLineId")
                NetState.setOnline(true)
                return out
            } catch {
                if error is CancellationError { throw error }
                if Task.isCancelled { throw error }
                let lineLevel = APIClient.isLineError(error)
                if flag.emitted {
                    // 已经显示半段：不换线重放。网络类错误保留在线状态，由上层标「回复中断」。
                    if lineLevel { NetState.setOnline(true) }
                    throw error
                }
                if !lineLevel { throw error }
                Self.markLineFailed(line.id)
                lastError = error
                continue
            }
        }
        NetState.setOnline(false)
        throw lastError
    }

    /// 主线程内共享的「本轮是否已吐增量」标记。
    private final class StreamEmitFlag {
        var emitted = false
    }

    /// 读取一条 SSE 流（或服务端忽略 stream 时退回的整包 JSON），聚合成一轮结果。
    @MainActor
    private static func consumeChatStream(
        bytes: URLSession.AsyncBytes,
        allowTools: Bool,
        flag: StreamEmitFlag,
        onContent: @escaping (String) -> Void,
        onReasoning: @escaping (String) -> Void
    ) async throws -> StreamRound {
        var out = StreamRound()
        var isSSE: Bool?
        var buffered: [String] = []
        // index → (id, name, arguments)：工具调用按 index 聚合碎片。
        var partialCalls: [Int: (id: String, name: String, args: String)] = [:]

        func absorbToolCalls(_ tcs: [[String: Any]]) {
            for (pos, tc) in tcs.enumerated() {
                let idx = (tc["index"] as? NSNumber)?.intValue ?? pos
                var cur = partialCalls[idx] ?? (id: "", name: "", args: "")
                if let cid = tc["id"] as? String, !cid.isEmpty, cur.id.isEmpty { cur.id = cid }
                if let fn = tc["function"] as? [String: Any] {
                    if let n = fn["name"] as? String, !n.isEmpty {
                        if cur.name.isEmpty { cur.name = n }
                        else if !n.hasPrefix(cur.name) { cur.name += n }
                    }
                    if let a = fn["arguments"] as? String, !a.isEmpty {
                        cur.args += a
                    } else if let objArgs = fn["arguments"], !(objArgs is NSNull), !(objArgs is String),
                              JSONSerialization.isValidJSONObject(objArgs),
                              let ad = try? JSONSerialization.data(withJSONObject: objArgs),
                              let asText = String(data: ad, encoding: .utf8) {
                        cur.args += asText
                    }
                }
                partialCalls[idx] = cur
            }
        }

        for try await rawLine in bytes.lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if isSSE == nil {
                if trimmed.isEmpty { continue }
                if trimmed.hasPrefix("data:") { isSSE = true }
                else if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { isSSE = false }
                else { continue }
            }
            if isSSE == false { buffered.append(rawLine); continue }
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            if payload.isEmpty { continue }
            if payload == "[DONE]" { out.sawDone = true; break }
            guard let data = payload.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            // 业务错误信封（HTTP 200 但 code 非 200/0）
            if let biz = (obj["code"] as? NSNumber)?.intValue, biz != 200, biz != 0, obj["choices"] == nil {
                let msg = (obj["msg"] as? String) ?? ""
                Self.notifyIfAccountStatusBlocked(biz)
                throw APIError.http(biz, msg)
            }
            let d = (obj["data"] as? [String: Any]) ?? obj
            if let st = (d["status"] as? String) ?? (obj["status"] as? String), !st.isEmpty {
                out.status = st
            }
            let choicesOpt = (obj["choices"] as? [[String: Any]]) ?? (d["choices"] as? [[String: Any]])
            guard let first = choicesOpt?.first else { continue }
            let delta = (first["delta"] as? [String: Any])
                ?? (first["message"] as? [String: Any])
                ?? [:]
            // 思考过程（有些兼容实现字段名是 reasoning）
            if let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty {
                out.reasoning += r
                out.emitted = true
                flag.emitted = true
                onReasoning(r)
            }
            if let c = delta["content"] as? String, !c.isEmpty {
                out.content += c
                out.emitted = true
                flag.emitted = true
                onContent(c)
            }
            if allowTools {
                if let tcs = delta["tool_calls"] as? [[String: Any]] {
                    absorbToolCalls(tcs)
                } else if let fc = delta["function_call"] as? [String: Any] {
                    // 老式单工具 function_call 增量，按 index 0 聚合
                    var wrapped: [String: Any] = ["index": 0, "function": fc]
                    if let cid = delta["id"] as? String { wrapped["id"] = cid }
                    absorbToolCalls([wrapped])
                }
            }
            if let fr = first["finish_reason"] as? String, !fr.isEmpty {
                out.finishReason = fr
            }
        }

        // 服务端忽略 stream（或网关回了整包 JSON）：按非流式响应解析后一次性回调。
        if isSSE != true {
            let joined = buffered.joined(separator: "\n")
            guard let data = joined.data(using: .utf8),
                  let rawObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw APIError.decode("返回格式无法识别")
            }
            if let biz = (rawObj["code"] as? NSNumber)?.intValue, biz != 200, biz != 0 {
                let msg = (rawObj["msg"] as? String) ?? ""
                Self.notifyIfAccountStatusBlocked(biz)
                throw APIError.http(biz, msg)
            }
            let d = (rawObj["data"] as? [String: Any]) ?? rawObj
            if let st = (d["status"] as? String) ?? (rawObj["status"] as? String), !st.isEmpty { out.status = st }
            let choicesMsg = (rawObj["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
            let reasoning = (d["reasoning"] as? String) ?? (d["reasoning_content"] as? String)
                ?? (choicesMsg?["reasoning_content"] as? String) ?? ""
            let reply = replyText(d: d, json: rawObj)
            if !reasoning.isEmpty {
                out.reasoning = reasoning
                out.emitted = true
                flag.emitted = true
                onReasoning(reasoning)
            }
            if !reply.isEmpty {
                out.content = reply
                out.emitted = true
                flag.emitted = true
                onContent(reply)
            }
            out.calls = allowTools ? toolCalls(d: d, json: rawObj) : []
            out.finishReason = (d["finish_reason"] as? String) ?? "stop"
            return out
        }

        // 聚合 tool_calls（按 index 顺序），归一化成与 toolCalls() 相同的形状。
        var calls: [[String: Any]] = []
        if allowTools {
            for key in partialCalls.keys.sorted() {
                guard let cur = partialCalls[key] else { continue }
                let name = cur.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if name.isEmpty { continue }
                let trimmedArgs = cur.args.trimmingCharacters(in: .whitespacesAndNewlines)
                let argsText = trimmedArgs.isEmpty ? "{}" : cur.args
                let cid: String
                if cur.id.isEmpty {
                    cid = "call_aevis_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
                } else {
                    cid = cur.id
                }
                calls.append([
                    "id": cid,
                    "type": "function",
                    "function": ["name": name, "arguments": argsText],
                ])
            }
        }
        out.calls = calls
        // 既没有 [DONE] 也没有 finish_reason：连接被中途掐断（半截正文不该当成完整回复落定）。
        if !out.sawDone && out.finishReason == nil {
            throw URLError(.networkConnectionLost)
        }
        return out
    }
}
