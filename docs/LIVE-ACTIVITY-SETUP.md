# 音乐灵动岛（Live Activity）接入清单

> **状态：pbxproj 已接好 + 播放器已接线（`MusicPlayer` 五个时机全挂上了）。**
> 第 1 / 5 节保留的是「从零手动建」的步骤，**只作备查**——别再建第二个 Widget target。
> 现在只剩一件事需要人做：**真机装包，看退到桌面后卡片是否真的弹出来**。
>
> 目标：Aevis 的音乐在**退出 App / 锁屏后**也能在灵动岛和锁屏上显示 —— 封面、歌名、歌手、当前歌词、进度、播放状态。
> 本机是 Windows，**没有 Xcode**；编译结论一律以云构建（第 6 节）为准。

## 0. 已产出的文件（不要改名）

| 文件 | 职责 | 进哪个 target |
| --- | --- | --- |
| `ios-rewrite/AevisApp/Core/MusicActivityAttributes.swift` | `ActivityAttributes` 数据结构（含内嵌封面 `coverData: Data?`） | **App + Widget 两个都要** |
| `ios-rewrite/AevisApp/Core/MusicLiveActivityController.swift` | App 端 start / update / end + 封面压成 48×48 JPEG | **只加 App** |
| `ios-rewrite/AevisApp/Views/MusicLiveActivityWidget.swift` | 锁屏卡 + 灵动岛三态渲染（含 `@main` WidgetBundle） | **只加 Widget** |
| `docs/LIVE-ACTIVITY-SETUP.md` | 本文档 | 不进 target |

**不需要 App Group、不需要 entitlements**（为什么见第 4 节）。封面走「App 端压成 48×48 JPEG → `Data` 塞进 `ContentState` 内嵌」，零签名改动。

---

## 1. 新建 Widget Extension target

Xcode → `File > New > Target…` → **Widget Extension**：

- **Product Name**：`AevisMusicWidget`（决定产物 `AevisMusicWidget.appex`）
- **Team**：和 `AevisApp` 一致
- **Organization Identifier / Bundle ID**：`com.aevis.app.AevisMusicWidget`（必须是 App bundle id + 后缀）
- ☐ **Include Configuration Intent** —— **不要勾**（我们不用 SiriKit Intent，勾了会多一个 `IntentHandler` 文件且要求 `Intents` 框架）
- ☐ **Include Live Activity** —— 勾不勾都行（勾了会给一份模板 `*LiveActivity.swift` + `*Attributes.swift`，**删掉模板文件**，用我们自己的）
- **Embed in**：`AevisApp`（默认就是这个，别改）
- **Deployment Target**：`16.1` —— **硬要求，不是建议**。`DynamicIsland` / `ActivityConfiguration` 都是 iOS 16.1 才有的类型，Widget Extension 设成 16.0 会直接编译不过（`cannot find 'DynamicIsland' in scope`）。App 主 target 保持 16.0 不受影响，扩展单独抬到 16.1 就行。（另一边：App 侧 `MusicLiveActivity` 整个 enum 是 `@available(iOS 16.2, *)`，因为 request/update/end 都是 16.2 的 API —— 两边的门槛不一样是正常的，别互相拉齐。）
- Swift Language Version / 其它设置保持默认

建完立刻做两件事：

1. 删掉 Xcode 生成的模板文件（`AevisMusicWidget.swift` / `AevisMusicWidgetBundle.swift` / `AevisMusicWidgetLiveActivity.swift` / `AevisMusicWidgetAttributes.swift` 之类），**留着就和我们的 `@main` 撞车**。
2. 把 `AevisMusicWidget` 的 `Info.plist` 里 `NSExtension` 段核对成 Live Activity 形态（Xcode 一般已经写好）：

```xml
<key>NSExtension</key>
<dict>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.widgetkit-extension</string>
</dict>
```

---

## 2. 文件 → target 对应（**最容易错的一步**）

在 Xcode 里选中文件 → 右侧 File Inspector → `Target Membership`：

