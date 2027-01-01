package com.aevis.android

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n
import com.aevis.android.data.Api
import com.aevis.android.ui.AevisTheme
import com.aevis.android.ui.LoginScreen
import com.aevis.android.ui.Shell
import com.aevis.android.ui.WebLoginDialog
import com.aevis.android.ui.WebLoginRequest

class MainActivity : ComponentActivity() {

    /** 充值回跳：`aevis://pay?order=…`（易支付付完把浏览器带回 App）。*/
    private val payReturn = mutableStateOf(0)

    /** 登录态。放在 Activity 上而不是 inside setContent —— 深链回调要能改它。 */
    private val signedInState = mutableStateOf(false)

    /** 网页要求授权登录时的确认框（2026-11-13）。null = 不显示。 */
    private val webLoginReq = mutableStateOf<WebLoginRequest?>(null)
    private val webLoginBusy = mutableStateOf(false)

    /**
     * 第三方（聚集中转）首次登录提示：`need_email=1` 时后端给的是占位邮箱
     * `uz6_wx_xx@aevis.social`，必须提醒用户去换绑真邮箱。非空 = 弹窗里的平台名。
     */
    private val needEmailHint = mutableStateOf("")

    /** `src` → 平台中文名（消掉「一律写 QQ 登录失败」那种糊弄）。*/
    private fun socialName(src: String): String = when (src.lowercase()) {
        "wx", "wechat" -> "微信"
        "qq", "" -> "QQ"
        "sina", "weibo" -> "微博"
        "douyin", "tiktok" -> "抖音"
        "alipay" -> "支付宝"
        "baidu" -> "百度"
        "huawei" -> "华为"
        "xiaomi" -> "小米"
        "google" -> "谷歌"
        "microsoft" -> "微软"
        "feishu" -> "飞书"
        "dingtalk" -> "钉钉"
        "gitee" -> "Gitee"
        "github" -> "GitHub"
        "telegram" -> "Telegram"
        "social" -> "第三方"
        else -> src
    }

    // ---------------- 启动门禁（2026-11-29 建，2026-12-30 改为真客户端冷启动）----------------
    //
    // 不再把首屏锁死在公网响应上：
    //   崩溃上报 → 签名自检 → 本地签名缓存（有就秒进）→ 后台短超时异步校验。
    // 云端明确维护 / 封禁时用整页覆盖层拦住；断网 / 超时一律静默沿用缓存。
    private val gateState = mutableStateOf(com.aevis.android.core.Gate.State.CHECKING)
    private val gateMsg = mutableStateOf("")
    /** 维护页的标题 / 预计恢复时间（2026-12-05，`maintenance` 是对象时才有）。*/
    private val gateTitle = mutableStateOf("")
    private val gateEndsAt = mutableStateOf("")
    /** 进门之后云端又下发了维护 / 封禁 → 整页覆盖层（与 AppBootstrap 维护遮罩互不打架）。*/
    private val gateBlock = mutableStateOf<com.aevis.android.core.Gate.Result?>(null)

    /** 是否已放行（本地缓存 / 兜底 / 云端任一即可）。深链也要看它。*/
    @Volatile
    private var gatePassed = false
    /** 冷启动那条深链只消费一次（缓存放行 + 云端 ALLOW 会各回来一次）。*/
    private var deepLinkConsumed = false

    /** 防止「重试」连点起一堆线程。*/
    @Volatile
    private var gateBusy = false

    /** 首次安装无缓存时的最长首屏等待（2.5 秒后 fail-open，后台继续校验）。*/
    private val startHandler = Handler(Looper.getMainLooper())
    private var startFallback: Runnable? = null

    // ---------------- 维护遮罩（2026-12-04）----------------
    /** null = 没拉到 / 没开维护。*/
    private val maint = mutableStateOf<com.aevis.android.data.Api.Maintenance?>(null)
    /** 用户点过「暂时关闭」→ 只留悬浮按钮，不挡界面。*/
    private val maintDismissed = mutableStateOf(false)

