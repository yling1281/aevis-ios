import Foundation
import UIKit
import EventKit
import AVFoundation
import UserNotifications

/// build 177：把设置页「AI 工具权限」里早就列出、但之前 AI 根本拿不到的本机工具真正补齐。
///
/// 之前只有健康 / 蓝牙 / 米家 16 个工具（`DeviceToolKit.swift`），
/// 计算器、剪贴板、日历、提醒、本地通知、设备信息、定位、天气这些开关只是摆设。
/// 这里全部走 Apple 官方接口，**只在本机执行**，不经过服务器：
///   · 计算器 / 设备信息：纯本地，无权限；
///   · 剪贴板：UIPasteboard 读写文字；
///   · 日历 / 提醒：EventKit（iOS 17+ 用 requestFullAccessTo…，16 用 requestAccess）；
///   · 本地通知：UNUserNotificationCenter；
///   · 定位：复用 `OneShotLocation`（全 App 唯一一份 CLLocationManager）；
///   · 天气：复用 `EnvContext`（定位 → wttr.in；没授权时按南昌估算并如实说明）；
///   · 朗读：AVSpeechSynthesizer 在本机把文字念出来。
///
/// 开关仍由 `DeviceTools.isEnabled(category)` 统一控制（UserDefaults `aevisAITool_<分类>`）。
enum DeviceToolPack {

    // MARK: - 小工具

    private static func p(_ type: String, _ d: String) -> [String: Any] {
        return ["type": type, "description": d]
    }

    private static func obj(_ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        return ["type": "object", "properties": props, "required": required]
    }

    static func tools() -> [DeviceTool] {
        return calculatorTools() + deviceTools() + clipboardTools() + calendarTools()
            + reminderTools() + notifyTools() + locationTools() + weatherTools() + speakTools()
    }

    // 方法引用作为 async 闭包传入（与 `DeviceTools.tool_mihome_devices` 同样写法）
    static func t_calculator(_ args: [String: Any]) async -> String { await runCalculator(args) }
    static func t_deviceInfo(_ args: [String: Any]) async -> String { await deviceInfo() }
    static func t_clipboardRead(_ args: [String: Any]) async -> String { await clipboardRead() }
    static func t_clipboardWrite(_ args: [String: Any]) async -> String { await clipboardWrite(args) }
    static func t_calendarRead(_ args: [String: Any]) async -> String { await calendarRead(args) }
    static func t_calendarCreate(_ args: [String: Any]) async -> String { await calendarCreate(args) }
    static func t_remindersRead(_ args: [String: Any]) async -> String { await remindersRead(args) }
    static func t_remindersCreate(_ args: [String: Any]) async -> String { await remindersCreate(args) }
    static func t_notifyCreate(_ args: [String: Any]) async -> String { await notifyCreate(args) }
    static func t_locationGet(_ args: [String: Any]) async -> String { await locationGet() }
    static func t_weatherGet(_ args: [String: Any]) async -> String { await weatherGet(args) }
    static func t_speak(_ args: [String: Any]) async -> String { await speak(args) }

    /// 返回 nil 表示「不是我这里管的工具」，交回 `DeviceTools.execute` 原有分发。
    static func run(_ name: String, _ args: [String: Any]) async -> String? {
        switch name {
        case "calculator": return await runCalculator(args)
        case "get_device_info": return await deviceInfo()
        case "get_clipboard": return await clipboardRead()
        case "set_clipboard": return await clipboardWrite(args)
        case "get_calendar_events": return await calendarRead(args)
        case "create_calendar_event": return await calendarCreate(args)
        case "get_reminders": return await remindersRead(args)
        case "create_reminder": return await remindersCreate(args)
        case "schedule_local_notification": return await notifyCreate(args)
        case "get_current_location": return await locationGet()
        case "get_weather": return await weatherGet(args)
        case "speak": return await speak(args)
        default: return nil
        }
    }

    // MARK: - 工具定义