| 文件 | AevisApp | AevisMusicWidget |
| --- | --- | --- |
| `Core/MusicActivityAttributes.swift` | ✅ | ✅ |
| `Core/MusicLiveActivityController.swift` | ✅ | ❌ |
| `Views/MusicLiveActivityWidget.swift` | ❌ | ✅ |

三条铁律：

1. **两个 target 都要** `MusicActivityAttributes.swift`。只加一边 → 另一边 `cannot find type 'MusicActivityAttributes' in scope`。
2. `MusicLiveActivityWidget.swift` **只加 Widget**。加到 App 里 → 两个 `@main`（`AevisApp.swift` 的 `@main struct AevisApp` 和这里的 `AevisMusicWidgetBundle`）冲突，报 `'main' attribute cannot be used in a module that contains top-level code` 或 `duplicate '@main'`。
3. `MusicLiveActivityController.swift` **只加 App**。它 `import ActivityKit` + `import UIKit` 且用 `URLSession` 下封面，进 Widget 纯属多余，还会把 App 侧逻辑编进扩展。

> 顺带说明：Widget target **看不到** App target 的自定义类型。所以 `MusicLiveActivityWidget.swift` 里没有、也**不能有** `AE`（品牌色）、`MusicPlayer`、`NeteaseSong`；配色全部写死 `.white` / `.white.opacity(...)`。以后要改视觉，请直接改那个文件里的白值，别想着引 `AE`。

---

## 3. App target 的 Info.plist

`ios-rewrite/AevisApp/Info.plist` 加（和已有的 `UIBackgroundModes: audio` 平级）：

```xml
<key>NSSupportsLiveActivities</key>
<true/>
```

- 不加 → `Activity.request` 抛错 / 卡片根本起不来（日志里能看到我们打的 `[Music] Live Activity 启动失败`）。
- 可选：`NSSupportsLiveActivitiesFrequentUpdates` **不要加**。我们靠 `Text(timerInterval:)` 让系统自己走秒，不需要高频推送预算。

---

## 4. 封面方案：内嵌小图，不用 App Group

> **结论先说**：这一步**什么都不用配**。不需要 App Group、不需要 `.entitlements`、不需要 `CODE_SIGN_ENTITLEMENTS`。
> （已核实：`ios-rewrite/AevisApp/` 下确实 0 个 `.entitlements`、pbxproj 里 0 处 `CODE_SIGN_ENTITLEMENTS` —— 保持现状就好。）

### 4.1 为什么不用 App Group

Live Activity 的界面跑在 Widget Extension 进程里，不能联网、也读不到 App 沙盒，所以封面必须**事先准备好**。原来有两种做法：

1. **App Group 共享容器**（App 落盘 → Widget 读文件）：**放弃**。
   我们出的是**未签名 IPA**，用户用「全能签 / AltStore / Sideloadly」拿自己的证书 + 描述文件重签时，
   **工程里写的 entitlements 会被替换成描述文件里那套**，`com.apple.security.application-groups` 基本不生效
   → `containerURL(forSecurityApplicationGroupIdentifier:)` 恒为 nil → 封面永远出不来。
   更糟的是，多带一份 App Group 权益还会**提高重签失败概率**（主 App 都装不上），风险收益完全不对等。
2. **Widget 里网络下载 / AsyncImage**：**也不行**。渲染时机由系统给（可能只有几十毫秒），后台没网，只会得到白块。

### 4.2 采用方案：封面压成 48×48 JPEG，`Data` 直接进 `ContentState`

`ContentState` 本身是 Codable，`Data` 天然可编码，整条 state 走 ActivityKit 的 payload（**硬上限 4KB**）。

链路：

```
song.cover(URL) --下载--> UIImage --缩到 48×48、q0.4--> JPEG Data(~1.0~1.6KB)
   --装进 ContentState.coverData--> Activity.request / update --> Widget: UIImage(data:) --> Image(uiImage:)
```

参数（写在 `MusicLiveActivityController.compress` 里）：

| 档位 | 质量 | 接受阈值 | 说明 |
| --- | --- | --- | --- |
| 1 | q0.40 | ≤ 1536 B | 首选，绝大多数封面一次过 |
| 2 | q0.25 | ≤ 1536 B | 细节多的图回落 |
| 3 | q0.25 | ≤ 2048 B | 最后一档，再大就 `nil`（不要封面） |

