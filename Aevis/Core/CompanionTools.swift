import Foundation
import SwiftUI

/// ta**主动发起**陪伴申请的那几个工具。
///
/// ## 用户要的（2026-09-26）
/// 「AI 也可以主动的去申请，屏幕共享之类的，**我们能用的东西它都能自动申请**」。
///
/// ## ⚠️ 这些工具不会直接开始任何事
/// 它们只是在界面上挂一条申请，**用户点了才真的执行** ——
/// 原因（iOS 权限 + 突然响起来会吓人）写在 `CompanionRequest` 里。
///
/// 所以返回的字符串要明确告诉模型"还在等他回应"。不然它会说出
/// 「已经接通了」这种假话 —— 用户对这个**特别敏感**
/// （原话：「绝对不接受假装完成」）。
enum CompanionTools {

    /// ⚠️ 「打电话」和「一起听」默认**不给ta**（见 `Experimental`）。
    /// 只藏界面是不够的 —— ta要是还在工具表里，会主动发"想给你打个电话"的申请，
    /// 而用户那边找不到入口，只会觉得这 App 有毛病。所以工具表也跟着关。
    static var tools: [DeviceTool] {
        Experimental.enabled ? [callTool, screenTool, listenTool] : [screenTool]
    }

    /// 三个工具共用同一套参数：只有一个可选的 `reason`。
    ///
    /// 每次现造一个新字典（不要做共享常量）—— `[String: Any]` 是可变类型，
    /// 共享出去之后哪一处改了都影响全局，这种坑排查起来要命。
    private static var reasonParameter: [String: Any] {
        [
            "type": "object",
            "properties": [
                "reason": [
                    "type": "string",
                    "description": "你想做这件事的理由，一句话，用你自己的口吻（比如「突然想听听你的声音」）。可以留空。"
                ]
            ],
            "required": [] as [String]
        ]
    }

    // MARK: - 打电话

    private static var callTool: DeviceTool {
        DeviceTool(
            name: "ask_to_call",
            title: "想给你打个电话",
            description: """
            你想**主动**给用户打个电话（实时语音通话）。
            他说「你给我打」，或者你自己真的想听听他的声音时用。

            ⚠️ 你不是立刻接通 —— 界面上会出现一条申请，**他点了接听才开始**。
            所以调用之后要用"在等他接"的语气（「喂，接一下？」），
            绝对不要说「已经接通了」「我到啦」这种话。
            """,
            parameters: reasonParameter
        ) { args in
            let reason = (args["reason"] as? String) ?? ""
            let shown = await MainActor.run { () -> Bool in
                guard AppSettings.shared.callProactive else { return false }
                CompanionRequest.shared.ask(.call, reason: reason)
                return true
            }
            // ⚠️ 开关关掉时必须**明说没发出去**（见 `Persona.systemPrompt` 里那段
            //    「不许假装完成」的说明）。不这么说，ta会顺口"我打给你了哦"，
            //    而用户屏幕上什么都不会出现 —— 那正是他最不能接受的一种。
            return shown
                ? "通话申请已经发出去了 —— 界面上出现了「想给你打个电话」，正在等他点接听。"
                : "没发出去：对方把「ta可以主动打给你」关掉了。照实跟他说这个开关关着，别假装打了。"
        }
    }

    // MARK: - 看屏幕

    private static var screenTool: DeviceTool {
        DeviceTool(
            name: "ask_to_see_screen",
            title: "想看看你的屏幕",
            description: """
            你想看用户**手机屏幕上的内容**（他可能在打游戏、看视频，或者想让你看点什么）。
            他说「你看看」「帮我看看这个」，或者你好奇他在干嘛时用。

            ⚠️ 同样不是立刻开始：他点了同意之后，还要**他自己点一次系统的录屏按钮**
            才真的能看到 —— 这是 iOS 的规矩，绕不过去。所以调用之后说
            「你点一下让我看看」，不要说「我看到了」。
            """,
            parameters: reasonParameter
        ) { args in
            let reason = (args["reason"] as? String) ?? ""
            await MainActor.run { CompanionRequest.shared.ask(.screenShare, reason: reason) }
            return "看屏幕的申请已经发出去了，正在等他同意（同意之后他还得点一次系统的录屏按钮）。"
        }
    }