    private static func calculatorTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "calculator",
                title: "计算器",
                description: "在本机精确计算数学表达式并返回结果。支持 + - * / % 乘方 ^ 括号、小数、科学计数法，以及 sqrt/cbrt/abs/floor/ceil/round/exp/ln/log/sin/cos/tan/asin/acos/atan/pow/min/max 等函数和 pi、e 常量；也支持百分号（50% 表示 0.5，10%3 表示取余）。需要算数、算账、换算时优先调用它，不要心算。三角函数默认按角度制（sin(30)=0.5），要弧度制时 angle_unit 传 rad。",
                parameters: obj([
                    "expression": p("string", "要计算的数学表达式，例如 (23.5*3+18)/7、sqrt(144)+2^10、sin(30)+1"),
                    "angle_unit": p("string", "三角函数角度单位：deg（角度制，默认）或 rad（弧度制）"),
                ], required: ["expression"]),
                category: "calculator",
                run: DeviceToolPack.t_calculator
            ),
        ]
    }

    private static func deviceTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "get_device_info",
                title: "设备信息",
                description: "只读获取这台 iPhone 的设备名称、硬件型号、系统版本、电池电量与充电状态、是否低电量模式、设备温度状态、屏幕尺寸。用户问手机型号、系统版本、还剩多少电时调用。",
                parameters: obj(),
                category: "device",
                run: DeviceToolPack.t_deviceInfo
            ),
        ]
    }

    private static func clipboardTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "get_clipboard",
                title: "读取剪贴板",
                description: "读取用户手机剪贴板里当前复制的文字（iOS 会显示粘贴提示）。用户说「看看我剪贴板里有什么」「把我刚复制的内容整理一下」时调用。只拿得到文字，图片/文件拿不到。",
                parameters: obj(),
                category: "clipboard",
                run: DeviceToolPack.t_clipboardRead
            ),
            DeviceTool(
                name: "set_clipboard",
                title: "写入剪贴板",
                description: "把一段文字复制到用户手机的剪贴板（会覆盖原有内容）。用户要求「复制到剪贴板」「帮我复制这段话」时调用。传 text 或 content 均可。",
                parameters: obj([
                    "text": p("string", "要写入剪贴板的文字"),
                ], required: ["text"]),
                category: "clipboard",
                run: DeviceToolPack.t_clipboardWrite
            ),
        ]
    }

    private static func calendarTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "get_calendar_events",
                title: "查询日历",
                description: "读取系统日历里的日程（EventKit，仅本机）。可以查从今天起未来 N 天，也可以查某一天。用户问「明天有什么安排」「这周日程」「12月31日有没有空」时调用。没有权限时会返回说明。",
                parameters: obj([
                    "days": p("integer", "从现在起往后查多少天，默认 7，范围 1–60（只要开始时间在范围内就算）"),
                    "date": p("string", "查某一天时填日期，如 2026-12-31、12月31日、今天、明天、后天、昨天；填了 date 就忽略 days"),
                ]),
                category: "calendarRead",
                run: DeviceToolPack.t_calendarRead
            ),
            DeviceTool(
                name: "create_calendar_event",
                title: "创建日历",
                description: "在系统日历的默认日历里新建一条日程（EventKit，仅本机）。用户说「明天下午3点提醒我开会」「下周三下午2点跟客户吃饭，地点……」「元旦加个全天日程」时调用。时间格式：start 如 2026-12-31 15:00、明天 14:00、明天下午3点、2027-01-01（只给日期且没给结束时间/时长则建成全天日程）；默认持续 1 小时，可用 duration_minutes 指定。创建前把用户说的时间换算成明确日期。",
                parameters: obj([
                    "title": p("string", "日程标题"),
                    "start": p("string", "开始时间，如 2026-12-31 15:00、明天 14:00、明天下午3点、2027-01-01"),
                    "end": p("string", "可选：结束时间，格式同 start"),
                    "duration_minutes": p("number", "可选：持续多少分钟，默认 60"),
                    "location": p("string", "可选：地点"),
                    "notes": p("string", "可选：备注"),
                ], required: ["title", "start"]),
                category: "calendarWrite",
                run: DeviceToolPack.t_calendarCreate
            ),
        ]
    }

    private static func reminderTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "get_reminders",
                title: "查询提醒",
                description: "读取系统提醒事项（EventKit，仅本机）。默认只列未完成的，按到期时间排序；include_completed 为 true 时也列已完成的。用户问「我还有哪些待办」「提醒事项里有什么」时调用。",
                parameters: obj([
                    "include_completed": p("boolean", "是否包含已完成的提醒，默认 false"),
                ]),
                category: "remindersRead",
                run: DeviceToolPack.t_remindersRead
            ),
            DeviceTool(
                name: "create_reminder",
                title: "创建提醒",
                description: "在系统提醒事项的默认列表里新建一条提醒（EventKit，仅本机）。用户说「记一下明天要买菜」「提醒我周五交报告」时调用，或用户明确说「加个提醒」而不是「加个日程」时调用。due 可选，格式如 2026-12-31 09:00、明天 08:30、12月31日；填了具体时刻会加到期闹钟。",
                parameters: obj([
                    "title": p("string", "提醒标题"),
                    "due": p("string", "可选：到期时间，如 2026-12-31 09:00、明天 08:30、12月31日"),
                    "notes": p("string", "可选：备注"),
                    "priority": p("integer", "可选：优先级 0–9，1 最高，5 中，9 最低，0 无"),
                ], required: ["title"]),
                category: "remindersWrite",
                run: DeviceToolPack.t_remindersCreate
            ),
        ]
    }

    private static func notifyTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "schedule_local_notification",
                title: "本地提醒",
                description: "给这台 iPhone 设置一条本地通知（不经过服务器、不收费），用于「10 分钟后提醒我喝水」「3 秒后提醒我」这种一次性铃声/横幅提醒。after_seconds 省略或 0 表示立即发；最大 604800 秒（7 天）。需要系统通知权限。注意这是手机通知，不会发短信、微信或打电话。",
                parameters: obj([
                    "title": p("string", "通知标题，如「喝水提醒」"),
                    "body": p("string", "通知正文，如「起来活动一下吧」"),
                    "after_seconds": p("number", "多少秒后通知；省略或 0 = 立即通知"),
                ], required: ["title"]),
                category: "localNotify",
                run: DeviceToolPack.t_notifyCreate
            ),
        ]
    }

    private static func locationTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "get_current_location",
                title: "当前位置",
                description: "获取这台手机当前所在位置的经纬度（CoreLocation 一次性定位，约百米级，只在本机使用，不上传）。需要定位权限。用户问「我在哪」「我现在的位置」「给我附近的…」时调用；只问天气时优先用 get_weather。",
                parameters: obj(),
                category: "location",
                run: DeviceToolPack.t_locationGet
            ),
        ]
    }

    private static func weatherTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "get_weather",
                title: "天气",
                description: "查询用户当前所在地的实时天气：城市、天气描述、温度（定位 → wttr.in）。用户问「今天天气怎么样」「现在多少度」「要不要带伞」时调用。未授权定位或定位失败时会按南昌估算，返回里会明确标注是估算的，必须如实告诉用户。",
                parameters: obj(),
                category: "weather",
                run: DeviceToolPack.t_weatherGet
            ),
        ]
    }

    private static func speakTools() -> [DeviceTool] {
        return [
            DeviceTool(
                name: "speak",
                title: "朗读",
                description: "用这台 iPhone 的系统语音把一段文字朗读出来（AVSpeechSynthesizer 本机 TTS，离线可用，不产生聊天消息）。用户说「念给我听」「读出来」「朗读一下」时调用。只朗读文字，不会播放音乐或控制其他 App。",
                parameters: obj([
                    "text": p("string", "要朗读的文字（最多 2000 字）"),
                    "language": p("string", "可选：朗读语言，如 zh-CN、en-US；默认 zh-CN"),
                ], required: ["text"]),
                category: "speak",
                run: DeviceToolPack.t_speak
            ),
        ]
    }

    // MARK: - 计算器（本地递归下降解析，不执行任何脚本）

    private struct CalcError: Error {
        let message: String
    }

    private struct CalcParser {
        private let chars: [Character]
        private var pos: Int = 0
        private let radians: Bool

        init(_ raw: String, radians: Bool) {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = s.last, last == "=" || last == "？" || last == "?" {
                s.removeLast()
            }
            s = s.replacingOccurrences(of: "×", with: "*")
                .replacingOccurrences(of: "✕", with: "*")
                .replacingOccurrences(of: "÷", with: "/")
                .replacingOccurrences(of: "−", with: "-")
                .replacingOccurrences(of: "－", with: "-")
                .replacingOccurrences(of: "＋", with: "+")
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: "，", with: ",")
                .replacingOccurrences(of: "．", with: ".")
                .replacingOccurrences(of: "π", with: "pi")
                .replacingOccurrences(of: "“", with: "")
                .replacingOccurrences(of: "”", with: "")
                .replacingOccurrences(of: "\"", with: "")
            self.chars = s.filter { !$0.isWhitespace }
            self.radians = radians
        }

        private var current: Character? {
            return pos < chars.count ? chars[pos] : nil
        }

        mutating func evaluate() throws -> Double {
            let v = try expression()
            if let c = current {
                throw CalcError(message: "在「\(c)」附近无法解析，请检查表达式是否写完整、括号是否配对")
            }
            return v
        }

        private mutating func expression() throws -> Double {
            var v = try term()
            while let c = current {
                if c == "+" { pos += 1; v += try term() }
                else if c == "-" { pos += 1; v -= try term() }
                else { break }
            }
            return v
        }

        private mutating func term() throws -> Double {
            var v = try unary()
            while let c = current {
                if c == "*" {
                    pos += 1
                    v *= try unary()
                } else if c == "/" {
                    pos += 1
                    let d = try unary()
                    if d == 0 { throw CalcError(message: "除数不能为 0") }
                    v /= d
                } else if c == "%" {
                    pos += 1
                    if isPostfixPercentPosition() {
                        v /= 100
                    } else {
                        let d = try unary()
                        if d == 0 { throw CalcError(message: "取余的除数不能为 0") }
                        v = v.truncatingRemainder(dividingBy: d)
                    }
                } else if c.isNumber || c.isLetter || c == "(" || c == "." {
                    // 隐式乘法：2(3+4)、2pi、3sqrt(9)
                    v *= try unary()
                } else {
                    break
                }
            }
            return v
        }

        private func isPostfixPercentPosition() -> Bool {
            guard let c = current else { return true }
            return c == ")" || c == "+" || c == "-" || c == "*" || c == "/" || c == "^" || c == ","
        }

        private mutating func unary() throws -> Double {
            if let c = current {
                if c == "+" { pos += 1; return try unary() }
                if c == "-" { pos += 1; return -(try unary()) }
            }
            return try power()
        }

        private mutating func power() throws -> Double {
            let base = try primary()
            if current == "^" {
                pos += 1
                let e = try unary()
                return pow(base, e)
            }
            return base
        }

        private mutating func primary() throws -> Double {
            guard let c = current else {
                throw CalcError(message: "表达式不完整：末尾还缺一个数")
            }
            if c == "(" {
                pos += 1
                let v = try expression()
                guard current == ")" else { throw CalcError(message: "括号没闭合，缺少「)」") }
                pos += 1
                return v
            }
            if c.isNumber || c == "." {
                return try number()
            }
            if c.isLetter {
                let start = pos
                while let x = current, x.isLetter || x == "_" { pos += 1 }
                let name = String(chars[start..<pos]).lowercased()
                if current == "(" {
                    pos += 1
                    var args: [Double] = []
                    if current == ")" {
                        pos += 1
                    } else {
                        while true {
                            args.append(try expression())
                            if current == "," { pos += 1; continue }
                            if current == ")" { pos += 1; break }
                            throw CalcError(message: "函数 \(name)(…) 的参数括号没闭合")
                        }
                    }
                    return try applyFunction(name, args)
                }
                switch name {
                case "pi": return Double.pi
                case "e": return 2.718281828459045
                case "tau": return Double.pi * 2
                default:
                    throw CalcError(message: "不认识的名称「\(name)」（常量可用 pi、e；函数要带括号，如 sqrt(9)）")
                }
            }
            throw CalcError(message: "无法解析字符「\(c)」")
        }

        private mutating func number() throws -> Double {
            let start = pos
            var sawDot = false
            while let c = current {
                if c.isNumber {
                    pos += 1
                } else if c == "." {
                    if sawDot { break }
                    sawDot = true
                    pos += 1
                } else {
                    break
                }
            }
            // 科学计数法：1.5e3、2E-4
            if let c = current, c == "e" || c == "E" {
                var probe = pos + 1
                if probe < chars.count, chars[probe] == "+" || chars[probe] == "-" { probe += 1 }
                if probe < chars.count, chars[probe].isNumber {
                    pos = probe
                    while let x = current, x.isNumber { pos += 1 }
                }
            }
            let text = String(chars[start..<pos])
            guard let v = Double(text) else {
                throw CalcError(message: "数字「\(text)」写得不对")
            }
            return v
        }

        private func toRad(_ x: Double) -> Double {
            return radians ? x : x * Double.pi / 180
        }

        private func fromRad(_ x: Double) -> Double {
            return radians ? x : x * 180 / Double.pi
        }

        private func applyFunction(_ name: String, _ a: [Double]) throws -> Double {
            func need(_ n: Int) throws {
                if a.count != n {
                    throw CalcError(message: "函数 \(name) 需要 \(n) 个参数，收到 \(a.count) 个")
                }
            }
            switch name {
            case "sqrt": try need(1); return sqrt(a[0])
            case "cbrt": try need(1); return cbrt(a[0])
            case "abs": try need(1); return abs(a[0])
            case "floor": try need(1); return floor(a[0])
            case "ceil": try need(1); return ceil(a[0])
            case "round": try need(1); return a[0].rounded()
            case "exp": try need(1); return exp(a[0])
            case "ln": try need(1); return log(a[0])
            case "log":
                if a.count == 1 { return log10(a[0]) }
                if a.count == 2 { return log(a[0]) / log(a[1]) }
                throw CalcError(message: "log 需要 1 个参数（以 10 为底）或 2 个参数（log(值, 底)）")
            case "sin": try need(1); return sin(toRad(a[0]))
            case "cos": try need(1); return cos(toRad(a[0]))
            case "tan": try need(1); return tan(toRad(a[0]))
            case "asin": try need(1); return fromRad(asin(a[0]))
            case "acos": try need(1); return fromRad(acos(a[0]))
            case "atan": try need(1); return fromRad(atan(a[0]))
            case "pow": try need(2); return pow(a[0], a[1])
            case "min":
                if a.isEmpty { throw CalcError(message: "min 需要至少 1 个参数") }
                return a.min() ?? 0
            case "max":
                if a.isEmpty { throw CalcError(message: "max 需要至少 1 个参数") }
                return a.max() ?? 0
            default:
                throw CalcError(message: "不支持的函数「\(name)」")
            }
        }
    }

    static func formatCalcNumber(_ v: Double) -> String {
        if abs(v) < 1e-12 { return "0" }
        if v == v.rounded() && abs(v) < 1e15 {
            return String(format: "%.0f", v)
        }
        return String(format: "%.12g", v)
    }

    static func runCalculator(_ args: [String: Any]) async -> String {
        let expr = ToolArgs.string(args, "expression")
        guard !expr.isEmpty else { return "缺少要计算的表达式（expression）。" }
        let unit = ToolArgs.string(args, "angle_unit").lowercased()
        let radians = unit == "rad" || unit == "radian" || unit == "radians" || unit == "弧度"
        var parser = CalcParser(expr, radians: radians)
        do {
            let v = try parser.evaluate()
            if v.isNaN || v.isInfinite {
                return "表达式「\(expr)」的结果在数学上没有定义（例如对负数开平方、对非正数取对数）。"
            }
            return "\(expr) = \(formatCalcNumber(v))"
        } catch let e as CalcError {
            return "计算失败：\(e.message)。表达式：\(expr)"
        } catch {
            return "计算失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 设备信息

    private static func machineName() -> String {
        var info = utsname()
        _ = uname(&info)
        return withUnsafeBytes(of: &info.machine) { buf -> String in
            let bytes = buf.bindMemory(to: CChar.self)
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[0..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    static func deviceInfo() async -> String {
        let lines: [String] = await MainActor.run {
            let d = UIDevice.current
            d.isBatteryMonitoringEnabled = true
            let level = d.batteryLevel
            var battery = "未知"
            if level >= 0 {
                let pct = Int((level * 100).rounded())
                let state: String
                switch d.batteryState {
                case .charging: state = "充电中"
                case .full: state = "已充满"
                case .unplugged: state = "使用电池中"
                default: state = "状态未知"
                }
                battery = "\(pct)%（\(state)）"
            }
            let pi = ProcessInfo.processInfo
            let thermal: String
            switch pi.thermalState {
            case .nominal: thermal = "正常"
            case .fair: thermal = "略热"
            case .serious: thermal = "偏热，系统可能降频"
            case .critical: thermal = "过热，需要降温"
            @unknown default: thermal = "未知"
            }
            let screen = UIScreen.main
            let hw = machineName()
            var out: [String] = []
            out.append("设备名称：\(d.name)")
            out.append("型号：\(d.model)（硬件标识 \(hw)）")
            out.append("系统：\(d.systemName) \(d.systemVersion)")
            out.append("电量：\(battery)")
            out.append("低电量模式：\(pi.isLowPowerModeEnabled ? "已开启" : "未开启")")
            out.append("设备温度状态：\(thermal)")
            out.append("屏幕：\(Int(screen.bounds.width))×\(Int(screen.bounds.height)) pt，@\(Int(screen.scale))x")
            return out
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 剪贴板

    static func clipboardRead() async -> String {
        let text: String = await MainActor.run {
            return UIPasteboard.general.string ?? ""
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "当前剪贴板里没有文字（可能是空的，或者复制的是图片 / 文件，本工具只能读文字）。"
        }
        let limit = 4000
        if trimmed.count > limit {
            return "剪贴板文字（共 \(trimmed.count) 字，以下是前 \(limit) 字）：\n\(String(trimmed.prefix(limit)))\n…（后面还有 \(trimmed.count - limit) 字未显示）"
        }
        return "剪贴板文字（\(trimmed.count) 字）：\n\(trimmed)"
    }

    static func clipboardWrite(_ args: [String: Any]) async -> String {
        let text = ToolArgs.string(args, "text")
        guard !text.isEmpty else { return "没有要写入剪贴板的文字（text 为空）。" }
        await MainActor.run {
            UIPasteboard.general.string = text
        }
        return "已把这 \(text.count) 字的文本复制到剪贴板。"
    }

    // MARK: - 日期时间解析（日历 / 提醒共用）

    private static let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    static func fmtDateTime(_ d: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: d)
    }

    /// 解析「2026-12-31 / 12月31日 / 今天 / 明天 / 后天 / 昨天 / 下周三 / 周五」→ 当天 00:00。
    static func parseDay(_ raw: String) -> Date? {
        let cal = Calendar.current
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        let today = cal.startOfDay(for: Date())
        switch t {
        case "今天", "今日", "今晚", "today": return today
        case "明天", "明日", "tomorrow": return cal.date(byAdding: .day, value: 1, to: today)
        case "后天": return cal.date(byAdding: .day, value: 2, to: today)
        case "大后天": return cal.date(byAdding: .day, value: 3, to: today)
        case "昨天", "昨日", "yesterday": return cal.date(byAdding: .day, value: -1, to: today)
        default: break
        }
        // 周几：默认指本周/接下来的那一天
        var weekTarget: Int?
        var nextWeek = false
        var token = t
        var extraWeeks = 0
        if token.hasPrefix("下下周") {
            if let w = weekdayIndex(String(token.dropFirst(3))) { weekTarget = w; nextWeek = true; extraWeeks = 7 }
            token = ""
        } else if token.hasPrefix("下周") || token.hasPrefix("下星期") || token.hasPrefix("下礼拜") {
            let rest = token.replacingOccurrences(of: "下周", with: "").replacingOccurrences(of: "下星期", with: "").replacingOccurrences(of: "下礼拜", with: "")
            if let w = weekdayIndex(rest) { weekTarget = w; nextWeek = true }
        } else if token.hasPrefix("这周") || token.hasPrefix("本周") || token.hasPrefix("这星期") || token.hasPrefix("本星期") || token.hasPrefix("星期") || token.hasPrefix("礼拜") || token.hasPrefix("周") {
            var rest = token
            for k in ["这周", "本周", "这星期", "本周星期", "本星期", "星期", "礼拜", "周"] {
                if rest.hasPrefix(k) { rest = String(rest.dropFirst(k.count)); break }
            }
            if let w = weekdayIndex(rest) { weekTarget = w }
        }
        if let target = weekTarget {
            // Calendar weekday: 1 = 周日 … 7 = 周六
            let calWeekday = (target == 0 ? 1 : target + 1)
            let cur = cal.component(.weekday, from: today)
            let firstWeekday = cal.firstWeekday
            // 计算本周（以 firstWeekday 开始）中目标星期的偏移
            let daysFromStart = (calWeekday - firstWeekday + 7) % 7
            let todayFromStart = (cur - firstWeekday + 7) % 7
            var offset = daysFromStart - todayFromStart
            if nextWeek { offset += 7 + extraWeeks }
            else if offset < 0 { offset += 7 } // 本周已过 → 指下周
            return cal.date(byAdding: .day, value: offset, to: today)
        }
        let year = cal.component(.year, from: today)
        for f in ["yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd", "yyyy年M月d日", "yyyy年MM月dd日"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone.current
            df.dateFormat = f
            df.isLenient = false
            if let d = df.date(from: t) { return cal.startOfDay(for: d) }
        }
        for f in ["MM-dd", "MM/dd", "M月d日", "M月dd日"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone.current
            df.dateFormat = f
            df.isLenient = false
            if let d = df.date(from: t) {
                var c = cal.dateComponents([.month, .day], from: d)
                c.year = year
                if let r = cal.date(from: c) { return cal.startOfDay(for: r) }
            }
        }
        return nil
    }

    /// "一/二/…/日/天" → 0=周日 … 6=周六
    private static func weekdayIndex(_ s: String) -> Int? {
        let map: [String: Int] = ["日": 0, "天": 0, "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6]
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let v = map[t] { return v }
        if t == "1" { return 1 }
        return nil
    }

    /// 解析「15:30 / 下午3点 / 晚上8点半 / 9点15分 / 中午12点」→ (时, 分)。
    static func parseClock(_ raw: String) -> (Int, Int)? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        var pm = false
        var noon = false
        var stripped = true
        while stripped {
            stripped = false
            for k in ["下午", "晚上", "傍晚", "今晚", "夜里"] where t.hasPrefix(k) {
                pm = true
                t.removeFirst(k.count)
                stripped = true
            }
            for k in ["上午", "早上", "早晨", "凌晨", "今早", "明早"] where t.hasPrefix(k) {
                t.removeFirst(k.count)
                stripped = true
            }
            if t.hasPrefix("中午") {
                t.removeFirst(2)
                noon = true
                stripped = true
            }
        }
        t = t.trimmingCharacters(in: .whitespaces)
        t = t.replacingOccurrences(of: "：", with: ":")
        if t.hasSuffix("钟") { t.removeLast() }
        if t.hasSuffix("整") { t.removeLast() }
        var h = 0
        var m = 0
        if let colon = t.firstIndex(of: ":") {
            guard let hh = Int(t[..<colon]) else { return nil }
            h = hh
            let rest = t[t.index(after: colon)...]
            let digits = rest.prefix { $0.isNumber }
            guard !digits.isEmpty, let mm = Int(digits) else { return nil }
            m = mm
        } else if let dian = t.firstIndex(of: "点") {
            guard let hh = Int(t[..<dian]) else { return nil }
            h = hh
            let rest = t[t.index(after: dian)...]
            if rest.hasPrefix("半") {
                m = 30
            } else {
                let digits = rest.prefix { $0.isNumber }
                m = Int(digits) ?? 0
            }
        } else if t.hasSuffix("时") {
            let digits = t.prefix { $0.isNumber }
            guard let hh = Int(digits) else { return nil }
            h = hh
        } else {
            return nil
        }
        if (pm || noon) && h < 12 { h += 12 }
        guard h >= 0, h <= 23, m >= 0, m <= 59 else { return nil }
        return (h, m)
    }

    /// 返回 (日期, 是否包含具体时刻)。只给日期时返回当天 00:00 且 hasTime = false。
    static func parseDateTime(_ raw: String) -> (Date, Bool)? {
        let cal = Calendar.current
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        let markers: Set<String> = ["下午", "上午", "晚上", "早上", "早晨", "中午", "凌晨", "傍晚", "今晚", "今早", "明早", "夜里"]

        func combine(_ day: Date, _ h: Int, _ m: Int) -> Date {
            return cal.date(bySettingHour: h, minute: m, second: 0, of: day) ?? day
        }

        // 1) ISO：2026-12-31T15:30(:00)
        if let i = t.firstIndex(of: "T") {
            let dPart = String(t[..<i])
            var tmPart = String(t[t.index(after: i)...])
            if tmPart.hasSuffix("Z") { tmPart.removeLast() }
            let hm = tmPart.split(separator: ":")
            if hm.count >= 2, let h = Int(hm[0]), let m = Int(hm[1]), let day = parseDay(dPart) {
                return (combine(day, h, m), true)
            }
        }
        // 2) 「日期 时刻」或「日期 修饰词 时刻」
        let parts = t.split(separator: " ", maxSplits: 3).map(String.init)
        if parts.count >= 2 {
            var timeStr = parts.last ?? ""
            var dateStr = parts.dropLast().joined(separator: " ")
            if parts.count == 3 && markers.contains(parts[1]) {
                timeStr = parts[1] + parts[2]
                dateStr = parts[0]
            }
            if !dateStr.isEmpty, let (h, m) = parseClock(timeStr), let day = parseDay(dateStr) {
                return (combine(day, h, m), true)
            }
        }
        // 3) 连写：「明天下午3点」「今天15:30」「后天上午9点」
        for word in ["大后天", "今天", "明天", "后天", "昨天"] where t.hasPrefix(word) {
            let rest = String(t.dropFirst(word.count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty, let day = parseDay(word), let (h, m) = parseClock(rest) {
                return (combine(day, h, m), true)
            }
        }
        // 4) 只有日期
        if let day = parseDay(t) { return (day, false) }
        return nil
    }

    // MARK: - 日历（EventKit）

    private static func eventAuthorized(request: Bool) async -> Bool {
        let store = EKEventStore()
        let st = EKEventStore.authorizationStatus(for: .event)
        if #available(iOS 17.0, *) {
            switch st {
            case .authorized, .fullAccess: return true
            case .writeOnly: return false
            case .denied, .restricted: return false
            case .notDetermined:
                guard request else { return false }
                return (try? await store.requestFullAccessToEvents()) ?? false
            default: return false
            }
        } else {
            switch st {
            case .authorized: return true
            case .denied, .restricted: return false
            case .notDetermined:
                guard request else { return false }
                return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                    store.requestAccess(to: .event) { ok, _ in c.resume(returning: ok) }
                }
            default: return false
            }
        }
    }

    static func calendarRead(_ args: [String: Any]) async -> String {
        let cal = Calendar.current
        let now = Date()
        let dateStr = ToolArgs.string(args, "date")
        var start: Date
        var end: Date
        if !dateStr.isEmpty {
            guard let day = parseDay(dateStr) else {
                return "看不懂日期「\(dateStr)」。请用 2026-12-31、12月31日、今天、明天、后天、下周三 这样的写法。"
            }
            start = cal.startOfDay(for: day)
            // 「今天」从此刻开始往后看；其它日期看整天
            if dateStr == "今天" || dateStr == "今日" { start = now }
            end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: day)) ?? start.addingTimeInterval(86400)
        } else {
            let days = max(1, min(60, ToolArgs.int(args, "days") ?? 7))
            start = now
            end = cal.date(byAdding: .day, value: days, to: now) ?? now.addingTimeInterval(Double(days) * 86400)
        }
        let ok = await eventAuthorized(request: true)
        guard ok else {
            return "还没有日历权限（或只拿到了写入权限），读不到日程。请告诉用户：到 Aevis「设置 → AI 工具权限 → 查询日历」打开开关并允许访问日历；若之前拒绝过，需要去系统设置 → Aevis → 日历 里改成完全访问。"
        }
        let store = EKEventStore()
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: pred).sorted { ($0.startDate ?? now) < ($1.startDate ?? now) }
        if events.isEmpty {
            return "\(fmtDateTime(start)) 到 \(fmtDateTime(end)) 之间没有日程。"
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.timeZone = TimeZone.current
        df.dateFormat = "MM月dd日 EEE HH:mm"
        var lines: [String] = ["在 \(fmtDateTime(start)) ~ \(fmtDateTime(end)) 之间共 \(events.count) 条日程："]
        for (i, ev) in events.prefix(40).enumerated() {
            let s = ev.startDate ?? start
            let e = ev.endDate ?? s
            var line = "\(i + 1). \(ev.title ?? "（无标题）")｜\(df.string(from: s))–\(df.string(from: e))"
            if ev.isAllDay { line += "｜全天" }
            if let l = ev.location, !l.isEmpty { line += "｜地点：\(l)" }
            if let c = ev.calendar?.title, !c.isEmpty { line += "｜日历：\(c)" }
            lines.append(line)
        }
        if events.count > 40 { lines.append("…还有 \(events.count - 40) 条未列出") }
        return lines.joined(separator: "\n")
    }

    static func calendarCreate(_ args: [String: Any]) async -> String {
        let title = ToolArgs.string(args, "title")
        guard !title.isEmpty else { return "缺少日程标题（title）。" }
        let startRaw = ToolArgs.string(args, "start")
        let dateRaw = ToolArgs.string(args, "date")
        let timeRaw = ToolArgs.string(args, "time")
        var refRaw = startRaw
        if refRaw.isEmpty && !dateRaw.isEmpty {
            refRaw = dateRaw + (timeRaw.isEmpty ? "" : " " + timeRaw)
        }
        guard let (startDate, hasTime) = parseDateTime(refRaw) else {
            return "看不懂开始时间「\(refRaw)」。请用如「2026-12-31 15:00」「明天 14:00」「明天下午3点」「2027-01-01」这样的格式。"
        }
        let cal = Calendar.current
        let durArg = ToolArgs.double(args, "duration_minutes")
        let endRaw = ToolArgs.string(args, "end")
        var st = startDate
        var en: Date
        var allDay = false
        if let dur = durArg, dur > 0 {
            if !hasTime { st = cal.date(bySettingHour: 9, minute: 0, second: 0, of: startDate) ?? startDate }
            en = st.addingTimeInterval(min(dur, 24 * 60) * 60)
        } else if !endRaw.isEmpty {
            guard let (e, eHasTime) = parseDateTime(endRaw) else {
                return "看不懂结束时间「\(endRaw)」。格式同开始时间。"
            }
            if !hasTime && !eHasTime {
                allDay = true
                en = e
            } else if !hasTime {
                st = cal.date(bySettingHour: 9, minute: 0, second: 0, of: startDate) ?? startDate
                en = e
            } else if !eHasTime {
                en = cal.date(bySettingHour: 23, minute: 59, second: 0, of: e) ?? e
            } else {
                en = e
            }
        } else if !hasTime {
            allDay = true
            en = cal.date(byAdding: .day, value: 1, to: st) ?? st.addingTimeInterval(86400)
        } else {
            en = st.addingTimeInterval(3600)
        }
        if en <= st { return "结束时间必须晚于开始时间（开始 \(fmtDateTime(st))，结束 \(fmtDateTime(en))）。" }
        let ok = await eventAuthorized(request: true)
        guard ok else {
            return "还没有日历权限，写不进日程。请告诉用户：到 Aevis「设置 → AI 工具权限 → 创建日历」打开开关并允许访问日历；若之前拒绝过，需要去系统设置 → Aevis → 日历 里允许。"
        }
        let store = EKEventStore()
        guard let calendar = store.defaultCalendarForNewEvents else {
            return "系统里没有可写入的默认日历，请用户先在系统「日历」里添加一个日历账户。"
        }
        let ev = EKEvent(eventStore: store)
        ev.calendar = calendar
        ev.title = title
        ev.startDate = st
        ev.endDate = en
        ev.isAllDay = allDay
        let loc = ToolArgs.string(args, "location")
        if !loc.isEmpty { ev.location = loc }
        if let notes = args["notes"] as? String, !notes.isEmpty { ev.notes = notes }
        do {
            try store.save(ev, span: .thisEvent, commit: true)
            let when = allDay
                ? "\(fmtDateTime(st)) 全天（至 \(fmtDateTime(en))）"
                : "\(fmtDateTime(st)) – \(fmtDateTime(en))"
            return "已创建日程：「\(title)」，时间 \(when)，写入系统日历「\(calendar.title ?? "默认日历")」。"
        } catch {
            return "创建日程失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 提醒事项（EventKit）

    private static func reminderAuthorized(request: Bool) async -> Bool {
        let store = EKEventStore()
        let st = EKEventStore.authorizationStatus(for: .reminder)
        if #available(iOS 17.0, *) {
            switch st {
            case .authorized, .fullAccess: return true
            case .writeOnly: return false
            case .denied, .restricted: return false
            case .notDetermined:
                guard request else { return false }
                return (try? await store.requestFullAccessToReminders()) ?? false
            default: return false
            }
        } else {
            switch st {
            case .authorized: return true
            case .denied, .restricted: return false
            case .notDetermined:
                guard request else { return false }
                return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                    store.requestAccess(to: .reminder) { ok, _ in c.resume(returning: ok) }
                }
            default: return false
            }
        }
    }

    static func remindersRead(_ args: [String: Any]) async -> String {
        let includeCompleted = ToolArgs.bool(args, "include_completed") ?? false
        let ok = await reminderAuthorized(request: true)
        guard ok else {
            return "还没有提醒事项权限，读不到提醒。请告诉用户：到 Aevis「设置 → AI 工具权限 → 查询提醒」打开开关并允许访问提醒事项；若之前拒绝过，需要去系统设置 → Aevis → 提醒事项 里允许。"
        }
        let store = EKEventStore()
        let pred: NSPredicate
        if includeCompleted {
            pred = store.predicateForReminders(in: nil)
        } else {
            pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        }
        let raw: [EKReminder] = await withCheckedContinuation { (c: CheckedContinuation<[EKReminder], Never>) in
            store.fetchReminders(matching: pred) { list in
                c.resume(returning: list ?? [])
            }
        }
        let cal = Calendar.current
        func dueOf(_ r: EKReminder) -> Date? {
            guard let comps = r.dueDateComponents else { return nil }
            return cal.date(from: comps)
        }
        let list = raw.sorted { a, b in
            let da = dueOf(a)
            let db = dueOf(b)
            if let da = da, let db = db { return da < db }
            if da != nil { return true }
            if db != nil { return false }
            return (a.title ?? "") < (b.title ?? "")
        }
        if list.isEmpty {
            return includeCompleted ? "提醒事项里没有任何提醒。" : "提醒事项里没有未完成的提醒。"
        }
        var lines: [String] = ["共 \(list.count) 条提醒" + (includeCompleted ? "（含已完成）：" : "（未完成）：")]
        for (i, r) in list.prefix(50).enumerated() {
            let t = (r.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var line = "\(i + 1). \(t.isEmpty ? "（无标题）" : t)"
            if r.isCompleted { line += "｜已完成" }
            if let d = dueOf(r) {
                let hasTime = r.dueDateComponents?.hour != nil
                line += hasTime ? "｜到期 \(fmtDateTime(d))" : "｜到期 \(fmtDateOnly(d))"
            }
            if r.priority > 0 {
                let p: String
                switch r.priority { case 1...4: p = "高"; case 5: p = "中"; default: p = "低" }
                line += "｜优先级：\(p)"
            }
            if let l = r.calendar?.title, !l.isEmpty { line += "｜列表：\(l)" }
            if let n = r.notes, !n.isEmpty {
                let flat = n.replacingOccurrences(of: "\n", with: " ")
                line += "｜备注：\(flat.count > 80 ? String(flat.prefix(80)) + "…" : flat)"
            }
            lines.append(line)
        }
        if list.count > 50 { lines.append("…还有 \(list.count - 50) 条未列出") }
        return lines.joined(separator: "\n")
    }

    private static func fmtDateOnly(_ d: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: d)
    }

    static func remindersCreate(_ args: [String: Any]) async -> String {
        let title = ToolArgs.string(args, "title")
        guard !title.isEmpty else { return "缺少提醒标题（title）。" }
        let dueRaw = ToolArgs.string(args, "due")
        var dueDate: Date?
        var dueHasTime = false
        if !dueRaw.isEmpty {
            guard let (d, ht) = parseDateTime(dueRaw) else {
                return "看不懂提醒时间「\(dueRaw)」。请用如「2026-12-31 09:00」「明天 08:30」「12月31日」这样的格式。"
            }
            dueDate = d
            dueHasTime = ht
        }
        let ok = await reminderAuthorized(request: true)
        guard ok else {
            return "还没有提醒事项权限，写不进提醒。请告诉用户：到 Aevis「设置 → AI 工具权限 → 创建提醒」打开开关并允许访问提醒事项；若之前拒绝过，需要去系统设置 → Aevis → 提醒事项 里允许。"
        }
        let store = EKEventStore()
        guard let list = store.defaultCalendarForNewReminders() else {
            return "系统里没有可写入的默认提醒列表，请用户先在系统「提醒事项」里添加一个列表。"
        }
        let r = EKReminder(eventStore: store)
        r.calendar = list
        r.title = title
        if let notes = args["notes"] as? String, !notes.isEmpty { r.notes = notes }
        if let d = dueDate {
            let cal = Calendar.current
            if dueHasTime {
                r.dueDateComponents = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
                r.addAlarm(EKAlarm(absoluteDate: d))
            } else {
                r.dueDateComponents = cal.dateComponents([.year, .month, .day], from: d)
            }
        }
        if let p = ToolArgs.int(args, "priority") { r.priority = max(0, min(9, p)) }
        do {
            try store.save(r, commit: true)
            var when = ""
            if let d = dueDate { when = "，到期 " + (dueHasTime ? fmtDateTime(d) : fmtDateOnly(d)) }
            return "已创建提醒：「\(title)」\(when)，写入列表「\(list.title ?? "默认列表")」。到点由系统提醒事项通知（需允许提醒事项发通知）。"
        } catch {
            return "创建提醒失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 本地通知

    static func notifyCreate(_ args: [String: Any]) async -> String {
        let title = ToolArgs.string(args, "title")
        let body = (args["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty || !body.isEmpty else {
            return "缺少通知内容（title 或 body 至少给一个）。"
        }
        let seconds = ToolArgs.double(args, "after_seconds") ?? 0
        if seconds > 7 * 24 * 3600 {
            return "本地通知最多只能提前 7 天（604800 秒）设置；更远的日期请用 create_calendar_event 或 create_reminder。"
        }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var granted = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral
        if !granted && settings.authorizationStatus == .notDetermined {
            granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
        guard granted else {
            return "通知权限未开启，设置不了本地通知。请告诉用户：到 Aevis「设置 → AI 工具权限 → 本地提醒」打开开关，或到系统设置 → 通知 → Aevis 允许通知。"
        }
        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? "Aevis 提醒" : String(title.prefix(120))
        content.body = String(String(body.isEmpty ? title : body).prefix(600))
        content.sound = .default
        var trigger: UNNotificationTrigger?
        var when = "立即"
        if seconds >= 1 {
            let delay = min(seconds, 7 * 24 * 3600)
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            if delay >= 3600 {
                when = "\(String(format: "%.1f", delay / 3600)) 小时后"
            } else if delay >= 60 {
                when = "\(Int((delay / 60).rounded(.up))) 分钟后"
            } else {
                when = "\(Int(delay.rounded(.up))) 秒后"
            }
        }
        let req = UNNotificationRequest(identifier: "aevis.ai.\(UUID().uuidString)", content: content, trigger: trigger)
        do {
            try await center.add(req)
            return "已设置本地通知：\(when)提醒「\(title.isEmpty ? body : title)」。到时间由系统弹通知（不需要 App 开着）。"
        } catch {
            return "设置本地通知失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 定位 / 天气

    static func locationGet() async -> String {
        let coord = await OneShotLocation.shared.currentCoordinate(timeout: 10, allowPrompt: true)
        guard let c = coord else {
            return "没能拿到当前位置：可能定位权限未开启 / 被拒绝，或定位超时。请告诉用户检查 Aevis 的定位权限（设置 → AI 工具权限 → 当前位置，以及系统设置 → 隐私与安全性 → 定位服务）。"
        }
        let lat = (c.latitude * 10000).rounded() / 10000
        let lon = (c.longitude * 10000).rounded() / 10000
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "当前位置：纬度 \(lat)，经度 \(lon)（约百米级精度，仅本次在本机使用，不上传服务器）。\n定位时间：\(df.string(from: Date()))。\n如果用户想知道具体是哪个城市或附近地点，可以结合经纬度与常识回答，但不要编造精确街道地址。"
    }

    static func weatherGet(_ args: [String: Any]) async -> String {
        let snap = await EnvContext.shared.snapshot(maxWait: 6, force: true, allowPrompt: true)
        guard let s = snap else {
            return "暂时拿不到天气：定位和 wttr.in 天气服务都没有返回结果，请稍后再试，不要编造天气。"
        }
        let city = s.city.isEmpty ? "未知城市" : s.city
        var out = "\(city)当前天气：\(s.desc)，\(s.tempC)℃。"
        if s.locationAuthorized && !s.approximate && s.lat != nil && s.lon != nil {
            out += "\n数据来源：本机定位后的经纬度查询 wttr.in 实时天气。"
        } else {
            out += "\n注意：定位未授权或暂时失败，城市与天气是按「南昌」估算 / 兜底的，不一定是你所在地的天气，回答时请如实说明是估算值。"
        }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        out += "\n数据时间：\(df.string(from: s.at))（缓存 10 分钟内有效）"
        return out
    }

    // MARK: - 朗读（本机 AVSpeechSynthesizer）

    @MainActor
    private enum SpeechBox {
        static let synth = AVSpeechSynthesizer()
    }

    static func speak(_ args: [String: Any]) async -> String {
        let raw = ToolArgs.string(args, "text")
        guard !raw.isEmpty else { return "没有要朗读的文字（text 为空）。" }
        let text = String(raw.prefix(2000))
        let lang = ToolArgs.string(args, "language")
        let useLang = lang.isEmpty ? "zh-CN" : lang
        return await MainActor.run { () -> String in
            let synth = SpeechBox.synth
            if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
            let u = AVSpeechUtterance(string: text)
            let voice = AVSpeechSynthesisVoice(language: useLang)
            u.voice = voice
            u.rate = AVSpeechUtteranceDefaultSpeechRate
            synth.speak(u)
            return "已开始用本机系统语音朗读 \(text.count) 字（语言 \(useLang)\(voice == nil ? "，设备上没有这个语言的语音包，使用系统默认语音" : "")）。只在这台手机上播放，不会出现在聊天记录里。"
        }
    }
}