- `UIGraphicsImageRendererFormat.scale = 1`：48 就是 **48 像素**，不跟屏幕倍率走（@3x 会变 144px、字节翻好几倍）。
- 只缩不放；透明区先铺黑，和深色卡片一致。
- **payload 兜底**：`update`/`start` 发出去之前用 `JSONEncoder` 量真实字节（Data 会被编码成 base64，量到的就是系统实际收的大小），
  **> 3500 就先把 `coverData` 置 nil 再发**；还超就截歌词到 40 字；仍超则本次跳过（宁可卡片停一帧，也不能整条 payload 被系统丢掉）。
- 已知取舍：48px 放到锁屏 56pt 的封面上，@2x/@3x 会略微发虚。想更清晰就把 `prepareCoverData(maxEdge:)` 调到 60~72，字节数跟着涨，兜底逻辑会替你保命。
- `coverData == nil` 时 Widget 走**音符占位**（白渐变底 + `music.note`），歌名 / 歌手 / 歌词 / 进度 / 状态全部照常。

---

## 5. `project.pbxproj` 要改的地方

> 本轮**不改** pbxproj（另一路 worker 正在改同一文件，避免冲突）。以下是接线时的清单。

### 5.1 新增我们这三个文件的引用（PBXFileReference + PBXBuildFile + group children）

每个文件都要有 3 处：

1. `PBXFileReference`（一个 `lastKnownFileType = sourcecode.swift; path = Xxx.swift; sourceTree = "<group>";`）
2. `PBXBuildFile`（每个 target 一条，各自 UUID）
3. 所在 group 的 `children`（`Core` group 放两个 Core 文件，`Views` group 放 Widget 文件 —— ⚠️ 路径要能落到磁盘：`Views/MusicLiveActivityWidget.swift` 必须挂在 path 为 `Views` 的 group 下，`tools/_pbx_check.py` 会查这个）

然后：

4. **Sources build phase** 各自加：
   - `AevisApp` target 的 `PBXSourcesBuildPhase`：`MusicActivityAttributes.swift` + `MusicLiveActivityController.swift`
   - `AevisMusicWidget` target 的 `PBXSourcesBuildPhase`：`MusicActivityAttributes.swift` + `MusicLiveActivityWidget.swift`

> 就这些。**不需要新建 entitlements 文件，也不需要给任何 target 加 `CODE_SIGN_ENTITLEMENTS`** —— 封面内嵌在 `ContentState` 里，走不到共享容器（理由见第 4 节）。

### 5.2 新增 Widget target 本体（新增 target 时最容易漏的三块）

1. `PBXNativeTarget`（`productType = "com.apple.product-type.app-extension"`，`productName = AevisMusicWidget`）+ `buildConfigurationList`（Debug/Release）+ 对应的 `XCBuildConfiguration` 里设置：
   - `PRODUCT_BUNDLE_IDENTIFIER = com.aevis.app.AevisMusicWidget`
   - `INFOPLIST_FILE = AevisMusicWidget/Info.plist`
   - `IPHONEOS_DEPLOYMENT_TARGET = 16.1`
   - `SKIP_INSTALL = YES`、`LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks"`
   - `PRODUCT_NAME = "$(TARGET_NAME)"`、`SWIFT_VERSION = 5.0`、`TARGETED_DEVICE_FAMILY = 1`
   - **不要**加 `CODE_SIGN_ENTITLEMENTS`（不需要 App Group）
2. `PBXFileReference` + `PBXGroup` 里那个 `.appex` 产物，并把它加进 **`Products`** group
3. **`PBXCopyFilesBuildPhase`（name = `Embed App Extensions`，`dstSubfolderSpec = 13`）加在 `AevisApp` target 的 buildPhases 里**，并把 appex 的 `PBXBuildFile`（`settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }`）放进去 —— 漏了产物里就没有 `PlugIns/AevisMusicWidget.appex`，装上去灵动岛永远不出现
4. **`PBXTargetDependency` + `PBXContainerItemProxy`**：`AevisApp` 依赖 `AevisMusicWidget`。漏了 → 偶发「扩展没编译就打包」，或者 Xcode 报 cycle/找不到产物
5. `PBXProject` 的 `targets` 数组加上新 target 的 UUID；`attributes.TargetAttributes` 里补 `LastSwiftMigration` 之类的可省

