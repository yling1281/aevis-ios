// 红果短剧（2026-12-29）
//
// 用户：「iOS 的红果现在也赶紧做一下」。
// 之前 iOS / Android 都没有任何短剧实现；这里先落地一个「真实可用」的红果短剧页：
//   · 数据全部来自红果短剧官网 https://hongguoduanju.com 的服务端渲染页面（SSR 里的 `_ROUTER_DATA`），
//     不编数据、不伪造接口；
//   · 推荐 / 热播真人剧 / 漫剧 / AI 剧 分栏（官网首页 homeSections），每部剧有封面、集数、状态；
//   · 详情：剧情简介、集数、可试看集数（官网对未登录访客只开放前几集，其余提示到官方 App 看全集）；
//   · 选集播放：官网 player 页公开的 `<video src="/video/public/<vid>/360p.mp4">`，AVPlayer 直接播；
//   · 搜索：官网搜索页是纯客户端渲染、搜索接口有签名风控（实测 444/空），本版本先不接搜索，
//     页面里如实写明「搜索暂未接入」，不拿假结果糊弄。
//
// ⚠️ 官网明确写「前往红果短剧 App 端免费看全集」：网页端只公开少量试看集，
//    因此 iOS 里能播的就是官网公开的这些集；想看全集需到官方 App。这是上游限制，不是本页偷懒。

import SwiftUI
import Foundation
import AVFoundation
import UIKit

// MARK: - 数据模型

struct HongguoDrama: Identifiable, Hashable {
    let id: String            // series_id
    let title: String
    let cover: String
    let episodeCount: Int
    let episodeRightText: String   // 「全124集」「更新至…」
    let intro: String
    let tags: [String]
    let categoryName: String       // 热播短剧 / 热播真人剧 / 热播漫剧 / 热播AI剧
    let categoryKey: String        // all / human / comic / ai
}

struct HongguoEpisode: Identifiable, Hashable {
    let index: Int            // 1-based
    let vid: String           // v1_xxx（有公开 mp4 的 vid）
    let mp4: URL              // https://hongguoduanju.com/video/public/<vid>/360p.mp4
    var id: String { vid }
}

struct HongguoDramaDetail {
    var seriesID: String
    var name: String
    var cover: String
    var intro: String
    var tags: [String]
    var episodeCount: Int            // 官网标称总集数
    var accessibleCount: Int         // 官网公开可试看集数（通常 3）
    var episodes: [HongguoEpisode]   // 有公开 mp4 的集
    var rating: String
    var hotText: String
    var rankLabel: String
    var likeCount: Int = 0
    var favoriteCount: Int = 0
}

// MARK: - 错误

enum HongguoError: LocalizedError {
    case badURL
    case network(String)
    case parse(String)
    case empty(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "红果链接无效"
        case .network(let m): return "红果短剧暂时连不上：\(m)"
        case .parse(let m): return "红果短剧页面解析失败：\(m)"
        case .empty(let m): return m
        }
    }
}

// MARK: - 客户端（读官网 SSR）

/// 红果短剧官网公开页面抓取。
/// 只用官网自己的页面数据：首页 `/?tab=home` 的 `_ROUTER_DATA.loaderData.page.homeSections`、
/// 详情 `/detail?series_id=` 的 `detail_page.seriesDetail`、播放 `/player/<sid>` 的 `<video src>`。
@MainActor
enum HongguoAPI {
    static let base = "https://hongguoduanju.com"
    /// 移动 Safari UA —— 官网按 UA 返回手机版 SSR，结构更稳定。
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.httpShouldSetCookies = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    private static func fetchHTML(_ url: URL, referer: String? = nil) async throws -> (Data, HTTPURLResponse?) {
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        do {
            let (data, resp) = try await session.data(for: req)
            let http = resp as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            guard (200..<300).contains(status), !data.isEmpty else {
                throw HongguoError.network("服务器返回 \(status)")
            }
            return (data, http)
        } catch let e as HongguoError {
            throw e
        } catch {
            throw HongguoError.network(error.localizedDescription)
        }
    }

