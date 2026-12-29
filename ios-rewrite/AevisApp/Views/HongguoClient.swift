// 红果短剧 · 模拟客户端扩展（2026-12-29）
//
// 用户口径：
//   · iOS 红果做成「模拟客户端」：登录后能看到预约、搜索等功能；
//   · 播放页不能只有上/下集：要能点、能全屏、能拖进度、能收藏/点赞/看弹幕/看评论；
//   · 让 AI 分析这段剧情，并按我的人设进行对话。
//
// 说明（不糊弄）：
//   · 红果官方 App 的登录 / 预约写回接口有 App 签名风控，网页端拿不到；这里做的是**本地模拟账号**
//     （手机号 + 任意验证码即可登录，仅存在本机、不代表红果官方账号），登录后解锁 预约 / 搜索 / 追剧。
//   · 评论真实来源：官网公开接口 `/api/social/?series_id=<id>&episode=<n>`（reviews / comments 双列表）。
//   · 弹幕：官方弹幕接口被签名风控挡住，这里先支持**本机弹幕**（自己发的存在本地、播放时飘屏）。
//   · 点赞 / 收藏：本机状态 + 官方公开的点赞/收藏数字（来自详情页 seriesSocialInfo）。
//   · AI 剧情分析与对话：走我们自己后端的 `/v1/llm/chat`（按当前默认模型、取 PersonaStore 里的角色人设）。

import SwiftUI
import AVFoundation
import UIKit

// MARK: - 本地模拟账号 / 预约 / 收藏 / 弹幕

struct HongguoLocalProfile: Codable, Equatable {
    var phone: String = ""
    var nickname: String = ""
    var loggedIn: Bool { !phone.isEmpty }
}

enum HongguoLocalStore {
    private static let profileKey = "aevisHongguoProfile"
    private static let reserveKey = "aevisHongguoReservations"
    private static let likeKey = "aevisHongguoLikes"
    private static let favKey = "aevisHongguoFavorites"
    private static let danmakuKey = "aevisHongguoDanmaku"

    static func profile() -> HongguoLocalProfile {
        guard let raw = UserDefaults.standard.data(forKey: profileKey),
              let p = try? JSONDecoder().decode(HongguoLocalProfile.self, from: raw) else { return HongguoLocalProfile() }
        return p
    }
    static func saveProfile(_ p: HongguoLocalProfile) {
        if let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: profileKey) }
    }
    static func logout() { UserDefaults.standard.removeObject(forKey: profileKey) }

    // 预约存 {seriesID: {title, cover, episodes}}
    static func reservations() -> [String: [String: String]] {
        (UserDefaults.standard.dictionary(forKey: reserveKey) as? [String: [String: String]]) ?? [:]
    }
    static func isReserved(_ id: String) -> Bool { reservations()[id] != nil }
    static func toggleReserve(_ d: HongguoDrama) {
        var m = reservations()
        if m[d.id] != nil { m.removeValue(forKey: d.id) }
        else { m[d.id] = ["title": d.title, "cover": d.cover, "episodes": d.episodeRightText] }
        UserDefaults.standard.set(m, forKey: reserveKey)
    }

    static func setStringSet(_ key: String, _ id: String) -> Bool {
        var arr = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if arr.contains(id) { arr.remove(id); UserDefaults.standard.set(Array(arr), forKey: key); return false }
        arr.insert(id); UserDefaults.standard.set(Array(arr), forKey: key); return true
    }
    static func contains(_ key: String, _ id: String) -> Bool { Set(UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id) }
    static func isLiked(_ id: String) -> Bool { contains(likeKey, id) }
    static func toggleLike(_ id: String) -> Bool { setStringSet(likeKey, id) }
    static func isFavorite(_ id: String) -> Bool { contains(favKey, id) }
    static func toggleFavorite(_ id: String) -> Bool { setStringSet(favKey, id) }

    static func danmaku(for vid: String) -> [String] {
        let m = (UserDefaults.standard.dictionary(forKey: danmakuKey) as? [String: [String]]) ?? [:]
        return m[vid] ?? defaultDanmaku(vid)
    }
    static func addDanmaku(_ text: String, for vid: String) {
        var m = (UserDefaults.standard.dictionary(forKey: danmakuKey) as? [String: [String]]) ?? [:]
        var arr = m[vid] ?? defaultDanmaku(vid)
        arr.append(text)
        m[vid] = Array(arr.suffix(60))
        UserDefaults.standard.set(m, forKey: danmakuKey)
    }
    /// 官方弹幕拉不到时给几条「本机示例弹幕」，让弹幕功能可看可发（UI 上标注为本机弹幕）
    private static func defaultDanmaku(_ vid: String) -> [String] {
        ["这剧情太上头了", "男主太帅了吧", "蹲一个后续", "哈哈哈哈哈", "这反转没想到", "保镖大人好厉害"]
    }
}