### 5.3 校验

改完跑：

```bash
cd ios-rewrite
python3 tools/_pbx_check.py      # 引用必须都能落到磁盘
python3 tools/_ios_selfcheck.py  # 静态自检
```

---

## 6. 云构建验证点（`build-ipa-rewrite.yml`）

推 `ipa-rw-*` tag 后看 Actions 日志：

1. `Static self-check (Swift)` / `Swift syntax gate (swiftc -parse)` 绿 —— 注意 `swiftc -parse` 会**全量扫** `AevisApp/**/*.swift`，包括 Widget 那个文件；只做语法分析，`import ActivityKit` 不解析类型，过不了就纯是语法错。
2. 编译日志里出现 **`AevisMusicWidget`** 的 target 构建（`CompileSwift ... AevisMusicWidget`、`Ld ... AevisMusicWidget.appex/AevisMusicWidget`）。
3. 打包产物里存在：
   ```
   Payload/Aevis.app/PlugIns/AevisMusicWidget.appex
   Payload/Aevis.app/PlugIns/AevisMusicWidget.appex/AevisMusicWidget
   ```
   解 ipa 自查：
   ```bash
   unzip -l Aevis-rewrite-unsigned.ipa | grep -i AevisMusicWidget
   ```
4. 产物里 `Payload/Aevis.app/Info.plist` 含 `NSSupportsLiveActivities = true`：
   ```bash
   unzip -p Aevis-rewrite-unsigned.ipa Payload/Aevis.app/Info.plist | plutil -p - | grep -i liveactivit
   ```

真机验收（自签机）：播放一首歌 → 上滑退到桌面 → 灵动岛出现封面/歌名/歌词；锁屏可见深色卡片；暂停后数字冻结、图标变 `play.fill`；切歌封面和歌词跟着变（**不是每秒刷新**，是切歌 + 歌词换行时才 `update`）。

---

## 7. 常见失败对照表

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `'main' attribute cannot be used in a module that contains top-level code` / `duplicate '@main'` | `MusicLiveActivityWidget.swift` 被加进了 **App** target | 从 App target 的 Target Membership 里取消勾选 |
| `cannot find type 'MusicActivityAttributes' in scope` | `MusicActivityAttributes.swift` 只加了一个 target | 两个 target 都勾 |
| 卡片能起但**没有封面**，只有音符 | 封面下载失败 / 压缩后仍 > 2KB 被丢弃（日志 `封面压缩后仍超过 2KB`）/ payload 超限被兜底丢掉（日志 `payload 超限，已丢弃封面小图`） | 看日志确认是哪一层；这属于设计内降级，歌名/歌词/进度不受影响。别去加 App Group —— 自签名下拿不到共享容器 |
| 卡片完全不刷新 / 卡住 | `ContentState` 编码后超过 4KB payload 上限 | 已内置兜底（>3500 先丢封面、再截歌词）；若仍复现，说明是别的字段变大，检查 `lyricLine` 是否被塞了整篇歌词 |
| `Activity.request` 抛错，日志 `[Music] Live Activity 启动失败` | 少了 `NSSupportsLiveActivities`；或系统设置里关了本 App 的「实时活动」；或卡片数超限 | 加 Info.plist key；`start` 前我们已经把旧卡片全 `end(.immediate)` 了 |
| 灵动岛一直不出来，只有锁屏卡 | 设备 iOS < 16.2（App 侧代码门槛）/ 扩展没被嵌进 ipa / 系统设置里关了「实时活动」 | 真机验证；检查 `PlugIns/AevisMusicWidget.appex` |
| 卡片停在 00:00 不动 | 用了 App 端每秒 update 的老思路，或 `startedAt` 传了错误的时间点 | 进度只用 `Text(timerInterval:)` / `ProgressView(timerInterval:)`；暂停恢复时把 `startedAt` 往前推 |
| 卡片不消失（僵尸卡） | 结束走了 `.default` | `end` 用 `dismissalPolicy: .immediate`（已实现） |
| Widget 里 `cannot find 'AE' in scope` | 在 Widget 文件里引了 App 的品牌色 | 不允许；用 `.white` / `.white.opacity()` |

