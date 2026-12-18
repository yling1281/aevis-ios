import UIKit

/// TestFlight 更新入口（2026-12-17）。
///
/// 用户口径：「更新不用 IPA 那个了，得提交到 TF，让更新直接跳转到 TF 去更新」。
/// 判定：`Bundle.main.appStoreReceiptURL` 末段是 `sandboxReceipt` = TestFlight / App Store 沙盒收据包。
/// 这种包点更新 → 打开 TestFlight App（`itms-beta://`）；没装 TF 就去 App Store 的 TF 页面。
/// 侧载的未签名 IPA 仍回落原来的 IPA 下载链路（那条路上还没有 TF）。
enum TestFlightUpdate {
    static let appStoreURL = URL(string: "https://apps.apple.com/cn/app/testflight/id899247664")!

    /// 当前是不是 TestFlight（或 App Store 沙盒）安装的包。
    static var isTestFlightBuild: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    }

    /// 跳到 TestFlight App（失败兜底 App Store 的 TestFlight 页）。
    static func open() {
        guard let tf = URL(string: "itms-beta://") else { return }
        UIApplication.shared.open(tf, options: [:]) { ok in
            if !ok, let store = URL(string: "https://apps.apple.com/cn/app/testflight/id899247664") {
                UIApplication.shared.open(store)
            }
        }
    }
}