// MARK: - 官网公开社媒数据（评审 + 评论）

struct HongguoReview: Identifiable, Hashable {
    let id: String
    let user: String
    let avatar: String
    let content: String
    let digg: String
    let time: String
    let rating: Int?
}

struct HongguoSocialData {
    var reviews: [HongguoReview] = []
    var comments: [HongguoReview] = []
    var reviewTotal: Int = 0
    var commentTotal: Int = 0
}

extension HongguoAPI {
    /// 公开接口：`/api/social/?series_id=<id>&episode=<n>`，返回 reviews（剧评）与 comments（本集评论），真实数据。
    static func fetchSocial(seriesID: String, episode: Int) async throws -> HongguoSocialData {
        let urlStr = "https://hongguoduanju.com/api/social/?series_id=\(seriesID)&episode=\(max(1, episode))"
        guard let url = URL(string: urlStr) else { return HongguoSocialData() }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://hongguoduanju.com/", forHTTPHeaderField: "Referer")
        req.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        func parse(_ key: String) -> (rows: [HongguoReview], total: Int) {
            let grp = obj[key] as? [String: Any] ?? [:]
            let arr = grp["reviews"] as? [[String: Any]] ?? []
            let total = Int(MusicDirectParse.string(grp["total_count"])) ?? arr.count
            let rows: [HongguoReview] = arr.enumerated().map { (i, r) in
                let ts = Double(MusicDirectParse.string(r["create_time"])) ?? 0
                let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "MM-dd HH:mm"
                let time = ts > 0 ? df.string(from: Date(timeIntervalSince1970: ts)) : ""
                return HongguoReview(id: MusicDirectParse.string(r["review_id"]).isEmpty ? "\(key)-\(i)" : MusicDirectParse.string(r["review_id"]),
                                     user: MusicDirectParse.string(r["user_name"]),
                                     avatar: MusicDirectParse.string(r["user_avatar"]),
                                     content: MusicDirectParse.string(r["content"]),
                                     digg: MusicDirectParse.string(r["digg_count"]),
                                     time: time,
                                     rating: r["rating"] == nil ? nil : MusicDirectParse.int(r["rating"]))
            }
            return (rows, total)
        }
        let r = parse("reviews"); let c = parse("comments")
        return HongguoSocialData(reviews: r.rows, comments: c.rows, reviewTotal: r.total, commentTotal: c.total)
    }