    /// 从 HTML 里抠出 `_ROUTER_DATA = {...}` 这段 JSON（花括号配对，跳过字符串里的括号）。
    static func routerData(from html: String) throws -> [String: Any] {
        guard let range = html.range(of: "_ROUTER_DATA = ") else {
            throw HongguoError.parse("页面里没有数据段")
        }
        let tail = html[range.upperBound...]
        var depth = 0
        var inString = false
        var escaped = false
        var endIndex: String.Index?
        var idx = tail.startIndex
        while idx < tail.endIndex {
            let ch = tail[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { endIndex = tail.index(after: idx); break }
                }
            }
            idx = tail.index(after: idx)
        }
        guard let end = endIndex else { throw HongguoError.parse("数据段不完整") }
        let jsonText = String(tail[..<end])
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HongguoError.parse("数据段不是合法 JSON")
        }
        return obj
    }

    private static func str(_ any: Any?) -> String {
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }
    private static func int(_ any: Any?) -> Int {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) ?? 0 }
        return 0
    }
    /// 官网某些字段是「字符串里塞 JSON / Python 字面量」（如 category_list），这里尽量宽松解析。
    private static func looseArray(_ any: Any?) -> [[String: Any]] {
        if let arr = any as? [[String: Any]] { return arr }
        guard let text = any as? String, !text.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "'", with: "\"")
            .replacingOccurrences(of: "None", with: "null")
            .replacingOccurrences(of: "True", with: "true")
            .replacingOccurrences(of: "False", with: "false")
        guard let d = normalized.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
        return arr
    }

    // MARK: 首页推荐

    /// 首页热播短剧（全部 / 真人 / 漫剧 / AI 剧 四个分栏）。
    static func fetchHome() async throws -> [HongguoDrama] {
        guard let url = URL(string: base + "/?tab=home") else { throw HongguoError.badURL }
        let (data, _) = try await fetchHTML(url, referer: base + "/")
        guard let html = String(data: data, encoding: .utf8) else { throw HongguoError.parse("编码异常") }
        let root = try routerData(from: html)
        guard let loader = root["loaderData"] as? [String: Any],
              let page = loader["page"] as? [String: Any],
              let sections = page["homeSections"] as? [[String: Any]] else {
            throw HongguoError.parse("没找到首页推荐列表")
        }
        var out: [HongguoDrama] = []
        var seen = Set<String>()
        for section in sections {
            let key = str(section["tab_type"])
            let name = str(section["tab_name"])
            let rows = section["video_list"] as? [[String: Any]] ?? []
            for row in rows {
                let sid = str(row["series_id"])
                guard !sid.isEmpty else { continue }
                let dedupe = key + "|" + sid
                guard seen.insert(dedupe).inserted else { continue }
                let title = str(row["series_title"])
                guard !title.isEmpty else { continue }
                let tags = looseArray(row["category_list"]).compactMap { str($0["name"]) }.filter { !$0.isEmpty }
                out.append(HongguoDrama(id: sid, title: title, cover: str(row["series_cover"]),
                                        episodeCount: int(row["episode_cnt"]),
                                        episodeRightText: str(row["episode_right_text"]),
                                        intro: str(row["series_intro"]), tags: tags,
                                        categoryName: name.isEmpty ? "热播短剧" : name, categoryKey: key.isEmpty ? "all" : key))
            }
        }
        guard !out.isEmpty else { throw HongguoError.empty("红果短剧首页今天没返回剧目，稍后再试") }
        return out
    }

    // MARK: 详情 + 可播集

    static func fetchDetail(seriesID: String) async throws -> HongguoDramaDetail {
        guard let sidEnc = seriesID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: base + "/detail?series_id=" + sidEnc) else { throw HongguoError.badURL }
        let (data, _) = try await fetchHTML(url, referer: base + "/")
        guard let html = String(data: data, encoding: .utf8) else { throw HongguoError.parse("编码异常") }
        let root = try routerData(from: html)
        guard let loader = root["loaderData"] as? [String: Any],
              let page = loader["detail_page"] as? [String: Any],
              let sd = page["seriesDetail"] as? [String: Any] else {
            throw HongguoError.parse("没找到这部剧的资料")
        }
        let social = page["seriesSocialInfo"] as? [String: Any] ?? [:]
        let hot = social["hot_score_data"] as? [String: Any] ?? [:]
        var detail = HongguoDramaDetail(seriesID: seriesID,
                                        name: str(sd["series_name"]),
                                        cover: str(sd["series_cover"]),
                                        intro: str(sd["series_intro"]),
                                        tags: (sd["tags"] as? [String] ?? []).filter { !$0.isEmpty },
                                        episodeCount: int(sd["episode_cnt"]),
                                        accessibleCount: int(sd["accessible_episode_cnt"]),
                                        episodes: [],
                                        rating: str(social["rating"]),
                                        hotText: str(hot["text"]),
                                        rankLabel: str(social["rank_label"]),
                                        likeCount: Int(str(social["series_like_count"])) ?? 0,
                                        favoriteCount: Int(str(social["series_favorite_count"])) ?? 0)
        // 官网详情页已给出可试看集的 vid_list（顺序即集数顺序）；逐集拼官网公开 mp4 地址。
        let vids = (sd["vid_list"] as? [String] ?? []).filter { !$0.isEmpty }
        for (i, vid) in vids.enumerated() {
            if let u = URL(string: base + "/video/public/" + vid + "/360p.mp4") {
                detail.episodes.append(HongguoEpisode(index: i + 1, vid: vid, mp4: u))
            }
        }
        return detail
    }
}

// MARK: - 页面：红果短剧主页（从主页服务宫格进入，整屏）

