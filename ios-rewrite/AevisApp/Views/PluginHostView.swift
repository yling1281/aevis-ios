import SwiftUI
import WebKit

// MARK: - H5 ⇄ 原生宿主状态

struct PluginConfirm: Identifiable {
    let id: String
    let message: String
    let answer: (Bool) -> Void
}

struct PluginPickRequest {
    let answer: (String) -> Void
}

final class PluginHostModel: ObservableObject {
    @Published var title: String = ""
    @Published var toast: String = ""
    @Published var confirm: PluginConfirm?
    @Published var pickCharacter: PluginPickRequest?

    var dismiss: () -> Void = {}
    var openChat: (String) -> Void = { _ in }

    /// chat.send 首次要用户确认；同插件只问一次（按账号隔离）。
    func chatSendConfirmed(_ pluginID: String) -> Bool {
        UserDefaults.standard.bool(forKey: confirmKey(pluginID))
    }

    func markChatSendConfirmed(_ pluginID: String) {
        UserDefaults.standard.set(true, forKey: confirmKey(pluginID))
    }

    private func confirmKey(_ pluginID: String) -> String {
        "aevis.plugin.chatConfirmed#\(AccountScope.key)#\(pluginID)"
    }
}

// MARK: - chat.send：以用户身份真发一条消息（不伪造成功）

enum PluginChatSender {
    private static let ratePrefix = "aevis.plugin.chatSends"
    private static let rateLimit = 10
    private static let rateWindow: TimeInterval = 60

    /// 简单滑动窗口限流：60 秒内最多 10 条。写入在发消息前完成，失败也计入，防滥用。
    private static func takeRateTicket(_ pluginID: String) -> Bool {
        let d = UserDefaults.standard
        let key = "\(ratePrefix)#\(AccountScope.key)#\(pluginID)"
        let now = Date().timeIntervalSince1970
        var times = (d.array(forKey: key) as? [Double]) ?? []
        times = times.filter { now - $0 < rateWindow }
        guard times.count < rateLimit else { return false }
        times.append(now)
        d.set(times, forKey: key)
        return true
    }

    static func send(pluginID: String, characterID: String, text: String) async throws -> [String: Any] {
        guard let token = Session.shared.token, !token.isEmpty else {
            throw APIError.http(401, "请先登录再让插件发消息")
        }
        guard !characterID.isEmpty, !text.isEmpty else {
            throw APIError.decode("缺少角色或消息内容")
        }
        guard takeRateTicket(pluginID) else {
            throw APIError.http(429, "插件发消息太频繁，请稍后再试")
        }
        guard let persona = PersonaStore.get(id: characterID) else {
            throw APIError.decode("角色不存在")
        }

        let chosen = UserDefaults.standard.string(forKey: "aevisModel_\(characterID)") ?? ""
        var modelID = chosen.trimmingCharacters(in: .whitespacesAndNewlines)
        // 生图模型（id 带 -image）只走 `/v1/llm/image`，插件发消息是文本链路 → 当作没选，用服务端默认
        if APIClient.isImageModel(modelID) { modelID = "" }
        if modelID.isEmpty {
            // 不写死任何模型 id：拿不到服务端默认就明确失败，绝不悄悄用别的模型。
            let list = try await APIClient.llmModels()
            modelID = list.defaultID
        }
        guard !modelID.isEmpty else { throw APIError.decode("模型还没就绪，请先在角色设置里选模型") }

        let temperature = (UserDefaults.standard.object(forKey: "aevisTemp_\(characterID)") as? Double) ?? 1.0
        let history = LocalStore.load(pid: characterID).filter { !$0.skip }
        var messages: [[String: String]] = history.map { ["role": $0.role, "content": $0.content] }
        messages.append(["role": "user", "content": text])

        let chatPersona = APIClient.ChatPersona(
            id: persona.id, name: persona.name, relation: persona.relation,
            personality: persona.persona, appearance: "", worldview: "")
        let turn = try await APIClient.sendChatTurn(
            token: token, model: modelID, messages: messages,
            temperature: temperature, persona: chatPersona)

        let now = Date().timeIntervalSince1970
        var userMsg = Msg(role: "user", content: text)
        userMsg.ts = now
        var replyMsg = Msg(role: "assistant", content: turn.reply)
        replyMsg.ts = now
        var all = history
        all.append(userMsg)
        all.append(replyMsg)
        LocalStore.save(pid: characterID, msgs: all)

        return ["reply": turn.reply, "status": turn.status, "characterId": characterID]
    }
}