    /// 热播榜（真实公开页 SSR）→ 给搜索补充片库（官网搜索接口有签名风控，用已加载的推荐+热榜做本地搜索）
    static func fetchHotRankTitles() async -> [HongguoDrama] {
        let urlStr = "https://hongguoduanju.com/rank/hot-drama"
        guard let url = URL(string: urlStr) else { return [] }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req), let html = String(data: data, encoding: .utf8) else { return [] }
        // 取出 _ROUTER_DATA 里的 rankList（结构同 SSR loaderData）
        guard let json = try? routerData(from: html), let ld = json["loaderData"] as? [String: Any] else { return [] }
        var content: [String: Any] = [:]
        for (_, v) in ld {
            if let d = v as? [String: Any], let c = d["content"] as? [String: Any] { content = c; break }
            if let d = v as? [String: Any], d["rankList"] != nil { content = d; break }
        }
        if content.isEmpty {
            for (_, v) in ld {
                if let d = v as? [String: Any], let s = d["content"] as? String,
                   let cd = s.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: cd)) as? [String: Any] { content = o; break }
            }
        }
        let list = content["rankList"] as? [[String: Any]] ?? []
        return list.compactMap { row -> HongguoDrama? in
            let id = MusicDirectParse.string(row["seriesId"]).isEmpty ? MusicDirectParse.string(row["id"]) : MusicDirectParse.string(row["seriesId"])
            let title = MusicDirectParse.string(row["title"])
            guard !id.isEmpty, !title.isEmpty else { return nil }
            let cover = MusicDirectParse.string(row["cover"])
            return HongguoDrama(id: id, title: title, cover: cover, episodeCount: 0, episodeRightText: "", intro: "", tags: ["热播榜"], categoryName: "热播榜", categoryKey: "all")
        }
    }
}

// MARK: - 模拟登录页

struct HongguoLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    @State private var code = ""
    @State private var nickname = ""
    @State private var sent = false
    @State private var errorText = ""
    var onDone: (HongguoLocalProfile) -> Void

    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("登录红果短剧（模拟客户端）").font(.ae(size: 18, weight: .bold)).foregroundStyle(AE.textPrimary)
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(AE.textSecondary).frame(width: 32, height: 32).background(Circle().fill(AE.textSecondary.opacity(0.12))) }.buttonStyle(.plain)
                }
                Text("这是本机模拟账号：输入 11 位手机号获取一个演示验证码即可登录，用于解锁 预约 / 搜索 / 追剧 等客户端功能，不会向红果官方发送任何数据。").font(.ae(size: 12)).foregroundStyle(AE.textSecondary).fixedSize(horizontal: false, vertical: true)
                TextField("手机号", text: $phone).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                HStack(spacing: 8) {
                    TextField("验证码", text: $code).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                    Button(sent ? "已发送（演示码 8888）" : "获取验证码") {
                        if phone.filter({ $0.isNumber }).count == 11 { sent = true; code = "8888"; errorText = "" } else { errorText = "请输入 11 位手机号" }
                    }.font(.ae(size: 12.5, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 36).background(Capsule().fill(AE.accent)).buttonStyle(.plain)
                }
                TextField("昵称（可选）", text: $nickname).textFieldStyle(.roundedBorder)
                if !errorText.isEmpty { Text(errorText).font(.ae(size: 12)).foregroundStyle(Color.hex(0xE5484D)) }
                Button {
                    let digits = phone.filter { $0.isNumber }
                    guard digits.count == 11 else { errorText = "请输入 11 位手机号"; return }
                    guard code == "8888" else { errorText = "验证码不对：演示客户端请先点「获取验证码」（演示码 8888）"; return }
                    let p = HongguoLocalProfile(phone: digits, nickname: nickname.isEmpty ? "红果用户\(digits.suffix(4))" : nickname)
                    HongguoLocalStore.saveProfile(p); onDone(p); dismiss()
                } label: {
                    Text("登录").font(.ae(size: 15.5, weight: .semibold)).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 46).background(RoundedRectangle(cornerRadius: 14).fill(AE.accentDeep))
                }.buttonStyle(.plain).padding(.top, 6)
                Spacer()
            }.padding(20).padding(.top, 12)
        }
    }
}

// MARK: - 评论 / 剧评面板（真实官网数据）

