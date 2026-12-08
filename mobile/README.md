# 打包成 App（Android APK / iOS 主屏）

网页本身已经能全屏（PWA）。要真正装成 App、拿到摄像头权限，走这条路。

## 一、iPhone：不用打包

Safari 打开站点 → 分享 → **添加到主屏幕**。之后从桌面图标进，就是全屏：没有地址栏、没有 Safari 底部条。

这套已经配好：`manifest.webmanifest`、`apple-mobile-web-app-capable`、`black-translucent` 状态栏、`safe-area-inset` 全部让位、180×180 的 `apple-touch-icon`。

⚠️ iOS **只认 Safari**。用微信内置浏览器、「文件」预览打开都不会出现「添加到主屏幕」。

## 二、Android：两条路

### A. 先试 PWA（一分钟）

<u>Chrome 打开 → 菜单 → </u>**<u>安装应用</u>**<u>。装完同样是全屏，还能拿到摄像头/麦克风。  
Chrome 要求有 manifest + service worker，这两个都已经有了。</u>

### <u>B. 打成 APK（Capacitor）</u>

<u>本机没有 Android SDK/JDK 时，用云打包。仓库里放好 `.github/workflows/build-apk.yml`（就是同目录的 `build-apk.yml`），推上去点运行，产物在 Actions 的 Artifacts 里。</u>

本地有环境的话：

```bash
cd mobile
npm install
cp -r ../web ./www
npx cap add android
npx cap sync android
cd android && ./gradlew assembleDebug
# 产物：android/app/build/outputs/apk/debug/app-debug.apk
```

**关键一件事**：APK 里网页不是从你的域名加载的（走 `https://localhost`），所以接口地址要写死。  
`www/index.html` 和 `www/call.html` 里的

```html
<meta name="api-base" content="">
```

改成

```html
<meta name="api-base" content="https://call.你的域名.com">
```

不填这行，APK 里所有请求都会打到 `https://localhost/api/...`，全部 404。

### 权限

`AndroidManifest.xml` 里必须有 `CAMERA`、`RECORD_AUDIO`、`MODIFY_AUDIO_SETTINGS`。  
Capacitor 的 BridgeWebChromeClient 会把 `getUserMedia` 的请求转成系统权限弹窗 —— 这也正是忆伴插件缺的那一环。

如果真机上 `getUserMedia` 还是被拒，装 `@capacitor/camera` 兜底，或者自己重写 `MainActivity.onPermissionRequest`。

## 三、热更新（推荐做法）

别把网页打进 APK。用 `capacitor.config.remote.json`：

```bash
npx cap add android
cp capacitor.config.remote.json capacitor.config.json
npx cap sync android
cd android && ./gradlew assembleDebug
```

`server.url` 指向你的域名，APK 只是个壳，**打开时加载线上网页**。以后改文案、改界面、加功能，  
只要把 `web/` 传到服务器，用户下次打开就是新版 —— 不用重发 APK、不用用户重装。

代价两个，都得认：

- **断网打不开**：壳自己没内容。可以接受（通话本来就要联网）。
- **首次加载慢**：第一次打开要拉页面。第二次有 service worker 缓存，快很多。

要离线也能开，就得把网页打进包里（默认配置），那就失去了热更新，只能整包重发。

## 四、把 APK 发出去

服务器上：

```bash
scp app-debug.apk root@your-server:/opt/yiban-call/data/app.apk
cat > /opt/yiban-call/data/app-version.json <<'EOF'
{ "version": "0.1.0", "notes": "首个测试版", "url": "/app.apk" }
EOF
```

首页会自动出现「下载 APK」按钮（读到 `app-version.json` 才显示），下载地址是 `/app.apk`，  
带 `Content-Type: application/vnd.android.package-archive`，微信里点开会提示用浏览器打开。

发新壳（极少）：换 `app-version.json` 里的版本号 + 覆盖 `app.apk`。日常改网页不需要动这两步。

## 五、差异

|      | 插件（忆伴内） | PWA / APK     |
| ---- | ------- | ------------- |
| 摄像头  | ❌       | ✅             |
| 麦克风  | ❌       | ✅             |
| 后台常驻 | ❌       | ❌ 一样会被系统挂起    |
| 角色来源 | 忆伴      | 靠插件推人设过去      |
| 上架   | 忆伴插件市场  | 应用商店（APK 可侧载） |

## 六、注意

- 打包 App 后要**自己承担**摄像头权限的合规（隐私政策、权限说明），应用商店会查。
- APK 侧载渠道（应用宝、酷安、自己的群）比商店松，但用户信任成本高。
- iOS 想上 App Store 得用 Xcode 打包 + 审核，网页版装主屏是最省事的路。

## 七、系统本地语音识别（YbSpeech 插件）

麦克风按钮现在是三档降级：**壳里的 YbSpeech（设备本地） → 浏览器自带 → 直接禁用**。
插件在 `plugins/yb-speech/`，细节看那里的 `README.md`。

一句话：安卓没装中文离线语音包时，`isAvailable()` 会老实返回 `available: false`，网页据此把按钮置灰，
不会假装「没听清」骗用户。iOS 走 `SFSpeechRecognizer` + `requiresOnDeviceRecognition`，音频不出设备。

### 本机构建 APK

Capacitor 7 的 `capacitor.build.gradle` 里写死了 `JavaVersion.VERSION_21`，**JDK 17 会直接失败**（`invalid source release: 21`）。
所以本机用 21 —— 仓库里已经放了脚本，直接调：

```bat
cd mobile\android
build-local.bat :app:assembleDebug
:: 产物：android\app\build\outputs\apk\debug\app-debug.apk
```

脚本干的事（手动执行时照抄这几条）：

| 坑 | 解法 |
| --- | --- |
| JDK 版本 | `JAVA_HOME=F:\Operit\android-build\jdk-21.0.12.1+1`（不能用仓库里的 jdk-17） |
| SDK / 依赖缓存 | `ANDROID_HOME=F:\Operit\android-build\sdk`、`GRADLE_USER_HOME=F:\Operit\android-build\gradle-home` |
| git bash 下 `gradle` 脚本报 `xargs: environment is too large for exec` | 别用 `bin/gradle`，用 `gradle.bat` |
| AGP 拉起的 `javac`/`jlink` 子 JVM 默认要物理内存 1/4 的堆，报 `Could not reserve enough space` | `set JAVA_TOOL_OPTIONS=-Xmx512m` |
| daemon 默认堆 1.5G | `-Dorg.gradle.jvmargs=-Xmx1024m -XX:+UseSerialGC` |

只验证插件本身（不打包，最快）：

```bat
cd mobile\android
build-local.bat :yb-speech:assembleDebug
:: 产物：plugins\yb-speech\android\build\outputs\aar\yb-speech-debug.aar
```

注意：整包里 `:app:dexBuilderDebug` 那一步要吃 1.5G 以上内存。机器内存被占满时 daemon 会被系统直接杀掉
（`hs_err_pid*.log` 里写 `Native memory allocation (malloc) failed`），这不是代码问题 —— 等内存空出来再跑，
或者用云端 `build-apk.yml`。
