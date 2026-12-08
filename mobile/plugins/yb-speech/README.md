# yb-speech —— 系统本地语音识别插件

只用**系统自带**的语音识别，不联网、不接任何第三方 ASR（讯飞/阿里/Google Cloud 都没有）。

- Android：`android.speech.SpeechRecognizer` + `RecognizerIntent.EXTRA_PREFER_OFFLINE`
- iOS：`SFSpeechRecognizer` + `requiresOnDeviceRecognition = true`

## JS 契约

插件名 `YbSpeech`，网页侧用 `window.Capacitor.Plugins.YbSpeech`。

```js
// 1) 问系统支不支持本地识别
const r = await YbSpeech.isAvailable();
// { available: boolean, offline: boolean, authorized?: boolean,
//   reason: string, platform: 'android'|'ios', apiLevel?: number, languages?: string[] }

// 2) 开始听（说话结束自动收尾）
const { text } = await YbSpeech.start({ lang: 'zh-CN', preferOffline: true, timeout: 15000 });
// 没听到 → { text: '' }（不是 reject）

// 3) 取消 / 打断
await YbSpeech.stop();
```

行为约定：

| 情况 | 结果 |
| --- | --- |
| 没说话 / 没听清 | `start()` resolve `{ text: '' }` |
| 用户再点一次麦克风（网页调 `stop()`） | 挂着的 `start()` 用 `{ text: '' }` 结束，不会悬挂 |
| 超时（默认 15s） | resolve `{ text: '' }` 或已识别到的部分文本 |
| 没有离线语音包 | `isAvailable()` → `available: false`，网页自行降级，**不抛错** |
| `start()` 时才发现没包 | reject，`code = OFFLINE_UNAVAILABLE` / `LANGUAGE_UNAVAILABLE`，带中文提示 |
| 没给麦克风权限 | 先弹系统授权；拒了就 reject `MIC_PERMISSION_DENIED` |

## Android 的 `available` 怎么判的

`SpeechRecognizer` 对外没有「离线包在不在」的接口，所以分 API 版本：

- **API 33+**：`createOnDeviceSpeechRecognizer` + `checkRecognitionSupport()`，读 `getInstalledOnDeviceLanguages()`。
  非空才算 `available: true`（这是最准的）。
  需要 `RECORD_AUDIO` 权限才能探测；没权限时退回下一档。
- **API 31–32**：`SpeechRecognizer.isOnDeviceRecognitionAvailable()`。
- **API 23–30**：系统不给查。返回 `available: true, reason: 'legacy_unknown'`，
  让网页试一次（这些机器上 `EXTRA_PREFER_OFFLINE` 往往真能本地跑），真失败时 `start()` 会带原因 reject。
  这里故意不报 `false`，否则没装离线包的机器反而正常、装了包的机器被永久置灰。
- 完全没有识别服务（极简 ROM）：`available: false, reason: 'no_recognition_service'`。

`start()` 在 API 31+ 且系统支持时用 `createOnDeviceSpeechRecognizer()`，**强制走设备端**；
否则退回 `createSpeechRecognizer()` + `EXTRA_PREFER_OFFLINE`。

## 文件

```
plugins/yb-speech/
├── package.json                     # capacitor.android / capacitor.ios 指向下面两个目录
├── index.js                         # 空桩（原生插件，没有 web 实现）
├── YbSpeech.podspec                 # 名字必须叫 YbSpeech：CLI 用 fixName("yb-speech")
├── Package.swift                    # 以后切 SPM 时用，名字同样是 YbSpeech
├── android/
│   ├── build.gradle
│   └── src/main/
│       ├── AndroidManifest.xml      # RECORD_AUDIO + <queries> RecognitionService
│       └── java/com/yiban/speech/YbSpeechPlugin.java
└── ios/Sources/YbSpeechPlugin/YbSpeechPlugin.swift
```

## 安装（已在工程里做好）

`mobile/package.json` 里已加 `"yb-speech": "file:plugins/yb-speech"`，
`capacitor.config.json` 里已登记 `"includePlugins": ["yb-speech"]`。

```bash
cd mobile
npm install          # 本地插件是软链，改 plugins/ 下的代码立刻生效
npx cap sync android # 会写进 android/capacitor.settings.gradle + app/capacitor.build.gradle
npx cap sync ios     # 会往 Podfile 加 pod 'YbSpeech'
```

⚠️ `includePlugins` 是白名单：以后再加别的 Capacitor 插件，必须把包名补进这个数组，否则会被忽略。

## iOS 注意事项

- `Info.plist` 必需三个 key：`NSSpeechRecognitionUsageDescription`、`NSMicrophoneUsageDescription`、
  `NSCameraUsageDescription`（视频通话用），已加在 `ios/App/App/Info.plist`。
- `supportsOnDeviceRecognition` 是 iOS 13+；更老的系统直接 `available: false`。
- 首次使用要联网**下载中文离线模型**（系统行为，不是我们联网）；下完就不再需要网络。
- 模拟器上 `AVAudioEngine` 常常拿不到输入格式，会返回 `NO_AUDIO_INPUT`，请用真机测。

## 真机自测

```js
// Safari/Chrome 远程调试里直接跑
const P = window.Capacitor?.Plugins?.YbSpeech;
await P.isAvailable();            // 看 available / reason
await P.start({ lang: 'zh-CN' });  // 说一句「你好」
await P.stop();
```