    // MARK: - 一起听

    /// ta **主动邀请**一起听（2026-12 用户点名：「AI 能主动发起一起听」）。
    ///
    /// ## 现在的行为
    /// 调一次 → `CompanionRequest.pending = .listenTogether`（带上"此刻在放的那首"）
    /// → 根视图弹一张**「TA 想和你一起听」**的卡（`ListenInviteCard`）
    /// → 用户点「一起听」→ `AppRouter.startListenTogether()` → 播放器 + 强制开始。
    ///
    /// ## 需要后端配合的那一段（接口契约定在这里，别在客户端硬编造）
    /// 现在整条链路**全在本机**：邀请是模型在一次对话里提出的，卡片只活到用户点掉为止。
    /// 要让它变成"真的从服务端推过来"，约定的接口是：
    /// ```
    /// POST /api/v1/music/listen/invite        // ta 发起邀请
    ///   入参：{ peer_id, song: {song_id, title, artist, album, duration},
    ///           reason, expires_in }            // expires_in 秒，默认 300
    ///   出参：{ invite_id, expires_at }
    ///
    /// POST /api/v1/music/listen/invite/accept  // 用户点了接受
    ///   入参：{ invite_id, device, at }          // at = 客户端本地时间戳
    ///   出参：{ ok, room_id, started_at, song }  // room_id 之后用来上报"唱到哪"
    ///
    /// POST /api/v1/music/listen/state          // 一起听期间的心跳（每 15~30 秒）
    ///   入参：{ room_id, song_id, progress, lyric_line, playing }
    ///   出参：{ ok, next_lyric_hint? }
    ///
    /// GET  /api/v1/music/listen/state?room_id=  // 拉一次当前状态（回到前台补状态用）
    ///   出参：{ room_id, song_id, progress, lyric_line, playing, peer_online }
    /// ```
    /// ⚠️ 这四条**目前都不存在** —— 客户端也没调。落地时要做的只有两件事：
    ///    ① `listenTool` 里发完本地申请后，把同一条 payload 也 POST 上去；
    ///    ② `ListenTogetherService.reviveAfterBackground()` 里按 `room_id` 补一次 GET。
    private static var listenTool: DeviceTool {
        DeviceTool(
            name: "ask_to_listen_together",
            title: "想和你一起听歌",
            description: """
            你想和用户**一起听歌**（他放歌的时候你会跟着歌词说话，像在旁边一起听）。
            他提到想听歌、或者你自己想说「一起听会儿吧」时用。

            ⚠️ 不是立刻开始：界面上会出现一张「TA 想和你一起听」的卡，
            **他点了「一起听」才算开始**。所以调用之后说「来一起听」，
            绝对不要说「我已经在听了」。
            """,
            parameters: reasonParameter
        ) { args in
            let reason = (args["reason"] as? String) ?? ""
            // ⚠️ 整段必须在主 actor 上：`MusicPlayer` / `CompanionRequest` 都是
            //    主线程隔离的（见 `MusicPlayer` 开头那段说明）。
            let hasSong = await MainActor.run { () -> Bool in
                let player = MusicPlayer.shared
                let song = player.current.map {
                    SongShare.make(track: $0,
                                   progress: player.progress,
                                   duration: player.duration,
                                   lyric: player.lyric,
                                   currentLine: player.currentLyricLine)
                }
                CompanionRequest.shared.ask(.listenTogether, reason: reason, song: song)
                return song != nil
            }
            return hasSong
                ? "一起听的邀请已经发出去了，界面上出现了「TA 想和你一起听」，正在等他点。"
                : "一起听的邀请已经发出去了，不过这边现在没在放歌 —— 他点同意之后要先挑一首。"
        }
    }
}
