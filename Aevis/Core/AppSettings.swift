import CoreImage
import Foundation
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// 一次模型调用的完整参数快照。传值而不是传对象，避免跨线程访问设置。
struct LLMConfig {
    var baseURL: String
    var apiKey: String
    var model: String
    /// 推理预算。不支持的接口会自动降级重试。
    ///
    /// ⚠️ 默认 **`.medium`**（2026-10-05 起）：让ta「先想再答」是这次改版的
    ///    核心 —— 关闭时ta回得最快但最容易张口就来。不支持的接口会自动降级。
    var reasoning: ReasoningBudget = .medium
    /// 每次带多少条历史。
    var contextLimit: Int = 25
}

/// 语音从哪儿来。
enum TTSMode: String, Codable, CaseIterable, Identifiable {
    case system
    case remote

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "系统音色"
        case .remote: return "外部 API"
        }
    }
}

/// 一次语音合成的完整参数快照。
struct TTSConfig {
    var mode: TTSMode
    var baseURL: String
    var apiKey: String
    var model: String
    var voice: String
    /// 0.5 为正常语速；外接 API 时会映射成它的 speed 参数。
    var rate: Double
}

/// 聊天背景。默认纯白，但用户可以换成光晕、纯色、纸感或自己的图。
enum BackgroundStyle: String, Codable, CaseIterable, Identifiable {
    case white
    case aurora
    case plain
    case paper
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .white: return "纯白"
        case .aurora: return "光晕"
        case .plain: return "纯色"
        case .paper: return "纸感"
        case .custom: return "我的图片"
        }
    }
}

/// 聊天主题。微信风是默认；iMessage 风把气泡、表情面板都换成 iMessage 的样子。
enum ChatTheme: String, CaseIterable, Codable, Identifiable {
    case wechat
    case imessage

    var id: String { rawValue }

    var label: String {
        switch self {
        case .wechat: return "微信风"
        case .imessage: return "iMessage 风"
        }
    }
}

/// 表情发送频率 —— 只决定写进系统提示词的那句「怎么发表情」，不碰渲染逻辑。
enum EmojiFrequency: String, CaseIterable, Codable {
    case rarely
    case moderate
    case always

    var label: String {
        switch self {
        case .rarely: return "少发"
        case .moderate: return "适量"
        case .always: return "每句都带"
        }
    }
}

/// iMessage 风的配色。集中在这一个地方，想改色不用到处翻。
enum ImessagePalette {
    /// iMessage「我」这一侧的气泡蓝。
    static let blue = Color(red: 10/255, green: 132/255, blue: 255/255)
    /// iMessage「ta」那一侧的浅灰底。用 .primary 的半透明，深浅色都稳。
    static let incoming = Color.primary.opacity(0.10)
}

/// 内置的 API 供应商预设。
/// **用户明确要求「API 你要提前加好」** —— 所以不许让他手填 URL。
/// 预设只是省事：地址和模型名都还能改，改完就当自定义。
enum ProviderPreset: String, CaseIterable, Identifiable {
    case deepseek
    case openai
    case gemini
    case doubao
    case qwen
    case kimi
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .openai: return "ChatGPT"
        case .gemini: return "Google AI"
        case .doubao: return "豆包"
        case .qwen: return "千问"
        case .kimi: return "Kimi"
        case .custom: return "自定义"
        }
    }

    /// 都是 OpenAI 兼容的地址（这样一套调用逻辑能通吃）。
    var baseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com/v1"
        case .openai: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .doubao: return "https://ark.cn-beijing.volces.com/api/v3"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .kimi: return "https://api.moonshot.cn/v1"
        case .custom: return ""
        }
    }

    var defaultModel: String {
        switch self {
        // 🔴 2026-10-07 修：原来这里是 `deepseek-chat` —— **那是个已经死掉的模型名**。
        //
        //    DeepSeek 官方「更新日志」原文（api-docs.deepseek.com/zh-cn/updates/）：
        //      「旧有的 API 接口的两个模型名 deepseek-chat 与 deepseek-reasoner
        //        将于三个月后（2026-07-24）停止使用。」
        //    2026-04-24 起新模型名是 `deepseek-v4-pro` / `deepseek-v4-flash`
        //    （**base_url 不变**，只换 model 参数）。
        //
        //    ⇒ 拿今天（2026-10-07）去调 `deepseek-chat`，**每次都是 400**。
        //      而 400 在老代码里会触发"卸工具"降级 ⇒ ta 连手都没了，
        //      表现就是用户说的「APP 意识不到自己有能力」。
        //
        //    ⚠️ 官方给的迁移目标是 **V4-Flash**，而且**价格完全一样**
        //       （两个旧别名当年就是指到 V4-Flash 的）。千万别顺手迁到 `v4-pro`：
        //       那是贵约 3 倍的另一个档，不是迁移目标。
        case .deepseek: return "deepseek-v4-flash"
        case .openai: return "gpt-4o-mini"
        case .gemini: return "gemini-2.0-flash"
        case .doubao: return ""
        case .qwen: return "qwen-plus"
        case .kimi: return "moonshot-v1-8k"
        case .custom: return ""
        }
    }

    /// 拿 Key 的地方，直接写给用户看。
    var keyHint: String {
        switch self {
        case .deepseek: return "platform.deepseek.com"
        case .openai: return "platform.openai.com"
        case .gemini: return "aistudio.google.com"
        case .doubao: return "火山方舟控制台（注意要填接入点 ID 当模型名）"
        case .qwen: return "阿里云百炼控制台"
        case .kimi: return "platform.moonshot.cn"
        case .custom: return "你自己的中转站或自建服务"
        }
    }
}

/// 推理预算。很多模型支持「想多久」这个档位，用户要能自己定。
enum ReasoningBudget: String, CaseIterable, Identifiable {
    case off
    case low
    case medium
    case high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "关闭"
        case .low: return "LOW"
        case .medium: return "MEDIUM"
        case .high: return "HIGH"
        }
    }

    // ⚠️ 这里原来有个 `var parameter: String? { self == .off ? nil : rawValue }`，
    //    2026-10-07 **删掉了** —— 它直接把 `low`/`medium`/`high` 原样发给接口，
    //    而 DeepSeek V4 只认 `high`/`max`，于是 `.low`/`.medium` 每次都被 400 打回。
    //    取值翻译现在统一在 `LLMService.effortValue(_:baseURL:)` 里按供应商做，
    //    **别再在这个枚举上加"直接发 rawValue"的访问器** —— 那就是把同一个 bug 又种一遍。
    //    （`rawValue` 本身仍在用：存档、`ReasoningBudget(rawValue:)` 回读、UI 选中态。）

    var explanation: String {
        switch self {
        case .off: return "不额外思考，回得最快，适合闲聊"
        case .low: return "稍微想一下，速度快"
        case .medium: return "平衡"
        case .high: return "想得最久，适合复杂问题，也更慢更贵"
        }
    }
}

/// 一个搜索源。用 `{q}` 占位关键词。
struct SearchSource: Codable, Identifiable, Hashable {
    var name: String
    var template: String

    var id: String { name }

    func url(for keyword: String) -> URL? {
        let encoded = keyword.addingPercentEncoding(
            withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        ) ?? keyword
        return URL(string: template.replacingOccurrences(of: "{q}", with: encoded))
    }

    /// 内置几个。**必应是默认**（用户明确要求）。
    static let builtIn: [SearchSource] = [
        SearchSource(name: "必应", template: "https://www.bing.com/search?q={q}&setlang=zh-CN"),
        SearchSource(name: "百度", template: "https://www.baidu.com/s?wd={q}"),
        SearchSource(name: "DuckDuckGo", template: "https://duckduckgo.com/html/?q={q}")
    ]
}

/// 一套「API 商家」的配置快照 —— 用户可以存很多套、随时切换。
///
/// ## 为什么不做成"由它派生当前的配置"
/// 现在生效的那三栏（`AppSettings.baseURL` / `.model` / `.apiKey`）被全项目
/// 几十处直接用（`settings.llm` 就是拿它们拼的）。把它们改成从 profile 派生
/// 等于动地基，一改就是一大堆编译错误 —— 而本机没有 Xcode，试一次十几分钟。
///
/// 所以这里走的是**最小改动**：profile 只是一份「**命名快照**」。
/// - 切预设 → 把它的值**写进**那三栏
/// - 用户手改那三栏 → 再**回写**进当前这套（`syncIntoActiveProfile`）
///
/// 这样 `settings.llm` 和所有调用点一个字都不用动。
///
/// ## ⚠️ Key 不在这里
/// `apiProfiles` 会以 JSON 存进 UserDefaults（明文 plist），所以**不能放 Key**。
/// 每套的 Key 单独进钥匙串，账号名 `aevis.apiProfile.key.<id>`。
struct APIProfile: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    /// `ProviderPreset.rawValue`
    var provider: String
    var baseURL: String
    var model: String
    /// 收藏的置顶显示。
    var favorite: Bool = false
    /// 给自己看的备注，比如「余额 20」「便宜但慢」。
    var note: String = ""
    var createdAt: Double = 0
    var lastUsedAt: Double = 0

    var preset: ProviderPreset { ProviderPreset(rawValue: provider) ?? .custom }

    static func newID() -> String { UUID().uuidString }

    /// 从地址里取个能认出来的短标签，给列表当副标题。
    var hostLabel: String {
        guard let host = URL(string: baseURL)?.host, !host.isEmpty else {
            return baseURL.isEmpty ? "还没填地址" : baseURL
        }
        return host
    }
}

/// 玻璃材质四档。用户要能自己挑，所以不做成写死的。
enum GlassStyle: String, CaseIterable, Identifiable {
    case standard
    case clear
    case frosted
    case off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "标准"
        case .clear: return "清透"
        case .frosted: return "磨砂"
        case .off: return "关闭"
        }
    }

    var explanation: String {
        switch self {
        case .standard: return "iOS 26 是真液态玻璃，iOS 18 是加厚毛玻璃"
        case .clear: return "更透更亮，背景看得更清楚"
        case .frosted: return "更实的模糊，字最清楚"
        case .off: return "不要玻璃，用纯色卡片"
        }
    }
}

/// 气泡长什么样。**两侧各选一个** ——
/// 用户原话：「AI 的气泡也要改」「对方的气泡也能归我改」。
enum BubbleStyle: String, Codable, CaseIterable, Identifiable {
    case solid
    case glass
    case gradient
    case outline

    var id: String { rawValue }

    var label: String {
        switch self {
        case .solid: return "实心"
        case .glass: return "玻璃"
        case .gradient: return "渐变"
        case .outline: return "描边"
        }
    }

    var explanation: String {
        switch self {
        case .solid: return "一整块颜色，最清晰"
        case .glass: return "半透明材质，能透出背景"
        case .gradient: return "从深到浅，有一点层次"
        case .outline: return "只有一圈边，里面是空的"
        }
    }
}

/// 一侧气泡的完整外观。两侧各存一份，互不影响。
struct BubbleLook: Codable, Equatable {
    var style: BubbleStyle = .solid

    /// 颜色。-1 表示「跟随主题色」，其余是 `AppSettings.bubblePalette` 的下标。
    var colorIndex: Int = -1

    /// 在全局圆角之上再乘一次，让两侧气泡能各圆各的。
    var cornerScale: Double = 1.0
}