struct HongguoHomeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var dramas: [HongguoDrama] = []
    @State private var loading = true
    @State private var errorText = ""
    @State private var category = "all"
    @State private var opened: HongguoDrama?
    @State private var loadToken = 0
    // 官方网页版登录态（红果短剧官方扫码登录）+ 我的页数据
    @State private var session = HongguoSessionStore.load()
    @State private var showLogin = false
    @State private var query = ""
    @State private var hotPool: [HongguoDrama] = []
    @State private var showReservations = false
    @State private var showLocalFavs = false
    @State private var tab: HomeTab = .recommend
    @State private var likedItems: [HongguoDramaItem] = []
    @State private var shelfItems: [HongguoDramaItem] = []
    @State private var mineLoading = false
    @State private var mineError = ""
    private enum HomeTab: String { case recommend = "推荐", search = "搜索", mine = "我的" }

    private static let categoryOrder: [(String, String)] = [
        ("all", "热播短剧"), ("human", "真人剧"), ("comic", "漫剧"), ("ai", "AI剧")
    ]

    private var filtered: [HongguoDrama] {
        if category == "all" { return dramas }
        return dramas.filter { $0.categoryKey == category }
    }

    private var searchResults: [HongguoDrama] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var pool = dramas + hotPool
        // 补充已加载过的推荐 + 热榜；按标题/标签包含匹配
        var seen = Set<String>()
        pool = pool.filter { seen.insert($0.id).inserted }
        return pool.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.tags.contains(where: { $0.localizedCaseInsensitiveContains(q) }) || $0.intro.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if tab == .search {
                            searchBlock
                        } else if tab == .mine {
                            mineBlock
                        } else {
                            header
                            if !HongguoLocalStore.reservations().isEmpty { reservationStrip }
                            categoryBar
                            if loading && dramas.isEmpty {
                                loadingBlock
                            } else if !errorText.isEmpty && dramas.isEmpty {
                                errorBlock
                            } else {
                                grid
                                footerNote
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 28)
                }
                .refreshable { await load(force: true) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { AppBackground().ignoresSafeArea() }
            .toolbar(.hidden, for: .navigationBar)
            .fullScreenCover(item: $opened) { drama in
                HongguoDetailView(drama: drama)
            }
            .sheet(isPresented: $showLogin) {
                HongguoLoginSheet { s in session = s; Task { await loadMine() } }
            }
            .task {
                await load(force: false)
                if hotPool.isEmpty { hotPool = await HongguoAPI.fetchHotRankTitles() }
                if session.loggedIn { await loadMine() }
            }
        }
    }

    /// 固定顶栏：左上角返回键始终在最上层（滚动不离开屏幕）
    private var topBar: some View {
        HStack(spacing: 8) {
            AEBackPill(title: "返回", action: { dismiss() })
            Spacer(minLength: 0)
            // 三个页签：推荐 / 搜索 / 我的
            HStack(spacing: 4) {
                ForEach([HomeTab.recommend, .search, .mine], id: \.rawValue) { t in
                    Button {
                        if t == .mine && !session.loggedIn { showLogin = true; return }
                        withAnimation(.easeInOut(duration: 0.15)) { tab = t }
                        if t == .mine { Task { await loadMine() } }
                    } label: {
                        Text(t.rawValue).font(.ae(size: 12.5, weight: tab == t ? .semibold : .regular))
                            .foregroundStyle(tab == t ? Color.white : AE.textPrimary)
                            .opacity(t == .mine && !session.loggedIn ? 0.55 : 1)
                            .padding(.horizontal, 11).frame(height: 30)
                            .background(Capsule().fill(tab == t ? Color.hex(0xE5484D) : AE.textPrimary.opacity(0.06)))
                    }.buttonStyle(.plain)
                }
            }
            if session.loggedIn {
                Button { tab = .mine; Task { await loadMine() } } label: {
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 24)).foregroundStyle(Color.hex(0xE5484D))
                }.buttonStyle(.plain).accessibilityLabel("官方账号")
            } else {
                Button { showLogin = true } label: {
                    Text("官方登录").font(.ae(size: 12, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 10).frame(height: 30).background(Capsule().fill(AE.accentDeep))
                }.buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
        .zIndex(10)
    }

    // MARK: - 搜索（官方搜索接口有签名风控，匿名/登录都调不通；这里在已加载的官网推荐 + 热播榜片库里本地查找）
    private var searchBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(AE.textSecondary)
                TextField("搜剧名 / 题材 / 标签", text: $query)
                    .font(.ae(size: 13.5)).autocorrectionDisabled()
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(AE.textSecondary) }.buttonStyle(.plain) }
            }
            .padding(.horizontal, 12).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 13).fill(AE.textPrimary.opacity(0.06)))
            if trimmedQuery.isEmpty {
                Text("片库来自官网推荐 + 热播榜已加载的剧目（共 \(dramas.count + hotPool.count) 条，按剧名 / 标签 / 简介匹配）。官网搜索接口被签名风控拦截，登录也无法直连。").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary).fixedSize(horizontal: false, vertical: true)
            } else if searchResults.isEmpty {
                Text("没搜到「\(trimmedQuery)」相关的剧。可以换个关键词，或去推荐里看看热播。").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).padding(.top, 20)
            } else {
                Text("共 \(searchResults.count) 部").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                LazyVGrid(columns: cols, spacing: 14) {
                    ForEach(searchResults) { d in
                        Button { opened = d } label: { coverCard(d) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: - 官方加载我的数据

    private func loadMine() async {
        guard session.loggedIn else { return }
        mineLoading = true; mineError = ""
        defer { mineLoading = false }
        do {
            async let likes = HongguoOfficial.list(kind: "likes", session: session)
            async let shelf = HongguoOfficial.list(kind: "bookshelf", session: session)
            let l = (try? await likes) ?? []
            let sh = (try? await shelf) ?? []
            likedItems = l; shelfItems = sh
            if l.isEmpty && sh.isEmpty { mineError = "官方接口没有返回喜欢/追剧列表（可能登录态过期，请退出后重新扫码）" }
            if let p = try? await HongguoOfficial.profile(session: session), !p.nickname.isEmpty || !p.avatar.isEmpty {
                var ns = session; ns.nickname = p.nickname.isEmpty ? ns.nickname : p.nickname; ns.avatar = p.avatar.isEmpty ? ns.avatar : p.avatar; if !p.userId.isEmpty { ns.userId = p.userId }
                session = ns; HongguoSessionStore.save(ns)
            }
        } catch {
            mineError = "官方接口请求失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")"
        }
    }

    private func dramaFromItem(_ it: HongguoDramaItem) -> HongguoDrama {
        HongguoDrama(id: it.id, title: it.title, cover: it.cover, episodeCount: 0, episodeRightText: it.subtitle, intro: "", tags: [it.kind], categoryName: it.kind, categoryKey: "all")
    }

    // MARK: - 我的（官方账号 / 喜欢 / 追剧 / 本机预约）

    private var mineBlock: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !session.loggedIn {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.questionmark").font(.system(size: 38)).foregroundStyle(AE.textSecondary)
                    Text("登录红果短剧官方网页版后，可查看账号的喜欢 / 追剧列表").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).multilineTextAlignment(.center)
                    Button("红果官方扫码登录") { showLogin = true }.font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 18).frame(height: 38).background(Capsule().fill(AE.accentDeep)).buttonStyle(.plain)
                }.frame(maxWidth: .infinity).padding(.top, 30)
            } else {
                HStack(spacing: 12) {
                    AsyncImage(url: URL(string: session.avatar)) { ph in
                        if case .success(let img) = ph { img.resizable().scaledToFill() } else { Image(systemName: "person.crop.circle.fill").font(.system(size: 40)).foregroundStyle(Color.hex(0xE5484D)) }
                    }.frame(width: 46, height: 46).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(session.nickname.isEmpty ? "红果用户" : session.nickname).font(.ae(size: 16, weight: .bold)).foregroundStyle(AE.textPrimary).lineLimit(1)
                        Text("官方网页版登录态\(session.userId.isEmpty ? "" : " · ID \(session.userId)")").font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                    }
                    Spacer()
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).glassCard(cornerRadius: 14)
                if mineLoading { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("正在读取官方喜欢 / 追剧列表…").font(.ae(size: 12)).foregroundStyle(AE.textSecondary) } }
                if !mineError.isEmpty { Text(mineError).font(.ae(size: 11.5)).foregroundStyle(Color.hex(0xE5484D)).fixedSize(horizontal: false, vertical: true) }
                officialListBlock(title: "我喜欢的（官方）", note: "来自官方 liked-list", items: likedItems)
                officialListBlock(title: "我的追剧 / 书架（官方）", note: "来自官方 bookshelf-list", items: shelfItems)
                HStack(spacing: 10) {
                    Button { showReservations = true } label: {
                        VStack(spacing: 4) { Image(systemName: "calendar.badge.clock").font(.system(size: 18)); Text("本机预约 \(HongguoLocalStore.reservations().count)").font(.ae(size: 12, weight: .semibold)) }.foregroundStyle(AE.textPrimary).frame(maxWidth: .infinity).frame(height: 58).glassCard(cornerRadius: 14)
                    }.buttonStyle(.plain)
                    Button { showLocalFavs = true } label: {
                        VStack(spacing: 4) { Image(systemName: "star.fill").font(.system(size: 17)); Text("本机收藏").font(.ae(size: 12, weight: .semibold)) }.foregroundStyle(AE.textPrimary).frame(maxWidth: .infinity).frame(height: 58).glassCard(cornerRadius: 14)
                    }.buttonStyle(.plain)
                }
                Text("「本机预约 / 本机收藏」只保存在这台手机，不同步到官方账号（网页版没有公开的写入接口）。").font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary).fixedSize(horizontal: false, vertical: true)
                Button("退出官方登录") { let old = session; HongguoSessionStore.clear(); session = HongguoOfficialSession(); likedItems = []; shelfItems = []; tab = .recommend; Task { await HongguoOfficial.logout(session: old) } }.font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).buttonStyle(.plain).padding(.top, 4)
            }
        }
        .sheet(isPresented: $showReservations) { reservationList }
        .sheet(isPresented: $showLocalFavs) { favoriteList }
    }

    private func officialListBlock(title: String, note: String, items: [HongguoDramaItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title).font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(AE.textPrimary); Spacer(); Text(note).font(.ae(size: 10)).foregroundStyle(AE.textSecondary) }
            if items.isEmpty {
                Text("暂无（官方接口返回为空）").font(.ae(size: 12)).foregroundStyle(AE.textSecondary).padding(.vertical, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(items) { it in
                            Button { opened = dramaFromItem(it) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    AsyncImage(url: URL(string: it.cover)) { ph in if case .success(let img) = ph { img.resizable().scaledToFill() } else { RoundedRectangle(cornerRadius: 10).fill(AE.accentSoft) } }.frame(width: 92, height: 122).clipShape(RoundedRectangle(cornerRadius: 10))
                                    Text(it.title).font(.ae(size: 11.5, weight: .medium)).foregroundStyle(AE.textPrimary).lineLimit(2).frame(width: 92, alignment: .leading)
                                    if !it.subtitle.isEmpty { Text(it.subtitle).font(.ae(size: 10)).foregroundStyle(AE.textSecondary).lineLimit(1).frame(width: 92, alignment: .leading) }
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var reservationStrip: some View {
        let res = HongguoLocalStore.reservations()
        return Group {
            if !res.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text("本机预约 \(res.count) 部").font(.ae(size: 12.5, weight: .semibold)).foregroundStyle(AE.textPrimary); Spacer() }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(res.keys).sorted(), id: \.self) { k in
                                let v = res[k] ?? [:]
                                Text(v["title"] ?? k).font(.ae(size: 11.5)).foregroundStyle(AE.textPrimary).padding(.horizontal, 10).frame(height: 28).background(Capsule().fill(Color.hex(0xE5484D).opacity(0.12)))
                            }
                        }
                    }
                }.padding(.vertical, 2)
            }
        }
    }

    private var reservationList: some View {
        let res = HongguoLocalStore.reservations()
        return ZStack {
            AppBackground().ignoresSafeArea()
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("本机预约").font(.ae(size: 17, weight: .bold)).foregroundStyle(AE.textPrimary); Spacer() }
                if res.isEmpty { Text("还没有本机预约。在剧集详情页点「预约上线提醒」即可（仅存在本机）。").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).padding(.top, 20) }
                else {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(Array(res.keys).sorted(), id: \.self) { k in
                                let v = res[k] ?? [:]
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) { Text(v["title"] ?? k).font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(AE.textPrimary); if let e = v["episodes"], !e.isEmpty { Text(e).font(.ae(size: 11)).foregroundStyle(AE.textSecondary) } }
                                    Spacer()
                                    Button("取消预约") { if let d = dramas.first(where: { $0.id == k }) { HongguoLocalStore.toggleReserve(d) } else { var m = HongguoLocalStore.reservations(); m.removeValue(forKey: k); UserDefaults.standard.set(m, forKey: "aevisHongguoReservations") } }.font(.ae(size: 11.5)).foregroundStyle(Color.hex(0xE5484D)).buttonStyle(.plain)
                                }.padding(11).frame(maxWidth: .infinity, alignment: .leading).glassCard(cornerRadius: 13)
                            }
                        }
                    }
                }
                Spacer()
            }.padding(16).padding(.top, 10)
        }
    }

    private var favoriteList: some View {
        let favs = UserDefaults.standard.stringArray(forKey: "aevisHongguoFavorites") ?? []
        let all = (dramas + hotPool).reduce(into: [String: HongguoDrama]()) { if $0[$1.id] == nil { $0[$1.id] = $1 } }
        return ZStack {
            AppBackground().ignoresSafeArea()
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("本机收藏").font(.ae(size: 17, weight: .bold)).foregroundStyle(AE.textPrimary); Spacer() }
                if favs.isEmpty { Text("还没有本机收藏。在播放页点「本机收藏」就会出现在这里。").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).padding(.top, 20) }
                else {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(favs, id: \.self) { id in
                                HStack {
                                    Text(all[id]?.title ?? "已收藏剧目 \(id.suffix(6))").font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                                    Spacer()
                                    Button("取消收藏") { _ = HongguoLocalStore.toggleFavorite(id) }.font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary).buttonStyle(.plain)
                                }.padding(11).frame(maxWidth: .infinity, alignment: .leading).glassCard(cornerRadius: 13)
                            }
                        }
                    }
                }
                Spacer()
            }.padding(16).padding(.top, 10)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("红果短剧").font(.ae(size: 20, weight: .bold)).foregroundStyle(AE.textPrimary)
                Text("数据来自红果短剧官网 · 免费试看").font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.categoryOrder.indices, id: \.self) { i in
                    let key = Self.categoryOrder[i].0
                    let name = Self.categoryOrder[i].1
                    let on = category == key
                    Button { withAnimation(.easeInOut(duration: 0.16)) { category = key } } label: {
                        Text(name)
                            .font(.ae(size: 13, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Color.white : AE.textSecondary)
                            .padding(.horizontal, 14).frame(height: 32)
                            .background(Capsule().fill(on ? Color.hex(0xE5484D) : AE.textPrimary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var loadingBlock: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("正在从红果短剧官网加载热播剧…").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 48)
    }

    private var errorBlock: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 28)).foregroundStyle(AE.textSecondary)
            Text(errorText).font(.ae(size: 13)).foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("重试") { Task { await load(force: true) } }
                .font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 22).frame(height: 38)
                .background(Capsule().fill(AE.accentDeep))
                .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40).padding(.horizontal, 16)
    }

    private var grid: some View {
        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return LazyVGrid(columns: cols, spacing: 14) {
            ForEach(filtered) { d in
                Button { opened = d } label: { coverCard(d) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func coverCard(_ d: HongguoDrama) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AE.accentSoft)
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .overlay {
                        if let u = URL(string: d.cover) {
                            AsyncImage(url: u) { phase in
                                switch phase {
                                case .success(let image): image.resizable().scaledToFill()
                                case .failure: Image(systemName: "play.tv").font(.system(size: 22)).foregroundStyle(AE.textSecondary)
                                default: ProgressView().scaleEffect(0.7)
                                }
                            }
                        } else {
                            Image(systemName: "play.tv").font(.system(size: 22)).foregroundStyle(AE.textSecondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(d.episodeRightText.isEmpty ? "\(d.episodeCount)集" : d.episodeRightText)
                    .font(.ae(size: 9.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .padding(6)
            }
            Text(d.title).font(.ae(size: 12.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
                .lineLimit(2).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let tag = d.tags.first {
                Text(tag).font(.ae(size: 10)).foregroundStyle(AE.textSecondary).lineLimit(1)
            }
        }
    }

    private var footerNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.25)
            Text("红果短剧官网目前只公开试看前几集，点开剧目可看简介/评论/剧评并选集播放；想看完整剧集请到官方 App。搜索在「搜索」页（片库来自官网推荐+热榜）；登录后可预约/收藏/追剧。")
                .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }

    private func load(force: Bool) async {
        loadToken += 1
        let token = loadToken
        if dramas.isEmpty { loading = true }
        errorText = ""
        defer { if token == loadToken { loading = false } }
        do {
            let rows = try await HongguoAPI.fetchHome()
            guard token == loadToken else { return }
            dramas = rows
        } catch {
            guard token == loadToken else { return }
            if dramas.isEmpty { errorText = (error as? LocalizedError)?.errorDescription ?? "加载失败" }
        }
    }
}

// MARK: - 详情页

struct HongguoDetailView: View {
    let drama: HongguoDrama
    @Environment(\.dismiss) private var dismiss
    @State private var detail: HongguoDramaDetail?
    @State private var loading = true
    @State private var errorText = ""
    @State private var playing: HongguoEpisode?
    @State private var reserved = false
    @State private var showComments = false
    @State private var showAI = false
    @State private var showLogin = false
    @State private var showNeedLogin = false
    @State private var session = HongguoSessionStore.load()

    var body: some View {
        VStack(spacing: 0) {
            HStack { AEBackPill(title: "返回", action: { dismiss() }); Spacer() }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 6)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    topCard
                    actionRow
                    if loading {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 30)
                    } else if !errorText.isEmpty {
                        VStack(spacing: 10) {
                            Text(errorText).font(.ae(size: 13)).foregroundStyle(AE.textSecondary).multilineTextAlignment(.center)
                            Button("重试") { Task { await load() } }.font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(AE.accent)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 24)
                    } else if let d = detail {
                        if !d.intro.isEmpty { introBlock(d.intro) }
                        episodeBlock(d)
                        if !d.intro.isEmpty {
                            Button { showAI = true } label: {
                                HStack(spacing: 6) { Image(systemName: "sparkles"); Text("让 AI 分析剧情 · 用我的人设聊这段剧").font(.ae(size: 13.5, weight: .semibold)) }.foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 44).background(RoundedRectangle(cornerRadius: 13).fill(AE.accentDeep))
                            }.buttonStyle(.plain)
                            .padding(.top, 2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { AppBackground().ignoresSafeArea() }
        .task { reserved = HongguoLocalStore.isReserved(drama.id); await load() }
        .onAppear { session = HongguoSessionStore.load() }
        .fullScreenCover(item: $playing) { ep in
            HongguoPlayerScreen(episode: ep, title: drama.title, seriesID: drama.id, all: detail?.episodes ?? [ep], intro: detail?.intro ?? drama.intro) { playing = nil }
        }
        .sheet(isPresented: $showComments) { HongguoCommentsSheet(seriesID: drama.id, episode: 1, title: drama.title) }
        .sheet(isPresented: $showAI) { HongguoAISheet(title: drama.title, intro: detail?.intro ?? drama.intro, episode: 1, tags: detail?.tags ?? drama.tags, episodeCount: detail?.episodeCount ?? drama.episodeCount) }
    }

    /// 预约上线提醒 / 评论 / AI 分析 按钮行
    private var actionRow: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    if !session.loggedIn { showNeedLogin = true; return }
                    HongguoLocalStore.toggleReserve(drama)
                    reserved = HongguoLocalStore.isReserved(drama.id)
                } label: {
                    HStack(spacing: 5) { Image(systemName: reserved ? "calendar.badge.checkmark" : "calendar.badge.plus"); Text(reserved ? "已预约上线提醒" : "预约上线提醒").font(.ae(size: 12.5, weight: .semibold)) }
                        .foregroundStyle(reserved ? Color.white : Color.hex(0xE5484D)).frame(maxWidth: .infinity).frame(height: 40).background(RoundedRectangle(cornerRadius: 12).fill(reserved ? Color.hex(0xE5484D) : Color.hex(0xE5484D).opacity(0.10)))
                }.buttonStyle(.plain)
                Button { showComments = true } label: {
                    HStack(spacing: 5) { Image(systemName: "text.bubble"); Text("评论/剧评").font(.ae(size: 12.5, weight: .semibold)) }.foregroundStyle(AE.textPrimary).frame(maxWidth: .infinity).frame(height: 40).background(RoundedRectangle(cornerRadius: 12).fill(AE.textPrimary.opacity(0.06)))
                }.buttonStyle(.plain)
            }
            if showNeedLogin {
                HStack(spacing: 8) {
                    Text("预约上线提醒会本机记录；请先登录红果短剧官方网页版（抖音扫码）").font(.ae(size: 11)).foregroundStyle(AE.textSecondary).fixedSize(horizontal: false, vertical: true)
                    Button("去登录") { showLogin = true }.font(.ae(size: 11.5, weight: .semibold)).foregroundStyle(Color.hex(0xE5484D)).buttonStyle(.plain)
                    Spacer()
                }
            }
        }
        .sheet(isPresented: $showLogin) { HongguoLoginSheet { s in session = s; showNeedLogin = false } }
    }

    private var topCard: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AE.accentSoft)
                if let u = URL(string: (detail?.cover.isEmpty == false ? detail!.cover : drama.cover)) {
                    AsyncImage(url: u) { phase in
                        if case .success(let img) = phase { img.resizable().scaledToFill() }
                        else { Image(systemName: "play.tv").foregroundStyle(AE.textSecondary) }
                    }
                }
            }
            .frame(width: 108, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 7) {
                Text(detail?.name.isEmpty == false ? detail!.name : drama.title)
                    .font(.ae(size: 17, weight: .bold)).foregroundStyle(AE.textPrimary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if let d = detail {
                    if d.episodeCount > 0 {
                        Text("共 \(d.episodeCount) 集 · 当前可免费试看 \(min(d.accessibleCount, d.episodes.count)) 集")
                            .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                    }
                    if !d.rankLabel.isEmpty || !d.hotText.isEmpty {
                        Text([d.rankLabel, d.hotText].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.ae(size: 11.5)).foregroundStyle(Color.hex(0xE5484D))
                    }
                    if !d.rating.isEmpty, d.rating != "0" {
                        Text("评分 \(d.rating)").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                    }
                } else {
                    Text(drama.episodeRightText.isEmpty ? "共 \(drama.episodeCount) 集" : drama.episodeRightText)
                        .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                }
                if let d = detail, !d.tags.isEmpty {
                    Text(d.tags.prefix(4).joined(separator: " / "))
                        .font(.ae(size: 11)).foregroundStyle(AE.textSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func introBlock(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("剧情简介").font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
            Text(text).font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 14)
    }

    private func episodeBlock(_ d: HongguoDramaDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选集（官网公开试看）").font(.ae(size: 13.5, weight: .semibold)).foregroundStyle(AE.textPrimary)
            if d.episodes.isEmpty {
                Text("这部剧官网当前没有返回可播放的分集，可能还没上线，稍后再试。")
                    .font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 8) {
                    ForEach(d.episodes) { ep in
                        Button {
                            playing = ep
                        } label: {
                            Text("第 \(ep.index) 集")
                                .font(.ae(size: 12.5, weight: .medium))
                                .foregroundStyle(AE.accentDeep)
                                .frame(maxWidth: .infinity).frame(height: 36)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AE.accent.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if d.episodeCount > d.episodes.count {
                    Text("官网网页版仅开放前 \(d.episodes.count) 集试看，其余 \(max(0, d.episodeCount - d.episodes.count)) 集需到红果短剧官方 App 观看。")
                        .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 14)
    }

    private func load() async {
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            detail = try await HongguoAPI.fetchDetail(seriesID: drama.id)
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? "加载失败"
        }
    }
}

// MARK: - 播放页（AVPlayer）

/// 红果播放控制器：独立 AVPlayer，不和音乐播放器互相影响。
final class HongguoPlayerController: ObservableObject {
    let player = AVPlayer()
    @Published var isPlaying = false
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?

    init() {
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.onEnd?()
        }
        failObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            self?.onError?(err ?? "视频播放失败，可能是网络不稳定")
        }
    }
    deinit {
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        if let o = failObserver { NotificationCenter.default.removeObserver(o) }
    }
    /// 播完一集时由页面决定是否自动下一集
    var onEnd: (() -> Void)?

    func load(_ url: URL) {
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true
    }
    var onError: ((String) -> Void)?

    func play() { player.play(); isPlaying = true }
    func pause() { player.pause(); isPlaying = false }
    func toggle() { if isPlaying { pause() } else { play() } }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil); isPlaying = false }
}