// MARK: - WKScriptMessageHandler（所有 bridge 方法的真源）

final class PluginBridge: NSObject, WKScriptMessageHandler {
    private let model: PluginHostModel
    private let installed: PluginInstalled
    private weak var webView: WKWebView?

    init(model: PluginHostModel, installed: PluginInstalled) {
        self.model = model
        self.installed = installed
    }

    func attach(_ web: WKWebView) { webView = web }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "aevisHost",
              let body = message.body as? [String: Any] else { return }
        let method = (body["method"] as? String) ?? ""
        let callbackId = (body["callbackId"] as? String) ?? ""
        let params = (body["params"] as? [String: Any]) ?? [:]
        dispatch(method: method, params: params, callbackId: callbackId)
    }

    private func dispatch(method: String, params: [String: Any], callbackId: String) {
        // 创作插件 › 调试 › 记录接口调用（键见 PluginStoreView.swift 的 PluginDebugFlags）：
        // 开关打开时写系统日志，只记插件 id / 方法名 / 参数键，不落参数值（可能含聊天内容等隐私）。
        if UserDefaults.standard.bool(forKey: PluginDebugFlags.logCallsKey) {
            let keys = params.keys.sorted().joined(separator: ",")
            NSLog("[PluginBridge] pid=%@ method=%@ params=[%@] callback=%@",
                  installed.id, method, keys, callbackId)
        }
        if let need = PluginPermission.required(for: method),
           !installed.manifest.hasPermission(need) {
            reject(callbackId, "permission_denied", "插件未声明 \(need) 权限")
            return
        }
        switch method {
        case "info", "app.getInfo":
            // safeAreaInsets / traitCollection 是 UIKit 属性，统一回主线程读。
            DispatchQueue.main.async { self.resolve(callbackId, self.infoPayload()) }
        case "app.setTitle":
            let t = string(params["title"])
            DispatchQueue.main.async { self.model.title = t }
            resolve(callbackId, ["ok": true])
        case "app.close":
            DispatchQueue.main.async { self.model.dismiss() }
            resolve(callbackId, ["ok": true])
        case "permissions.list":
            resolve(callbackId, ["permissions": installed.manifest.permissions,
                                 "domains": installed.manifest.domains])
        case "characters.list":
            let list = PersonaStore.all().map { p -> [String: Any] in
                ["id": p.id, "name": p.name, "tagline": p.tagline,
                 "avatar": p.avatar, "persona": p.persona, "relation": p.relation]
            }
            resolve(callbackId, ["characters": list])
        case "characters.get":
            let pid = string(params["id"])
            guard let p = PersonaStore.get(id: pid) else {
                reject(callbackId, "not_found", "角色不存在")
                return
            }
            resolve(callbackId, ["id": p.id, "name": p.name, "tagline": p.tagline,
                                 "avatar": p.avatar, "persona": p.persona, "relation": p.relation])
        case "characters.getSetting":
            let pid = string(params["id"])
            let temp = UserDefaults.standard.object(forKey: "aevisTemp_\(pid)") as? Double ?? 1.0
            resolve(callbackId, [
                "characterId": pid,
                "chatStyle": APIClient.outputStyle(forPersonaID: pid),
                "temperature": temp,
                "model": UserDefaults.standard.string(forKey: "aevisModel_\(pid)") ?? ""
            ])
        case "chat.getMessages":
            let pid = string(params["characterId"])
            guard !pid.isEmpty else { reject(callbackId, "missing_character_id"); return }
            let limit = (params["limit"] as? NSNumber)?.intValue ?? 0
            var msgs = LocalStore.load(pid: pid).filter { !$0.skip }
            if limit > 0, msgs.count > limit { msgs = Array(msgs.suffix(limit)) }
            let rows: [[String: Any]] = msgs.map { m in
                ["role": m.role, "content": m.content, "who": m.who, "ts": m.ts]
            }
            resolve(callbackId, ["characterId": pid, "messages": rows])
        case "chat.search":
            let pid = string(params["characterId"])
            guard !pid.isEmpty else { reject(callbackId, "missing_character_id"); return }
            let query = string(params["query"])
            let hits = LocalStore.load(pid: pid).filter {
                !$0.skip && !query.isEmpty && $0.content.localizedCaseInsensitiveContains(query)
            }
            let rows: [[String: Any]] = hits.map { m in
                ["role": m.role, "content": m.content, "who": m.who, "ts": m.ts]
            }
            resolve(callbackId, ["characterId": pid, "query": query, "messages": rows])
        case "chat.count":
            let pid = string(params["characterId"])
            guard !pid.isEmpty else { reject(callbackId, "missing_character_id"); return }
            resolve(callbackId, ["characterId": pid,
                                 "count": LocalStore.load(pid: pid).filter { !$0.skip }.count])
        case "chat.send":
            chatSend(params: params, callbackId: callbackId)
        case "user.getProfile":
            let email = UserDefaults.standard.string(forKey: "email") ?? ""
            var nickname = ""
            var avatar = Session.shared.avatar
            if let raw = APIClient.cachedJSON(.memberState, scope: APIClient.cacheScope) {
                let d = (raw["data"] as? [String: Any]) ?? raw
                nickname = (d["nickname"] as? String) ?? ""
                if avatar.isEmpty { avatar = (d["avatar"] as? String) ?? "" }
            }
            resolve(callbackId, ["email": email, "nickname": nickname, "avatar": avatar,
                                 "loggedIn": Session.shared.token != nil])
        case "storage.get":
            let key = string(params["key"])
            let value = PluginRegistry.storageGet(installed.id, key) ?? NSNull()
            resolve(callbackId, ["value": value])
        case "storage.set":
            let key = string(params["key"])
            guard !key.isEmpty else { reject(callbackId, "invalid_key"); return }
            PluginRegistry.storageSet(installed.id, key, params["value"] ?? NSNull())
            resolve(callbackId, ["ok": true])
        case "storage.remove":
            let key = string(params["key"])
            PluginRegistry.storageRemove(installed.id, key)
            resolve(callbackId, ["ok": true])
        case "ui.toast":
            let message = string(params["message"])
            DispatchQueue.main.async {
                self.model.toast = message
                Task {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    await MainActor.run {
                        if self.model.toast == message { self.model.toast = "" }
                    }
                }
            }
            resolve(callbackId, ["ok": true])
        case "ui.confirm":
            let message = string(params["message"])
            let c = PluginConfirm(id: UUID().uuidString, message: message) { ok in
                self.resolve(callbackId, ["confirmed": ok])
            }
            DispatchQueue.main.async { self.model.confirm = c }
        case "ui.pickCharacter":
            let req = PluginPickRequest { pid in
                self.resolve(callbackId, ["characterId": pid])
            }
            DispatchQueue.main.async { self.model.pickCharacter = req }
        case "ui.openChat":
            let pid = string(params["characterId"])
            DispatchQueue.main.async {
                self.model.dismiss()
                self.model.openChat(pid)
            }
            resolve(callbackId, ["ok": true])
        case "net.fetch":
            netFetch(params: params, callbackId: callbackId)
        case "net.apiCall":
            apiCall(params: params, callbackId: callbackId)
        default:
            reject(callbackId, "method_not_found", "未知方法 \(method)")
        }
    }

    // MARK: 各能力实现

    private func infoPayload() -> [String: Any] {
        let insets = webView?.safeAreaInsets ?? .zero
        let dark = webView?.traitCollection.userInterfaceStyle == .dark
        return [
            "pluginId": installed.id,
            "pluginVersion": installed.version,
            "api": 1,
            "platform": "ios",
            "name": installed.manifest.name,
            "permissions": installed.manifest.permissions,
            "theme": [
                "dark": dark,
                "safeArea": [
                    "top": Double(insets.top), "bottom": Double(insets.bottom),
                    "left": Double(insets.left), "right": Double(insets.right)
                ]
            ]
        ]
    }

    private func chatSend(params: [String: Any], callbackId: String) {
        let text = string(params["text"])
        let cid = string(params["characterId"])
        guard !text.isEmpty, !cid.isEmpty else {
            reject(callbackId, "invalid_params", "需要 characterId 和 text")
            return
        }
        let run = {
            Task {
                do {
                    let result = try await PluginChatSender.send(
                        pluginID: self.installed.id, characterID: cid, text: text)
                    self.resolve(callbackId, result)
                } catch {
                    self.reject(callbackId, Self.code(for: error), error.localizedDescription)
                }
            }
        }
        if model.chatSendConfirmed(installed.id) {
            run()
        } else {
            let c = PluginConfirm(
                id: UUID().uuidString,
                message: "插件「\(installed.manifest.name)」请求以你的身份给角色发一条消息：\(text)"
            ) { ok in
                guard ok else {
                    self.reject(callbackId, "user_cancelled")
                    return
                }
                self.model.markChatSendConfirmed(self.installed.id)
                run()
            }
            DispatchQueue.main.async { self.model.confirm = c }
        }
    }

    /// net.fetch：只放行 manifest.domains 里**精确匹配**的 host；违规直接 domain_not_allowed。
    private func netFetch(params: [String: Any], callbackId: String) {
        let raw = string(params["url"])
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else {
            reject(callbackId, "invalid_url")
            return
        }
        // 2026-12-18：manifest.domains 支持通配（*.music.163.com / *.126.net）——
        // 之前只认精确匹配，云音乐插件（domains 里全是 *.）所有 net.fetch 都被 domain_not_allowed 拒了。
        let allowed = installed.manifest.domains.contains { rule in
            let r = rule.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if r == host { return true }
            if r.hasPrefix("*.") {
                let suffix = String(r.dropFirst(1))   // ".music.163.com"
                return host.hasSuffix(suffix) && host.count > suffix.count
            }
            return false
        }
        guard allowed else {
            reject(callbackId, "domain_not_allowed", "插件未声明域名 \(host)")
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = string(params["method"]).isEmpty ? "GET" : string(params["method"])
        req.timeoutInterval = 20
        if let headers = params["headers"] as? [String: String] {
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        }
        if let body = params["body"] as? String {
            req.httpBody = Data(body.utf8)
        } else if let body = params["body"] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: body) {
            req.httpBody = data
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        Task {
            do {
                let (data, resp) = try await APIClient.mediaSession(for: url).data(for: req)
                guard data.count <= 5 * 1024 * 1024 else { throw PluginError.tooLarge }
                let text = String(data: data, encoding: .utf8) ?? ""
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                resolve(callbackId, ["status": status, "body": text,
                                     "ok": (200..<300).contains(status)])
            } catch {
                reject(callbackId, Self.code(for: error), error.localizedDescription)
            }
        }
    }

    /// 官方插件的服务端能力：H5 只给路径白名单，token 由原生补；appId/appSecret 永不进包。
    private func apiCall(params: [String: Any], callbackId: String) {
        let path = string(params["path"])
        let whitelist = ["/v1/me", "/v1/quota/state", "/v1/points", "/v1/app/config"]
        guard whitelist.contains(path) else {
            reject(callbackId, "path_not_allowed", "该后端接口不在插件白名单里")
            return
        }
        guard let token = Session.shared.token, !token.isEmpty else {
            reject(callbackId, "not_authenticated")
            return
        }
        let method = string(params["method"]).isEmpty ? "GET" : string(params["method"])
        let body = params["body"] as? [String: Any]
        Task {
            do {
                let json = try await APIClient.request(
                    path, method: method, body: body, token: token)
                resolve(callbackId, PluginRegistry.jsonSafe(json))
            } catch {
                reject(callbackId, Self.code(for: error), error.localizedDescription)
            }
        }
    }

    // MARK: 回传

    private func resolve(_ callbackId: String, _ data: Any) {
        let payload = PluginRegistry.jsonSafe(data)
        guard let jsonData = try? JSONSerialization.data(withJSONObject: ["data": payload]),
              let json = String(data: jsonData, encoding: .utf8) else { return }
        let js = "window.__aevisResolve(\(Self.jsString(callbackId)), \(json))"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func reject(_ callbackId: String, _ code: String, _ message: String = "") {
        guard let jsonData = try? JSONSerialization.data(
            withJSONObject: ["__error": code, "message": message]),
              let json = String(data: jsonData, encoding: .utf8) else { return }
        let js = "window.__aevisResolve(\(Self.jsString(callbackId)), \(json))"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    /// JSON 字符串字面量本身就是合法 JS 字符串字面量（含引号/反斜杠转义）。
    private static func jsString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]),
              let raw = String(data: data, encoding: .utf8), raw.count >= 2 else { return "\"\"" }
        return String(raw.dropFirst().dropLast())
    }

    private static func code(for error: Error) -> String {
        if let api = error as? APIError, case let .http(c, _) = api, c == 429 { return "rate_limited" }
        if let p = error as? PluginError, case .tooLarge = p { return "too_large" }
        return "error"
    }

    private func string(_ any: Any?) -> String { (any as? String) ?? "" }

    // MARK: 注入脚本（在页面 load 前）

    static func bootstrapJS() -> String {
"""
(function(){
  if (window.aevis && window.aevis.__host) return;
  var seq = 0;
  var pending = {};
  window.__aevisResolve = function(id, payload){
    var p = pending[id];
    if (!p) return;
    delete pending[id];
    if (payload && payload.__error) {
      var e = new Error(payload.message || payload.__error);
      e.code = payload.__error;
      p.reject(e);
      return;
    }
    p.resolve((payload && Object.prototype.hasOwnProperty.call(payload, 'data')) ? payload.data : payload);
  };
  function call(method, params){
    return new Promise(function(resolve, reject){
      var id = 'cb' + (++seq);
      pending[id] = {resolve: resolve, reject: reject};
      try {
        window.webkit.messageHandlers.aevisHost.postMessage({method: method, params: params || {}, callbackId: id});
      } catch (e) {
        delete pending[id];
        reject(e);
      }
    });
  }
  function str(v){ return (typeof v === 'string') ? v : ''; }
  var aevis = {
    __host: true,
    api: 1,
    ready: function(cb){
      var p = call('info', {});
      if (typeof cb === 'function') { p.then(cb); }
      return p;
    },
    info: function(){ return call('info', {}); },
    app: {
      getInfo: function(){ return call('app.getInfo', {}); },
      setTitle: function(t){ return call('app.setTitle', {title: str(t)}); },
      close: function(){ return call('app.close', {}); }
    },
    permissions: { list: function(){ return call('permissions.list', {}); } },
    characters: {
      list: function(){ return call('characters.list', {}); },
      get: function(id){ return call('characters.get', {id: str(id)}); },
      getSetting: function(id){ return call('characters.getSetting', {id: str(id)}); }
    },
    chat: {
      getMessages: function(o){ return call('chat.getMessages', o || {}); },
      search: function(o){ return call('chat.search', o || {}); },
      count: function(o){ return call('chat.count', o || {}); },
      send: function(o){ return call('chat.send', o || {}); }
    },
    user: { getProfile: function(){ return call('user.getProfile', {}); } },
    storage: {
      get: function(k){ return call('storage.get', {key: str(k)}); },
      set: function(k, v){ return call('storage.set', {key: str(k), value: v}); },
      remove: function(k){ return call('storage.remove', {key: str(k)}); }
    },
    ui: {
      toast: function(m){ return call('ui.toast', {message: str(m)}); },
      confirm: function(m){ return call('ui.confirm', {message: str(m)}); },
      pickCharacter: function(){ return call('ui.pickCharacter', {}); },
      openChat: function(id){ return call('ui.openChat', {characterId: str(id)}); }
    },
    net: {
      fetch: function(o){ return call('net.fetch', o || {}); },
      apiCall: function(o){ return call('net.apiCall', o || {}); }
    }
  };
  window.aevis = aevis;
})();
"""
    }
}