/// 全局设置。API Key 只进钥匙串，其余进 UserDefaults（图片走文件）。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Key {
        static let baseURL = "aevis.baseURL"
        static let model = "aevis.model"
        static let modelList = "aevis.modelList"
        static let providerPreset = "aevis.providerPreset"
        static let reasoningBudget = "aevis.reasoningBudget"
        static let contextLimit = "aevis.contextLimit"
        static let searchSources = "aevis.searchSources"
        static let apiProfiles = "aevis.apiProfiles"
        static let activeProfile = "aevis.apiProfile.active"
        static let activeSearchSource = "aevis.activeSearchSource"
        static let autoTestOnLaunch = "aevis.autoTestOnLaunch"
        static let homeStyle = "aevis.homeStyle"
        /// iPad 侧边 Dock 靠哪边（2026-11-15 用户：「肯定要可以切换的呀」）
        static let padDockSide = "aevis.padDockSide"
        static let speakerEnabled = "aevis.speakerEnabled"
        static let voiceMessageEnabled = "aevis.voiceMessageEnabled"
        static let speechRate = "aevis.speechRate"
        static let ttsMode = "aevis.ttsMode"
        static let ttsBaseURL = "aevis.ttsBaseURL"
        static let ttsModel = "aevis.ttsModel"
        static let ttsVoice = "aevis.ttsVoice"
        static let ttsVoices = "aevis.ttsVoices"
        static let useGlass = "aevis.useGlass"
        static let glassStyle = "aevis.glassStyle"
        static let myBubble = "aevis.myBubble"
        static let aiBubble = "aevis.aiBubble"
        static let showMyAvatar = "aevis.showMyAvatar"
        static let showAiAvatar = "aevis.showAiAvatar"
        /// ⭐ 气泡字号（2026-12「聊天配置」里的那一档）。以前是写死的 15.5/17.5。
        static let bubbleFontSize = "aevis.bubbleFontSize"
        static let cornerScale = "aevis.cornerScale"
        static let tintStrength = "aevis.tintStrength"
        static let fontColorIndex = "aevis.fontColorIndex"
        static let simpleMode = "aevis.simpleMode"
        // ⚠️ 这三个键从 2026-10-05 起语义正式定为「**聊天背景**」——
        //    界面上一开始就叫「聊天背景」，语义天然对齐，所以旧 Key 名字不改、
        //    `ConfigShare` / `DemoSeed` / `SelfCheckView` 那些调用点一行都不用动。
        static let backgroundStyle = "aevis.backgroundStyle"
        static let backgroundDim = "aevis.backgroundDim"
        // 「开始页背景」**独立的一套** —— 门禁 / 登录 / 主界面那一层底用。
        // 用户 2026-10-05：「选开始页……我要是选哪背景是聊天就是点进那个聊天框，
        // 其他的不要」→ 开始页一套、聊天页一套，其余页面不再跟随。
        static let startBackgroundStyle = "aevis.startBackgroundStyle"
        static let startBackgroundDim = "aevis.startBackgroundDim"
        static let chatTheme = "aevis.chatTheme"
        static let emojiFrequency = "aevis.emojiFrequency"
        static let accentIndex = "aevis.accentIndex"
        /// 界面密度（0/1/2）与「主题色跟着头像走」
        static let densityIndex = "aevis.densityIndex"
        static let dynamicAccent = "aevis.dynamicAccent"
        static let proactiveEnabled = "aevis.proactiveEnabled"
        static let fixedTimesEnabled = "aevis.fixedTimesEnabled"
        static let fixedTimes = "aevis.fixedTimes"
        static let randomEnabled = "aevis.randomEnabled"
        static let randomPerDay = "aevis.randomPerDay"
        static let proactiveLines = "aevis.proactiveLines"
        /// 「ta趁你不在时打给你」—— 一条带「接听」按钮的本地通知。默认关。
        static let callEnabled = "aevis.callEnabled"
        static let callProactive = "aevis.callProactive"
        /// 通话时用苹果那套系统界面（灵动岛 / 锁屏上那张通话卡）。默认开。
        static let systemCallUI = "aevis.systemCallUI"
        /// ta的消息上**灵动岛**（Live Activity）。默认开。
        static let liveIsland = "aevis.liveIsland"
        static let barkEnabled = "aevis.barkEnabled"
        static let barkURL = "aevis.barkURL"
        static let memoryEnabled = "aevis.memoryEnabled"
        static let memoryExtractEvery = "aevis.memoryExtractEvery"
        static let memoryInjectEnabled = "aevis.memoryInjectEnabled"
        static let momentsEnabled = "aevis.momentsEnabled"
        static let momentsPerDay = "aevis.momentsPerDay"
        static let momentAutoReact = "aevis.momentAutoReact"
        static let momentLikeMine = "aevis.momentLikeMine"
        static let momentMaxComments = "aevis.momentMaxComments"
        static let momentAutoReply = "aevis.momentAutoReply"
        static let momentMaxReplies = "aevis.momentMaxReplies"
        static let momentDMEnabled = "aevis.momentDMEnabled"
        static let momentDMChance = "aevis.momentDMChance"
        static let momentSignature = "aevis.momentSignature"
        // ——— 朋友圈个性化 ———
        static let momentStylePrompt = "aevis.momentStylePrompt"
        static let momentImageMode = "aevis.momentImageMode"
        static let momentMorningWeight = "aevis.momentMorningWeight"
        static let momentNoonWeight = "aevis.momentNoonWeight"
        static let momentEveningWeight = "aevis.momentEveningWeight"
        static let momentNightWeight = "aevis.momentNightWeight"
        static let momentFontScale = "aevis.momentFontScale"
        static let momentDensityIndex = "aevis.momentDensityIndex"
        static let momentTimeStyle = "aevis.momentTimeStyle"
        static let momentCorner = "aevis.momentCorner"
        static let douyinConfirmRisky = "aevis.douyinConfirmRisky"
        /// AI 权限：总开关 + 被关掉的分类（存 `ToolCategory.rawValue`）。
        static let aiToolsEnabled = "aevis.aiToolsEnabled"
        static let aiToolsDisabled = "aevis.aiToolsDisabled"
        static let companionEnabled = "aevis.companionEnabled"
        static let companionInterval = "aevis.companionInterval"
        /// 打开 App 先进哪个 tab（通讯录 / 聊天 / 发现 / 我）。
        static let defaultTab = "aevis.defaultTab"
        static let lockShortcutName = "aevis.lockShortcutName"
        static let screenTimeShortcutName = "aevis.screenTimeShortcutName"
        // ⚠️ 这里原来有一条 `aevis.listenTogetherMode`（一起听的形态）。
        //    2026-10-02 连同形态选择器一起删了 —— 见 `ListenTogetherService` 顶部那段。
        //    老版本写过这个键，留着不管就行：读不到任何东西，也没人会去读它。
        /// 放歌就自动一起听（出厂开）
        static let listenTogetherAutoStart = "aevis.listenTogetherAutoStart"
        /// QQ 桥接：总开关 / 那个 OneBot 服务的地址 / 允不允许替用户发消息
        static let qqBridgeEnabled = "aevis.qqBridge.enabled"
        static let qqBridgeURL = "aevis.qqBridge.url"
        static let qqBridgeCanSend = "aevis.qqBridge.canSend"
        /// QQ 官方机器人
        static let qqBotEnabled = "aevis.qqBot.enabled"
        static let qqBotAppID = "aevis.qqBot.appID"
        static let qqBotSandbox = "aevis.qqBot.sandbox"
        static let qqBotKeepAlive = "aevis.qqBot.keepAlive"
        /// 网易云走哪条通道：`plain`（明文，默认）/ `weapi`（加密）。
        static let neteaseChannel = "aevis.netease.channel"
        static let neteaseCookieKeychain = "netease.cookie"
        static let douyinCookieKeychain = "douyin.cookie"
        /// QQ 桥接（OneBot）的 Access Token
        static let qqBridgeTokenKeychain = "qq.bridge.token"
        /// 账号登录后的 token
        static let accountTokenKeychain = "aevis.account.token"
        /// QQ 官方机器人的 AppSecret
        static let qqBotSecretKeychain = "aevis.qqBot.secret"
        static let qqBotCodeEnabled = "aevis.qqBotCode.enabled"
        static let qqBotCodeKeyword = "aevis.qqBotCode.keyword"
        static let qqBotCodeKeyKeychain = "aevis.qqBotCode.key"
        static let qqBotCodeGroups = "aevis.qqBotCode.groups"
        /// 微信机器人（ClawBot / iLink）：扫码绑定 + 长轮询**整条都在内置真 Linux 里跑**。
        static let weChatBotEnabled = "aevis.weChatBot.enabled"
        static let weChatBotKeepAlive = "aevis.weChatBot.keepAlive"
        /// 扫码绑定后拿到的 bot token —— **只进钥匙串**（是凭证，不落 UserDefaults）
        static let weChatBotTokenKeychain = "aevis.weChatBot.token"
        /// 绑的是哪个 bot（ilink_bot_id）—— 不是密钥，明文放这儿，界面用来显示
        static let weChatBotILinkID = "aevis.weChatBot.ilinkID"
        /// 绑定时间（unix 秒）—— 0 = 还没绑过
        static let weChatBotBoundAt = "aevis.weChatBot.boundAt"
        static let accountServerURL = "aevis.account.serverURL"
        static let accountExpiresAt = "aevis.account.expiresAt"
        /// 登录账号的完整邮箱（4-4 的 /v1/me 只回打码值，完整值在这里存着）
        static let accountEmail = "aevis.account.email"
        /// 这台设备通过了授权（设备码绑到某个账号上了）。
        /// **授权一次就永久记住** —— 服务器抖一下、地铁里没信号，
        /// 都不该让用户打不开自己手机里的聊天记录。
        static let deviceAuthorized = "aevis.device.authorized"
        /// 授权时绑的那个账号（服务器给的就是打码邮箱），只用来显示。
        static let deviceAuthorizedAccount = "aevis.device.authorizedAccount"
        /// 通话时「说完一句」要等多久（秒）。
        /// **这个值直接决定ta会不会抢话** —— 出厂 2.5 秒，设置里能调（1.5 / 2.5 / 3.5）。
        static let callSilenceSeconds = "aevis.call.silenceSeconds"
        static let llmKeychain = "openai.apiKey"
        static let ttsKeychain = "tts.apiKey"
        static let baiduPanAppKey = "baidu.pan.appKey"
        static let baiduPanSecretKey = "baidu.pan.secretKey"
        static let baiduPanToken = "baidu.pan.token"
        static let baiduPanRefreshToken = "baidu.pan.refreshToken"
        /// 授权完成后百度往哪跳。填 `oob` 就是「把授权码显示在页面上」。
        static let baiduPanRedirect = "aevis.baiduPan.redirect"
        /// 通行证的到期时刻（秒）。到点前用 refresh_token 悄悄续，不让用户重授权。
        static let baiduPanExpiresAt = "aevis.baiduPan.expiresAt"
        /// 最近一次授权/续期失败的原文。界面上要显示出来 ——
        /// 光说一句"授权失败"用户和我都没法判断是回调不合法还是 SecretKey 错了。
        static let baiduPanLastError = "aevis.baiduPan.lastError"
        /// 自动同步（聊天记录 → 网盘）。见 `AutoSync`。
        static let autoSyncEnabled = "aevis.autoSync.enabled"
        static let autoRestoreEnabled = "aevis.autoRestore.enabled"
        /// ⭐ 2026-10-04：网盘引导弹窗是不是**已经弹过**了（只弹一次，落盘记着）。
        static let panGuideShown = "aevis.panGuide.shown"
    }

    /// 主题色候选。用户挑一个，界面里所有强调色跟着变。
    /// 主题色候选。
    ///
    /// 2026-11-01 换血：前两个改成**淡紫 / 淡蓝**（跟安卓 v2 用同一份取色），
    /// 出厂默认就是淡紫。后面四个留着 —— 有用户就爱玫红，别夺走。
    static let accentPalette: [Color] = [
        Color(red: 0.608, green: 0.541, blue: 0.941),   // 淡紫 #9B8AF0
        Color(red: 0.435, green: 0.659, blue: 0.910),   // 淡蓝 #6FA8E8
        Color(red: 0.13, green: 0.64, blue: 0.58),      // 青
        Color(red: 0.88, green: 0.32, blue: 0.52),      // 玫红
        Color(red: 0.92, green: 0.55, blue: 0.18),      // 橙
        Color(red: 0.40, green: 0.62, blue: 0.20)       // 绿
    ]

    static let accentNames = ["淡紫", "淡蓝", "青", "玫红", "橙", "绿"]

    /// 文字颜色候选。第一个是「跟随系统」。
    static let fontColorPalette: [Color] = [
        Color.primary,
        Color(red: 0.10, green: 0.11, blue: 0.14),
        Color(red: 0.26, green: 0.20, blue: 0.46),
        Color(red: 0.10, green: 0.30, blue: 0.46),
        Color(red: 0.42, green: 0.14, blue: 0.22),
        Color(red: 0.14, green: 0.33, blue: 0.19)
    ]

    static let fontColorNames = ["默认", "墨黑", "深紫", "深蓝", "酒红", "墨绿"]

    /// 气泡可选的颜色。第一个是中性灰，后面跟着六个主题色板。
    /// （下标 -1 另有一档「跟随主题色」，不在这个数组里。）
    static let bubblePalette: [Color] = [
        Color(red: 0.55, green: 0.56, blue: 0.62)
    ] + accentPalette

    static let bubbleColorNames = ["中性灰", "紫", "蓝", "青", "玫红", "橙", "绿"]

    // MARK: - 模型接入

    @Published var baseURL: String {
        didSet {
            UserDefaults.standard.set(baseURL, forKey: Key.baseURL)
            syncIntoActiveProfile()      // 手改了就回写进"当前那套 API 预设"
        }
    }

    @Published var model: String {
        didSet {
            UserDefaults.standard.set(model, forKey: Key.model)
            syncIntoActiveProfile()
        }
    }

    @Published var modelList: [String] {
        didSet { UserDefaults.standard.set(modelList, forKey: Key.modelList) }
    }

    @Published var apiKey: String {
        didSet {
            Keychain.set(apiKey, for: Key.llmKeychain)          // 老位置，兼容老逻辑
            // 当前这套预设也存一份 —— 切走再切回来时，Key 得跟着回来
            if !activeProfileID.isEmpty {
                Keychain.set(apiKey, for: Self.profileKeychainKey(activeProfileID))
            }
        }
    }

    /// 当前用的是哪个预设供应商。切预设会自动填地址和模型名。
    @Published var providerPreset: ProviderPreset {
        didSet {
            UserDefaults.standard.set(providerPreset.rawValue, forKey: Key.providerPreset)
            syncIntoActiveProfile()
        }
    }

    /// 推理预算：关闭 / LOW / MEDIUM / HIGH。
    @Published var reasoningBudget: ReasoningBudget {
        didSet { UserDefaults.standard.set(reasoningBudget.rawValue, forKey: Key.reasoningBudget) }
    }

    /// 每次带多少条历史给模型。带太多会又慢又贵，太少ta会失忆。
    @Published var contextLimit: Int {
        didSet { UserDefaults.standard.set(contextLimit, forKey: Key.contextLimit) }
    }

    /// 搜索源列表。用户能加能删，**必应是默认第一个**。
    @Published var searchSources: [SearchSource] {
        didSet {
            if let data = try? JSONEncoder().encode(searchSources) {
                UserDefaults.standard.set(data, forKey: Key.searchSources)
            }
        }
    }

    @Published var activeSearchSource: String {
        didSet { UserDefaults.standard.set(activeSearchSource, forKey: Key.activeSearchSource) }
    }

    /// 启动时自动测一次连接，不通就直接在聊天页提示。
    @Published var autoTestOnLaunch: Bool {
        didSet { UserDefaults.standard.set(autoTestOnLaunch, forKey: Key.autoTestOnLaunch) }
    }

    /// 首页风格，两套让人自己挑：
    /// - `wechat`：聊天 / 通讯录 / 发现 / 我（跟微信一样）
    /// - `personal`：打开就是「我的」，上面头像名字、一排圆形入口，联系人和朋友圈往下排
    @Published var homeStyle: String {
        didSet { UserDefaults.standard.set(homeStyle, forKey: Key.homeStyle) }
    }

    /// 首页是不是「个人中心」那套。
    var isPersonalHome: Bool { homeStyle == "personal" }

    // MARK: - iPad 侧边 Dock

    /// iPad 上那条玻璃胶囊 Dock 靠哪边：`"left"` / `"right"`。
    ///
    /// 2026-11-15 用户：「平板端不是可以去左边或者右边吗」「肯定要可以切换的呀」。
    /// 只影响 iPad 布局，iPhone 的底栏不读它。
    @Published var padDockSide: String {
        didSet { UserDefaults.standard.set(padDockSide, forKey: Key.padDockSide) }
    }

    var padDockOnRight: Bool { padDockSide == "right" }

    // MARK: - API 预设（能存很多套，随时切）
    //
    // 用户要的：「每个 App 可以添加很多个 API 商家，能收藏、有记忆」。
    // 所以是一个列表 + 一个「当前在用哪套」，不是一套写死的配置。
    // ⚠️ 具体设计取舍见 `APIProfile` 的注释（为什么不改成派生）。

    @Published var apiProfiles: [APIProfile] {
        didSet {
            if let data = try? JSONEncoder().encode(apiProfiles) {
                UserDefaults.standard.set(data, forKey: Key.apiProfiles)
            }
        }
    }

    @Published var activeProfileID: String {
        didSet { UserDefaults.standard.set(activeProfileID, forKey: Key.activeProfile) }
    }

    var activeProfile: APIProfile? {
        apiProfiles.first { $0.id == activeProfileID }
    }

    /// 列表顺序：**收藏的在前，然后最近用过的在前**。
    /// 不用列表原始顺序 —— 用户存了十几套以后，翻找是件很烦的事。
    var sortedProfiles: [APIProfile] {
        apiProfiles.sorted { a, b in
            if a.favorite != b.favorite { return a.favorite }
            if a.lastUsedAt != b.lastUsedAt { return a.lastUsedAt > b.lastUsedAt }
            return a.createdAt > b.createdAt
        }
    }

    static func profileKeychainKey(_ id: String) -> String { "aevis.apiProfile.key." + id }

    func apiKey(forProfile id: String) -> String {
        Keychain.get(Self.profileKeychainKey(id)) ?? ""
    }

    /// 切到某一套：把它的地址 / 模型 / Key 一起换过去。
    @discardableResult
    func useProfile(_ id: String) -> Bool {
        guard let index = apiProfiles.firstIndex(where: { $0.id == id }) else { return false }
        // ⚠️ 顺序要紧：**先认下"在用哪套"，再写那三栏** ——
        // 反过来的话，写 baseURL 会触发回写逻辑，把新值写进**上一套**里。
        activeProfileID = id
        providerPreset = apiProfiles[index].preset
        baseURL = apiProfiles[index].baseURL
        model = apiProfiles[index].model
        apiKey = apiKey(forProfile: id)
        modelList = []
        apiProfiles[index].lastUsedAt = Date().timeIntervalSince1970
        return true
    }

    /// 把**当前生效的配置**存成一套新的预设，并切到它。
    @discardableResult
    func saveCurrentAsProfile(name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let stamp = Date().timeIntervalSince1970
        var profile = APIProfile(
            id: APIProfile.newID(),
            name: trimmed.isEmpty ? Self.fallbackProfileName(baseURL: baseURL,
                                                            provider: providerPreset) : trimmed,
            provider: providerPreset.rawValue,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        profile.createdAt = stamp
        profile.lastUsedAt = stamp
        apiProfiles.append(profile)
        activeProfileID = profile.id
        Keychain.set(apiKey, for: Self.profileKeychainKey(profile.id))
        return profile.id
    }

    private static func fallbackProfileName(baseURL: String, provider: ProviderPreset) -> String {
        if let host = URL(string: baseURL)?.host, !host.isEmpty { return host }
        return provider.label
    }

    func renameProfile(_ id: String, to name: String, note: String) {
        guard let index = apiProfiles.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { apiProfiles[index].name = trimmed }
        apiProfiles[index].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func toggleFavorite(_ id: String) {
        guard let index = apiProfiles.firstIndex(where: { $0.id == id }) else { return }
        apiProfiles[index].favorite.toggle()
    }

    /// 复制一份（改坏了能退回去；或者同一个商家开两个 Key 分别用）。
    @discardableResult
    func duplicateProfile(_ id: String) -> String? {
        guard let source = apiProfiles.first(where: { $0.id == id }) else { return nil }
        var copy = source
        copy.id = APIProfile.newID()
        copy.name = source.name + " 副本"
        copy.favorite = false
        copy.createdAt = Date().timeIntervalSince1970
        copy.lastUsedAt = 0
        apiProfiles.append(copy)
        // 钥匙串里的 Key 也要跟着复制一份 —— 不然切过去是空的，用户会以为丢了
        let key = apiKey(forProfile: source.id)
        if !key.isEmpty { Keychain.set(key, for: Self.profileKeychainKey(copy.id)) }
        return copy.id
    }

    func deleteProfile(_ id: String) {
        apiProfiles.removeAll { $0.id == id }
        // 删的是当前在用的那套 → 退回收藏里的第一个（没有就留空）
        if activeProfileID == id {
            activeProfileID = sortedProfiles.first?.id ?? ""
            if let next = activeProfile { useProfile(next.id) }
        }
    }

    /// 用户手改了地址 / 模型 / 服务商 → **回写进当前这套**。
    /// 不回写的话，他改完切走再切回来，改动就没了 —— 那才是真的坑。
    /// ⚠️ 只在值真的变了才写，否则每敲一个字都要编码一遍整个数组。
    private func syncIntoActiveProfile() {
        guard !activeProfileID.isEmpty,
              let index = apiProfiles.firstIndex(where: { $0.id == activeProfileID })
        else { return }
        var profile = apiProfiles[index]
        var changed = false
        if profile.baseURL != baseURL { profile.baseURL = baseURL; changed = true }
        if profile.model != model { profile.model = model; changed = true }
        if profile.provider != providerPreset.rawValue {
            profile.provider = providerPreset.rawValue
            changed = true
        }
        if changed { apiProfiles[index] = profile }
    }

    // MARK: - 说话

    @Published var speakerEnabled: Bool {
        didSet { UserDefaults.standard.set(speakerEnabled, forKey: Key.speakerEnabled) }
    }

    /// ⭐ ta除了文字，再发一条**语音消息**（微信那种语音条，点一下播放）。
    /// 依赖外部 API 音色（系统音色导不出音频文件）。
    @Published var voiceMessageEnabled: Bool {
        didSet { UserDefaults.standard.set(voiceMessageEnabled, forKey: Key.voiceMessageEnabled) }
    }

    @Published var speechRate: Double {
        didSet { UserDefaults.standard.set(speechRate, forKey: Key.speechRate) }
    }

    @Published var ttsMode: TTSMode {
        didSet { UserDefaults.standard.set(ttsMode.rawValue, forKey: Key.ttsMode) }
    }

    @Published var ttsBaseURL: String {
        didSet { UserDefaults.standard.set(ttsBaseURL, forKey: Key.ttsBaseURL) }
    }

    @Published var ttsModel: String {
        didSet { UserDefaults.standard.set(ttsModel, forKey: Key.ttsModel) }
    }

    @Published var ttsVoice: String {
        didSet { UserDefaults.standard.set(ttsVoice, forKey: Key.ttsVoice) }
    }

    @Published var ttsVoices: [String] {
        didSet { UserDefaults.standard.set(ttsVoices, forKey: Key.ttsVoices) }
    }

    @Published var ttsAPIKey: String {
        didSet { Keychain.set(ttsAPIKey, for: Key.ttsKeychain) }
    }

    // MARK: - 外观

    /// 用不用液态玻璃。关掉就变纯色卡片。
    @Published var useGlass: Bool {
        didSet { UserDefaults.standard.set(useGlass, forKey: Key.useGlass) }
    }

    /// 玻璃的材质。和 useGlass 配合：useGlass 关掉时这个值保留着，下次开还用它。
    @Published var glassStyle: GlassStyle {
        didSet { UserDefaults.standard.set(glassStyle.rawValue, forKey: Key.glassStyle) }
    }

    /// 我这一侧的气泡长什么样。
    @Published var myBubble: BubbleLook {
        didSet { Self.store(myBubble, forKey: Key.myBubble) }
    }

    /// ta 那一侧的气泡长什么样。**和我的分开** —— 各改各的。
    @Published var aiBubble: BubbleLook {
        didSet { Self.store(aiBubble, forKey: Key.aiBubble) }
    }

    /// 聊天里显不显示我自己的头像。
    @Published var showMyAvatar: Bool {
        didSet { UserDefaults.standard.set(showMyAvatar, forKey: Key.showMyAvatar) }
    }

    /// 聊天里显不显示 ta 的头像。
    @Published var showAiAvatar: Bool {
        didSet { UserDefaults.standard.set(showAiAvatar, forKey: Key.showAiAvatar) }
    }

    /// 聊天气泡的字号（pt）。**「聊天配置」里可以直接拖**，立刻生效。
    ///
    /// 范围定在 13~19：
    /// - 12 以下中文在气泡里挤成一条，读起来累；
    /// - 20 以上一屏只放得下两三条，聊天页会变成"翻页看字"。
    /// 简易模式不再走它（那个模式有自己的一套更大的字号），见 `MessageBubble`。
    @Published var bubbleFontSize: Double {
        didSet { UserDefaults.standard.set(bubbleFontSize, forKey: Key.bubbleFontSize) }
    }

    /// 圆角系数。1.0 是默认，可大可小。
    @Published var cornerScale: Double {
        didSet { UserDefaults.standard.set(cornerScale, forKey: Key.cornerScale) }
    }

    /// 主题色的上色浓度。0 = 几乎不着色，1 = 很浓。
    @Published var tintStrength: Double {
        didSet { UserDefaults.standard.set(tintStrength, forKey: Key.tintStrength) }
    }

    /// 文字颜色的选择，0 表示跟随系统。
    @Published var fontColorIndex: Int {
        didSet { UserDefaults.standard.set(fontColorIndex, forKey: Key.fontColorIndex) }
    }

    /// 简易模式：更大的字、更松的间距、不要花哨装饰。
    @Published var simpleMode: Bool {
        didSet { UserDefaults.standard.set(simpleMode, forKey: Key.simpleMode) }
    }

    @Published var backgroundStyle: BackgroundStyle {
        didSet { UserDefaults.standard.set(backgroundStyle.rawValue, forKey: Key.backgroundStyle) }
    }

    /// 「开始页背景」的样式 —— **独立于聊天背景**。
    /// 门禁 / 登录 / 主界面那一层底看它（见 `RootView` 的 `AevisBackground(scope: .start)`）。
    @Published var startBackgroundStyle: BackgroundStyle {
        didSet { UserDefaults.standard.set(startBackgroundStyle.rawValue, forKey: Key.startBackgroundStyle) }
    }

    /// 聊天主题：微信风 / iMessage 风。
    @Published var chatTheme: ChatTheme {
        didSet { UserDefaults.standard.set(chatTheme.rawValue, forKey: Key.chatTheme) }
    }

    /// ta发表情的频率。只进提示词，不改渲染。
    @Published var emojiFrequency: EmojiFrequency {
        didSet { UserDefaults.standard.set(emojiFrequency.rawValue, forKey: Key.emojiFrequency) }
    }

    /// 自定义背景图（已压缩）。放文件，不放 UserDefaults。
    /// ⚠️ 这是**聊天背景**那份（语义见上方 Key 注释）。
    @Published var customBackgroundData: Data? {
        didSet {
            let url = Self.backgroundFileURL
            if let data = customBackgroundData {
                try? data.write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// 「开始页背景」的自定义图（已压缩）。和聊天那份**各存各的文件**。
    @Published var startCustomBackgroundData: Data? {
        didSet {
            let url = Self.startBackgroundFileURL
            if let data = startCustomBackgroundData {
                try? data.write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - 朋友圈装扮
    //
    // 用户要「每个人都能装扮自己的朋友圈」。⚠️ 但朋友圈现在**是共享的一份**
    // （不是按联系人分开存的），所以装扮先做成整页的：封面 + 一句签名。
    // 想做成"每个人一套"，得先把朋友圈本身改成按联系人分库 —— 那是数据结构改动。

    /// 朋友圈封面图（已压缩）。跟背景图一样放文件。
    @Published var momentCoverData: Data? {
        didSet {
            let url = Self.momentCoverFileURL
            if let data = momentCoverData {
                try? data.write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// 朋友圈封面上的那句签名（留空就不显示）。
    @Published var momentSignature: String {
        didSet { UserDefaults.standard.set(momentSignature, forKey: Key.momentSignature) }
    }

    @Published var accentIndex: Int {
        didSet { UserDefaults.standard.set(accentIndex, forKey: Key.accentIndex) }
    }

    /// 界面密度（0 紧凑 / 1 标准 / 2 宽松）。只改间距，不改字号。
    @Published var densityIndex: Int {
        didSet { UserDefaults.standard.set(densityIndex, forKey: Key.densityIndex) }
    }

    /// 主题色跟着当前联系人的头像走。
    /// 开关一开，`avatarTint` 里那份从图里取出来的颜色就接管 `accentColor`。
    @Published var dynamicAccent: Bool {
        didSet {
            UserDefaults.standard.set(dynamicAccent, forKey: Key.dynamicAccent)
            if !dynamicAccent { avatarTint = nil }
        }
    }

    /// 从头像上取出来的主色。**只在头像变化时算一次**（见 `refreshAvatarTint`）。
    @Published private(set) var avatarTint: Color?

    /// 自定义背景图上压的那层遮罩有多重。0 = 不压。压太重会把图糊掉，所以默认很轻。
    /// ⚠️ 这是**聊天背景**那份。
    @Published var backgroundDim: Double {
        didSet { UserDefaults.standard.set(backgroundDim, forKey: Key.backgroundDim) }
    }

    /// 「开始页背景」自定义图上那层遮罩有多重。和聊天那份各存各的。
    @Published var startBackgroundDim: Double {
        didSet { UserDefaults.standard.set(startBackgroundDim, forKey: Key.startBackgroundDim) }
    }

    // MARK: - 主动消息

    /// 总开关。关掉之后不再排任何主动消息。
    @Published var proactiveEnabled: Bool {
        didSet { UserDefaults.standard.set(proactiveEnabled, forKey: Key.proactiveEnabled) }
    }

    /// 定时发消息开关。
    @Published var fixedTimesEnabled: Bool {
        didSet { UserDefaults.standard.set(fixedTimesEnabled, forKey: Key.fixedTimesEnabled) }
    }

    /// 定时的时间点，格式 "HH:mm"。
    @Published var fixedTimes: [String] {
        didSet { UserDefaults.standard.set(fixedTimes, forKey: Key.fixedTimes) }
    }

    /// 不定时发消息开关。
    @Published var randomEnabled: Bool {
        didSet { UserDefaults.standard.set(randomEnabled, forKey: Key.randomEnabled) }
    }

    /// 不定时每天几条。
    @Published var randomPerDay: Int {
        didSet { UserDefaults.standard.set(randomPerDay, forKey: Key.randomPerDay) }
    }

    /// 提前写好的一批「ta会主动说的话」。
    @Published var proactiveLines: [String] {
        didSet { UserDefaults.standard.set(proactiveLines, forKey: Key.proactiveLines) }
    }

    /// 「ta趁你不在时打给你」—— 一条带「接听」按钮的通知（用户 2026-10-01 要的）。
    ///
    /// ⚠️ **和 `proactiveEnabled` 是两个开关，不是父子**。
    ///    有人只想收ta的文字消息、不想被"来电"打断；也有人反过来。
    ///    用户点名要这一个，就不该被藏在总开关后面。
    @Published var callEnabled: Bool {
        didSet { UserDefaults.standard.set(callEnabled, forKey: Key.callEnabled) }
    }

    /// 通话时用苹果那套系统界面（灵动岛 / 锁屏上那张通话卡）。
    ///
    /// 🔴 **默认已改成「关」（2026-10-01 探针真机实测之后）。**
    ///
    /// 之前默认开，理由是"调不通的代价是零，调通了是白赚的"。探针
    /// （`AevisCallProbe`，真机装过、点过）给出的结论是**不通**：
    /// 全能签重签用的那份描述文件里**没有** `aps-environment`，
    /// 所以 `ConversationManager.perform([StartConversationAction])` 必然抛错，
    /// 苹果那张卡永远弹不出来。
    ///
    /// ⚠️ 那"代价是零"还成立吗？**不完全**：
    /// 开着它，每次打电话都会先去调一次系统界面 → 必然报错 → 用户在通话页上
    /// 看到一行"苹果那套来电界面调不出来"的说明。**通话本身没坏**，
    /// 但那条提示是白白吓人的 —— 而且老板为此跑来问过三次。
    ///
    /// 所以默认关掉，设置项也改成**如实说明**（见 `CompanionCard`）：
    /// 想要它的前提是换一份带通话资格的描述文件，否则开了也只是多一行错误。
    @Published var systemCallUI: Bool {
        didSet { UserDefaults.standard.set(systemCallUI, forKey: Key.systemCallUI) }
    }

    /// ta可以**主动打给你**（不经过你先点一下）。
    ///
    /// ⚠️ 和 `callEnabled` 完全是两件事，别合并：
    ///    · `callEnabled` = 「ta趁你不在时打给你」的**通知**（你不在 App 里时收得到）；
    ///    · 这个 = 你**正在聊天**时，ta可以不问一句直接拨过来 —— 聊天页顶上会弹一条
    ///      「ta想打个电话 / 接 · 先不了」，你点了「接」才真的接通。
    /// 用户 2026-10-01：「不要让他束手束脚的……你要让他真的能动起来」。
    /// 所以默认**开**：控制权还在你手上（永远要你点一下接听），
    /// 但ta终于有了主动找你的手，而不是只能等你说"打个电话吧"。
    @Published var callProactive: Bool {
        didSet { UserDefaults.standard.set(callProactive, forKey: Key.callProactive) }
    }

    /// ta回消息时，把这句话送上**灵动岛**（Live Activity）—— 老板要的「弹窗」。
    ///
    /// ⚠️ 说清代价：开着的时候，挂机态的活动会一直挂着，**灵动岛角落会一直有
    ///    一个不起眼的小标记**（表示「ta在」）。关掉之后就完全不上岛。
    ///
    /// 默认**开**（老板拍板："默认挂机"）。另外远端配置还能在它之上**再加一道
    /// kill switch**：本地开着、远端没关，才真的干活（见 `LiveIslandCenter.enabled`）。
    @Published var liveIsland: Bool {
        didSet { UserDefaults.standard.set(liveIsland, forKey: Key.liveIsland) }
    }

    @Published var barkEnabled: Bool {
        didSet { UserDefaults.standard.set(barkEnabled, forKey: Key.barkEnabled) }
    }

    @Published var barkURL: String {
        didSet { UserDefaults.standard.set(barkURL, forKey: Key.barkURL) }
    }

    // MARK: - 长期记忆

    /// 开着的话，聊够一段就自动让ta提炼一次。
    @Published var memoryEnabled: Bool {
        didSet { UserDefaults.standard.set(memoryEnabled, forKey: Key.memoryEnabled) }
    }

    /// 每攒够多少条新消息提炼一次。
    @Published var memoryExtractEvery: Int {
        didSet { UserDefaults.standard.set(memoryExtractEvery, forKey: Key.memoryExtractEvery) }
    }

    /// 要不要把记忆带进每次对话。关掉之后记忆还在，只是ta这次不提。
    @Published var memoryInjectEnabled: Bool {
        didSet { UserDefaults.standard.set(memoryInjectEnabled, forKey: Key.memoryInjectEnabled) }
    }

    // MARK: - 朋友圈

    /// 让ta自己发朋友圈。
    @Published var momentsEnabled: Bool {
        didSet { UserDefaults.standard.set(momentsEnabled, forKey: Key.momentsEnabled) }
    }

    /// 一天大概几条。
    @Published var momentsPerDay: Int {
        didSet { UserDefaults.standard.set(momentsPerDay, forKey: Key.momentsPerDay) }
    }

    /// 我发完动态之后，ta自动来互动（点赞 / 评论）。
    @Published var momentAutoReact: Bool {
        didSet { UserDefaults.standard.set(momentAutoReact, forKey: Key.momentAutoReact) }
    }

    /// ta会给我点赞吗。
    @Published var momentLikeMine: Bool {
        didSet { UserDefaults.standard.set(momentLikeMine, forKey: Key.momentLikeMine) }
    }

    /// ta最多在我一条动态下评论几条。
    @Published var momentMaxComments: Int {
        didSet { UserDefaults.standard.set(momentMaxComments, forKey: Key.momentMaxComments) }
    }

    /// 我在ta动态下评论之后，ta自动回一句。
    @Published var momentAutoReply: Bool {
        didSet { UserDefaults.standard.set(momentAutoReply, forKey: Key.momentAutoReply) }
    }

    /// ta最多回复几条 —— 到上限就不再回了，免得没完没了。
    @Published var momentMaxReplies: Int {
        didSet { UserDefaults.standard.set(momentMaxReplies, forKey: Key.momentMaxReplies) }
    }

    /// ta刷到我动态之后，有时候会**直接私信**我，而不是只在评论区说。
    @Published var momentDMEnabled: Bool {
        didSet { UserDefaults.standard.set(momentDMEnabled, forKey: Key.momentDMEnabled) }
    }

    /// 私信的概率。0.4 = 大概十次里有四次ta会直接来找我。
    @Published var momentDMChance: Double {
        didSet { UserDefaults.standard.set(momentDMChance, forKey: Key.momentDMChance) }
    }

    // MARK: - 朋友圈个性化（2026-09-25 用户要求「能自定义的都自定义」）

    /// ta的朋友圈风格。用户写一段（例如「爱发吃的和猫，语气懒懒的，偶尔发牢骚」），
    /// 会拼进生成动态的指令里。**留空就不干预**，模型自由发挥。
    @Published var momentStylePrompt: String {
        didSet { UserDefaults.standard.set(momentStylePrompt, forKey: Key.momentStylePrompt) }
    }

    /// ta发动态带不带图：
    ///   `none`    —— 只发文字
    ///   `library` —— 从「ta的图库」里挑一张（图库是**用户自己往里放的**）
    /// ⚠️ 我们没法凭空给ta生成照片。与其假装能，不如让ta从你给的图里挑。
    @Published var momentImageMode: String {
        didSet { UserDefaults.standard.set(momentImageMode, forKey: Key.momentImageMode) }
    }

    /// 一天四个时段的偏好（0–100，早/午/晚/深夜）。
    /// 不是百分比 —— 只按**相对比例**算，所以四个都填 50 和都填 100 效果一样。
    /// 全填 0 = 不按时段干预，回到原来的「平均间隔」。
    @Published var momentMorningWeight: Int {
        didSet { UserDefaults.standard.set(momentMorningWeight, forKey: Key.momentMorningWeight) }
    }

    @Published var momentNoonWeight: Int {
        didSet { UserDefaults.standard.set(momentNoonWeight, forKey: Key.momentNoonWeight) }
    }

    @Published var momentEveningWeight: Int {
        didSet { UserDefaults.standard.set(momentEveningWeight, forKey: Key.momentEveningWeight) }
    }

    @Published var momentNightWeight: Int {
        didSet { UserDefaults.standard.set(momentNightWeight, forKey: Key.momentNightWeight) }
    }

    // ——— 朋友圈界面 ———

    /// 字号缩放。0.9 小 / 1.0 标准 / 1.15 大。
    @Published var momentFontScale: Double {
        didSet { UserDefaults.standard.set(momentFontScale, forKey: Key.momentFontScale) }
    }

    /// 卡片疏密：0 紧凑 / 1 标准 / 2 宽松。
    @Published var momentDensityIndex: Int {
        didSet { UserDefaults.standard.set(momentDensityIndex, forKey: Key.momentDensityIndex) }
    }

    /// 时间怎么显示：`relative` 三分钟前 / `clock` 21:04。
    @Published var momentTimeStyle: String {
        didSet { UserDefaults.standard.set(momentTimeStyle, forKey: Key.momentTimeStyle) }
    }

    /// 卡片圆角。
    @Published var momentCorner: Double {
        didSet { UserDefaults.standard.set(momentCorner, forKey: Key.momentCorner) }
    }

    static let momentWeightNames = ["早上 5–11", "中午 11–17", "晚上 17–22", "深夜 22–5"]

    /// 某个钟点落在哪个时段。
    static func momentBucket(ofHour hour: Int) -> Int {
        switch hour {
        case 5..<11: return 0
        case 11..<17: return 1
        case 17..<22: return 2
        default: return 3
        }
    }

    /// 当前时段的相对权重。1.0 = 刚好平均；2.0 = 这个时段ta勤快一倍；
    /// 0 = 这个点ta不发（调用方据此直接跳过）。
    var momentCurrentWeight: Double {
        let weights = [momentMorningWeight, momentNoonWeight,
                       momentEveningWeight, momentNightWeight]
        let total = weights.reduce(0, +)
        // 全填 0 → 不干预
        guard total > 0 else { return 1 }
        let hour = Calendar.current.component(.hour, from: Date())
        let weight = weights[Self.momentBucket(ofHour: hour)]
        guard weight > 0 else { return 0 }
        return Double(weight) / (Double(total) / 4.0)
    }

    // MARK: - AI 权限（总开关 + 分类）
    //
    // 用户 2026-09-30：「AI 拥有操控这个手机的全部功能。当然，**你拥有最高权限**，
    // 可以控制它开或者不开。」→ 问他要哪种形态，他选了 **总开关 + 分类开关**。
    //
    // ⚠️ 这两个值只影响**发给模型的工具清单**（`DeviceTools.all()`）。
    //    关掉不等于"ta不会说话了" —— **聊天永远在**。

    /// 🔴 总开关。关掉之后ta**只能聊天**，一个工具都拿不到。
    ///
    /// 出厂是开的 —— 这些能力本来就是卖点，默认关掉等于没有。
    @Published var aiToolsEnabled: Bool {
        didSet { UserDefaults.standard.set(aiToolsEnabled, forKey: Key.aiToolsEnabled) }
    }

    /// 被关掉的工具类别（存 `ToolCategory.rawValue`）。**空 = 全开**。
    ///
    /// 存"关掉的"而不是"开着的"：以后新增分类时，老用户的默认值天然是"开着"，
    /// 不会因为存档里没有那个新名字而被静默关掉。
    @Published var disabledToolCategories: [String] {
        didSet { UserDefaults.standard.set(disabledToolCategories, forKey: Key.aiToolsDisabled) }
    }

    /// 某一类现在是不是开着的（总开关 + 分类开关都要满足）。
    func isToolOn(_ category: ToolCategory) -> Bool {
        guard aiToolsEnabled else { return false }
        return !disabledToolCategories.contains(category.rawValue)
    }

    /// 开 / 关某一类。
    func setTool(_ category: ToolCategory, on: Bool) {
        var next = Set(disabledToolCategories)
        if on {
            next.remove(category.rawValue)
        } else {
            next.insert(category.rawValue)
        }
        disabledToolCategories = next.sorted()
    }

    // MARK: - 录屏陪伴

    /// 让ta看你的屏幕（只在本机认文字，不传画面）。
    @Published var companionEnabled: Bool {
        didSet { UserDefaults.standard.set(companionEnabled, forKey: Key.companionEnabled) }
    }

    /// 每隔多少秒看一次。
    @Published var companionInterval: Double {
        didSet { UserDefaults.standard.set(companionInterval, forKey: Key.companionInterval) }
    }

    // MARK: - 系统桥接

    /// 「锁屏」快捷指令的名字 —— iOS 不让 App 锁屏，只能靠它。
    @Published var lockShortcutName: String {
        didSet { UserDefaults.standard.set(lockShortcutName, forKey: Key.lockShortcutName) }
    }

    /// 打开 App 先进哪个 tab。存的是 `MainTab` 的 rawValue。
    /// 出厂是「通讯录」—— 用户要求「进去就是联系人」。
    ///
    /// 🔴 2026-11-01 修「点『我』闪退」的真正根因：
    /// 这个键在 UserDefaults 里**存在很久了**，历史版本 `MainTab` 的 case 名换过
    /// （`me` / `moments` / `music` / `calls` …）。老用户机器上躺着的是**非法旧值**。
    /// 「我」页那个分段选择器把 `defaultTab` 直接当 selection、把当前 case 当 tag ——
    /// selection 不在 tag 集合里时，`UISegmentedControl` 会拿到越界的
    /// `selectedSegmentIndex`，在 `layoutSubviews` 里直接 crash。
    /// 模拟器是全新安装、没有旧值，所以永远复现不出来。
    ///
    /// 两道保险：① 读的时候清洗；② 写的时候也清洗（`didSet` 只写入合法值）。
    @Published var defaultTab: String {
        didSet {
            let safe = AppSettings.sanitizeTab(defaultTab)
            UserDefaults.standard.set(safe, forKey: Key.defaultTab)
        }
    }

    /// tab 的合法值表。**不要**在 Core 层 import `MainTab`（那在 App 层），
    /// 这里用字符串副本；`MainTab.named()` 另有兜底。
    static let validTabs = ["chats", "contacts", "discover", "me"]

    static func sanitizeTab(_ raw: String?) -> String {
        // 出厂进的是**通讯录**，不是聊天 —— 用户 2026-11-01 明确要求
        // 「首页不要聊天」。以前这里兜底成 "chats"，跟设置页写的「出厂是通讯录」
        // 是两套说法，第一次装完点进去会落在聊天列表。
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              validTabs.contains(raw) else { return "contacts" }
        return raw
    }

    /// 「屏幕使用时间」快捷指令的名字 —— 数据靠它跑完用 aevis:// 发回来。
    @Published var screenTimeShortcutName: String {
        didSet { UserDefaults.standard.set(screenTimeShortcutName, forKey: Key.screenTimeShortcutName) }
    }

    /// 在 App 里放歌时，**自动开始一起听**。
    ///
    /// 用户的原话：「在 App 内放音乐的话，默认一起听。」
    /// 出厂是开的 —— 但**这是个开关**，不想让ta插嘴的人可以关掉。
    @Published var listenTogetherAutoStart: Bool {
        didSet { UserDefaults.standard.set(listenTogetherAutoStart, forKey: Key.listenTogetherAutoStart) }
    }

    /// 网易云用哪条通道。
    ///
    /// 默认 `plain`（明文接口）—— 实测加密的 weapi 通道**已经被网易掐掉**：
    /// 无论怎么签名、带不带 cookie，搜索都恒定返回 `{"code":50000005}`，
    /// 而同一台机器上走明文 `/api/search/get` 立刻能搜到 335 条结果。
    ///
    /// 留这个开关不是给用户玩的，是给自己留后路：万一哪天明文也被掐，
    /// 在诊断页切回 `weapi` 就能当场验证，不用重新出包。
    @Published var neteaseChannel: String {
        didSet { UserDefaults.standard.set(neteaseChannel, forKey: Key.neteaseChannel) }
    }

    // MARK: - QQ 桥接（OneBot 兼容）
    //
    // QQ 没有给第三方的 IM 接口，**App 也没法在手机上自己登 QQ**（详见 QQBridge
    // 的注释）。所以通行做法是**在外面跑一个 OneBot 实现**（NapCat / LLOneBot /
    // go-cqhttp），由它登录，对外开一个 HTTP 端口，手机连过去。
    //
    // ⚠️「外面」不等于「电脑」：放服务器上更好 —— 手机在任何网络下都能用，
    // 也不用一直开着电脑。用户明确说过不想依赖电脑。
    // 不管跑在哪，账号密码都不经过这个 App。

    /// 整块功能的总开关。关着就等于没这回事。
    @Published var qqBridgeEnabled: Bool {
        didSet { UserDefaults.standard.set(qqBridgeEnabled, forKey: Key.qqBridgeEnabled) }
    }

    /// 那个 OneBot 服务的地址，形如 `https://qq.example.com` 或 `http://192.168.1.5:3000`。
    /// **留空就整块不生效**，不会报错 —— 没配的东西就该安静地不存在。
    ///
    /// 填公网地址最好（手机在哪都能用、不用开着电脑）；填局域网地址就只有
    /// 同一个 WiFi 下能用。
    @Published var qqBridgeURL: String {
        didSet { UserDefaults.standard.set(qqBridgeURL, forKey: Key.qqBridgeURL) }
    }

    /// OneBot 的 Access Token。**只进钥匙串**，和 API Key 一个待遇。
    @Published var qqBridgeToken: String {
        didSet { Keychain.set(qqBridgeToken, for: Key.qqBridgeTokenKeychain) }
    }

    /// 允不允许ta**以用户本人的身份发 QQ 消息**。
    ///
    /// 出厂开着（不然这个功能没意义），但它是个开关：
    /// 不想让人替自己说话的时候关掉，读消息不受影响。
    @Published var qqBridgeCanSend: Bool {
        didSet { UserDefaults.standard.set(qqBridgeCanSend, forKey: Key.qqBridgeCanSend) }
    }

    // MARK: - QQ 官方机器人
    //
    // ⭐ **这条是唯一能「在手机上、不用电脑、不用服务器」跑 QQ 的路**：
    // 官方机器人由平台替你登录，我们只是一个 HTTPS + WebSocket 客户端。
    // 详见 QQBotClient / QQBotService 的注释。走这条就不需要上面那个 OneBot 桥接了。

    /// 总开关。
    @Published var qqBotEnabled: Bool {
        didSet { UserDefaults.standard.set(qqBotEnabled, forKey: Key.qqBotEnabled) }
    }

    /// QQ 开放平台给的 AppID。**它不是密钥**，可以明文放这儿。
    @Published var qqBotAppID: String {
        didSet { UserDefaults.standard.set(qqBotAppID, forKey: Key.qqBotAppID) }
    }

    /// AppSecret。**只进钥匙串**。
    /// ⚠️ 平台那边不支持二次查看 —— 再点一次会强制重置，所以填进来之后自己留好一份。
    @Published var qqBotSecret: String {
        didSet { Keychain.set(qqBotSecret, for: Key.qqBotSecretKeychain) }
    }

    /// 用沙箱环境（只有加进去的测试成员能用）。先做通再关掉。
    @Published var qqBotSandbox: Bool {
        didSet { UserDefaults.standard.set(qqBotSandbox, forKey: Key.qqBotSandbox) }
    }

    /// 后台静音保活。**出厂开** —— 不开的话他在 QQ 里聊、App 一进后台被挂起，ta就不回了。
    /// 但它费电，所以给开关（用户的原则：能自定义的都自定义）。
    @Published var qqBotKeepAlive: Bool {
        didSet { UserDefaults.standard.set(qqBotKeepAlive, forKey: Key.qqBotKeepAlive) }
    }

    // MARK: - 微信机器人（本地 Linux）
    //
    // ⭐ 这条和上面的 QQ 官方机器人**不是一回事**：微信这条（腾讯官方 ClawBot /
    //    iLink 通道）的扫码绑定 + 长轮询**整个跑在 App 内置的真 Linux（iSH / Alpine）里**，
    //    既不过我们的账号服务器、也不过电脑。理由与踩过的坑见
    //    `WeChatBotService` 与 `ish-scripts/wechat_bind.sh`。

    /// 总开关。**出厂关** —— 要先把内置 Linux 跑通、扫码绑上才有意义。
    @Published var weChatBotEnabled: Bool {
        didSet { UserDefaults.standard.set(weChatBotEnabled, forKey: Key.weChatBotEnabled) }
    }

    /// 后台静音保活。**出厂关** —— 这条常驻轮询跑在 guest 里，不开保活的话
    /// App 一进后台被挂起，轮询也就停了。
    @Published var weChatBotKeepAlive: Bool {
        didSet { UserDefaults.standard.set(weChatBotKeepAlive, forKey: Key.weChatBotKeepAlive) }
    }

    /// 扫码绑定后拿到的 bot token。**只进钥匙串**（它是凭证，不能落 UserDefaults）。
    @Published var weChatBotToken: String {
        didSet { Keychain.set(weChatBotToken, for: Key.weChatBotTokenKeychain) }
    }

    /// ilink_bot_id。**不是密钥**，明文放这儿，界面用来显示「绑的是哪个 bot」。
    @Published var weChatBotILinkID: String {
        didSet { UserDefaults.standard.set(weChatBotILinkID, forKey: Key.weChatBotILinkID) }
    }

    /// 绑定时间（unix 秒）。0 = 还没绑过。
    @Published var weChatBotBoundAt: Double {
        didSet { UserDefaults.standard.set(weChatBotBoundAt, forKey: Key.weChatBotBoundAt) }
    }

    // MARK: - QQ 机器人：发注册码
    //
    // 用户在 QQ 里发「注册」就能领一张注册码，**一个 QQ 一张**。
    //
    // ⚠️ 为什么要"群里拿口令、私聊换码"两步（见 QQCodeGate 里的详解）：
    // 官方**没有**可用的「查群成员」接口（群成员列表还在内邀），而且
    // 私聊用的是 user_openid、群聊用的是 member_openid，**是两个不同的值** ——
    // 所以在私聊里没法反查对方是不是群成员。
    // 于是把"证明他在群里"搬回群里做：他能在群里 @ 到机器人，这件事本身就是证据。

    /// 总开关。**出厂关** —— 这是一条"往外发东西"的功能，
    /// 钥匙没填就打开，只会让他每次发「注册」都收到一句报错。
    @Published var qqBotCodeEnabled: Bool {
        didSet { UserDefaults.standard.set(qqBotCodeEnabled, forKey: Key.qqBotCodeEnabled) }
    }

    /// 触发词。默认「注册」，用户想换成什么都行。
    @Published var qqBotCodeKeyword: String {
        didSet { UserDefaults.standard.set(qqBotCodeKeyword, forKey: Key.qqBotCodeKeyword) }
    }

    /// 服务器发码钥匙。**只进钥匙串**。
    ///
    /// 它不在公开仓库里，也不走 GitHub Secrets —— 用户从自己的管理后台
    /// （`AevisHosts.accountWeb(AevisHosts.adminPath)`）复制过来填一次。
    /// 少一个要他配置的地方。
    @Published var qqBotCodeKey: String {
        didSet { Keychain.set(qqBotCodeKey, for: Key.qqBotCodeKeyKeychain) }
    }

    /// 哪些群能领注册码。**空 = 不限**（机器人所在的群都行）。
    /// 存 JSON 数组 —— UserDefaults 不认 [String] 这种自定义类型。
    @Published var qqBotCodeGroups: [String] {
        didSet {
            let data = try? JSONEncoder().encode(qqBotCodeGroups)
            UserDefaults.standard.set(data, forKey: Key.qqBotCodeGroups)
        }
    }

    // MARK: - 账号（给「以后那个服务器」留的）
    //
    // 用户说「到时候会拿新的服务器跟你对接」。所以现在**只做接口层**：
    // 地址他自己填、留空就是未连接，本地功能一样都不少。

    /// 账号服务器地址。**出厂就内嵌**，用户不用自己填。
    ///
    /// 2026-09-25 用户明确：「账号直接就内嵌了嘛，不用自己去调，因为我就是卖这个」——
    /// 这个 App 是他卖出去的成品，让买家去填一个服务器地址属于把内部决定推给用户。
    /// 地址只在 `AevisHosts` 里定义一处，这里引用它。
    @Published var accountServerURL: String {
        didSet { UserDefaults.standard.set(accountServerURL, forKey: Key.accountServerURL) }
    }

    /// 内嵌的账号服务器。**域名在 `AevisHosts.swift` 里改**，别在这儿写字面量
    /// （2026-09-26：换域名时发现 6 处都写死了旧域名，漏一处就是一批用户登不进去）。
    static let builtInAccountServer = AevisHosts.accountBase

    /// 登录后的 token。**只进钥匙串**，和 API Key 一个待遇。
    @Published var accountToken: String {
        didSet { Keychain.set(accountToken, for: Key.accountTokenKeychain) }
    }

    /// token 的到期时刻（Unix 秒）。0 表示没记录。
    @Published var accountExpiresAt: Double {
        didSet { UserDefaults.standard.set(accountExpiresAt, forKey: Key.accountExpiresAt) }
    }

    /// 登录账号的**完整邮箱**。
    ///
    /// 为什么本地要记一份：4-4 的 `/v1/me` **故意只回打码邮箱**（`p***@aevis.cn`），
    /// 而界面（「我的」页、资料卡）要显示完整的那一个。完整值只在
    /// `/v1/auth/login/email` 的响应里出现过一次，所以那时就存下来。
    @Published var accountEmail: String {
        didSet { UserDefaults.standard.set(accountEmail, forKey: Key.accountEmail) }
    }

    /// 这台设备通过授权了没有。**一旦为真就一直为真** ——
    /// 这是「一个账号一个设备码」那条规矩的本地凭据，不是每次都联网问。
    @Published var deviceAuthorized: Bool {
        didSet { UserDefaults.standard.set(deviceAuthorized, forKey: Key.deviceAuthorized) }
    }

    /// 授权时绑的账号（打码后的邮箱），只用来在界面上说清楚"绑在谁那儿"。
    @Published var deviceAuthorizedAccount: String {
        didSet {
            UserDefaults.standard.set(deviceAuthorizedAccount, forKey: Key.deviceAuthorizedAccount)
        }
    }

    /// 通话时「你停顿多久才算这一句说完了」。
    ///
    /// 用户报过：说完话只停一下下（1 秒出头）ta就接了，像是在抢话。
    /// 现在默认 **2.5 秒**，并且设置里给三档 —— 这个只他本人体感最准，
    /// 不该由我们定死。
    @Published var callSilenceSeconds: Double {
        didSet { UserDefaults.standard.set(callSilenceSeconds, forKey: Key.callSilenceSeconds) }
    }

    // MARK: - 第三方登录凭据

    /// 网易云的 Cookie。**只进钥匙串**，和 API Key 一个待遇。
    @Published var neteaseCookie: String {
        didSet { Keychain.set(neteaseCookie, for: Key.neteaseCookieKeychain) }
    }

    // MARK: - 百度网盘

    /// 百度网盘开放平台的应用凭据。
    ///
    /// **SecretKey 也进钥匙串** —— 它能换 token，和 Cookie、API Key 一个待遇。
    /// 为什么要用户自己申请：App 拿不到"用户的网盘"，
    /// 必须由开发者应用出面走一次 OAuth 授权，这是百度的规矩。
    @Published var baiduPanAppKey: String {
        didSet { Keychain.set(baiduPanAppKey, for: Key.baiduPanAppKey) }
    }

    @Published var baiduPanSecretKey: String {
        didSet { Keychain.set(baiduPanSecretKey, for: Key.baiduPanSecretKey) }
    }

    /// 授权后拿到的通行证（约 30 天）和用来续期的 refresh_token。
    @Published var baiduPanToken: String {
        didSet { Keychain.set(baiduPanToken, for: Key.baiduPanToken) }
    }

    @Published var baiduPanRefreshToken: String {
        didSet { Keychain.set(baiduPanRefreshToken, for: Key.baiduPanRefreshToken) }
    }

    /// 授权完成后百度往哪跳。
    ///
    /// 默认 `oob`：百度会把**授权码直接显示在页面上**，用户复制回来就能用。
    /// 开发者后台如果登记的是内网地址（`http://192.168.x.x/...`），
    /// 手机上多半打不开那个页面 —— 但地址栏里会带 `?code=xxx`，
    /// 复制出来一样能用。所以两种情况这个字段都不用改，
    /// 填成跟后台一致的那个值就行。
    @Published var baiduPanRedirect: String {
        didSet { UserDefaults.standard.set(baiduPanRedirect, forKey: Key.baiduPanRedirect) }
    }

    /// 通行证到期时刻（Unix 秒）。0 表示还没授权过。
    @Published var baiduPanExpiresAt: Double {
        didSet { UserDefaults.standard.set(baiduPanExpiresAt, forKey: Key.baiduPanExpiresAt) }
    }

    /// 最近一次授权失败的原因原文，直接显示给用户。
    @Published var baiduPanLastError: String {
        didSet { UserDefaults.standard.set(baiduPanLastError, forKey: Key.baiduPanLastError) }
    }

    // MARK: - 自动同步（聊天记录 → 网盘）
    //
    // ⭐ 2026-10-03 老板要的：「每次退出这个 App 就把聊天记录备份到百度网盘，
    //    登录其他设备的话就从网盘恢复，还有实时同步 —— 每发一句话就同步过去。」
    //    真正干活的在 `AutoSync`，这里只是两个开关。

    /// 开着就每说一句（去抖几秒）把聊天记录同步到网盘。
    @Published var autoSyncEnabled: Bool {
        didSet { UserDefaults.standard.set(autoSyncEnabled, forKey: Key.autoSyncEnabled) }
    }

    /// 换设备时（本机还是空的）自动从网盘把聊天记录拉回来。
    ///
    /// ⚠️ 只在**本机还没有人和聊天**的时候才动手 —— 见 `AutoSync.autoRestoreIfNewDevice()`。
    ///    这条不能反：本地有数据还自动恢复，等于把用户正在用的记录覆盖掉。
    @Published var autoRestoreEnabled: Bool {
        didSet { UserDefaults.standard.set(autoRestoreEnabled, forKey: Key.autoRestoreEnabled) }
    }

    /// ⭐ 2026-10-04：登录之后那条「把东西存到你自己的网盘」的引导**只弹一次**。
    ///
    /// 弹之前先把它置 true —— 用户点了「以后再说」也算弹过，不再打扰。
    /// （落盘存，跨启动有效；跟 `AutoSync.lastSyncKey` 一个写法。）
    @Published var panGuideShown: Bool {
        didSet { UserDefaults.standard.set(panGuideShown, forKey: Key.panGuideShown) }
    }

    private static var backgroundFileURL: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("aevis-background.img")
    }

    /// 「开始页背景」图存这儿。和聊天那份是**两个文件**，各改各的互不影响。
    private static var startBackgroundFileURL: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("aevis-start-background.img")
    }

    /// 朋友圈封面（用户自己挑的图）。
    static var momentCoverFileURL: URL {
        Self.storageURL("aevis-moment-cover.img")
    }

    /// 应用支持目录里的一个文件（背景图、朋友圈封面都放这儿）。
    static func storageURL(_ name: String) -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent(name)
    }

    /// DeepSeek 于 **2026-07-24** 停用的两个模型别名。
    ///
    /// 官方公告（api-docs.deepseek.com/zh-cn/updates/）：「旧有的 API 接口的两个模型名
    /// deepseek-chat 与 deepseek-reasoner 将于三个月后(2026-07-24)停止使用。」
    /// 新名字是 `deepseek-v4-flash` / `deepseek-v4-pro`，**base_url 不变**。
    ///
    /// 🔴 留这份清单是为了**迁移老存档**，不是为了继续用它们 ——
    ///    光改 `defaultModel` 救不到老用户，他们手机里 UserDefaults 已经存着旧名了。
    private static let retiredDeepSeekAliases: Set<String> = [
        "deepseek-chat", "deepseek-reasoner"
    ]

    private init() {
        let defaults = UserDefaults.standard
        baseURL = defaults.string(forKey: Key.baseURL) ?? "https://api.deepseek.com/v1"
        // ⚠️ 这里必须和 `ProviderPreset.defaultModel` 的 DeepSeek 档保持一致 ——
        //    `deepseek-chat` 已于 2026-07-24 停用（见上面那段注释）。
        model = defaults.string(forKey: Key.model) ?? "deepseek-v4-flash"
        modelList = defaults.stringArray(forKey: Key.modelList) ?? []
        apiKey = Keychain.get(Key.llmKeychain) ?? ""
        providerPreset = ProviderPreset(rawValue: defaults.string(forKey: Key.providerPreset) ?? "") ?? .deepseek

        // ⚠️⚠️ 「把老存档里已停用的模型名换掉」那段迁移**挪到 init 的最末尾**了（见本函数结尾）。
        //    它要读 `providerPreset` / `baseURL` / `model`，而这几个都是带 `didSet` 的
        //    `@Published`：Swift 走保守路径，**在所有存储属性赋值完之前**碰 `self` 就报
        //    `'self' used in property access 'X' before all stored properties are initialized`。
        //    🔴 build-155 / build-156 连续挂在这一点上 —— **别再把它往前面挪**。

        // ⚠️ 出厂默认 **`.medium`** —— 必须跟 `LLMConfig.reasoning` 的默认值保持一致。
        //    只改上面那个默认值是不够的：`settings.llm` 用的是这个 `@Published` 属性，
        //    而它从 UserDefaults 读，没存过时落到这里。两处要一起改。
        reasoningBudget = ReasoningBudget(rawValue: defaults.string(forKey: Key.reasoningBudget) ?? "") ?? .medium
        // ⚠️ 0.0.108：出厂默认从 40 降成 **25**（用户口径）。
        //    光改默认值**覆盖不到老用户** —— 他们手机里已经存着 40。
        //    判据：存的就是 40（= 旧出厂值）⇒ 视为"没自己拖过滑杆"，迁到 25；
        //    存的是别的数（用户真调过）⇒ 一律不动。
        if let stored = defaults.object(forKey: Key.contextLimit) as? Int, stored != 40 {
            contextLimit = stored
        } else {
            contextLimit = 25
        }
        autoTestOnLaunch = defaults.object(forKey: Key.autoTestOnLaunch) as? Bool ?? true
        homeStyle = defaults.string(forKey: Key.homeStyle) ?? "wechat"
        padDockSide = defaults.string(forKey: Key.padDockSide) ?? "left"
        if let data = defaults.data(forKey: Key.searchSources),
           let decoded = try? JSONDecoder().decode([SearchSource].self, from: data),
           !decoded.isEmpty {
            searchSources = decoded
        } else {
            searchSources = SearchSource.builtIn
        }
        activeSearchSource = defaults.string(forKey: Key.activeSearchSource) ?? (SearchSource.builtIn.first?.name ?? "必应")
        speakerEnabled = defaults.object(forKey: Key.speakerEnabled) as? Bool ?? false
        voiceMessageEnabled = defaults.object(forKey: Key.voiceMessageEnabled) as? Bool ?? false
        speechRate = defaults.object(forKey: Key.speechRate) as? Double ?? 0.48
        ttsMode = TTSMode(rawValue: defaults.string(forKey: Key.ttsMode) ?? "") ?? .system
        ttsBaseURL = defaults.string(forKey: Key.ttsBaseURL) ?? ""
        ttsModel = defaults.string(forKey: Key.ttsModel) ?? "tts-1"
        ttsVoice = defaults.string(forKey: Key.ttsVoice) ?? ""
        ttsVoices = defaults.stringArray(forKey: Key.ttsVoices) ?? []
        ttsAPIKey = Keychain.get(Key.ttsKeychain) ?? ""
        useGlass = defaults.object(forKey: Key.useGlass) as? Bool ?? true
        glassStyle = GlassStyle(rawValue: defaults.string(forKey: Key.glassStyle) ?? "") ?? .standard
        // 出厂状态：我的气泡实心跟着主题色；ta 的气泡**实心、跟卡片同色**
        // （`colorIndex == -2`）。2026-12 用户说气泡「有点透透的」——
        // 玻璃那档在浅色背景上几乎能看见后面的字，跟旁边的卡片不是一套东西。
        // 老用户存过的选择一律不动。
        myBubble = Self.loadLook(forKey: Key.myBubble) ?? BubbleLook(style: .solid, colorIndex: -1)
        aiBubble = Self.loadLook(forKey: Key.aiBubble) ?? BubbleLook(style: .solid, colorIndex: -2)
        showMyAvatar = defaults.object(forKey: Key.showMyAvatar) as? Bool ?? true
        showAiAvatar = defaults.object(forKey: Key.showAiAvatar) as? Bool ?? true
        bubbleFontSize = defaults.object(forKey: Key.bubbleFontSize) as? Double ?? 15.5
        cornerScale = defaults.object(forKey: Key.cornerScale) as? Double ?? 1.0
        tintStrength = defaults.object(forKey: Key.tintStrength) as? Double ?? 1.0
        fontColorIndex = defaults.object(forKey: Key.fontColorIndex) as? Int ?? 0
        simpleMode = defaults.object(forKey: Key.simpleMode) as? Bool ?? false
        // 背景样式：没显式存过 → 默认纯白；存过 → 原样读回来。
        // 不能直接 `?? .white` 一把梭：老用户已经存了 aurora 的，得保留他们的选择，
        // 别把正在用的背景偷偷换掉。backgroundStyle 只在 didSet 写 UserDefaults，
        // 所以「没改过 = 没存过」天然成立。
        // ⚠️⚠️ 这里**只准用局部变量**，绝对不许读 `self.backgroundStyle` 之类的已初始化属性：
        //    `AppSettings` 的 `@Published` 都带 `didSet`，Swift 会走保守路径，
        //    在**所有存储属性赋值完之前**禁止碰 `self`，否则报
        //    `'self' used in property access 'X' before all stored properties are initialized`。
        //    （0.0.106 第 1 轮就是这么挂的：3 处 error 全在 init 里读了 self。）
        let initialChatStyle: BackgroundStyle
        if defaults.object(forKey: Key.backgroundStyle) == nil {
            initialChatStyle = .white
        } else {
            initialChatStyle = BackgroundStyle(rawValue: defaults.string(forKey: Key.backgroundStyle) ?? "") ?? .white
        }
        backgroundStyle = initialChatStyle
        let initialChatDim = defaults.object(forKey: Key.backgroundDim) as? Double ?? 0.12
        backgroundDim = initialChatDim
        // ——— 「开始页背景」：一次性兼容迁移 ———
        //
        // 逻辑：没存过 → 跟聊天那套当前值（原样继承）；存过 → 按存的解析；兜底 `.white`。
        // 「聊天那套当前值」取自上面两个局部常量 `initialChatStyle` / `initialChatDim`
        // （不是读 self）—— 这样老用户升上来视觉 100% 不变。
        if defaults.object(forKey: Key.startBackgroundStyle) == nil {
            startBackgroundStyle = initialChatStyle
        } else {
            startBackgroundStyle = BackgroundStyle(rawValue: defaults.string(forKey: Key.startBackgroundStyle) ?? "") ?? .white
        }
        if defaults.object(forKey: Key.startBackgroundDim) == nil {
            startBackgroundDim = initialChatDim
        } else {
            startBackgroundDim = defaults.object(forKey: Key.startBackgroundDim) as? Double ?? 0.12
        }
        chatTheme = ChatTheme(rawValue: defaults.string(forKey: Key.chatTheme) ?? "") ?? .wechat
        emojiFrequency = EmojiFrequency(rawValue: defaults.string(forKey: Key.emojiFrequency) ?? "") ?? .moderate
        accentIndex = defaults.object(forKey: Key.accentIndex) as? Int ?? 0
        densityIndex = defaults.object(forKey: Key.densityIndex) as? Int ?? 1
        dynamicAccent = defaults.object(forKey: Key.dynamicAccent) as? Bool ?? false
        proactiveEnabled = defaults.object(forKey: Key.proactiveEnabled) as? Bool ?? false
        fixedTimesEnabled = defaults.object(forKey: Key.fixedTimesEnabled) as? Bool ?? false
        fixedTimes = defaults.stringArray(forKey: Key.fixedTimes) ?? ["09:00", "13:30", "22:30"]
        randomEnabled = defaults.object(forKey: Key.randomEnabled) as? Bool ?? false
        randomPerDay = defaults.object(forKey: Key.randomPerDay) as? Int ?? 2
        proactiveLines = defaults.stringArray(forKey: Key.proactiveLines) ?? []
        // 「ta打给你」默认**关**：一条会响的来电通知，不该在用户没要求时就排上。
        callEnabled = defaults.object(forKey: Key.callEnabled) as? Bool ?? false
        // 系统通话界面默认**开**（2026-10-31：用户已取得开发者账号与通话资格，
        // 真机签名带得上 `aps-environment` + `voip`，苹果那张卡能弹出来了）。
        // 旧注释说"侧载弹不出"——那是没开发者账号时的限制，现在解除了。
        systemCallUI = defaults.object(forKey: Key.systemCallUI) as? Bool ?? true
        // ta可以主动拨过来：默认**开**（接不接永远是你点一下说了算）。
        callProactive = defaults.object(forKey: Key.callProactive) as? Bool ?? true
        // ta的消息上灵动岛：默认**开**（挂机态在灵动岛角落留一个不起眼的小标记）。
        liveIsland = defaults.object(forKey: Key.liveIsland) as? Bool ?? true
        barkEnabled = defaults.object(forKey: Key.barkEnabled) as? Bool ?? false
        barkURL = defaults.string(forKey: Key.barkURL) ?? ""
        memoryEnabled = defaults.object(forKey: Key.memoryEnabled) as? Bool ?? true
        memoryExtractEvery = defaults.object(forKey: Key.memoryExtractEvery) as? Int ?? 12
        memoryInjectEnabled = defaults.object(forKey: Key.memoryInjectEnabled) as? Bool ?? true
        momentsEnabled = defaults.object(forKey: Key.momentsEnabled) as? Bool ?? true
        momentsPerDay = defaults.object(forKey: Key.momentsPerDay) as? Int ?? 2
        momentAutoReact = defaults.object(forKey: Key.momentAutoReact) as? Bool ?? true
        momentLikeMine = defaults.object(forKey: Key.momentLikeMine) as? Bool ?? true
        momentMaxComments = defaults.object(forKey: Key.momentMaxComments) as? Int ?? 1
        momentAutoReply = defaults.object(forKey: Key.momentAutoReply) as? Bool ?? true
        momentMaxReplies = defaults.object(forKey: Key.momentMaxReplies) as? Int ?? 1
        momentDMEnabled = defaults.object(forKey: Key.momentDMEnabled) as? Bool ?? true
        momentDMChance = defaults.object(forKey: Key.momentDMChance) as? Double ?? 0.4
        momentSignature = defaults.string(forKey: Key.momentSignature) ?? ""
        // ——— 朋友圈个性化（默认值刻意「不改变现状」：风格留空 = 自由发挥；
        //      四个时段都填 50 = 相对比例全是 1，等价于原来的平均间隔）———
        momentStylePrompt = defaults.string(forKey: Key.momentStylePrompt) ?? ""
        momentImageMode = defaults.string(forKey: Key.momentImageMode) ?? "none"
        momentMorningWeight = defaults.object(forKey: Key.momentMorningWeight) as? Int ?? 50
        momentNoonWeight = defaults.object(forKey: Key.momentNoonWeight) as? Int ?? 50
        momentEveningWeight = defaults.object(forKey: Key.momentEveningWeight) as? Int ?? 50
        momentNightWeight = defaults.object(forKey: Key.momentNightWeight) as? Int ?? 50
        momentFontScale = defaults.object(forKey: Key.momentFontScale) as? Double ?? 1.0
        momentDensityIndex = defaults.object(forKey: Key.momentDensityIndex) as? Int ?? 1
        momentTimeStyle = defaults.string(forKey: Key.momentTimeStyle) ?? "relative"
        momentCorner = defaults.object(forKey: Key.momentCorner) as? Double ?? 16
        // AI 权限：出厂总开关**开**、分类全开（一个都没关）。
        aiToolsEnabled = defaults.object(forKey: Key.aiToolsEnabled) as? Bool ?? true
        disabledToolCategories = defaults.stringArray(forKey: Key.aiToolsDisabled) ?? []
        companionEnabled = defaults.object(forKey: Key.companionEnabled) as? Bool ?? false
        companionInterval = defaults.object(forKey: Key.companionInterval) as? Double ?? 20
        defaultTab = AppSettings.sanitizeTab(defaults.string(forKey: Key.defaultTab))
        lockShortcutName = defaults.string(forKey: Key.lockShortcutName) ?? ""
        screenTimeShortcutName = defaults.string(forKey: Key.screenTimeShortcutName) ?? ""
        // ⚠️ 必须用 object(forKey:) 判「有没有设过」。
        // 直接 bool(forKey:) 在没设过时返回 false —— 而出厂值是 **true**（开），
        // 用错就把默认值反过来了。
        listenTogetherAutoStart = defaults.object(forKey: Key.listenTogetherAutoStart) as? Bool ?? true
        neteaseCookie = Keychain.get(Key.neteaseCookieKeychain) ?? ""
        qqBridgeToken = Keychain.get(Key.qqBridgeTokenKeychain) ?? ""
        qqBridgeEnabled = defaults.object(forKey: Key.qqBridgeEnabled) as? Bool ?? false
        qqBridgeURL = defaults.string(forKey: Key.qqBridgeURL) ?? ""
        // 出厂允许ta替你发 —— 这是这个功能的意义所在；不想让人替自己说话的可以关掉
        qqBridgeCanSend = defaults.object(forKey: Key.qqBridgeCanSend) as? Bool ?? true
        // QQ 官方机器人
        qqBotEnabled = defaults.object(forKey: Key.qqBotEnabled) as? Bool ?? false
        qqBotAppID = defaults.string(forKey: Key.qqBotAppID) ?? ""
        qqBotSecret = Keychain.get(Key.qqBotSecretKeychain) ?? ""
        qqBotSandbox = defaults.object(forKey: Key.qqBotSandbox) as? Bool ?? true
        // 出厂开：不开的话他在 QQ 里聊、App 进后台被挂起，ta就不回了
        qqBotKeepAlive = defaults.object(forKey: Key.qqBotKeepAlive) as? Bool ?? true
        // 微信机器人（本地 Linux）—— 两个开关都出厂关（要先把内置 Linux 跑通才有意义）
        weChatBotEnabled = defaults.object(forKey: Key.weChatBotEnabled) as? Bool ?? false
        weChatBotKeepAlive = defaults.object(forKey: Key.weChatBotKeepAlive) as? Bool ?? false
        // token 只进钥匙串；bot id / 时间只是展示用的，明文放 UserDefaults
        weChatBotToken = Keychain.get(Key.weChatBotTokenKeychain) ?? ""
        weChatBotILinkID = defaults.string(forKey: Key.weChatBotILinkID) ?? ""
        weChatBotBoundAt = defaults.double(forKey: Key.weChatBotBoundAt)
        qqBotCodeEnabled = defaults.object(forKey: Key.qqBotCodeEnabled) as? Bool ?? false
        qqBotCodeKeyword = defaults.string(forKey: Key.qqBotCodeKeyword) ?? "注册"
        qqBotCodeKey = Keychain.get(Key.qqBotCodeKeyKeychain) ?? ""
        // JSON 存 [String]：UserDefaults 只认 plist 里那几种类型，数组要自己编码
        if let data = defaults.data(forKey: Key.qqBotCodeGroups),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            qqBotCodeGroups = list
        } else {
            qqBotCodeGroups = []
        }
        // 内嵌地址：老用户存过的值优先（万一以后要临时指向别处），
        // 没存过就用出厂那个 —— 用户不需要知道也不需要填。
        let storedAccountServer = defaults.string(forKey: Key.accountServerURL) ?? ""
        accountServerURL = storedAccountServer.isEmpty ? Self.builtInAccountServer : storedAccountServer
        accountToken = Keychain.get(Key.accountTokenKeychain) ?? ""
        accountExpiresAt = defaults.double(forKey: Key.accountExpiresAt)
        accountEmail = defaults.string(forKey: Key.accountEmail) ?? ""
        deviceAuthorized = defaults.object(forKey: Key.deviceAuthorized) as? Bool ?? false
        deviceAuthorizedAccount = defaults.string(forKey: Key.deviceAuthorizedAccount) ?? ""
        // ⚠️ 必须用 object(forKey:) 判「有没有设过」—— 出厂值不是 0
        callSilenceSeconds = defaults.object(forKey: Key.callSilenceSeconds) as? Double ?? 2.5
        neteaseChannel = defaults.string(forKey: Key.neteaseChannel) ?? "plain"
        // 百度网盘凭据：**用户自己填的优先，没填就用编译时注入的那份**
        // （见 BuiltInSecrets 的说明：仓库里那份是空值，真值只在 CI 注入）。
        // 这样两种人都能用 —— 你自己填自己的，朋友拿到包直接开箱。
        let storedAppKey = Keychain.get(Key.baiduPanAppKey) ?? ""
        baiduPanAppKey = storedAppKey.isEmpty ? BuiltInSecrets.baiduPanAppKey : storedAppKey
        let storedSecret = Keychain.get(Key.baiduPanSecretKey) ?? ""
        baiduPanSecretKey = storedSecret.isEmpty ? BuiltInSecrets.baiduPanSecretKey : storedSecret
        baiduPanToken = Keychain.get(Key.baiduPanToken) ?? ""
        baiduPanRefreshToken = Keychain.get(Key.baiduPanRefreshToken) ?? ""
        baiduPanRedirect = defaults.string(forKey: Key.baiduPanRedirect) ?? "oob"
        baiduPanExpiresAt = defaults.double(forKey: Key.baiduPanExpiresAt)
        baiduPanLastError = defaults.string(forKey: Key.baiduPanLastError) ?? ""
        // ⭐ 自动同步默认**开**：老板要的就是"不用管它，自己一直在同步"。
        //    ⚠️ 默认值取 `?? true` 要小心 —— 老用户升级上来 UserDefaults 里没这个键，
        //       拿到的是默认值，所以"默认开"对老用户同样生效（这正是我们要的）。
        autoSyncEnabled = defaults.object(forKey: Key.autoSyncEnabled) as? Bool ?? true
        autoRestoreEnabled = defaults.object(forKey: Key.autoRestoreEnabled) as? Bool ?? true
        // ⭐ 网盘引导弹窗：默认**没弹过**（false）。
        panGuideShown = defaults.object(forKey: Key.panGuideShown) as? Bool ?? false
        // 同上：只准用局部变量读文件（init 里读 self 会报 "before all stored properties
        // are initialized"）。
        let chatData = try? Data(contentsOf: Self.backgroundFileURL)
        customBackgroundData = chatData
        // 「开始页背景」图：先读自己那份文件；**若为空、而聊天那份有图**，
        // 就把聊天那份复制一份过来（一次性）—— 保证两套初始完全一致，
        // 老用户升上来开始页不会突然变空。
        //
        // ⚠️ init 里给 @Published 属性赋值**不会触发 didSet**，
        //    所以这里得**手动**把文件写出去，不能指望 didSet 代劳。
        if let startData = try? Data(contentsOf: Self.startBackgroundFileURL) {
            startCustomBackgroundData = startData
        } else if let chatData {
            try? chatData.write(to: Self.startBackgroundFileURL, options: .atomic)
            startCustomBackgroundData = chatData
        } else {
            startCustomBackgroundData = nil
        }
        momentCoverData = try? Data(contentsOf: Self.momentCoverFileURL)

        // —— API 预设（放在 init 最末尾：这时候所有属性都已就位，才能调方法）——
        if let data = defaults.data(forKey: Key.apiProfiles),
           let list = try? JSONDecoder().decode([APIProfile].self, from: data) {
            apiProfiles = list
        } else {
            apiProfiles = []
        }
        activeProfileID = defaults.string(forKey: Key.activeProfile) ?? ""
        // 老用户升级上来：本地已经填着一套能用的配置，替他存成一个预设，
        // 免得他升级完发现"我的 API 怎么没了"（其实是没坏，只是没有预设）。
        if apiProfiles.isEmpty, !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            activeProfileID = saveCurrentAsProfile(name: "")
        }
        // 当前那套被删掉了 → 退回到排序后的第一个
        if !activeProfileID.isEmpty, activeProfile == nil {
            activeProfileID = sortedProfiles.first?.id ?? ""
        }

        // 🔴 2026-10-07 迁移：**把老存档里那个已停用的模型名换掉**。
        //
        //    ⚠️⚠️ 这段**必须待在 init 最末尾**（上面那句「才能调方法」同样适用于它）：
        //       它要读 `providerPreset` / `baseURL` / `model`，而这三个都是带 `didSet`
        //       的 `@Published` —— 在所有存储属性赋值完之前碰 `self`，Swift 直接报
        //       `'self' used in property access 'X' before all stored properties are initialized`。
        //       🔴 build-155 / build-156 连续挂在这一条上，别再往前面挪。
        //
        //    只改 `defaultModel` 是**救不到老用户的** —— 他们手机里 UserDefaults
        //    已经存着 `deepseek-chat` 了（老板这台就是）。留着它 = 每次请求都 400
        //    ⇒ 触发"卸工具"降级 ⇒ ta 变成只会聊天、张口就来。
        //
        //    ⚠️ 判据要**宽一点**：预设选的是 DeepSeek，**或者**地址就是 deepseek 域名
        //       （有些人是从"自定义"进去手填的 `api.deepseek.com`，预设字段还停在 .custom）。
        //       两种都算"这台在打 DeepSeek"，否则老板那台照样救不回来。
        //    ⚠️ 但**只认那两个已停用的别名**才换；用户填的别的名字一律不动 ——
        //       那可能是中转站的自定义名，动了会坏。
        //    ⚠️ 换完**要写回 UserDefaults**，否则每次冷启动都白算一遍。
        let looksLikeDeepSeek = providerPreset == .deepseek
            || baseURL.lowercased().contains("deepseek")
        if looksLikeDeepSeek, Self.retiredDeepSeekAliases.contains(model) {
            model = "deepseek-v4-flash"
            defaults.set(model, forKey: Key.model)
        }
    }

    // MARK: - 派生

    var isConfigured: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var accentColor: Color {
        // 用户勾了「主题色跟着 ta 的头像走」而且真取到了颜色，就用它；
        // 取不到（没设头像 / 取色失败）就老老实实回到他挑的那一个 —— 不能变透明。
        if dynamicAccent, let avatarTint { return avatarTint }
        let index = min(max(accentIndex, 0), Self.accentPalette.count - 1)
        return Self.accentPalette[index]
    }

    /// 界面密度：紧凑 / 标准 / 宽松。
    /// 只作用在**间距和留白**上 —— 字号另有开关，这两件事别混在一起。
    var densityScale: Double {
        switch min(max(densityIndex, 0), 2) {
        case 0: return 0.82
        case 2: return 1.22
        default: return 1.0
        }
    }

    static let densityNames = ["紧凑", "标准", "宽松"]

    /// 从一张图里取主色。
    ///
    /// 做法很省：把整张图**平均成一个像素**（`CIAreaAverage`），再把这个
    /// 平均色往「能当主题色用」的方向调一下 —— 平均色往往发灰，
    /// 直接拿来做主题色会显得脏。
    ///
    /// 只在头像变化时调一次，不在渲染路径上。
    static func dominantColor(of image: UIImage) -> Color? {
        #if canImport(UIKit)
        guard let ciImage = CIImage(image: image), !ciImage.extent.isEmpty else { return nil }

        guard let filter = CIFilter(name: "CIAreaAverage") else { return nil }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: ciImage.extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return nil }

        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        let base = UIColor(
            red: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )

        // 提饱和度、把亮度夹到「能用」的区间 —— 太暗会看不清，太亮会发白
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)

        return Color(
            hue: Double(hue),
            saturation: Double(min(0.85, max(0.45, saturation))),
            brightness: Double(min(0.95, max(0.55, brightness)))
        )
        #else
        return nil
        #endif
    }

    // MARK: - 从头像取主题色

    /// 从头像图里取一个主色当主题色。
    ///
    /// ⚠️ **不能在 `accentColor` 里现算** —— 那个属性被几十处界面读，
    /// 每次都跑一遍 CoreImage 会把界面拖死。所以只在头像变化时算一次，
    /// 结果放在 `avatarTint` 里。
    func refreshAvatarTint(from image: UIImage?) {
        guard dynamicAccent else { return }
        guard let image else {
            avatarTint = nil
            return
        }
        avatarTint = Self.dominantColor(of: image)
    }

    /// 正文文字的颜色。用户挑的那个。
    var fontColor: Color {
        let index = min(max(fontColorIndex, 0), Self.fontColorPalette.count - 1)
        return Self.fontColorPalette[index]
    }

    /// 一侧气泡该用哪个颜色。
    ///
    /// - `-2`：**跟卡片同色**（浅色下是卡片白、深色下是卡片黑）——
    ///   2026-12 起的出厂值，目的是让气泡和列表卡片是同一套材料；
    /// - `-1`：跟随主题色；
    /// - `>= 0`：`bubblePalette` 的下标。
    func bubbleColor(_ look: BubbleLook) -> Color {
        if look.colorIndex == -2 {
            return Color(UIColor { trait in
                trait.userInterfaceStyle == .dark
                    ? UIColor(red: 0.118, green: 0.114, blue: 0.149, alpha: 1) // #1E1D26
                    : UIColor(red: 1, green: 1, blue: 1, alpha: 1)
            })
        }
        guard look.colorIndex >= 0 else { return accentColor }
        let index = min(look.colorIndex, Self.bubblePalette.count - 1)
        return Self.bubblePalette[index]
    }

    /// 给人看的颜色名，界面上标一下当前选的是哪个。
    func bubbleColorName(_ look: BubbleLook) -> String {
        if look.colorIndex == -2 { return "跟卡片同色" }
        guard look.colorIndex >= 0 else { return "跟随主题色" }
        let index = min(look.colorIndex, Self.bubbleColorNames.count - 1)
        return Self.bubbleColorNames[index]
    }

    /// 把一套气泡外观写进 UserDefaults。
    private static func store(_ look: BubbleLook, forKey key: String) {
        guard let data = try? JSONEncoder().encode(look) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    private static func loadLook(forKey key: String) -> BubbleLook? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(BubbleLook.self, from: data)
    }

    /// 模型调用参数快照。
    ///
    /// ★ 2026-10-31：**不再让用户自己填 API Key 和接口地址**。
    /// 用户 2026-10-31 原话：「我们的那个 API 就取消啊，把那个积分顶替掉那个 API，
    /// 用我们云端的那个 API，云端的大模型……让用户自己选择」。
    ///
    /// 所以这里固定走**我们自己的云端网关**（`AevisHosts.accountBase`），
    /// 鉴权用**账号 token**（不是 DeepSeek 的 key），费用从**积分**里扣。
    /// 模型由用户在设置里从云端下发的列表里挑（`CloudModelStore.selectedID`）。
    ///
    /// ⚠️ 这里**不再读** `baseURL` / `apiKey` / `model` 三个用户填的值 ——
    ///    但 `tts` 仍会回落到 `baseURL`（外接语音地址是另一回事，用户自己填）。
    var llm: LLMConfig {
        LLMConfig(
            baseURL: AevisHosts.accountBase,
            apiKey: accountToken,
            // ⚠️ 用**非隔离的静态**存取器 —— `llm` getter 不在 MainActor 上。
            model: CloudModelStore.selectedID,
            reasoning: reasoningBudget,
            contextLimit: contextLimit
        )
    }

    /// 语音参数快照。外接语音的地址与 Key 留空时自动沿用模型那套，
    /// 这样大多数中转站不用重复填。
    var tts: TTSConfig {
        let url = ttsBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ttsAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = ttsModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return TTSConfig(
            mode: ttsMode,
            baseURL: url.isEmpty ? baseURL : url,
            apiKey: key.isEmpty ? apiKey : key,
            model: name.isEmpty ? "tts-1" : name,
            voice: ttsVoice,
            rate: speechRate
        )
    }
}