---

## 8. 接线（已落地在 `MusicPlayer`）

控制器只暴露静态方法，不依赖 `MusicPlayer` 内部。已按下面五个时机全部挂上（全在 `Views/MusicView.swift` 的 `MusicPlayer`）：

| 时机 | 位置 | 动作 |
| --- | --- | --- |
| 切歌（网络歌） | `load(_:)` 成功分支 / `playLocal(_:)` | `startLiveActivity(for:)` → 先 `start`（无封面）立卡片，再补封面 + 首句歌词 `update` |
| 恢复播放 | `resume()` | `syncLiveActivity(isPlaying: true)`，`startedAt = now − elapsed` |
| 暂停 | `pause()` | `syncLiveActivity(isPlaying: false)` |
| 拖进度 | `seek(to:)` | `syncLiveActivity(isPlaying:)`（进度条立刻对齐） |
| 歌词换行 | `tick()` → `syncLiveActivityLyric()` | 行号变了 **且** 距上次 ≥5s 才 `update` |
| 收卡片 | `load` 失败 / 队列播完 / 手动停 | `endLiveActivity()`（`.immediate`） |
| 冷启动 | `init()` | `MusicLiveActivity.endAll()` 清残留 |

**不要**在返回主页 / 退到桌面 / `onDisappear` 里 end —— 用户要的就是退出后还在。

```swift
// 切歌（实际实现是分两步：先立卡，再补封面+歌词）
await MusicLiveActivity.start(songId: "\(target.id)", title: target.name, artist: target.artist,
                              coverData: nil, lyricLine: "", duration: total, startedAt: Date())
let cover = await MusicLiveActivity.prepareCoverData(url: target.cover)   // 只下这一次
await MusicLiveActivity.update(..., coverData: cover, lyricLine: 首句, ...)
```

注意事项：

- **进度不要 update**。0.5s 的 `timeObserver` 只用来刷 App 内 UI；灵动岛进度靠 `Text(timerInterval:)` 自己走。
- **封面只下一次**：切歌时算一次 `Data` 存进 `activityCoverData`，后续 `update` 复用；锁屏封面（`artworkCache`）已存在时用同参同步版 `prepareCoverData(image:)`，不再发 CDN 请求。
- **歌词节流**：`activityLyricIndex`（行号）+ `lastLyricUpdateAt`（时间戳）双闸，≥5 秒才推一次。
- 全部调用都包在 **`if #available(iOS 16.2, *) { }`** 里（枚举本身已经是 `@available(iOS 16.2, *)`）。**不要写 16.1**。
- 为什么是 16.2 而不是 16.1：`Activity.request(attributes:content:pushType:)` / `ActivityContent(state:staleDate:)` / `update(_:)` / `end(_:dismissalPolicy:)` 全是 16.2 的 API（16.1 只有 `DynamicIsland` 那套 UI）。所以方法内部**不再有** `guard #available`，可用性一刀切在类型上。iOS 16.0 / 16.1 上不会有灵动岛，其它功能不受影响。
- `Info.plist` 只保留 `NSSupportsLiveActivities`；**`NSSupportsLiveActivitiesFrequentUpdates` 已删**（零推送、纯本地 update，用不到，反而可能踩到需要 Apple 特批 entitlement 的分支）。

### 歌词（已接）

`MusicPlayer.startLiveActivity` 里用 `NeteaseAPI.lyric(id:)` 取 LRC 原文，`MusicPlayer.parseLRC` 解析成 `[(time: Double, text: String)]`（只认行首 `[mm:ss.xx]`，`[ti:]` / `[ar:]` / `[offset:]` 这类元信息会被 `parseStamp` 挡掉），`tick()` 里按 `elapsed` 找当前行。取不到歌词就是空串，卡片只显示歌名 / 歌手 / 进度。