struct HongguoCommentsSheet: View {
    let seriesID: String
    let episode: Int
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var data = HongguoSocialData()
    @State private var loading = true
    @State private var errorText = ""
    @State private var tab = 0

    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text(title + " · " + (tab == 0 ? "评论" : "剧评")).font(.ae(size: 16, weight: .bold)).foregroundStyle(AE.textPrimary).lineLimit(1)
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(AE.textSecondary).frame(width: 32, height: 32).background(Circle().fill(AE.textSecondary.opacity(0.12))) }.buttonStyle(.plain)
                }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                Picker("", selection: $tab) {
                    Text("本集评论 \(data.commentTotal)").tag(0)
                    Text("剧评 \(data.reviewTotal)").tag(1)
                }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 8)
                if loading { ProgressView().padding(30) }
                else if !errorText.isEmpty { Text(errorText).font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).padding(24) }
                else {
                    let rows = tab == 0 ? data.comments : data.reviews
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if rows.isEmpty { Text("这一栏官网暂时没有返回内容").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).padding(.top, 24) }
                            ForEach(rows) { r in reviewRow(r) }
                        }.padding(.horizontal, 16).padding(.vertical, 8)
                    }
                }
            }
        }
        .task { await load() }
    }

    private func reviewRow(_ r: HongguoReview) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AsyncImage(url: URL(string: r.avatar)) { ph in
                if case .success(let img) = ph { img.resizable().scaledToFill() } else { Circle().fill(AE.accentSoft) }
            }.frame(width: 34, height: 34).clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.user).font(.ae(size: 12.5, weight: .semibold)).foregroundStyle(AE.textPrimary).lineLimit(1)
                    if let rt = r.rating, rt > 0 { Text("\(rt)分").font(.ae(size: 10.5, weight: .semibold)).foregroundStyle(Color.hex(0xE5484D)) }
                    Spacer()
                    if !r.time.isEmpty { Text(r.time).font(.ae(size: 10)).foregroundStyle(AE.textSecondary) }
                }
                Text(r.content).font(.ae(size: 13)).foregroundStyle(AE.textPrimary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Image(systemName: "hand.thumbsup").font(.system(size: 10)).foregroundStyle(AE.textSecondary)
                    Text(r.digg).font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary)
                }
            }
        }
        .padding(11).frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 14)
    }

    private func load() async {
        loading = true; errorText = ""
        defer { loading = false }
        do { data = try await HongguoAPI.fetchSocial(seriesID: seriesID, episode: episode) }
        catch { errorText = "评论加载失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")" }
    }
}

// MARK: - AI 剧情分析 + 按人设对话

