import Foundation
import SwiftUI

/// 全局配置：令牌 + 账号信息（只存 token，不存密码）。
final class Config: ObservableObject {
    static let shared = Config()

    static let server = "https://tp.lingyan.cyou"
    static let isDemo: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-demo")
        #else
        return false
        #endif
    }()

    @Published var token: String {
        didSet { UserDefaults.standard.set(token, forKey: "tp.token") }
    }
    @Published var username: String {
        didSet { UserDefaults.standard.set(username, forKey: "tp.user") }
    }
    @Published var isAdmin: Bool {
        didSet { UserDefaults.standard.set(isAdmin, forKey: "tp.admin") }
    }
    @Published var allowed: Bool {
        didSet { UserDefaults.standard.set(allowed, forKey: "tp.allowed") }
    }

    var hasToken: Bool { !token.isEmpty }

    private init() {
        self.token = UserDefaults.standard.string(forKey: "tp.token") ?? ""
        self.username = UserDefaults.standard.string(forKey: "tp.user") ?? ""
        self.isAdmin = UserDefaults.standard.bool(forKey: "tp.admin")
        self.allowed = UserDefaults.standard.bool(forKey: "tp.allowed")
    }

    func logout() {
        token = ""
        username = ""
        isAdmin = false
        allowed = false
    }

    func applyLogin(_ d: [String: Any]) {
        if let t = d["token"] as? String { token = t }
        if let u = d["user"] as? String { username = u }
        if let a = d["is_admin"] as? Bool { isAdmin = a }
        if let al = d["allowed"] as? Bool { allowed = al }
    }
}
