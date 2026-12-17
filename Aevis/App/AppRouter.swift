import Foundation

/// 全局的界面跳转信号。
///
/// 为什么要有它：设置、朋友圈、一起听、通话这几个面板原来都挂在聊天页上，
/// 而聊天页现在是「从会话列表点进去」的**二级页面** ——
/// 可截图自检需要在**启动时**就把设置打开，那时聊天页根本还没出现。
///
/// 所以把这些「要弹哪个面板」提到根视图上，谁都能发这个信号：
/// 二级页面能发，根视图也能发，截图自检的启动参数也走这里。
final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    // ⚠️ 这几个 `didSet` 是**全量操作埋点**的一半（用户 2026-09-26 要求
    // 「不管点了哪个按键都要记起来」）：所有弹层/全屏都得经过这里，
    // 在这一处记 = 这几个面板的开关一个都不会漏。
    // 各页面自己的出现走 `.aevisScreen(_:)`。
    @Published var showSettings = false {
        didSet { track("设置", showSettings) }
    }
    @Published var showMoments = false {
        didSet { track("朋友圈", showMoments) }
    }
    @Published var showCall = false {
        didSet { track("通话", showCall) }
    }
    /// 全屏播放器（仿网易云那个封面转盘）。**在列表里点一首歌就弹它。**
    ///
    /// ⚠️ **它同时就是「一起听」的界面**（2026-10-01 用户拍板）。
    /// 以前另有一个 `showTogether` 开 `TogetherView`（三张设置卡片），
    /// 用户说「把一起听砍掉，做成官网那样的界面」「现在的不好用」——
    /// 于是 `showTogether` 和 `TogetherView` 一起删了，
    /// 发现页 / 聊天加号 / 通话申请这几处的「一起听」**全部改成开这个**。
    /// 形态选择和找歌都搬进来了，见 `PlayerView`。
    @Published var showPlayer = false {
        didSet { track("播放器", showPlayer) }
    }

    /// 打开设置时**直接落到哪一张卡**（nil 就是完整的设置页）。
    ///
    /// 「ta申请看屏幕」点同意之后要用这条：iOS 不允许 App 自己开录屏，
    /// 只有陪伴卡里那个系统按钮点得动，所以得把人送到那一张卡前面。
    @Published var settingsFocus: String?

    private func track(_ name: String, _ opened: Bool) {
        BlackBox.log(opened ? "⇢ 打开 \(name)" : "⇠ 关掉 \(name)")
    }

    /// 「ta 邀请一起听，用户点了接受」这个**一次性信号**（2026-12）。
    ///
    /// 为什么不用 `showPlayer` 一个标志搞定：`showPlayer` 只说明"打开播放器"，
    /// 而用户设的「放歌就一起听」开关可能是关的 —— 但**他刚点了「一起听」**，
    /// 那就是最明确的同意，必须真的进房间，不能只是把播放器打开。
    /// `PlayerView.onAppear` 读到它 → 强制 `together.start()` → 立刻清回 false。
    ///
    /// ⚠️ 故意不是 `@Published`：它不驱动界面，只是两处之间递一个"这次要强制开始"。
    var listenInviteAccepted = false

    // MARK: - 一起听

    /// **所有「ta 邀请的一起听」被接受时都走这里。**
    ///
    /// 现在只有一处调用：根视图那张 `ListenInviteCard` 的「一起听」按钮。
    /// 把"置标志 + 开播放器"合成一步，免得以后多一个入口时漏掉其中一半
    /// （只开播放器不置标志 = 点了接受却什么都没开始，用户只会觉得没反应）。
    func startListenTogether() {
        listenInviteAccepted = true
        showPlayer = true
    }

    // MARK: - 打通话

    /// **所有"要打电话"的入口都走这里。**
    ///
    /// 通话能从五个地方拉起来：聊天加号、发现页、ta主动提的申请条、
    /// `aevis://call` 快捷指令、通知上的「接听」。
    /// 加了「系统来电界面」之后，这几处的行为必须**一模一样** ——
    /// 系统界面那一步在 `CallService.start()` 里（那是唯一真正开始通话的地方），
    /// 所以这里只负责"把那一屏调出来"，但它同时是**唯一的说明处**：
    /// 想确认"打一通电话会发生什么"，看这一行就够。
    func startCall() {
        showCall = true
    }

    private init() {}
}