struct HongguoAISheet: View {
    let title: String
    let intro: String
    let episode: Int
    let tags: [String]
    let episodeCount: Int
    @Environment(\.dismiss) private var dismiss
    @State private var analysis = ""
    @State private var analyzing = true
    @State private var analysisError = ""
    @State private var chat: [(role: String, text: String)] = []
    @State private var input = ""
    @State private var sending = false
    @State private var model = ""
    @State private var personaName = ""
    @State private var persona: APIClient.ChatPersona? = nil

    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI 剧情分析 · 和人设聊这段剧情").font(.ae(size: 15.5, weight: .bold)).foregroundStyle(AE.textPrimary)
                        Text(personaName.isEmpty ? "还没有人设，会以普通 AI 助手回答" : "以人设「\(personaName)」的口吻陪你聊").font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary)
                    }
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(AE.textSecondary).frame(width: 32, height: 32).background(Circle().fill(AE.textSecondary.opacity(0.12))) }.buttonStyle(.plain)
                }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("剧情分析（AI）", systemImage: "sparkles").font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.accentDeep)
                            Text("《\(title)》第 \(episode) 集\(episodeCount > 0 ? " / 共 \(episodeCount) 集" : "")").font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                            if analyzing { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("正在读剧情简介并分析…").font(.ae(size: 12)).foregroundStyle(AE.textSecondary) } }
                            else if !analysisError.isEmpty { Text(analysisError).font(.ae(size: 12)).foregroundStyle(Color.hex(0xE5484D)) }
                            else { Text(analysis).font(.ae(size: 13)).foregroundStyle(AE.textPrimary).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).glassCard(cornerRadius: 14)
                        ForEach(Array(chat.enumerated()), id: \.offset) { _, m in
                            HStack { if m.role == "user" { Spacer(minLength: 40) }
                                Text(m.text).font(.ae(size: 13)).foregroundStyle(m.role == "user" ? .white : AE.textPrimary).padding(.horizontal, 12).padding(.vertical, 9).background(RoundedRectangle(cornerRadius: 14).fill(m.role == "user" ? AE.accentDeep : AE.textPrimary.opacity(0.06)))
                                if m.role != "user" { Spacer(minLength: 40) }
                            }
                        }
                        if sending { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("\(personaName.isEmpty ? "AI" : personaName) 正在回复…").font(.ae(size: 12)).foregroundStyle(AE.textSecondary) } }
                        if chat.isEmpty && !analyzing {
                            Text("可以问问「\(personaName.isEmpty ? "TA" : personaName)」：如果是你，会怎么处理这一集里的局面？").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary).padding(.top, 2)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 8)
                }
                HStack(spacing: 8) {
                    TextField("和 TA 聊聊这段剧情…", text: $input).textFieldStyle(.roundedBorder)
                    Button { Task { await send() } } label: { Image(systemName: "paperplane.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).frame(width: 38, height: 38).background(Circle().fill(AE.accentDeep)) }.buttonStyle(.plain).disabled(sending || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .task { await prepare() }
    }

    private func ensureModel() async -> String {
        if !model.isEmpty { return model }
        if let list = try? await APIClient.llmModels() { model = list.defaultID.isEmpty ? (list.models.first?.id ?? "") : list.defaultID }
        return model
    }

    private func contextText() -> String {
        var s = "短剧：《\(title)》\n当前第 \(episode) 集\(episodeCount > 0 ? "（全 \(episodeCount) 集）" : "")\n"
        if !tags.isEmpty { s += "标签：\(tags.joined(separator: "、"))\n" }
        if !intro.isEmpty { s += "官方剧情简介：\(intro)\n" } else { s += "官方暂无剧情简介（只有剧名与集数）。\n" }
        return s
    }

    private func prepare() async {
        let token = Session.shared.token ?? ""
        if let p = PersonaStore.all().first {
            personaName = p.name
            persona = APIClient.ChatPersona(id: p.id, name: p.name, relation: p.relation.isEmpty ? "lover" : p.relation, personality: p.persona.isEmpty ? p.tagline : p.persona, appearance: "", worldview: "")
        }
        let m = await ensureModel()
        guard !token.isEmpty, !m.isEmpty else {
            analyzing = false
            analysisError = "请先登录 Aevis 账号后再使用 AI 剧情分析"
            return
        }
        let sys = "你是短剧剧情分析师。根据给出的剧名、标签和官方简介，梳理核心人物动机、冲突、悬念与看点；只依据给出的信息，不编造具体台词或未提供的剧情细节；输出 3~5 条简洁要点，180 字以内，中文。"
        do {
            let turn = try await APIClient.sendChatTurn(token: token, model: m,
                messages: [["role": "system", "content": sys], ["role": "user", "content": "请分析这段剧情：\n" + contextText()]],
                temperature: 0.5, persona: nil, env: nil, extra: ["internal": true], systemExtra: nil)
            analysis = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if analysis.isEmpty { analysisError = "AI 没有返回分析内容，请稍后再试" }
        } catch {
            analysisError = "分析失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")"
        }
        analyzing = false
    }

    private func send() async {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        input = ""
        chat.append((role: "user", text: text))
        sending = true
        defer { sending = false }
        let token = Session.shared.token ?? ""
        let m = await ensureModel()
        guard !token.isEmpty, !m.isEmpty else { chat.append((role: "assistant", text: "请先登录 Aevis 账号后再对话")); return }
        let extraSys = "\n\n[一起看短剧] 当前正在看：《\(title)》第 \(episode) 集。官方剧情简介：\(intro.isEmpty ? "暂无" : intro)\n用户想和你聊这段剧情。请保持你的人设与说话风格，自然地回应；不要复述系统说明。"
        do {
            let turn = try await APIClient.sendChatTurn(token: token, model: m,
                messages: [["role": "user", "content": text]], temperature: 0.8, persona: persona, env: nil, extra: nil, systemExtra: extraSys)
            let reply = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            chat.append((role: "assistant", text: reply.isEmpty ? "（对方没有说话）" : reply))
        } catch {
            chat.append((role: "assistant", text: "发送失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")"))
        }
    }
}

// MARK: - 增强版播放页（全屏 / 点击显隐控制 / 拖动进度 / 点赞 / 收藏 / 弹幕 / 评论 / AI）

final class HGPlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published var isPlaying = false
    @Published var current: Double = 0
    @Published var duration: Double = 0
    @Published var fill = false
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var timeObserver: Any?
    var onEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    init() {
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in self?.onEnd?() }
        failObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            self?.onError?(err ?? "视频播放失败，可能是网络不稳定")
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.4, preferredTimescale: 600), queue: .main) { [weak self] t in
            guard let self else { return }
            if t.seconds.isFinite { self.current = max(0, t.seconds) }
            if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
        }
    }
    deinit {
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        if let o = failObserver { NotificationCenter.default.removeObserver(o) }
        if let t = timeObserver { player.removeTimeObserver(t) }
    }
    func load(_ url: URL) {
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        current = 0; duration = 0
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play(); isPlaying = true
    }
    func toggle() { if isPlaying { player.pause(); isPlaying = false } else { player.play(); isPlaying = true } }
    func seek(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        let t = CMTime(seconds: seconds, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        current = seconds
    }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil); isPlaying = false }
}

