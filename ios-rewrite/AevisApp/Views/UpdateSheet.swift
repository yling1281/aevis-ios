import SwiftUI

/// 更新弹窗（2026-12-13 展示层改为**内嵌 H5**）。
///
/// 改动边界（重要，别把行为一起改了）：
/// - **没动**：`AppUpdateCenter` 的检测 / 版本比较 / 强制标记 / 30 分钟节流、
///   `AevisApp.updateBinding` 的空 set + `.interactiveDismissDisabled` 双重关闭保护、
///   以及 `openInstall()`（全能签优先，`completion == false` 回落浏览器）。
/// - **只换皮**：原来这一屏是原生 SwiftUI 拼的（logo / 版本行 / 磨砂说明卡 / 大按钮），
///   现在由 `UpdatePageBuilder` 生成 `Documents/AevisUpdate/update.html`，
///   `UpdateWebView` 加载它，页面里两个按钮通过 `aevisUpdate` 消息通道回调到这里。
///
/// 为什么保留一套原生兜底：H5 依赖 WebKit + 沙盒可写。一旦写文件失败或 webview 起不来，
/// **强制更新必须仍然能装**（否则用户被永久锁在弹窗里）。兜底只做最小集：版本行 + 主按钮。
struct UpdateSheet: View {
    @ObservedObject var center: AppUpdateCenter

    /// 已生成的 H5 路径；nil = 还没生成完（显示占位）。
    @State private var pageURL: URL?
    /// 页面生成失败（写盘失败等）→ 落回原生兜底界面。
    @State private var pageFailed = false
    /// webview 身份标识：内容重写后 +1，逼 `UpdateWebView` 重建一次（否则路径没变不会重载）。
    @State private var pageToken = 0

    private var info: AppUpdateCenter.UpdateInfo? { center.latest }

    var body: some View {
        ZStack {
            if let info {
                if let url = pageURL {
                    UpdateWebView(fileURL: url) { action in
                        handle(action, info: info)
                    }
                    // token 变了就换一个 webview 实例：`loadFileURL` 只在首次加载，
                    // 同路径重写文件不会自动刷新（`updateUIView` 里比对的是 URL）。
                    .id(pageToken)
                } else if pageFailed {
                    nativeFallback(info)
                } else {
                    // 生成 html 是毫秒级同步操作，这一帧基本看不到；给个占位避免白屏闪一下
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        // 强制更新时禁止下滑关闭（外层 binding 的 set 也已置空，这里是第二道保险）
        .interactiveDismissDisabled(info?.force ?? false)
        // 版本信息一变就重写页面（`UpdateInfo` 是 Equatable，task(id:) 可直接用）
        .task(id: info) {
            prepare(info)
        }
    }

    // MARK: - 生成页面

    /// 生成 `update.html` + 顺手落一份 `manifest-<ver>.plist` 留存。
    ///
    /// 两者都不联网、都是 KB 级，放主线程足够（写盘用 `atomically`，不会读到半个文件）。
    /// manifest 写失败**不影响弹窗**（它只是留存 / 分享用的存档，见 `UpdateManifest` 文件头）。
    @MainActor
    private func prepare(_ info: AppUpdateCenter.UpdateInfo?) {
        guard let info else { return }
        let build = AppGate.appBuild
        let content = UpdatePageBuilder.Content(
            currentVersion: info.current.isEmpty ? AppGate.appVersion : info.current,
            latestVersion: info.latest.isEmpty ? AppGate.appVersion : info.latest,
            build: build,
            notes: info.notes,
            force: info.force,
            hasOTA: info.hasOTA,
            isTestFlight: TestFlightUpdate.isTestFlightBuild
        )
        do {
            let url = try UpdatePageBuilder.write(content)
            try? UpdateManifest.write(version: content.latestVersion, build: build)
            pageURL = url
            pageFailed = false
            pageToken &+= 1
        } catch {
            NSLog("[UpdateSheet] 更新页生成失败，回落原生界面：\(error.localizedDescription)")
            pageFailed = true
            pageURL = nil
        }
    }

    // MARK: - H5 动作

    /// H5 只发两个字符串：`install` / `later`（见 `UpdatePageBuilder` 模板）。
    private func handle(_ action: String, info: AppUpdateCenter.UpdateInfo) {
        switch action {
        case "install":
            // 与原生版同一个入口：全能签 `nsk-sign://web?url=<ipa>` 优先，没装回落浏览器
            center.openInstall()
        case "later":
            // 强制更新时「稍后」按钮在 H5 里是隐藏的，这里再挡一道，防止被改包绕过
            guard !info.force else { return }
            center.dismiss()
        default:
            break
        }
    }

    // MARK: - 原生兜底（H5 起不来时）

    /// 最小可用界面：只保证「能看到版本 + 能点更新 + 非强制能关掉」。
    private func nativeFallback(_ info: AppUpdateCenter.UpdateInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AevisMascot(size: 44)
                    .shadow(color: AE.shadowColor, radius: 6, y: 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Aevis \(info.latest) 更新")
                        .font(.ae(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.accent)
                    Text("当前 \(info.current) · 最新 \(info.latest)")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }

            Text(info.notes.isEmpty ? "本次更新包含稳定性改进与问题修复。" : info.notes)
                .font(.ae(size: 14))
                .lineSpacing(6)
                .foregroundStyle(AE.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            Button { center.openInstall() } label: {
                Text("立即更新")
                    .font(.ae(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            if !info.force {
                Button { center.dismiss() } label: {
                    Text("以后再说")
                        .font(.ae(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
    }
}
