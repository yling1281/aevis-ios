import Foundation

// MARK: - OTA 安装清单（manifest.plist）生成器（2026-12-13）
//
// ⚠️⚠️ 先把事实写死在这里，别再让别人踩一遍：
//   `itms-services://?action=download-manifest&url=<plist>` 里的 plist 地址
//   **必须是公网可达的 https**。iOS 收到这个 scheme 后，是由**系统安装服务**（不是本 App）
//   去下载 plist、再按 plist 里的 `software-package` 去下 IPA —— 那个进程读不到 App 沙盒，
//   所以 `file://` / `Documents` 里这份 plist **永远装不上**，点了只会静默失败或弹「无法连接」。
//   写成 `itms-services://...&url=file://...` 也不行（系统进程没有沙盒权限）。
//   → 本地这份 plist 的用途只有两个：**留存归档 + 分享给别人**，别对用户承诺「点它就能装」。
//
// 安装优先级（与 `UpdateSheet` 的文案、`AppUpdateCenter.openInstall()` 的行为一致）：
//   ① 全能签 `nsk-sign://web?url=<ipa 直链>`
//      —— 已装全能签：下载 + 导入 + 签名 + 安装一步到位，这是**本 App 唯一顺滑的升级路径**
//         （线上发的是未签名 IPA，iOS 自己不会装，必须过签名工具）；
//   ② `itms-services://?action=download-manifest&url=https://api2.lingyan.cyou/dl/manifest-<ver>.plist`
//      —— 只有「企业签名 / 已签名 IPA + 公网 https 清单」才走得通，未签名包走到这步会失败；
//   ③ 系统浏览器打开 ipa 直链 —— 落到「文件」App，再由用户拿签名工具安装。
//
// 换句话说：①是给人用的，②是给「将来换成已签名分发」留的口子，③是最后兜底。

enum UpdateManifest {