// MARK: - SwiftUI ⇄ WKWebView

struct PluginWebContainer: UIViewRepresentable {
    let installed: PluginInstalled
    let model: PluginHostModel

    func makeCoordinator() -> PluginBridge {
        PluginBridge(model: model, installed: installed)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "aevisHost")
        let script = WKUserScript(source: PluginBridge.bootstrapJS(),
                                  injectionTime: .atDocumentStart, forMainFrameOnly: true)
        cfg.userContentController.addUserScript(script)
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.backgroundColor = .clear
        web.isOpaque = false
        context.coordinator.attach(web)

        // 只允许访问这个插件自己的安装目录，跨插件文件读不到。
        if let entry = PluginRegistry.entryURL(for: installed) {
            let scope = PluginRegistry.installDir(id: installed.id, version: installed.version)
            web.loadFileURL(entry, allowingReadAccessTo: scope)
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 页面

struct PluginHostView: View {
    let installed: PluginInstalled
    var onOpenChat: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PluginHostModel()

    var body: some View {
        ZStack(alignment: .top) {
            PluginWebContainer(installed: installed, model: model)
                .ignoresSafeArea()

            // page 模式保留返回胶囊；full 模式由调用方整屏 present，不叠导航栏。
            if installed.manifest.display != "full" {
                HStack(spacing: 8) {
                    AEBackPill(title: modelTitle) { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
            }

            if !model.toast.isEmpty {
                VStack {
                    Spacer()
                    Text(model.toast)
                        .font(.ae(size: 13, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 28)
                }
                .allowsHitTesting(false)
            }
        }
        .background(Color.paper)
        .onAppear {
            model.dismiss = { dismiss() }
            model.openChat = { pid in onOpenChat?(pid) }
        }
        .alert(item: $model.confirm) { c in
            Alert(
                title: Text("插件请求"),
                message: Text(c.message),
                primaryButton: .default(Text("允许")) { c.answer(true) },
                secondaryButton: .cancel { c.answer(false) }
            )
        }
        .sheet(isPresented: Binding(
            get: { model.pickCharacter != nil },
            set: { _ in
                if model.pickCharacter != nil {
                    model.pickCharacter?.answer("")
                    model.pickCharacter = nil
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 8) {
                Text("选择一个角色").font(.ae(size: 16, weight: .semibold))
                ForEach(PersonaStore.all()) { p in
                    Button {
                        model.pickCharacter?.answer(p.id)
                        model.pickCharacter = nil
                    } label: {
                        HStack {
                            Text(p.name).font(.ae(size: 14))
                            Spacer(minLength: 0)
                            if !p.tagline.isEmpty {
                                Text(p.tagline).font(.ae(size: 11))
                                    .foregroundStyle(AE.textSecondary)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .presentationDetents([.medium])
        }
    }

    private var modelTitle: String {
        model.title.isEmpty ? (installed.manifest.name.isEmpty ? "插件" : installed.manifest.name) : model.title
    }
}