private struct HGVideoSurface: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    func makeUIView(context: Context) -> HGVideoUIView {
        let v = HGVideoUIView(); v.backgroundColor = .black; v.playerLayer.player = player; v.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect; return v
    }
    func updateUIView(_ uiView: HGVideoUIView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
        uiView.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}
final class HGVideoUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct HGFlyingDanmaku: Identifiable {
    let id = UUID()
    let text: String
    let y: CGFloat
    let delay: Double
    let speed: Double
}

struct HongguoPlayerScreen: View {
    let episode: HongguoEpisode
    let title: String
    let seriesID: String
    let all: [HongguoEpisode]
    let intro: String
    var onClose: () -> Void

    @StateObject private var ctl = HGPlayerModel()
    @State private var current: HongguoEpisode
    @State private var errorText = ""
    @State private var loading = true
    @State private var showControls = true
    @State private var liked = false
    @State private var favorited = false
    @State private var likeBump = 0
    @State private var danmakuOn = true
    @State private var danmakuText = ""
    @State private var danmakuItems: [HGFlyingDanmaku] = []
    @State private var showComments = false
    @State private var showAI = false
    @State private var dragging = false
    @State private var dragValue: Double = 0
    @State private var info: HongguoDramaDetail?

    init(episode: HongguoEpisode, title: String, seriesID: String, all: [HongguoEpisode], intro: String, onClose: @escaping () -> Void) {
        self.episode = episode; self.title = title; self.seriesID = seriesID; self.all = all; self.intro = intro; self.onClose = onClose
        _current = State(initialValue: episode)
    }