    // ---------------- 重要公告（2026-12-12）----------------
    /** 当前要弹的公告；null = 没有/已关。*/
    private val notice = mutableStateOf<com.aevis.android.data.Api.AppNotice?>(null)
    /** 每回一次前台 +1 → Compose 侧重拉一次（`LaunchedEffect` 的 key）。*/
    private val noticeTick = mutableIntStateOf(0)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 崩溃上报（2026-11-16，101）：**必须最先装**，否则早期崩溃抓不到。
        // 只落盘 + 交回系统 handler，不吞异常。
        runCatching { com.aevis.android.core.CrashReporter.install(this) }
        // 签名校验（2026-11-16，106）：证书 MD5 不匹配直接退出（防二次打包）。
        // 2026-11-24：debug 包由 CI 用 debug key 签名，MD5 必然 ≠ 正式证书，侧载会直接
        // finish()。只在 release 走校验（原逻辑完全不变）；debug 构建整段跳过。
        if (!com.aevis.android.BuildConfig.DEBUG && !verifySignature()) return
        // 多语言：读 assets 里的共用词表，跟随系统语言
        runCatching { I18n.init(this) }
        enableEdgeToEdge()
        runCatching { Api.init(this) }
        // 下面这些本地 Store 一律单独兜底：某个文件损坏 / 权限异常不该把整个 App 带崩。
        // 2026-12-13：本机数据按账号隔离。**必须在任何读盘之前**跑：
        // 记下「升级前是哪个账号」，并把老的无后缀数据复制进它的账号目录 / 键。
        // 未登录时什么都不做（见 AccountScope.migrateIfNeeded 的三条保险）。
        runCatching { com.aevis.android.core.AccountScope.onAppStart(this) }
        // 1.1.107：聊天页「我方」气泡头像走 AvatarStore。之前漏了 init，导致
        // ctxRef 为 null，渲染每条我方消息时 AvatarStore.file("me") 直接空指针闪退。
        runCatching { com.aevis.android.core.AvatarStore.init(this) }
        // 1.1.120：聊天 system 要注入「城市 / 天气 / 时间」，这里给它 Context 拿定位。
        runCatching { com.aevis.android.core.RealityEnv.init(this) }
        runCatching { com.aevis.android.core.ChatPrefs.init(this) }
        runCatching { com.aevis.android.core.DiaryStore.init(this) }
        runCatching { com.aevis.android.core.FontStore.init(this) }
        // 常驻通知（2026-11-16）：默认开；关掉就不起前台服务
        runCatching { com.aevis.android.core.AeviService.apply(this) }
        // 悬浮锁屏（2026-12-05）：开关开着但服务没跑（重启/被系统回收）就拉起来；
        // 开关关着却在跑（老包残留）就停掉。**没有悬浮窗权限时这里什么都不会做**。
        runCatching { com.aevis.android.core.OverlayLockService.sync(this) }
        runCatching { com.aevis.android.core.ModelPrefs.init(this) }
        // 把上次崩的栈 / QQ 登录步骤发出去（后台线程，别卡启动）
        runCatching {
            Thread { runCatching { com.aevis.android.core.CrashReporter.flush(this) } }.start()
        }
        // P0（2026-11-17）：孤儿会话救济 —— 有消息但没有 persona 的，补占位角色挂回列表。
        // 只加不删；服务端列表拿不到时本轮跳过（见 OrphanConvs 注释）。
        runCatching {
            Thread {
                runCatching { com.aevis.android.core.OrphanConvs.adopt() }
            }.start()
        }
        runCatching { com.aevis.android.core.BackgroundStore.init(this) }
        // 主背景图（2026-11-16，112）：跟聊天背景分开存（files/bg/app.jpg）
        runCatching { com.aevis.android.ui.AppBgStore.init(this) }
        runCatching { com.aevis.android.core.AnimPrefs.init(this) }
        runCatching { com.aevis.android.core.ThemePrefs.init(this) }
        runCatching { com.aevis.android.core.LocalPersonaStore.init(this) }
        runCatching { com.aevis.android.core.GroupStore.init(this) }
        signedInState.value = runCatching { Api.signedIn() }.getOrDefault(false)

        // 2026-12-30：真客户端冷启动 —— 本地签名缓存先放行进门，不等公网。
        val cached = runCatching { com.aevis.android.core.Gate.cachedAllow(this) }.getOrNull()
        if (cached != null) {
            gatePassed = true
            gateState.value = com.aevis.android.core.Gate.State.ALLOW
            consumeIntent(intent)
        } else {
            // 首次安装 / 缓存过期：最多等 2.5 秒，超时也放行，后台继续校验。
            val fb = Runnable {
                if (!gatePassed) {
                    gatePassed = true
                    gateState.value = com.aevis.android.core.Gate.State.ALLOW
                    consumeIntent(intent)
                }
            }
            startFallback = fb
            startHandler.postDelayed(fb, 2500L)
        }
        // 云端门禁异步校验（3 秒硬超时，绝不阻塞首屏）
        runGate()

