// QQ 授权回跳 URL 的 Foundation 解析实测（2026-12-09）
//
// 目的：确认 `aevis://login/?token=…`（werkzeug redirect() 规范化后会多一个斜杠）
// 在 URL / URLComponents 上到底解析成什么，以及 AevisApp 里判断是否认得出它。
// 本机是 Windows 装不了 Swift/Foundation，所以放到 GitHub Actions 的 macOS runner 上跑，
// 结果用 `::notice::` 输出到 check-run 注解（匿名可读，见 PR/run 页面）。
//
// 跑法：swift Tests/QQDeepLinkParse.swift
import Foundation

struct ProbeCase {
    let name: String
    let raw: String
}

let token43 = "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8S9t0UvW"   // 43 字符，和服务端 _issue() 长度一致
let cases: [ProbeCase] = [
    ProbeCase(name: "服务端实际形态(带斜杠)", raw: "aevis://login/?token=\(token43)&uid=42&src=qq"),
    ProbeCase(name: "源码直拼形态(无斜杠)", raw: "aevis://login?token=\(token43)&uid=42&src=qq"),
    ProbeCase(name: "失败分支(带斜杠)", raw: "aevis://login/?src=qq&qq_error=access_denied&msg=%E7%94%A8%E6%88%B7%E5%8F%96%E6%B6%88%E6%8E%88%E6%9D%83"),
    ProbeCase(name: "token 含 Base64 特殊字符", raw: "aevis://login/?token=AbC%2BdEf%2Fgh%3D&src=qq"),
    ProbeCase(name: "scheme 后直接跟 path", raw: "aevis:///login?token=\(token43)"),
    ProbeCase(name: "大写 scheme/host", raw: "AEVIS://Login?token=\(token43)")
]

func oldLogic(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "aevis"
        && ((url.host ?? "").lowercased() == "login" || url.absoluteString.contains("login?"))
}

func newLogic(_ url: URL) -> Bool {
    let scheme = (url.scheme ?? "").lowercased()
    let host = (url.host ?? "").lowercased()
    let path = url.path.lowercased()
    let lowered = url.absoluteString.lowercased()
    return scheme == "aevis"
        && (host == "login"
            || path == "/login" || path.hasPrefix("/login")
            || lowered.contains("login?"))
}

func report(_ c: ProbeCase) {
    let url = URL(string: c.raw)!
    let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let items = comps?.queryItems ?? []
    func v(_ n: String) -> String { items.first(where: { $0.name == n })?.value ?? "<nil>" }
    let token = v("token")
    let tokenLen = token == "<nil>" ? 0 : token.count
    // 单行输出：GitHub 注解一条消息，便于匿名从 check-run annotations 读取
    print("::notice::QQPROBE[\(c.name)] absoluteString=\(url.absoluteString)"
        + " | URL.host=\(url.host ?? "<nil>") URL.path=\(url.path)"
        + " | URLComponents.host=\(comps?.host ?? "<nil>") URLComponents.path=\(comps?.path ?? "<nil>")"
        + " | queryKeys=\(items.map { $0.name }.joined(separator: ","))"
        + " | tokenLen=\(tokenLen) tokenHead=\(token == "<nil>" ? "<nil>" : String(token.prefix(6)))"
        + " | qqError=\(v("qq_error")) msgLen=\(v("msg") == "<nil>" ? 0 : v("msg").count)"
        + " | isAppDeepLink_old=\(oldLogic(url)) isAppDeepLink_new=\(newLogic(url))")
}

print("::notice::QQPROBE begin：Foundation URL/URLComponents 实测（macOS runner）")
for c in cases { report(c) }
print("::notice::QQPROBE end（共 \(cases.count) 条）")