struct HongguoPlayerView: View {
    let episode: HongguoEpisode
    let title: String
    let all: [HongguoEpisode]
    var onClose: () -> Void

    @StateObject private var ctl = HongguoPlayerController()
    @State private var current: HongguoEpisode
    @State private var errorText = ""
    @State private var loading = true

    init(episode: HongguoEpisode, title: String, all: [HongguoEpisode], onClose: @escaping () -> Void) {
        self.episode = episode
        self.title = title
        self.all = all
        self.onClose = onClose
        _current = State(initialValue: episode)
    }

    private var indexInAll: Int? { all.firstIndex(where: { $0.vid == current.vid }) }
    private var hasPrev: Bool { (indexInAll ?? 0) > 0 }
    private var hasNext: Bool { if let i = indexInAll { return i + 1 < all.count }; return false }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            HongguoVideoSurface(player: ctl.player)
                .ignoresSafeArea()
            if loading && errorText.isEmpty {
                ProgressView().tint(.white)
            }
            if !errorText.isEmpty {
                VStack(spacing: 10) {
                    Text(errorText).foregroundStyle(.white).font(.ae(size: 13)).multilineTextAlignment(.center)
                    Button("重试") { start(current) }.foregroundStyle(.white).padding(.horizontal, 18).frame(height: 34)
                        .background(Capsule().fill(Color.white.opacity(0.2)))
                }
                .padding(.horizontal, 24)
            }
            VStack {
                HStack(spacing: 10) {
                    Button { close() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 38, height: 38).background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    .buttonStyle(.plain).accessibilityLabel("关闭")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.ae(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        Text("第 \(current.index) 集 · 红果短剧官网试看").font(.ae(size: 10.5)).foregroundStyle(.white.opacity(0.75))
                    }
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.top, 8)
                Spacer()
                HStack(spacing: 12) {
                    Button { switchTo(offset: -1) } label: {
                        Text("上一集").font(.ae(size: 13, weight: .semibold))
                            .foregroundStyle(hasPrev ? .white : .white.opacity(0.35))
                            .padding(.horizontal, 16).frame(height: 38)
                            .background(Capsule().fill(Color.white.opacity(hasPrev ? 0.18 : 0.06)))
                    }.buttonStyle(.plain).disabled(!hasPrev)
                    Spacer()
                    Button { ctl.toggle() } label: {
                        Image(systemName: ctl.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 52, height: 52).background(Circle().fill(Color.white.opacity(0.22)))
                    }.buttonStyle(.plain).accessibilityLabel(ctl.isPlaying ? "暂停" : "播放")
                    Spacer()
                    Button { switchTo(offset: 1) } label: {
                        Text("下一集").font(.ae(size: 13, weight: .semibold))
                            .foregroundStyle(hasNext ? .white : .white.opacity(0.35))
                            .padding(.horizontal, 16).frame(height: 38)
                            .background(Capsule().fill(Color.white.opacity(hasNext ? 0.18 : 0.06)))
                    }.buttonStyle(.plain).disabled(!hasNext)
                }
                .padding(.horizontal, 20).padding(.bottom, 30)
            }
        }
        .onAppear {
            ctl.onEnd = {
                // 播完自动下一集：按「当前正在播的 vid」算，不能读 body 里缓存的 hasNext
                if let i = all.firstIndex(where: { $0.vid == current.vid }), all.indices.contains(i + 1) {
                    switchTo(offset: 1)
                } else { ctl.isPlaying = false }
            }
            ctl.onError = { msg in
                DispatchQueue.main.async {
                    loading = false
                    errorText = msg
                }
            }
            start(current)
        }
        .onDisappear { ctl.stop() }
    }

    private func start(_ ep: HongguoEpisode) {
        loading = true
        errorText = ""
        ctl.load(ep.mp4)
        // 网络慢时不用无限转圈：0.8 秒后收起 loading，若失败由状态回调显示原因
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if current.vid == ep.vid { loading = false }
        }
    }

    private func switchTo(offset: Int) {
        guard let i = indexInAll else { return }
        let j = i + offset
        guard all.indices.contains(j) else { return }
        current = all[j]
        start(current)
    }

    private func close() {
        ctl.stop()
        if let i = indexInAll, all.indices.contains(i + 1) {
            UserDefaults.standard.set("\(title)|\(all[i + 1].vid)", forKey: "aevisHongguoLastWatched")
        }
        onClose()
    }
}

/// AVPlayer 的 UIView 宿主（红果播放独立成一个，别和音乐播放器互相影响）。
private struct HongguoVideoSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> HongguoVideoUIView {
        let v = HongguoVideoUIView()
        v.backgroundColor = .black
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ uiView: HongguoVideoUIView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}

final class HongguoVideoUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