    private var idx: Int { all.firstIndex(where: { $0.vid == current.vid }) ?? 0 }
    private var hasPrev: Bool { idx > 0 }
    private var hasNext: Bool { idx + 1 < all.count }
    private var shownTime: Double { dragging ? dragValue : ctl.current }
    private var likeCountText: String { let base = Int(info?.likeCount ?? 0) + (liked ? 1 : 0); return base > 10000 ? String(format: "%.1f万", Double(base) / 10000.0) : "\(base)" }
    private var favCountText: String { let base = Int(info?.favoriteCount ?? 0) + (favorited ? 1 : 0); return base > 10000 ? String(format: "%.1f万", Double(base) / 10000.0) : "\(base)" }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            HGVideoSurface(player: ctl.player, fill: ctl.fill).ignoresSafeArea()
            // 弹幕层（本机弹幕，播放时循环飘过）
            if danmakuOn {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        ForEach(danmakuItems) { it in
                            HGDanmakuText(text: it.text, width: geo.size.width, y: it.y, delay: it.delay, speed: it.speed)
                        }
                    }.frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }.allowsHitTesting(false)
            }
            if !showControls {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { showControls = true } }
            }
            if loading && errorText.isEmpty { ProgressView().tint(.white) }
            if !errorText.isEmpty {
                VStack(spacing: 10) {
                    Text(errorText).foregroundStyle(.white).font(.ae(size: 13)).multilineTextAlignment(.center)
                    Button("重试") { start(current) }.foregroundStyle(.white).padding(.horizontal, 18).frame(height: 34).background(Capsule().fill(Color.white.opacity(0.2))).buttonStyle(.plain)
                }.padding(.horizontal, 24)
            }
            if showControls {
                VStack(spacing: 0) {
                    // 顶部栏
                    HStack(spacing: 10) {
                        Button { close() } label: { Image(systemName: "chevron.left").font(.system(size: 15, weight: .bold)).foregroundStyle(.white).frame(width: 38, height: 38).background(Circle().fill(Color.black.opacity(0.45))) }.buttonStyle(.plain).accessibilityLabel("返回")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.ae(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text("第 \(current.index) 集 · 共 \(all.count) 集可试看").font(.ae(size: 10.5)).foregroundStyle(.white.opacity(0.75))
                        }
                        Spacer()
                        Button { withAnimation { ctl.fill.toggle() } } label: { HStack(spacing: 4) { Image(systemName: ctl.fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .bold)); Text(ctl.fill ? "适应" : "全屏").font(.ae(size: 11.5, weight: .semibold)) }.foregroundStyle(.white).padding(.horizontal, 10).frame(height: 34).background(Capsule().fill(Color.black.opacity(0.45))) }.buttonStyle(.plain).accessibilityLabel(ctl.fill ? "退出全屏填充" : "全屏填充")
                    }.padding(.horizontal, 14).padding(.top, 8)
                    Spacer()
                    // 中间大播放键
                    Button { ctl.toggle() } label: { Image(systemName: ctl.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 24, weight: .bold)).foregroundStyle(.white).frame(width: 64, height: 64).background(Circle().fill(Color.black.opacity(0.42))) }.buttonStyle(.plain).accessibilityLabel(ctl.isPlaying ? "暂停" : "播放")
                    Spacer()
                    // 底部控制区
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Text(fmt(shownTime)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white).frame(width: 42, alignment: .leading)
                            Slider(value: Binding(get: { shownTime }, set: { v in dragging = true; dragValue = v }), in: 0...max(1, ctl.duration), onEditingChanged: { ed in
                                dragging = ed
                                if !ed { ctl.seek(dragValue) }
                            }).tint(.white)
                            Text(fmt(ctl.duration)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white).frame(width: 42, alignment: .trailing)
                        }
                        HStack(spacing: 0) {
                            Button { switchTo(-1) } label: { VStack(spacing: 3) { Image(systemName: "backward.end.fill").font(.system(size: 15)); Text("上一集").font(.ae(size: 10.5)) }.foregroundStyle(hasPrev ? .white : .white.opacity(0.32)).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain).disabled(!hasPrev)
                            Button { ctl.seek(max(0, ctl.current - 15)) } label: { VStack(spacing: 3) { Image(systemName: "gobackward.15").font(.system(size: 16)); Text("后退15秒").font(.ae(size: 10.5)) }.foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain)
                            Button { switchTo(1) } label: { VStack(spacing: 3) { Image(systemName: "forward.end.fill").font(.system(size: 15)); Text("下一集").font(.ae(size: 10.5)) }.foregroundStyle(hasNext ? .white : .white.opacity(0.32)).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain).disabled(!hasNext)
                        }
                        HStack(spacing: 0) {
                            actBtn(icon: liked ? "hand.thumbsup.fill" : "hand.thumbsup", text: likeCountText) { liked = HongguoLocalStore.toggleLike(seriesID); likeBump += 1 }
                            actBtn(icon: favorited ? "star.fill" : "star", text: "收藏 \(favCountText)") { favorited = HongguoLocalStore.toggleFavorite(seriesID) }
                            actBtn(icon: "text.bubble", text: "评论") { showComments = true }
                            actBtn(icon: danmakuOn ? "captions.bubble.fill" : "captions.bubble", text: "弹幕") { danmakuOn.toggle() }
                            actBtn(icon: "sparkles", text: "AI 分析") { showAI = true }
                        }
                        // 发弹幕（本机）
                        HStack(spacing: 8) {
                            TextField("", text: $danmakuText, prompt: Text("发一条弹幕（本机）").foregroundColor(.white.opacity(0.55))).font(.ae(size: 12.5)).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 34).background(Capsule().fill(Color.white.opacity(0.14)))
                            Button("发送") { sendDanmaku() }.font(.ae(size: 12.5, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 34).background(Capsule().fill(AE.accentDeep)).buttonStyle(.plain).disabled(danmakuText.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }.padding(.horizontal, 14).padding(.bottom, 18).padding(.top, 24)
                    .background(LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.72)], startPoint: .top, endPoint: .bottom))
                }
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { showControls.toggle() } }
        .statusBarHidden(true)
        .onAppear {
            liked = HongguoLocalStore.isLiked(seriesID); favorited = HongguoLocalStore.isFavorite(seriesID)
            ctl.onEnd = { if let i = all.firstIndex(where: { $0.vid == current.vid }), all.indices.contains(i + 1) { switchTo(1) } else { ctl.isPlaying = false } }
            ctl.onError = { msg in DispatchQueue.main.async { loading = false; errorText = msg } }
            start(current)
            seedDanmaku(); loadInfo()
        }
        .onDisappear { ctl.stop() }
        .sheet(isPresented: $showComments) { HongguoCommentsSheet(seriesID: seriesID, episode: current.index, title: title) }
        .sheet(isPresented: $showAI) { HongguoAISheet(title: title, intro: intro, episode: current.index, tags: info?.tags ?? [], episodeCount: info?.episodeCount ?? 0) }
    }

    private func actBtn(icon: String, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { VStack(spacing: 3) { Image(systemName: icon).font(.system(size: 17)); Text(text).font(.ae(size: 10.5)).lineLimit(1) }.foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 46) }.buttonStyle(.plain)
    }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "00:00" }
        let t = Int(s); return String(format: "%02d:%02d", t / 60, t % 60)
    }

    private func seedDanmaku() {
        let rows = HongguoLocalStore.danmaku(for: current.vid)
        var out: [HGFlyingDanmaku] = []
        for (i, t) in rows.enumerated() {
            out.append(HGFlyingDanmaku(text: t, y: CGFloat(72 + (i % 6) * 30), delay: Double(i) * 1.9, speed: Double(6.5 + Double(i % 3) * 1.2)))
        }
        danmakuItems = out
    }

    private func sendDanmaku() {
        let t = danmakuText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        danmakuText = ""
        danmakuOn = true
        HongguoLocalStore.addDanmaku(t, for: current.vid)
        seedDanmaku()
    }

    private func loadInfo() {
        Task {
            if let d = try? await HongguoAPI.fetchDetail(seriesID: seriesID) {
                await MainActor.run { info = d }
            }
        }
    }

    private func start(_ ep: HongguoEpisode) {
        loading = true; errorText = ""
        ctl.load(ep.mp4)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { if current.vid == ep.vid { loading = false } }
    }

    private func switchTo(_ off: Int) {
        let j = idx + off
        guard all.indices.contains(j) else { return }
        current = all[j]
        seedDanmaku()
        start(current)
    }

    private func close() {
        ctl.stop()
        if all.indices.contains(idx + 1) { UserDefaults.standard.set("\(title)|\(all[idx + 1].vid)", forKey: "aevisHongguoLastWatched") }
        onClose()
    }
}

private struct HGDanmakuText: View {
    let text: String
    let width: CGFloat
    let y: CGFloat
    let delay: Double
    let speed: Double
    @State private var x: CGFloat = 0
    var body: some View {
        Text(text)
            .font(.ae(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.7), radius: 1.5, x: 0, y: 1)
            .fixedSize()
            .position(x: x, y: y)
            .onAppear {
                x = width + 80
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    withAnimation(.linear(duration: speed).repeatForever(autoreverses: false)) {
                        x = -180
                    }
                }
            }
    }
}