        // 2026-12-11：云端引导快照（前台每 2 秒一次）—— 功能开关 / 维护 / 更新**全部跟它走**。
        // 先接回调：冷启动第一趟回来就能把维护页弹出来；磁盘上那份在 [AppBootstrap] 里先顶上。
        com.aevis.android.core.AppBootstrap.onChanged = {
            runOnUiThread { applyBootstrap() }
        }
        // 2026-12-11：静默预拉挂到「配置变了」上 —— 指纹一变就在后台重拉广场/表情并写缓存，
        // 不用等用户点开那个页面（README：App 是空壳，内容随时由服务端下发）。
        runCatching { com.aevis.android.core.SilentSync.install() }
        applyBootstrap()

        setContent {
            AevisTheme {
                // 主背景（2026-11-16，125 改）：**不再在根节点垫一张图**。
                // 用户明确要求「要每个二级菜单自己的背景都换成这张图」——
                // 所以背景由各页面的 `PageBackdrop {}` 自己画（解码结果走进程级缓存，
                // 不会每页解一次）。根这里只留一个普通 Box。
                Box(Modifier.fillMaxSize()) {

                    // 2026-11-29：门禁是**唯一入口**。没过就停占位页，
                    // 连登录页都不画（登录本身也要联网，画出来只会让人白填邮箱）。
                    val gate = gateState.value
                    if (gate != com.aevis.android.core.Gate.State.ALLOW) {
                        com.aevis.android.ui.GateScreen(
                            state = gate,
                            message = gateMsg.value,
                            title = gateTitle.value,
                            endsAt = gateEndsAt.value,
                            onRetry = { runGate() }
                        )
                    } else {

                    val signedIn by signedInState
                    // 收到支付回跳就重建一次「我」页（余额会重新拉）
                    val tick by payReturn
                    // 语言一变就整棵树重建 —— 文案是在各个 Composable 里现取的，
                    // 不重建的话只有正在重组的那个子节点会变，其它地方还是旧语言。
                    val langVer = I18n.version
                    key(tick, langVer) {
                        if (signedIn) {
                            Shell(onSignOut = {
                                Api.signOut()
                                signedInState.value = false
                            })
                        } else {
                            // 125：登录页也自己铺背景（跟登录后的页面同一套观感）
                            com.aevis.android.ui.PageBackdrop {
                                LoginScreen(onDone = { signedInState.value = true })
                            }
                        }
                    }

                    // 网页授权确认框：不放在 `key(tick)` 里面 ——
                    // 支付回跳重建 Shell 时它不该跟着消失。
                    val req by webLoginReq
                    val busy by webLoginBusy
                    req?.let { r ->
                        WebLoginDialog(
                            req = r,
                            busy = busy,
                            onAllow = { approveWebLogin(r) },
                            onDeny = { denyWebLogin(r) },
                        )
                    }

                    // 第三方首登提示（2026-12-10）：新号是占位邮箱，提醒换绑真邮箱
                    val who = needEmailHint.value
                    if (who.isNotEmpty()) {
                        androidx.compose.material3.AlertDialog(
                            onDismissRequest = { needEmailHint.value = "" },
                            confirmButton = {
                                androidx.compose.material3.TextButton(
                                    onClick = { needEmailHint.value = "" }
                                ) {
                                    androidx.compose.material3.Text("知道了")
                                }
                            },
                            title = { androidx.compose.material3.Text("${who}登录成功") },
                            text = {
                                androidx.compose.material3.Text(
                                    "这是新账号，现在用的是系统占位邮箱。建议去「我 → 账号」" +
                                        "换绑一个真实邮箱 —— 换手机或重装时靠它找回账号。",
                                    fontSize = 14.sp, lineHeight = 21.sp
                                )
                            }
                        )
                    }

                    // 维护遮罩（2026-12-04）：盖在业务界面之上；「暂时关闭」后只留悬浮按钮
                    val mm = maint.value
                    if (mm != null && mm.enabled) {
                        if (!maintDismissed.value) {
                            com.aevis.android.ui.MaintenanceOverlay(mm) {
                                maintDismissed.value = true
                            }
                        } else {
                            Box(
                                Modifier.fillMaxSize(),
                                contentAlignment = androidx.compose.ui.Alignment.BottomEnd
                            ) {
                                com.aevis.android.ui.MaintenanceFab {
                                    maintDismissed.value = false
                                }
                            }
                        }
                    }

                    // 重要公告（2026-12-12）：底部磨砂卡片 + 后台可配的强制阅读秒数。
                    // 进前台 / 冷启动各拉一次；已读版本一致就不再弹（用户不想每次开 App 都被拦）。
                    LaunchedEffect(noticeTick.intValue) {
                        val seen = com.aevis.android.ui.noticeSeenVersion(this@MainActivity)
                        val got = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                            Api.appNotice("android", seen)
                        }
                        // 空正文绝对不弹 —— 弹一个只有标题的空壳只会被当成 bug
                        if (got != null && got.body.isNotBlank() &&
                            got.version.ifBlank { got.id } != seen
                        ) {
                            notice.value = got
                        }
                    }
                    val nn = notice.value
                    if (nn != null) {
                        com.aevis.android.ui.NoticeSheet(nn) {
                            com.aevis.android.ui.markNoticeSeen(
                                this@MainActivity, nn.version.ifBlank { nn.id }
                            )
                            notice.value = null
                        }
                    }
                    }

                    // 云端异步校验返回维护 / 封禁 → 整页覆盖拦住（只在服务端明确说了才弹）
                    val gb = gateBlock.value
                    if (gb != null) {
                        com.aevis.android.ui.GateScreen(
                            state = gb.state,
                            message = gb.message,
                            title = gb.title,
                            endsAt = gb.endsAt,
                            onRetry = { gateBlock.value = null; runGate() }
                        )
                    }
                }
            }
        }
    }

    override fun onDestroy() {
        cancelFallback()
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        // 2026-12-19：QQ 原生登录（QQ SDK 回调）
        runCatching { com.aevis.android.core.QQAuth.onActivityResult(requestCode, resultCode, data) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun cancelFallback() {
        startFallback?.let { startHandler.removeCallbacks(it) }
        startFallback = null
    }

    /** 冷启动那条深链只消费一次（缓存放行 + 云端 ALLOW 两次回调都要调它）。*/
    private fun consumeIntent(i: Intent?) {
        if (deepLinkConsumed) return
        deepLinkConsumed = true
        handleIntent(i)
    }

    /**
     * 云端门禁**异步**校验（2026-12-30）。
     *
     * 后台线程跑（3 秒硬超时 + HMAC 校验），结果回主线程：
     * - `ALLOW` → 更新快照、取消兜底、保证已进门，补上冷启动深链
     * - `MAINTENANCE` / `BLOCKED` → 已进门则弹整页覆盖层；未进门则停占位页
     * - `NEED_NETWORK` → 已进门就静默沿用缓存；未进门由 2.5 秒兜底自动放行
     */
    private fun runGate() {
        if (gateBusy) return
        gateBusy = true
        if (!gatePassed) gateState.value = com.aevis.android.core.Gate.State.CHECKING
        Thread {
            val r = runCatching { com.aevis.android.core.Gate.check(this, fast = true) }
                .getOrElse {
                    com.aevis.android.core.Gate.Result(
                        com.aevis.android.core.Gate.State.NEED_NETWORK,
                        it.message ?: "启动失败"
                    )
                }
            // 2027-01-01：自家 API 连不上（NEED_NETWORK）→ 问云服务兜底公告。
            // 后台线程里同步拉（短超时），结果只在本线程生效，回 UI 线程再落状态。
            val fb = if (r.state == com.aevis.android.core.Gate.State.NEED_NETWORK)
                runCatching { com.aevis.android.core.GateStatus.fetchMaintenance() }.getOrNull()
            else null
            runOnUiThread {
                gateBusy = false
                gateMsg.value = r.message
                gateTitle.value = r.title
                gateEndsAt.value = r.endsAt
                when (r.state) {
                    com.aevis.android.core.Gate.State.ALLOW -> {
                        cancelFallback()
                        gateBlock.value = null
                        gatePassed = true
                        gateState.value = com.aevis.android.core.Gate.State.ALLOW
                        consumeIntent(intent)
                    }
                    com.aevis.android.core.Gate.State.MAINTENANCE,
                    com.aevis.android.core.Gate.State.BLOCKED -> {
                        cancelFallback()
                        if (gatePassed) {
                            gateBlock.value = r
                        } else {
                            gateState.value = r.state
                        }
                    }
                    else -> {
                        // NEED_NETWORK / CHECKING：断网、超时、签名不过都不踢人、不弹窗
                        // 2027-01-01：但兜底公告拉到了 maintenance → 用现有维护遮罩顶上
                        if (fb != null && maint.value?.enabled != true) {
                            maintDismissed.value = false
                            maint.value = fb
                        }
                    }
                }
            }
        }.start()
    }

    /**
     * 把云端快照里的「维护」落到界面状态（2026-12-11）。
     *
     * - false → true：**立刻**弹维护页；同一轮维护里用户点过「暂时关闭」就不再反复弹
     * - true → false：自动收起，`maintDismissed` 归零 —— 下一轮维护要重新弹
     * - 文案用 `maintenance_title` / `maintenance_text` / `maintenance_ends_at`
     */
    private fun applyBootstrap() {
        val bootOn = com.aevis.android.core.AppBootstrap.maintenance()
        // 2027-01-01：云端兜底公告 —— 自家 API 连不上时 GateStatus 拉到的维护行
        // 也要能顶住 2 秒一轮的引导轮询（否则弹出来一拍就被这里清掉）。
        // 自家 API 自己说了维护时优先用自家的文案。
        val fb = if (!bootOn)
            runCatching { com.aevis.android.core.GateStatus.cachedMaintenance() }.getOrNull()
        else null
        val on = bootOn || fb != null
        if (!on) {
            val showing = maint.value?.enabled == true
            if (showing) {
                maint.value = null
                maintDismissed.value = false
            }
            return
        }
        val showing = maint.value?.enabled == true
        if (!showing) maintDismissed.value = false   // 新一轮维护 → 重新弹
        maint.value = if (bootOn) com.aevis.android.data.Api.Maintenance(
            enabled = true,
            title = com.aevis.android.core.AppBootstrap.maintenanceTitle(),
            message = com.aevis.android.core.AppBootstrap.maintenanceText(),
            endsAt = com.aevis.android.core.AppBootstrap.maintenanceEndsAt()
        ) else fb!!
    }

    private fun handleIntent(intent: Intent?) {
        // 2026-11-29：没过门禁的跳转一律丢掉（防 `aevis://login?token=` 绕过门禁）。
        if (!gatePassed) return
        // 2026-12-31（build 294）：点「AI 回复」或主动消息的系统通知进来。
        // 通知不是 aevis:// 深链，原样没有 data，必须在读 uri 之前单独处理；
        // 进 PendingNav，由已登录的 Shell 观察到后进对应会话（冷启动等门禁放行后才会走到这里）。
        val notifyPid = intent?.getStringExtra(com.aevis.android.core.ProactiveService.EXTRA_PID)
            ?: intent?.getStringExtra(com.aevis.android.core.ReplyNotifier.EXTRA_PID)
        if (!notifyPid.isNullOrBlank()) {
            com.aevis.android.core.PendingNav.openChat(notifyPid)
            // 同一次 intent 不再当作深链继续处理（它本来也没有 data，这里只是明确语义）。
            return
        }
        val uri = intent?.data ?: return
        if (uri.scheme != "aevis") return
        when (uri.host) {
            // 充值回来：核对到账靠「我」页重新拉余额
            "pay" -> {
                Toast.makeText(this, "已回到 Aevis，正在核对到账", Toast.LENGTH_SHORT).show()
                payReturn.value += 1
            }
            // 第三方登录回调：QQ（自家互联）**和**聚集中转（微信/微博/抖音/华为/小米…）
            // 都 302 回这里，格式统一：
            //   成功   aevis://login?src=wx&token=…&uid=…
            //   新用户 同上 + need_email=1（占位邮箱，要提示去绑真邮箱）
            //   失败   aevis://login?src=wx&social_error=<code>&msg=<中文>
            // QQ 那条不带 src（保持老口径），按 QQ 说。
            "login" -> {
                val src = uri.getQueryParameter("src").orEmpty()
                // 云服务扫码登录回调（2027-01-01）：
                //   aevis://login?src=gate&provider=<wechat|email|phone>&gate=<64hex>&payload=v1.<b64url>.<b64url>
                // gate+payload 是云服务网页签发的一次性凭据，POST /v1/auth/gate/exchange
                // 换正式 token（Api.gateExchange 内部已走 save），后面与 src=wx 同一条
                // 「写登录态 → 进主界面」路径；need_email=true 走同一个换绑邮箱提示。
                if (src == "gate") {
                    val gate = uri.getQueryParameter("gate").orEmpty()
                    val payload = uri.getQueryParameter("payload").orEmpty()
                    if (gate.isEmpty() || payload.isEmpty()) {
                        Toast.makeText(this, "云授权登录失败：回调参数缺失，请稍后再试",
                            Toast.LENGTH_LONG).show()
                        return
                    }
                    val who = when (uri.getQueryParameter("provider").orEmpty().lowercase()) {
                        "wechat", "wx" -> "微信"
                        "email" -> "邮箱"
                        "phone" -> "手机号"
                        else -> "第三方"
                    }
                    Thread {
                        val r = runCatching {
                            kotlinx.coroutines.runBlocking { Api.gateExchange(gate, payload) }
                        }.getOrElse {
                            Api.GateExchangeResult(msg = it.message ?: "网络异常，检查一下网络再试")
                        }
                        runOnUiThread {
                            if (!r.ok) {
                                Toast.makeText(this, "云授权登录失败：${r.msg}",
                                    Toast.LENGTH_LONG).show()
                            } else {
                                signedInState.value = true
                                if (r.needEmail) needEmailHint.value = who
                                Toast.makeText(this, "${who}登录成功", Toast.LENGTH_SHORT).show()
                            }
                        }
                    }.start()
                    return
                }
                val who = socialName(src)
                val token = uri.getQueryParameter("token").orEmpty()
                val socialErr = uri.getQueryParameter("social_error").orEmpty()
                if (token.isEmpty()) {
                    // 服务端把平台那边的原话放在 msg 里（「换用户信息失败」「授权未完成」…），
                    // 照原样弹出来，别一律写「QQ 登录失败」。
                    val why = uri.getQueryParameter("msg").orEmpty()
                    val codeTxt = if (socialErr.isEmpty()) "" else "（$socialErr）"
                    Toast.makeText(
                        this,
                        if (why.isEmpty()) "${who}登录失败$codeTxt，请稍后再试"
                        else "${who}登录失败：$why$codeTxt",
                        Toast.LENGTH_LONG
                    ).show()
                    return
                }
                Api.save(token, uri.getQueryParameter("email").orEmpty(),
                    uri.getQueryParameter("uid").orEmpty())
                signedInState.value = true
                // need_email=1：新号用的是 uz6_xx@aevis.social 占位邮箱，提醒换绑真邮箱，
                // 否则换手机/重装就找不回来了。
                if (uri.getQueryParameter("need_email").orEmpty() == "1") {
                    needEmailHint.value = who
                }
                Toast.makeText(this, "${who}登录成功", Toast.LENGTH_SHORT).show()
            }
            // 绑定第三方账号回调（2026-12-10，1.1.122）：`aevis://bind?src=wx&ok=1`
            //   成功   aevis://bind?src=wx&ok=1
            //   失败   aevis://bind?src=wx&ok=0&err=<code>&msg=<中文>
            // **绝不**走进 login 那条：这里不 save token、不改登录态，
            // 只刷新「第三方账号」列表（identitiesTick）+ 弹一句提示。
            "bind" -> {
                val src = uri.getQueryParameter("src").orEmpty()
                val who = if (src.isEmpty()) "第三方账号" else socialName(src)
                val ok = uri.getQueryParameter("ok").orEmpty() == "1"
                val msg = uri.getQueryParameter("msg").orEmpty()
                val err = uri.getQueryParameter("err").orEmpty()
                // 账号页 LaunchedEffect 订阅这个值，回来自动重拉一次绑定状态
                Api.identitiesTick.intValue++
                if (ok) {
                    Toast.makeText(this, "${who}绑定成功", Toast.LENGTH_SHORT).show()
                } else {
                    val codeTxt = if (err.isEmpty()) "" else "（$err）"
                    Toast.makeText(
                        this,
                        if (msg.isEmpty()) "${who}绑定失败$codeTxt，请稍后再试"
                        else "${who}绑定失败：$msg$codeTxt",
                        Toast.LENGTH_LONG
                    ).show()
                }
            }
            // 网页要授权登录（2026-11-13）：`aevis://weblogin?t=…`
            // 浏览器那边已经开着票在轮询，这里只负责问用户同不同意。
            "weblogin" -> {
                val ticket = uri.getQueryParameter("t").orEmpty()
                if (ticket.isEmpty()) return
                handleScanTicket(ticket)
            }
        }
    }

    /// 拿到票号 → 查一眼 → 弹确认框。两条入口共用：
    ///   · 浏览器/系统相机扫到 `aevis://weblogin?t=…`（深链）
    ///   · App 里「我 → 扫一扫」原生扫码（2026-11-13）
    fun handleScanTicket(ticket: String) {
        if (ticket.isEmpty()) return
        if (!Api.signedIn()) {
            Toast.makeText(this, "先在 Aevis 里登录账号，再扫这张码", Toast.LENGTH_LONG).show()
            return
        }
        Thread {
            val (_, obj) = Api.webLoginPeek(ticket)
            val data = obj.optJSONObject("data")
            runOnUiThread {
                if (data == null || !data.optBoolean("ok", false)) {
                    Toast.makeText(this, obj.optString("msg", "这个登录码用不了"),
                        Toast.LENGTH_LONG).show()
                } else {
                    webLoginReq.value = WebLoginRequest(
                        ticket = ticket,
                        code = data.optString("code"),
                        device = data.optString("device"),
                    )
                }
            }
        }.start()
    }

    /// 点「允许」：让服务端把这票标成 confirmed，然后开一下 `wlogin?ok=1`
    /// 给用户看一句「已授权」。**不要**在这里跳回充值页 ——
    /// 那会新开一个浏览器标签，原来那页还在原地等。
    private fun approveWebLogin(req: WebLoginRequest) {
        if (webLoginBusy.value) return
        webLoginBusy.value = true
        Thread {
            val (_, obj) = Api.webLoginConfirm(req.ticket)
            val ok = obj.optInt("code", -1) == 200
            val redirect = obj.optJSONObject("data")?.optString("redirect").orEmpty()
            runOnUiThread {
                webLoginBusy.value = false
                webLoginReq.value = null
                if (ok) {
                    Toast.makeText(this, "已授权，回到浏览器就能直接充值了",
                        Toast.LENGTH_LONG).show()
                    if (redirect.isNotEmpty()) {
                        runCatching {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(redirect)))
                        }
                    }
                } else {
                    Toast.makeText(this, obj.optString("msg", "授权没成功"),
                        Toast.LENGTH_LONG).show()
                }
            }
        }.start()
    }

    private fun denyWebLogin(req: WebLoginRequest) {
        webLoginReq.value = null
        Thread { Api.webLoginCancel(req.ticket) }.start()
    }

    /**
     * App 退到后台（2026-11-16）：**强制推一次**云备份（绕过节流）。
     * 用户离开时是最该落云的时刻，不能再等 30 秒节流窗口。
     */
    override fun onStop() {
        // 退后台停云端配置轮询（2 秒一次的节奏不能带进后台），省电。
        runCatching { com.aevis.android.core.AppBootstrap.stop() }
        runCatching { com.aevis.android.core.HotConfig.stop() }
        runCatching {
            if (com.aevis.android.data.Api.tokenIsThere()) {
                Thread { runCatching { com.aevis.android.data.Api.backupPushNow() } }.start()
            }
        }
        super.onStop()
    }


    /** App 回到前台拉一次未读（2026-11-16，104）—— 不做轮询，只这一次。 */
    override fun onStart() {
        super.onStart()
        // 2026-12-12：**回前台 → 通知所有页面的数据加载点重跑一次**（CloudSync 信号）。
        // 用户的真实抱怨：「每次都要把 App 从后台杀掉再打开，才看到最新数据」。
        // 以前各页都是 `LaunchedEffect(Unit)`，Activity 不销毁就永远不再拉。
        runCatching { com.aevis.android.core.CloudSync.foreground("onStart") }
        // 2026-12-12：崩溃积压补发（每进程一次）。原来只在 onCreate 发一次，
        // 用户这次「打开→正常用→退回」时，上一次的栈也能发出去（见 CrashReporter.flushQuick）。
        runCatching {
            Thread { runCatching { com.aevis.android.core.CrashReporter.flushQuick(this) } }.start()
        }
        runCatching {
            Thread { runCatching { com.aevis.android.core.InboxBadge.refresh() } }.start()
        }
        // 2026-11-29：**回前台就刷一次配置**（功能开关 / 线路 / 模型）。
        // 用户要求「服务端改完立刻生效」，切回 App 是最自然的时机；内部有 20 秒节流。
        runCatching { com.aevis.android.data.Api.refreshConfig() }
        // 2026-11-30：回前台也重新竞速一次（可能在后台换了网络，回调没收到）。
        // 内部 25 秒节流 + 手动选线时直接不动作。
        runCatching { com.aevis.android.data.Api.reevaluateLines("回前台") }
        // 2026-12-12：回前台也重拉一次「重要公告」（后台可能刚发了新的，见 NoticeSheet）。
        runCatching { noticeTick.intValue = noticeTick.intValue + 1 }
        // 2026-12-11：**一条轮询拿全部云端配置**（开关 / 维护 / 更新 / 热配置）。
        // 前台 2 秒一次、维护中 1 秒一次、失败 2→4→6→8 秒退避（见 core/AppBootstrap.kt）。
        // 原来那套「每 8 秒拉版本号」的 HotConfig 轮询已经作废（现在 start/stop 是空实现）。
        runCatching {
            com.aevis.android.core.AppBootstrap.refreshNow()
            com.aevis.android.core.AppBootstrap.start()
        }
        // 2026-12-19：把「不定时打电话」的本地排期续上（进程被杀后闹钟丢了就靠这里补）。
        runCatching { com.aevis.android.call.AutoCallScheduler.resumeIfEnabled(this) }
        // 2026-12-14：回前台/冷启动先向服务端拉一次主动消息（有未读就写本地会话+角标/横幅）。
        runCatching { com.aevis.android.core.ProactiveHint.requestRefresh() }
        // 2026-12-11：回前台顺手静默预拉一次重内容（广场/表情，节流 5 分钟；缓存空则立刻拉）。
        // 只是后台写缓存，不弹任何 UI。
        runCatching { com.aevis.android.core.SilentSync.warmStart() }
    }

    /**
     * 2026-12-12：onStart 之外再兜一层。某些机型/场景（多窗口、锁屏解锁、画中画）
     * 只走 onResume 不走 onStart；CloudSync 内部有 800ms 节流，两个都调不会双触发。
     */
    override fun onResume() {
        super.onResume()
        runCatching { com.aevis.android.core.CloudSync.foreground("onResume") }
        // 有些机型只走 onResume：这里也敲一次主动消息拉取（内部 500ms 节流）
        runCatching { com.aevis.android.core.ProactiveHint.requestRefresh() }
    }

    /**
     * 签名校验（2026-11-16，106）：APK 签名证书的 **MD5** 必须是
     * `9fe3dbf9837aef3b76362f997efc9ab0`（team-lead 用 apksigner 从 release 包读出来的），
     * 不匹配 → 直接退出（防二次打包的最低成本手段）。
     *
     * ⚠️ 2026-12-12 第十三轮：正式签名密钥丢失，已换新钥匙（1.1.133 起）。
     * 旧值 `EC4CD9B1EBEDDA734618F706C7503EAE` 是 1.1.132 及以前的证书；
     * 换了钥匙就必须同步改这里，否则新包一启动就会自我了断。
     */
    private fun verifySignature(): Boolean {
        val expect = "9FE3DBF9837AEF3B76362F997EFC9AB0"
        return runCatching {
            val sig = packageManager.getPackageInfo(
                packageName,
                android.content.pm.PackageManager.GET_SIGNATURES
            ).signatures?.firstOrNull() ?: return false
            val md5 = java.security.MessageDigest.getInstance("MD5")
                .digest(sig.toByteArray())
                .joinToString("") { "%02X".format(it) }
            if (md5 != expect) {
                android.util.Log.e("AevisSign", "signature mismatch: $md5")
                false
            } else true
        }.getOrDefault(false).also { ok ->
            if (!ok) {
                // 退出前给一句提示，别让用户以为闪退
                runCatching {
                    android.widget.Toast.makeText(
                        this, "安装包被修改，请从官网重新下载", android.widget.Toast.LENGTH_LONG
                    ).show()
                }
                finish()
            }
        }
    }
}
