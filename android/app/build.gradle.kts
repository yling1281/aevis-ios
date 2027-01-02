import java.util.Properties

// 正式签名的参数放在 `android/keystore.properties`（不进 git）。
// 文件不在就回退 debug 签名 —— CI 上没有密钥也能出包，只是那个包不能覆盖安装线上版。
val ksProps = Properties().apply {
    val f = rootProject.file("keystore.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
val hasReleaseKey = (ksProps.getProperty("storeFile") ?: "").isNotEmpty()

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    // 2026-12-19：本机内存小，release 的 lintVital 会在 Metaspace 上 OOM，先关掉
    lint {
        checkReleaseBuilds = false
        abortOnError = false
    }
    namespace = "com.aevis.android"
    compileSdk = 36
    // 共享 C++ 底层（shared-core/aevis_core.cpp）
    ndkVersion = "26.1.10909125"

    defaultConfig {
        applicationId = "com.aevis.android"
        minSdk = 26
        targetSdk = 34
        // 2026-12-10：218 → 219（支付分链，见下面 2026-12-10 那条说明）
        // 2026-12-10 第二轮：219 → 220。所有支付一律外跳付款页，客户端不再渲染二维码。
        // 2026-12-10 第三轮（versionCode 221）：自家角色彻底本地化 —— 创建/编辑/头像只写本机；
        // 广场保留为公开下载目录（投稿 / 我发布的两个接口删除）；聊天 system 注入城市/天气/时间。
        // 2026-12-10 第四轮（versionCode 222）：登录页**微信改走聚集中转**（login.uz6.cn，
        // Custom Tabs 打开 → 后端 302 回 aevis://login?src=wx），抖音一并放开；旧小程序码只兜底。
        // 2026-12-10 第五轮（versionCode 223）：线路迁移——北京隧道已 502，内置兜底改西安 api2，直连降为末位。
        // 2026-12-11 第六轮（versionCode 224）：配对码登录 + 第三方账号绑定管理 + 逐字气泡。
        // 2026-12-11 第七轮（versionCode 225）：广场合并重做（人设+表情包一个入口，搜索/二级筛选/
        //   双列人设卡+三列表情卡/两个详情页）+ 角色设置中心页（毛玻璃）+ QQ 接入改官方扫码即绑
        //   （发 6 位验证码确认）+ 绑定后人设切 /v1/qqbot/persona。
        // 2026-12-11 第八轮（versionCode 226）：云端配置改成每 2 秒拉一次全量 JSON
        //   （/v1/app/bootstrap：开关 + 更新 + 维护 + 公告 + 线路 + 支付模板），
        //   维护期 1 秒、失败 2→4→6→8 退避；旧的 8 秒版本号轮询删除。
        // 2026-12-12 第九轮（versionCode 230 / 1.1.129）：QQ 接入页补「待验证」态 ——
        //   扫码连上但没把 6 位码发进 QQ 时不再显示成已绑定，改成大字摆码 + 3 秒刷新；
        //   扫码轮询改带 task_id（官方扫码只有这条会返 done）。
        // 2026-12-12 第十轮（versionCode 231 / 1.1.130）：对接「重要公告」——
        //   /v1/app/notice 的底部磨砂玻璃卡片（真·预模糊背景 + 猫头线稿），
        //   后台可配 minReadSec 强制阅读秒数（倒计时没走完「确定」不亮），已读版本落盘判重。
        // 2026-12-12 第十一轮（versionCode 232 / 1.1.131）：小狗矢量图标（10 个 Canvas 手绘）+ 掐掉暗色模式
        //   （全 App 固定浅色，设置页外观三档改成不可点静态行）。
        // 2026-12-12 第十二轮（versionCode 233 / 1.1.132）：导入 DeepSeek **不再截断** ——
        //   删掉 60 会话 / 20000 条 / 单条 8000 字三个上限（用户：「我他妈是不是说过安卓本地？」）。
        //   本地存储没有存储成本，上限只会让用户丢对话。
        // 🔴 2026-12-12 第十三轮（versionCode 234 / 1.1.133）：**换正式签名钥匙**。
        //   旧密钥（MD5 ec4cd9b1…）在清理时被误删且已确认不可恢复，新钥匙 MD5 9fe3dbf9…。
        //   ⚠️ 签名变了 ⇒ 旧版本**无法覆盖安装**，用户必须先「我 → 导出聊天记录」再卸载重装。
        // 2026-12-19：安卓 2.0（对齐 iOS 2.0：气泡主题协议、违禁词、通话/音色/不定时打电话、AI 工具权限）
        // 2026-12-19 第 2 次：修启动闪退（字体目录 bug）+ 主页/底栏回 iOS（玻璃 Dock、狗头、用量圆环）
        // 2026-12-27（versionCode 282）：方案 A 换壳 —— 忆伴色板（暖米白底 #F7F6F3 / 鼠尾草绿 #5E7E5E / 1dp 描边卡）
        //   + 5 页签底栏（主页/聊天/动态/音乐/设置，软绿胶囊 + 绿下划线）；音乐 tab 去返回键
        // 2026-12-27（versionCode 283）：设置页三组对齐忆伴壳 —— 偏好设置 / 数据管理 / 软件设置（+ 顶部账号卡）
        // 2026-12-27 晚（versionCode 284）：按用户 4 条投诉对齐苹果 —— 色板改回 iOS 墨靛蓝（去忆伴绿）；
        //   设置页按 iOS SettingsView 重做（用户卡 + 账号/配置/系统/更多 白玻璃卡 + 行高 52）；
        //   聊天页动效对齐 iOS；商城购买后改全屏原生收银台（微信出码 / 支付宝唤起）
        // 2026-12-27 晚（versionCode 285 / 2.0.1）：修「点检查更新永远提示已是最新版本」——
        //   checkUpdate / gate 都带上 build=versionCode（后端按整数 build 比较）；对外版本名升到 2.0.1，
        //   让已经装在手机上的旧 2.0 客户端（只传 version 的）也能靠版本号比较检测到这次更新。
        // 2026-12-30（versionCode 286 / 2.0.2）：设置页入口按行名重配（账号安全 / 聊天配置 /
        //   主题与背景 / 通知与推送 / 外观与显示）+ 系统组收拢进「数据与存储」；聊天每条新消息
        //   都播进场动效；收银台补进场与 sheet 动效；音乐页精简玻璃与一起听、重做背景与音源配置。
        // 2026-12-30（versionCode 288 / 2.0.4）：真客户端冷启动（本地签名缓存秒进 + 云端 3 秒
        //   异步校验，维护/封禁后置拦截）；红果官网扫码登录 + 我的 + 小卡片分享；修「点不进
        //   我的歌单」并接入 QQ 音乐；动态页背景/右上角区分；设置页精简与补齐。
        // 2026-12-30（versionCode 289 / 2.0.5）：AI 可控锁 APP/锁手机 —— 接管窗改用被锁
        //   App 自身图标+名称，每个 App 由 AI 单独写一句台词并落盘可重写；补 unlock_app、
        //   设备管理员锁屏优先、权限状态与一键授权引导。
        // 2026-12-30（versionCode 290 / 2.0.6）：修「让 AI 锁微信 → 它锁整机屏 + 一直正在输入中」——
        //   lock 只给锁手机用（带 App 名时按 lock_app 处理）；锁屏改为回复显示后再执行（不再掐断请求）；
        //   发送流程 try/finally 兜底复位 sending。
        // 2026-12-30（versionCode 291 / 2.0.7）：微信支付出「小程序码」——
        //   云端 App 请求带 img=1 时直接下发微信收款单小程序码（data URI），App 本地解码显示，
        //   修掉「卡在加载不出码」（以前把短链当图片 URL 去拉，永远拿不到图）；
        //   码面新增「保存到相册」「打开微信」两步入口。
        // 2026-12-30（versionCode 292 / 2.0.8）：修「2.0.7 气泡弹跳又没了」——
        //   气泡进场账本改成可观察状态（freshFrom..freshTo），组合期直接读，不再依赖一次性 claim+remember
        //   （名额被下一次 settle 清掉就把 -1 永久锁死）；BubblePopIn 改为首次看到 animate 才起播。
        // 2026-12-30（versionCode 293 / 2.0.9）：气泡进场判定用 derivedStateOf 包一层 ——
        //   fresh 区间变化只重组结果真变的那几条消息，不会把整屏历史气泡一起重画导致掉帧。
        // 2026-12-31（versionCode 294 / 2.0.10）：AI 回复整条落库后发系统通知（前台聊天页也发），
        //   点通知经 PendingNav 打开对应会话；主动消息通知的点击跳转一并修好。
        // 2026-12-31（versionCode 295 / 2.0.11）：设置新增连接器中心（主动感知可关闭；网易云登录/退出、红果登录状态与入口；通知与权限入口）；
        //   米家账号支持扫码登录、云端设备列表、MIoT 属性读写；AI 可经云端控制米家设备，可在连接器中心关闭。
        // 2026-12-31（versionCode 296 / 2.0.12）：连接器中心新增「健康数据」：只读本机 Android Health Connect（步数、距离、活动消耗、心率、静息心率、睡眠、运动记录）；
        //   用户逐项授权后才读取，可随时关闭「允许 AI 读取健康数据」；AI 新增健康摘要 / 运动记录工具。不写健康数据、不上传。
        // 2026-12-31（versionCode 297 / 2.0.13）：客户端只认动态 API 入口 —— 启动先向北京/香港拉 /v1/app/entry，缓存主入口并只用它；不再按 /v1/ping 负载选线/换线（负载均衡放服务端）。
        // 2027-01-01（versionCode 298 / 2.0.14）：模型页选中的模型真正生效（修掉聊天页写死 deepseek-flash）；接入 Gemini 3.8 Flash；AI 生图（聊天选生图模型直接出图 / 模型页生图分组 / 朋友圈 AI 配图）。
        // 2027-01-01（versionCode 299 / 2.0.15）：模型伪装（去品牌名/隐藏原始 id/新 Logo）+ 模型页审核提示（墨曜可能触发审核，畅聊优先选墨雅）。
        // 2027-01-01（versionCode 300 / 2.0.16）：模型改名：Claude→德克士、Gemini→双子星；提示文案同步。
        // 2027-01-02（versionCode 301 / 2.0.17）：新增「连接器」页（米家扫码绑定 + Zepp Life 账密绑定，对齐 iOS ConnectorView 同一套 /v1/connector/* 契约）。
        versionCode = 301
        // 2026-11-16（113）：版本名跟着 build 走（112 → 1.1.02，113 → 1.1.03）；
        // 界面上只显示 versionName，versionCode 只给系统覆盖安装用。
        // 2026-11-24：1.1.91 → 1.1.92，带「App 内直接下载安装 APK」，开更新提醒。
        // 2026-11-25：1.1.92 → 1.1.93，versionCode 192 → 193。
        // 2026-11-27：1.1.93 → 1.1.94。商城「额度」独立栏 + 会员单档 19.9 接入
        //             /v1/shop/order（与 iOS 同源），老 7/30/90 天档位全部下线。
        // 2026-11-27：1.1.95 → 1.1.96。聚合支付（不再选微信/支付宝，直接出码）；
        //             额度改「百分比 + 万 token」口径；线路收敛为 独立IP(4-4) 主 / 北京 备。
        // 2026-11-27：1.1.96 → 1.1.97。内置 CA 换成补全 keyUsage 的 v2（同一把 CA 密钥，
        // 老客户端照样验得过）；主线路 4-4 证书补齐 AKI/SKI，严格校验不再报链缺陷。
        // 2026-11-28：1.1.97 → 1.1.98。QQ 接入改成「扫码即绑」（不再手输六位码）；
        //             「发现 → 群聊」接上后台配置的官方群；充值到账自动检测。
        // 2026-11-28：1.1.100 → 1.1.101。口径改「机器人是你在 QQ 开放平台自己注册的，
        //             我们只提供通道」；群聊直接用后台邀请链接；海外线路走 aevis.cn。
        // 2026-11-28：1.1.101 → 1.1.102。aevis.cn 让位备案，全量切 aevis.lingyan.cyou
        //             （客服/条款/隐私/官网/支付链接）；内置线路不变（独立IP 主 / 北京 备）。
        // 2026-11-29：1.1.103 → 1.1.104。聊天页整页重做，对齐 iOS ChatView。
        // 2026-11-29：1.1.107。修聊天页打开闪退：MainActivity 漏 init AvatarStore，
        //             MeBubbleAvatar 读 file("me") 时 ctxRef!! 空指针；同时 dir()/load()
        //             全部改成永不抛异常，头像读不到就显示「我」字。
        // 2026-12-04：1.1.116。①维护遮罩 /v1/app/maintenance（可暂时关闭 + 悬浮入口）；
        //             ②更新日志离线可看（签名缓存）；③persona/parse 双模式接口层就绪；
        // 2026-12-04：1.1.117。维修遮罩改全屏（吞触摸+长文可滚），配 iOS 2.36。
        // 2026-12-05：1.1.118。①回复风格（chat / narrative）透传 `output_style`；
        //             ②维护模式整页拦截（maintenance 优先于 allow，只能重试）；
        //             ③会员页四档 2×2 网格（不划线原价、不提折扣）；
        //             ④悬浮锁屏（SYSTEM_ALERT_WINDOW + 前台服务）；
        //             ⑤无障碍服务 + 聊天 tool_calls 多轮操控手机。versionCode 217 → 218。
        // 2026-12-10：1.1.118 第二轮，versionCode 218 → 219。支付分链对齐后端
        //             `/v1/shop/order`、`/v1/points/recharge` 的 `channel`：
        //             支付宝（channel=alipay）不再画二维码，直接 ACTION_VIEW 外跳官方 H5
        //             （以前把收银台链接画成码，支付宝扫出来只提示「请用浏览器打开」）；
        //             微信（epay）出码逻辑一行没动；下单前加「选择支付方式」半窗。
        // 2026-12-10 第二轮（versionCode 220）：用户改口径 —— **所有支付一律外跳**
        //             （系统浏览器 / 微信 / 支付宝），客户端支付链路不再渲染任何二维码；
        //             聚合短链（paylink）、后端接口全部不动。
        // 2026-12-10 第三轮（versionCode 221）：人设彻底本地化（创建/编辑/头像 + 切断云端广场），
        //             聊天 system 注入「当前环境：城市/天气 + 现在时间」。
        // 2026-12-10 第四轮（versionCode 222 / 1.1.121）：微信登录走聚集中转 + 抖音放开。
        // 2026-12-10 第五轮（versionCode 223 / 1.1.122）：线路迁移，内置兜底改西安 api2。
        // 2026-12-11 第六轮（versionCode 224 / 1.1.123）：配对码登录 + 第三方账号绑定管理 + 逐字气泡。
        // 2026-12-11 第八轮（versionCode 226 / 1.1.125）：2 秒全量配置轮询。
        // 2026-12-12 第十三轮（versionCode 234 / 1.1.133）：换正式签名钥匙（旧钥匙丢失不可恢复）。
        versionName = "2.0.17"
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                // 2026-12-04：用 **rootProject** 解析（`android/keystore.properties` 里的
                // storeFile 约定是相对 android/ 的路径）。之前用 `file(...)` 会按 app/ 解析，
                // CI 还原出来的 android/aevis-release.jks 就找不到 → 静默回退 debug 签名 →
                // 用户装上覆盖失败。
                storeFile = rootProject.file(ksProps.getProperty("storeFile"))
                storePassword = ksProps.getProperty("storePassword")
                keyAlias = ksProps.getProperty("keyAlias")
                keyPassword = ksProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // 有正式密钥就用正式的；没有（比如 CI）才退回 debug，保证还能出包。
            signingConfig = if (hasReleaseKey) signingConfigs.getByName("release")
                            else signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // 先出可安装的 debug 包，签名在 CI 里用 debug key（侧载够用）
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    // BuildConfig 默认不生成（AGP 8），版本号要显示在「我」页，得打开
    buildFeatures { compose = true; buildConfig = true }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }
}

dependencies {
    // 2026-12-19 阿里云 FusionAuth（一键登录/短信认证）本地 aar
    implementation(fileTree(mapOf("dir" to "libs", "include" to listOf("*.aar", "*.jar"))))
    implementation(platform("androidx.compose:compose-bom:2024.09.00"))
    // 2026-12-19 FusionAuth SDK 的布局用到了 AppCompat 主题
    implementation("androidx.appcompat:appcompat:1.6.1")
    implementation("androidx.activity:activity-compose:1.9.2")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.annotation:annotation:1.8.2")
    // QQ 登录（2026-11-16，97）：坐标 3.53.0（3.52.0 用 apache http，Android 9+ 必崩），只在阿里云镜像上有。
    // 客户端只需要 AppID；AppKey 在服务端 .env（进 APK 等于泄漏）。
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.6")
    // 扫码（2026-11-13）：只引解码核心，相机用系统 `android.hardware.Camera`，
    // 不再拉 CameraX 那一串依赖 —— 包体只涨 ~500KB。
    implementation("com.google.zxing:core:3.5.3")
    // HTTP（2026-11-29）：**全局一个 OkHttpClient**，连接池 5 个 / 5 分钟。
    // 之前每个请求都 `HttpURLConnection` + 成功也 `disconnect()`，等于每次都重新
    // DNS+TCP+TLS（实测冷连接 70ms、复用 25ms）。换 OkHttp 后同域名第二个请求
    // 直接吃池里的连接，首包只剩服务端处理时间。
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    // Custom Tabs（2026-12-09）：第三方登录（微博/抖音/华为/小米）用真浏览器窗口开授权页 ——
    // 和浏览器同一套 cookie，不会被平台当成「内嵌 WebView」拦；302 回 aevis://login 照样拉起 App。
    implementation("androidx.browser:browser:1.8.0")
    // 2026-12-31（versionCode 296 / 2.0.12）：连接器中心接入 Android Health Connect（本机健康数据，只读）。
    implementation("androidx.health.connect:connect-client:1.1.0")
}