    /// 与 `Info.plist` / pbxproj 的真实值一致：`com.aevis.app`。
    /// 运行时优先取 `Bundle.main.bundleIdentifier`（分渠道包改 bundle id 时不用改代码），
    /// 取不到才落这个常量（脚本 / 测试环境没有 Bundle 时）。
    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "com.aevis.app"
    }

    /// 国内直链根（西安节点）。plist 里的 `software-package` 也指向这里 ——
    /// 系统安装服务是**在设备上**发请求的，所以这两条 URL 必须是设备能通的公网地址。
    static let publicBaseURL = "https://api2.lingyan.cyou/dl"

    /// 图标：服务器上已有一张 `aevis-source.png`（与官网同源），`display-image` 与
    /// `full-size-image` 共用它。iOS 的安装确认框只认 png/jpeg，别塞 svg。
    static let iconURL = publicBaseURL + "/aevis-source.png"

    /// `kind=software` 那一项固定标题（安装确认框里显示）。
    static let appTitle = "Aevis"

    // MARK: - 地址

    /// IPA 的**国内直链**（落盘文件名约定：`Aevis-<ver>-build<build>-unsigned.ipa`）。
    static func ipaURL(version: String, build: String) -> String {
        publicBaseURL + "/Aevis-\(version)-build\(build)-unsigned.ipa"
    }

    /// 服务器上这份清单的公网地址（`/dl/` 由 nginx `alias` 指到 `/var/www/aevis-dl/`，
    /// 且已单独补 `default_type application/xml`，否则 iOS 会因 MIME 不对拒收）。
    static func publicManifestURL(version: String) -> String {
        publicBaseURL + "/manifest-\(version).plist"
    }

    /// 生成可直接 `UIApplication.open` 的 `itms-services` 链接。
    ///
    /// ⚠️ 只能指向**公网 https** 的清单（见文件头）。本地 `Documents` 里的那份传进来必然失败。
    /// query value 要编码：`.urlQueryAllowed` 不转义 `?` `&` `=`，会截断参数。
    static func itmsServicesURL(manifestURL: String) -> URL? {
        let target = manifestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "?&=+#%")
        guard let encoded = target.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "itms-services://?action=download-manifest&url=" + encoded)
    }

    /// 按版本拼服务器上那份清单的地址（`https://api2.lingyan.cyou/dl/manifest-<ver>.plist`）。
    static func itmsServicesURL(version: String) -> URL? {
        itmsServicesURL(manifestURL: publicManifestURL(version: version))
    }

    // MARK: - 内容

    /// OTA 清单 XML。
    ///
    /// 键必须齐（少 `metadata.bundle-identifier` 系统直接不理）：
    /// - `items[0].assets`：`software-package`=IPA 的 https 地址、`display-image`、`full-size-image`；
    /// - `items[0].metadata`：`bundle-identifier` / `bundle-version` / `kind=software` / `title`。
    ///
    /// `bundle-version` 用 **build 号**（`CFBundleVersion`）而不是 marketing version：
    /// 系统拿它跟已装包比对，`2.85` 这种值在同一个 major 内改了 build 也看不出差别。
    ///
    /// 模板同样走 `__XXX__` 占位符而不是 Swift 字符串插值：`tools/_ios_selfcheck.py` 的
    /// 括号平衡检查会把 `\(` 当成「括号被吞掉」，插值一多就误报。
    static func manifestXML(version: String, build: String) -> String {
        // 顺序不能反：`<?xml?>` 必须是第一行，DOCTYPE 紧随其后，然后才是 `<plist>`。
        // 反过来（DOCTYPE 在声明前）plistlib / 系统安装服务都会判「Invalid file」。
        var xml = xmlDecl + "\n" + doctype + "\n" + template
        xml = xml.replacingOccurrences(of: "__IPA_URL__", with: ipaURL(version: version, build: build))
        xml = xml.replacingOccurrences(of: "__ICON_URL__", with: iconURL)
        xml = xml.replacingOccurrences(of: "__BUNDLE_ID__", with: bundleIdentifier)
        xml = xml.replacingOccurrences(of: "__BUILD__", with: build)
        xml = xml.replacingOccurrences(of: "__TITLE__", with: appTitle + " " + version)
        return xml
    }

    /// XML 声明与 DOCTYPE 各用**单行**常量：DOCTYPE 里的 `-//Apple//DTD` 与 `http://` 含着
    /// 两段 `//`，放进多行模板会被 `tools/_ios_selfcheck.py` 的注释扫描误判
    /// （把后半行当行内注释吞掉，连带括号平衡一起报错）。
    private static let xmlDecl = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
    private static let doctype = "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"

    private static var template: String {
        """
        <plist version="1.0">
        <dict>
            <key>items</key>
            <array>
                <dict>
                    <key>assets</key>
                    <array>
                        <dict>
                            <key>kind</key>
                            <string>software-package</string>
                            <key>url</key>
                            <string>__IPA_URL__</string>
                        </dict>
                        <dict>
                            <key>kind</key>
                            <string>display-image</string>
                            <key>needs-shine</key>
                            <false/>
                            <key>url</key>
                            <string>__ICON_URL__</string>
                        </dict>
                        <dict>
                            <key>kind</key>
                            <string>full-size-image</string>
                            <key>needs-shine</key>
                            <false/>
                            <key>url</key>
                            <string>__ICON_URL__</string>
                        </dict>
                    </array>
                    <key>metadata</key>
                    <dict>
                        <key>bundle-identifier</key>
                        <string>__BUNDLE_ID__</string>
                        <key>bundle-version</key>
                        <string>__BUILD__</string>
                        <key>kind</key>
                        <string>software</string>
                        <key>title</key>
                        <string>__TITLE__</string>
                    </dict>
                </dict>
            </array>
        </dict>
        </plist>

        """
    }

    // MARK: - 落盘

    /// 写到 `Documents/AevisUpdate/manifest-<ver>.plist`，返回路径。
    ///
    /// 存到沙盒里只是「留一份可分享的清单」（用户点「分享」能把它发给别人 / 后台留存），
    /// **不是**安装入口 —— `itms-services` 只认公网 https，见文件头。
    @discardableResult
    static func write(version: String, build: String) throws -> URL {
        let dir = try UpdatePageBuilder.directory()
        let url = dir.appendingPathComponent("manifest-\(version).plist", isDirectory: false)
        let xml = manifestXML(version: version, build: build)
        try xml.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
