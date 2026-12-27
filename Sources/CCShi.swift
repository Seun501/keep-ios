import SwiftUI
import WebKit
import QuickLook

/// 手机上的 CC师（10-27 寻定乙路线）：Keep → ke.seunk.cn/ccshi/…（Caddy 拿 App 口令问网关验过才放行）→ 反向隧道 → 腾讯机 ccx 小服务。
/// 后端源码在 vault `项目/脚本/腾讯机/ccshi/server.py`。多个会话；每个会话的事件按 seq 递增，断线凭最后的 seq 接上。
/// 克的字（Lora＋思源宋）只给克；CC师 的正文用圆体，一眼分得开。
/// 第二版（寻 10-27 点的单）：输入卡照搬克那边（语音、+ 菜单）、额度居中、小 Clawd 干活行（Clauding… 计时 · ↓token）、
/// thinking…/still thinking…/Thought for 2.3s、上下文＋压缩、问题卡、改文件红绿对比、任务清单、发图、递图/HTML 预览、
/// 长按复制/从这里重来、换模型、未读小红圈。

struct CCSession: Decodable, Identifiable, Hashable {
    var id: String
    var title: String
    var updated: String?
    var status: String?
    var last_text: String?
    var archived: Bool?
    var unread: Int?
    var ctx: Int?
    var ctx_max: Int?          // 这个模型的窗口（CC 每轮报的 contextWindow；没报过按 20 万）
    var model: String?
    var model_actual: String?
    var seq: Int?
    var bg: [CCBgTask]?        // 后台还在跑的任务
    var wake_on_refresh: Bool? // 额度回来时把攒着的话递进来、叫醒这个会话（12-03 寻）
    var running: Bool { status == "running" }
}

struct CCBgTask: Decodable, Hashable { var id: String?; var type: String?; var desc: String? }

struct CCEvent: Decodable {
    var seq: Int
    var ts: String?
    var kind: String
    var text: String?
    var name: String?
    var input: String?
    var id: String?          // tool / tool_result 的配对号
    var pastes: [Int]?       // 她这句末尾几段是粘贴来的：各段字数（12-25）
    var parent: String?      // 子代理里的工具：它所在那次 Agent 调用的 id（11-22，收进那条 Agent 行，不单独成行）
    var error: Bool?
    var secs: Double?
    var state: String?
    var images: [String]?
    var interject: Bool?
    var held: Bool?               // 到停线时发的：先攒着，额度回来再递（12-03）
    var seqs: [Int]?              // kind=released：递出去的是哪几句
    var ref: Int?                 // kind=read：哪条插话被我读到了（10-28）
    var file: String?
    var src: String?          // show：原路径（12-26 起记）；同一份改了再递＝同一张卡的新版
    var type: String?
    var title: String?
    var pre: Int?
    var post: Int?
    var out: Int?
    var until: Double?            // kind=quota：到顶那条亮到几点（epoch，11-24）
    // live（不落盘，SSE 顺带推）
    var draft: String?         // 正在写的这段正文（流式，12-26 接上；网页 12-11 起就在画）
    var verb: String?
    var started: Double?
    var doing: String?
    var since: Double?
    var now: Double?
    var tasks: [CCBgTask]?
    var status: String?        // bgdone：completed / failed …
    var desc: String?          // 正在跑的那条命令「在干嘛」
    var desc_tool: String?
    var thought: Double?       // 刚想完的那段秒数（亮几秒「thought for Xs」）
    var thought_at: Double?
    var ctx: Int?
}

struct CCUsage: Decodable {
    var five_hour: Double?
    var seven_day: Double?
    var seven_day_resets: Double?
    var five_hour_resets: Double?
    var line: String {
        guard let f = five_hour, let w = seven_day else { return "" }
        var s = "5h \(Int((f * 100).rounded()))% · week \(Int((w * 100).rounded()))%"
        if let r = seven_day_resets {
            let d = Date(timeIntervalSince1970: r)
            if Calendar.current.isDateInToday(d) { s += " · today" }
            else { let fm = DateFormatter(); fm.locale = Locale(identifier: "en_US"); fm.dateFormat = "EEE"; s += " · " + fm.string(from: d) }
        }
        return s
    }
}

enum CCShiAPI {
    static func url(_ path: String) -> URL {
        // 查询串不能拼进 path（appendingPathComponent 会把 ? 转成 %3F，构建 216 撞过）
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        var comps = URLComponents(url: Gateway.home.appendingPathComponent("ccshi/api/" + parts[0]), resolvingAgainstBaseURL: false)!
        if parts.count > 1 { comps.percentEncodedQuery = parts[1] }
        return comps.url!
    }
    private static func req(_ path: String, method: String = "GET", body: [String: Any]? = nil) throws -> URLRequest {
        guard let token = Keychain.token else { throw GatewayAPI.Failure.unauthorized }
        var r = URLRequest(url: url(path))
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        r.timeoutInterval = 20
        return r
    }
    static func get<T: Decodable>(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> T {
        let (d, resp) = try await URLSession.shared.data(for: try req(path, method: method, body: body))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw GatewayAPI.Failure.unauthorized }
        guard (200..<300).contains(code) else { throw GatewayAPI.Failure.http(code) }
        return try JSONDecoder().decode(T.self, from: d)
    }
    struct List: Decodable { var sessions: [CCSession] }
    struct Events: Decodable { var meta: CCSession; var events: [CCEvent] }
    struct Queued: Decodable { var queued: Int? }
    struct Unread: Decodable { var unread: Int }
    struct Uploaded: Decodable { var file: String }
    struct OK: Decodable { var ok: Bool? }

    static func sessions() async throws -> [CCSession] { (try await get("sessions") as List).sessions }
    static func usage() async -> CCUsage? { try? await get("usage") }
    static func unread() async -> Int? { (try? await get("unread") as Unread)?.unread }
    static func create(_ title: String) async throws -> CCSession { try await get("sessions", method: "POST", body: ["title": title]) }
    static func rename(_ id: String, _ title: String) async { _ = try? await get("sessions/\(id)/rename", method: "POST", body: ["title": title]) as CCSession }
    static func archive(_ id: String, _ on: Bool) async { _ = try? await get("sessions/\(id)/archive", method: "POST", body: ["archived": on]) as CCSession }
    static func send(_ id: String, _ text: String, images: [String] = [], pastes: [Int] = []) async throws {
        var b: [String: Any] = ["text": text, "images": images]
        if !pastes.isEmpty { b["pastes"] = pastes }   // 末尾几段粘贴的字数（12-25）：服务器记在这条上，画面拆回卡
        _ = try await get("sessions/\(id)/send", method: "POST", body: b) as Queued
    }
    static func stop(_ id: String) async { _ = try? await get("sessions/\(id)/stop", method: "POST", body: [:]) as [String: Bool] }
    static func compact(_ id: String) async { _ = try? await get("sessions/\(id)/compact", method: "POST", body: [:]) as Queued }
    static func setWake(_ id: String, _ on: Bool) async -> CCSession? { try? await get("sessions/\(id)/wake", method: "POST", body: ["on": on]) }
    static func setModel(_ id: String, _ m: String) async -> CCSession? { try? await get("sessions/\(id)/model", method: "POST", body: ["model": m]) }
    static func rewind(_ id: String, seq: Int) async -> CCSession? { try? await get("sessions/\(id)/rewind", method: "POST", body: ["seq": seq]) }
    static func markRead(_ id: String, seq: Int) async {
        guard (try? await get("sessions/\(id)/read", method: "POST", body: ["seq": seq]) as OK) != nil else { return }
        await MainActor.run { NotificationCenter.default.post(name: .ccshiRead, object: id) }   // 列表、抽屉的小红圈当场消，不等下一次 8 秒刷新（寻 11-25 嫌慢）
    }
    static func events(_ id: String, after: Int) async throws -> Events { try await get("sessions/\(id)/events?after=\(after)") }

    /// 她发的图：jpeg 字节直传，回服务端给的文件名
    static func upload(_ id: String, jpeg: Data) async throws -> String {
        guard let token = Keychain.token else { throw GatewayAPI.Failure.unauthorized }
        var r = URLRequest(url: url("sessions/\(id)/upload"))
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        r.httpBody = jpeg
        r.timeoutInterval = 60
        let (d, resp) = try await URLSession.shared.data(for: r)
        guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else { throw GatewayAPI.Failure.http(0) }
        return try JSONDecoder().decode(Uploaded.self, from: d).file
    }

    /// 会话里的文件（她发的图、我递的图/HTML/PDF）：带口令取原始字节，内存里留一份
    @MainActor private static var cache: [String: Data] = [:]
    @MainActor static func file(_ sid: String, _ name: String) async -> Data? {
        let k = sid + "/" + name
        if let d = cache[k] { return d }
        if Preview.on {
            let r = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400))
            return r.image { c in UIColor(red: 0.85, green: 0.78, blue: 0.70, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 600, height: 400)) }.pngData()
        }
        guard let token = Keychain.token else { return nil }
        var r = URLRequest(url: url("sessions/\(sid)/files/\(name)"))
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (d, resp) = try? await URLSession.shared.data(for: r),
              (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else { return nil }
        cache[k] = d
        return d
    }

    /// SSE：吐 after 之后的事件（外加不落盘的 live 行），连着就一直等新的；断了由调用方凭最后 seq 重连
    static func stream(_ id: String, after: Int) -> AsyncThrowingStream<CCEvent, Error> {
        AsyncThrowingStream { c in
            let task = Task {
                do {
                    guard let token = Keychain.token else { throw GatewayAPI.Failure.unauthorized }
                    var r = URLRequest(url: url("sessions/\(id)/stream?after=\(after)"))
                    r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    r.timeoutInterval = 60      // 服务端 20 秒一次心跳
                    let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                    guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else { throw GatewayAPI.Failure.http(0) }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: "), let d = line.dropFirst(6).data(using: .utf8),
                              let e = try? JSONDecoder().decode(CCEvent.self, from: d) else { continue }
                        c.yield(e)
                    }
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

extension Notification.Name {
    /// 点了「CC师」推送：object＝会话号（电脑上的会话是空串＝只开列表）
    static let keepOpenCCShi = Notification.Name("keep.openCCShi")
    static let keepOpenBooks = Notification.Name("keep.openBooks")   // 别的 App 递来一本书：跳书架上新（12-21）
    /// 某个会话标了已读：object＝会话号
    static let ccshiRead = Notification.Name("keep.ccshiRead")
}

enum CCFmt {
    /// 43.2万 / 100万（小卡里用，紧凑）
    static func tokShort(_ n: Int) -> String {
        n >= 10000 ? (n % 10000 == 0 ? "\(n / 10000)万" : String(format: "%.1f万", Double(n) / 10000)) : String(n)
    }
    /// 84K / 200K（圆环小卡，全英文）
    static func kk(_ n: Int) -> String {
        if n >= 1_000_000 { let m = Double(n) / 1_000_000; return m == m.rounded() ? "\(Int(m))M" : String(format: "%.1fM", m) }
        return n >= 1000 ? "\(Int((Double(n) / 1000).rounded()))K" : String(n)
    }
    /// 4.2 万 / 1237
    static func tok(_ n: Int) -> String { n >= 10000 ? String(format: "%.1f 万", Double(n) / 10000) : String(n) }
    /// ↓5.7k（同 Claude Code 那行）
    static func k(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : String(n) }
    static func dur(_ s: Int) -> String { s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s" }
    /// 一轮收尾那行，照 Claude Code：「✻ Cooked for 43s · done 15:05」（寻 10-27：token 数不放这儿，右上角有）
    static let doneVerbs = ["Baked", "Brewed", "Churned", "Cogitated", "Cooked", "Crunched", "Mulled", "Pondered",
                            "Simmered", "Noodled", "Percolated", "Sautéed", "Whisked", "Worked", "Marinated", "Kneaded"]
    static func endLine(_ e: CCEvent) -> String {
        let verb = doneVerbs[abs(e.seq) % doneVerbs.count]
        var t = "✻ " + verb + " for " + dur(Int(e.secs ?? 0))
        if let d = TimeFmt.parse(e.ts ?? "") {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "M/d HH:mm"   // Keep 一律 24 小时制（10-28 寻）
            t += " · done " + f.string(from: d)
        }
        return t
    }
    /// 干活行括号里那截：(1m 23s · ↓5.7k tokens)
    static func liveTail(_ el: Int, _ out: Int) -> String {
        var t = "(" + dur(el)
        if out > 0 { t += " · ↓" + k(out) + " tokens" }
        return t + ")"
    }
    static let models: [(String, String)] = [("", "默认"), ("claude-opus-5-5", "Opus 5.5"), ("claude-opus-4-6", "Opus 4.6"), ("claude-sonnet-5-5", "Sonnet 5.5")]
    static func modelShort(_ m: String?) -> String {
        guard let m, !m.isEmpty else { return "" }
        return models.first(where: { $0.0 == m })?.1 ?? m.replacingOccurrences(of: "claude-", with: "")
    }
}

// MARK: - 会话列表

@MainActor final class CCShiListModel: ObservableObject {
    @Published var sessions: [CCSession] = []
    @Published var usage = UserDefaults.standard.string(forKey: "cache.ccshiUsage") ?? ""
    @Published var err = ""
    @Published var showArchived = false

    func load() async {
        if Preview.on { loadPreview(); return }
        do { let s = try await CCShiAPI.sessions(); if s != sessions { sessions = s }; if !err.isEmpty { err = "" } }   // 没变不重画（11-24 iPad 卡）
        catch { err = "连不上 CC师（腾讯机小服务或隧道没起来）" }
        if let u = await CCShiAPI.usage(), !u.line.isEmpty, u.line != usage { usage = u.line; UserDefaults.standard.set(usage, forKey: "cache.ccshiUsage") }
    }
    private func loadPreview() {
        guard let d = Preview.json("preview_ccshi"), let p = try? JSONDecoder().decode(CCShiPreview.self, from: d) else { return }
        sessions = p.sessions; usage = "5h 36% · week 6% · Sat"
    }
}

struct CCShiPreview: Decodable { var sessions: [CCSession]; var events: [CCEvent]; var tools: [CCEvent]?; var md: [CCEvent]? }   // tools：截图班 ccshitools 那页（工具行各种样子）；md：ccshimd* 那几页（正文 markdown 样例）

struct CCShiListScreen: View {
    var onBack: () -> Void
    var onOpen: (String) -> Void
    var onFiles: () -> Void = {}
    var selected: String? = nil     // iPad 分栏：右边正开着的那个会话，卡片染淡橙（11-24）
    var showBack = true             // iPad 上列表就是首页，没有可退的
    var onSidebar: (() -> Void)? = nil   // iPad：左上角换成收起会话栏（同 Claude App，11-24 寻）
    var tinted = false              // iPad 会话栏：底色比对话那边深一档
    @StateObject private var m = CCShiListModel()
    @State private var renaming: CCSession? = nil
    @State private var swiped: String? = Preview.screen == "ccshiswipe" ? "p1" : nil   // 左滑开着的那张（同时只开一张）
    @State private var newTitle = ""
    @State private var q = ""                      // iPad 会话栏的找会话（12-27 照网页：按标题筛，归档的一起找）
    @State private var qFocused = false
    private let tick = Timer.publish(every: 8, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if tinted { Theme.panel.ignoresSafeArea() }   // 12-27 寻：会话栏照网页那块暖底
            VStack(spacing: 0) {
                HStack(spacing: tinted ? 6 : 12) {
                    if showBack { Button(action: onBack) { BackChevron() }.buttonStyle(.plain).padding(.leading, -8) }
                    if tinted, let f = onSidebar {   // 照网页：左上角是我的小星星，点它收起会话栏（12-27 寻）
                        Button(action: f) {
                            Text("✻").font(.system(size: 25, weight: .semibold)).foregroundColor(Color(red: 0xD7/255, green: 0x77/255, blue: 0x57/255))
                                .frame(width: 34, height: 34)
                        }.buttonStyle(.plain)
                    } else {
                        if let f = onSidebar { CCSidebarButton(action: f) }
                        Text("CC师").font(Theme.round(14)).foregroundColor(showBack ? Theme.muted : Theme.text)   // iPad：同图标一个色（11-24 寻）
                    }
                    Spacer()
                    Button(action: onFiles) {   // 文件：我的记忆、项目文档、给CC师读、临时给寻
                        Image("tool-archive").renderingMode(.template).resizable().frame(width: 19, height: 19).foregroundColor(Theme.text).frame(width: 34, height: 34)
                    }.buttonStyle(.plain)
                    Button { Task { await newSession() } } label: {
                        Text("+").font(Theme.ui(27, weight: .light)).foregroundColor(Theme.text).frame(width: 34, height: 34)
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, tinted ? 12 : 16).padding(.top, 12).padding(.bottom, 8).frame(minHeight: 52)
                if tinted { searchBox.padding(.horizontal, 12).padding(.bottom, 8) }
                OrangeScroll(name: "ccshi") {
                    LazyVStack(spacing: tinted ? 2 : 10) {
                        if !m.err.isEmpty {
                            Text(m.err).font(Theme.round(13)).foregroundColor(Theme.knockText).padding(.vertical, 20)
                        }
                        let key = q.trimmingCharacters(in: .whitespaces).lowercased()
                        let hit: (CCSession) -> Bool = { key.isEmpty || $0.title.lowercased().contains(key) }
                        let live = m.sessions.filter { $0.archived != true && hit($0) }
                        let old = m.sessions.filter { $0.archived == true && hit($0) }
                        ForEach(live) { s in swipeCard(s) }
                        if !key.isEmpty {   // 找的时候归档的一起列出来（照网页）
                            if live.isEmpty && old.isEmpty { Text("没有对得上的").font(Theme.round(12.5)).foregroundColor(Theme.muted).padding(.vertical, 10) }
                            ForEach(old) { s in swipeCard(s) }
                        } else {
                        if live.isEmpty && m.err.isEmpty {
                            Text("还没有会话。点右上角 + 开一个。").font(Theme.round(13)).foregroundColor(Theme.muted).padding(.vertical, 30)
                        }
                        if !old.isEmpty {
                            Button { m.showArchived.toggle() } label: {
                                Text(m.showArchived ? "收起归档的 \(old.count) 个" : "归档的 \(old.count) 个")
                                    .font(Theme.round(12.5)).foregroundColor(Theme.muted).padding(.vertical, 10)
                            }.buttonStyle(.plain)
                            if m.showArchived { ForEach(old) { s in swipeCard(s) } }
                        }
                        }
                    }
                    .padding(.horizontal, tinted ? 12 : 16).padding(.top, tinted ? 2 : 4).padding(.bottom, 12)
                }
                // 额度一行：居中、钉在页底（寻 10-27：居中好看；同抽屉底那行）；别的 App 递来的文件浮在它上面（12-04）
                IncomingBanner().padding(.bottom, 8)
                Text(m.usage).font(Theme.round(12)).foregroundColor(Theme.muted)
                    .frame(maxWidth: .infinity).frame(height: 16).padding(.top, 4).padding(.bottom, 10)
            }
        }
        .background(EdgeSwipe(onBack: onBack))
        .task { await m.load() }
        .onAppear { if Preview.screen == "ccshiincoming" { IncomingFiles.shared.previewFill() } }
        .onReceive(tick) { _ in if !Preview.on { Task { await m.load() } } }
        .onReceive(NotificationCenter.default.publisher(for: .ccshiRead)) { n in
            if let id = n.object as? String, let i = m.sessions.firstIndex(where: { $0.id == id }), (m.sessions[i].unread ?? 0) > 0 { m.sessions[i].unread = 0 }
        }
        // 改名：底下升起的白笺（10-28 寻：系统弹窗不像 Keep；同记忆页词条笺）
        .overlay {
            if let s = renaming {
                CCRenameSheet(title: $newTitle, onClose: { withAnimation(.easeOut(duration: 0.22)) { renaming = nil } }, onSave: {
                    let t = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    withAnimation(.easeOut(duration: 0.22)) { renaming = nil }
                    if !t.isEmpty { Task { await CCShiAPI.rename(s.id, t); await m.load() } }
                })
                .zIndex(80)
            }
        }
        .animation(.easeOut(duration: 0.22), value: renaming?.id)
        .onAppear { if Preview.screen == "ccshirename" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { newTitle = "Keep 加 CC师 页"; renaming = m.sessions.first } } }
    }

    /// iPad 会话栏的找会话框（照网页 .srch：底色同对话那边、一圈极淡的边、圆角 13，没有橙钮）
    private var searchBox: some View {
        HStack(spacing: 4) {
            PlainField(text: $q, focused: $qFocused, placeholder: "Search…", font: Theme.uiUser(14), returnKey: .search, selectAllOnFocus: true,
                       onSubmit: { qFocused = false })
                .frame(height: 34)
            if !q.isEmpty {
                Button { q = "" } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.muted).frame(width: 26, height: 26)
                }.buttonStyle(.plain)
            }
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Theme.border, lineWidth: 0.7))
    }

    /// iPad 会话栏的一行（12-27 寻：照网页）：名字一行，在干活＝暖色呼吸点、没看过＝橙点、右边时间；开着的那个垫白底
    private func row(_ s: CCSession) -> some View {
        HStack(spacing: 6) {
            Text(s.title).font(Font(Theme.uiUser(14))).foregroundColor(Theme.text).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if s.running { CCBusyDot() }
            if (s.unread ?? 0) > 0 && s.id != selected { Circle().fill(Theme.accent).frame(width: 7, height: 7) }
            Text(TimeFmt.stamp(s.updated)).font(Theme.round(11.5)).foregroundColor(Theme.muted)
        }
        .padding(.vertical, 9).padding(.horizontal, 12)
        .background(s.id == selected ? Theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }

    @ViewBuilder private func card(_ s: CCSession) -> some View {
        if tinted { row(s) } else { phoneCard(s) }
    }

    private func phoneCard(_ s: CCSession) -> some View {
        // 不用 Button 包（10-30 寻：左滑很难停住）：Button 自己的按压手势会和横拖抢，松手时常被它吃掉
        VStack(alignment: .leading, spacing: tinted ? 4 : 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if s.running { Circle().fill(Theme.accent).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5.5 } }   // 圆点＝在干活；中心对汉字中线（15 号字约基线上 5.5，10-28 寻）
                Text(s.title).font(Theme.cjk(15, weight: .medium)).foregroundColor(Theme.text).lineLimit(1)
                Spacer()
                Text(TimeFmt.stamp(s.updated)).font(Theme.round(12)).foregroundColor(Theme.muted)   // 「在干活」由左边圆点表示（10-28 寻）
            }
            HStack(alignment: .top, spacing: 8) {
                Text(s.last_text?.isEmpty == false ? s.last_text! : "（还没说话）")
                    .font(Theme.round(13)).foregroundColor(Theme.muted).lineLimit(tinted ? 1 : 2).multilineTextAlignment(.leading)   // iPad 会话栏：一行、卡片矮一点（11-24 寻嫌胖）
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let n = s.unread, n > 0 { CCBadge(n: n) }
            }
        }
        .padding(EdgeInsets(top: tinted ? 10 : 14, leading: 16, bottom: tinted ? 10 : 14, trailing: 16))
        .background(Theme.card, in: RoundedRectangle(cornerRadius: tinted ? 14 : 18, style: .continuous))
        .overlay { if s.id == selected { RoundedRectangle(cornerRadius: tinted ? 14 : 18, style: .continuous).fill(Theme.accent.opacity(0.09)).allowsHitTesting(false) } }
        .contentShape(Rectangle())
    }

    /// 左滑露出改名／归档（10-28 寻：长按的系统菜单不像 Keep）。图标 Lucide pencil／archive，淡底深色、不描边
    private func swipeCard(_ s: CCSession) -> some View {
        CCSwipe(open: Binding(get: { swiped == s.id }, set: { swiped = $0 ? s.id : nil }), content: { card(s) },
                actions: [
                    ("tool-pencil", "改名", { newTitle = s.title; renaming = s; swiped = nil }),
                    ("tool-archive", s.archived == true ? "移出归档" : "归档",
                     { swiped = nil; Task { await CCShiAPI.archive(s.id, s.archived != true); await m.load() } }),
                ],
                onTap: { if swiped != nil { withAnimation(.easeOut(duration: 0.2)) { swiped = nil } } else { onOpen(s.id) } },
                btn: tinted ? 32 : 44)   // 有卡开着时点卡片＝收起
    }

    private func newSession() async {
        if Preview.on { return }
        let f = DateFormatter(); f.dateFormat = "M-d HH:mm"
        if let s = try? await CCShiAPI.create("新会话 " + f.string(from: Date())) { onOpen(s.id) }
    }
}

/// 会话在干活：暖色小点一呼一吸（照网页 .busy）
struct CCBusyDot: View {
    @State private var dim = false
    var body: some View {
        Circle().fill(Color(red: 0xD9/255, green: 0x9A/255, blue: 0x66/255)).frame(width: 7, height: 7)
            .opacity(dim ? 0.35 : 1)
            .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { dim = true } }
    }
}

/// 改名小弹窗（10-28 寻：内容少，用小窗不用白笺）：暗幕＋纸色小卡，摆在上三分之一，键盘起来也挡不住
struct CCRenameSheet: View {
    @Binding var title: String
    var onClose: () -> Void
    var onSave: () -> Void
    @State private var focused = false
    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 48/255, green: 45/255, blue: 39/255).opacity(0.32).ignoresSafeArea()
                .onTapGesture { focused = false; onClose() }
            VStack(spacing: 14) {
                Text("改名").font(Theme.cjk(15, weight: .semibold)).foregroundColor(Theme.text)
                PlainField(text: $title, focused: $focused, placeholder: "会话名", font: Theme.uiSys(15), returnKey: .done, onSubmit: onSave)
                    .frame(height: 20)
                    .padding(.vertical, 10).padding(.horizontal, 12)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                HStack(spacing: 0) {
                    Button { focused = false; onClose() } label: {
                        Text("取消").font(Theme.cjk(14)).foregroundColor(Theme.muted).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }.buttonStyle(.plain)
                    Button { focused = false; onSave() } label: {
                        Text("保存").font(Theme.cjk(14, weight: .medium)).foregroundColor(Theme.accent).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }.buttonStyle(.plain)
                }
            }
            .padding(EdgeInsets(top: 18, leading: 18, bottom: 10, trailing: 18))
            .frame(width: 280)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.top, UIScreen.main.bounds.height * 0.22)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
        .ignoresSafeArea(.keyboard)
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focused = true } }
    }
}

/// 左滑露出一排圆钮（照记忆页 SwipeDelete 的手势：横向拖过一半就开，点卡片收起）
/// 横拖走 UIKit 的 pan（12-26）：SwiftUI 的 DragGesture 挂在滚动区里的卡片上，会把竖滑也吃掉——会话多到一屏放不下时整页滑不动（12-23 寻）。
/// UIKit 这只开头就看方向，竖着的立刻让给滚动；点按也一并由它收（盖在卡片上，SwiftUI 的点按收不到）
struct CCSwipe<Content: View>: View {
    @Binding var open: Bool
    @ViewBuilder var content: () -> Content
    var actions: [(String, String, () -> Void)]
    var onTap: () -> Void = {}
    var btn: CGFloat = 44   // iPad 会话栏一行矮（12-27），圆钮跟着小，别把行撑高
    @State private var drag: CGFloat = 0
    private var w: CGFloat { CGFloat(actions.count) * (btn + 10) + 6 }
    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 10) {
                ForEach(Array(actions.enumerated()), id: \.offset) { _, a in
                    Button(action: a.2) {
                        Image(a.0).renderingMode(.template).resizable().frame(width: btn < 40 ? 15 : 18, height: btn < 40 ? 15 : 18)
                            .foregroundColor(Theme.text)
                            .frame(width: btn, height: btn)
                            .background(Theme.attachBg, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(a.1)
                }
            }
            .padding(.trailing, 2)
            .opacity(open || drag < 0 ? 1 : 0)
            content()
                .overlay(HPanCatcher(onChange: { drag = $0 }, onEnd: { t, fling0 in
                    // 10-30：按松手时的「甩」算，轻轻一甩也停得住；过三分之一就开
                    let at = (open ? -w : 0) + t
                    let fling = (open ? -w : 0) + fling0
                    withAnimation(.easeOut(duration: 0.2)) { open = min(at, fling) < -w / 3 && !(open && fling > -w * 2 / 3); drag = 0 }
                }, onTap: onTap))
                .offset(x: min(0, max(-w - 20, (open ? -w : 0) + drag)))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 只认横拖的 pan＋点按（盖在卡片上）。竖着起手 shouldBegin 就回 false，滚动区照常滚
struct HPanCatcher: UIViewRepresentable {
    var onChange: (CGFloat) -> Void
    var onEnd: (_ translation: CGFloat, _ predicted: CGFloat) -> Void
    var onTap: () -> Void
    func makeUIView(context: Context) -> UIView {
        let v = UIView(); v.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coord.pan(_:)))
        pan.delegate = context.coordinator
        v.addGestureRecognizer(pan)
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coord.tap)))
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.p = self }
    func makeCoordinator() -> Coord { Coord(self) }
    final class Coord: NSObject, UIGestureRecognizerDelegate {
        var p: HPanCatcher
        init(_ p: HPanCatcher) { self.p = p }
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y)
        }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view).x
            switch g.state {
            case .changed: p.onChange(t)
            case .ended: p.onEnd(t, t + g.velocity(in: g.view).x * 0.2)
            case .cancelled, .failed: p.onEnd(t, t)
            default: break
            }
        }
        @objc func tap() { p.onTap() }
    }
}

/// 未读小红圈：照抽屉留言板那枚（20 高、最小 20 宽、一位数正圆）
struct CCBadge: View {
    let n: Int
    var body: some View {
        Text("\(n)").font(Theme.round(12)).foregroundColor(.white)
            .padding(.horizontal, 6).frame(minWidth: 20).frame(height: 20)
            .background(Theme.accent, in: Capsule())
    }
}

// MARK: - 会话页

@MainActor final class CCShiSessionModel: ObservableObject {
    let id: String
    @Published var meta: CCSession? = nil
    @Published var events: [CCEvent] = []
    @Published var live: CCEvent? = nil
    /// 流式那段眼下画到哪（12-26 寻：一截一截跳、不流畅）：照克那边打字机——30 帧/秒往前放，积压越多每帧放越多（约 0.4 秒追平）
    @Published var draftShown = ""
    private var draftTimer: Timer?
    private func syncDraft() {
        let target = live?.draft ?? ""
        if target.isEmpty { if !draftShown.isEmpty { draftShown = "" }; draftTimer?.invalidate(); draftTimer = nil; return }
        if !target.hasPrefix(draftShown) { draftShown = "" }   // 换了一段新的
        guard draftTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self else { t.invalidate(); return }
                let tg = self.live?.draft ?? ""
                if !tg.hasPrefix(self.draftShown) { self.draftShown = "" }
                let n = tg.count, k = self.draftShown.count
                guard k < n else { t.invalidate(); self.draftTimer = nil; if tg.isEmpty { self.draftShown = "" }; return }
                self.draftShown = String(tg.prefix(min(n, k + max(1, Int((Double(n - k) / 12).rounded())))))
            }
        }
        RunLoop.main.add(t, forMode: .common); draftTimer = t
    }
    @Published var liveOffset: Double = 0     // 服务端时钟 − 手机时钟（计时用服务端的起点）
    var liveAt = Date()                       // 最近一次收到干活行更新（转星卡住变红用；不发布，TimelineView 自己每帧读）
    @Published var err = ""
    private(set) var last = 0
    private var streamTask: Task<Void, Never>? = nil
    var onNew: (() -> Void)? = nil
    init(id: String) { self.id = id }

    var running: Bool { meta?.running == true }
    /// 消息流的段（10-30 寻：打字卡）：按事件条数＋末条号缓存——每敲一个字页面都会重算，
    /// 现拼一遍不光费时，还让每段都成了「新的」，整页跟着重画
    private var blockKey: (Int, Int) = (-1, -1)
    private var blockCache: [CCBlock] = []
    private var imageCache: [String] = []
    private var unreadCache: Set<Int> = []
    private var endTextCache: [Int: CCEvent] = [:]
    fileprivate var blocks: [CCBlock] {
        refreshCache()
        return blockCache
    }
    /// 会话里所有的图（她发的＋我递的），按出现先后——看大图时左右翻（11-24 寻）
    var imageNames: [String] {
        refreshCache()
        return imageCache
    }
    /// 插话里还没 read 回执的那几条（seq）
    var unreadInterjects: Set<Int> {
        refreshCache()
        return unreadCache
    }
    /// 还攒着没递的那几句（seq）
    var heldSeqs: Set<Int> {
        refreshCache()
        return heldCache
    }
    private var heldCache: Set<Int> = []
    private func refreshCache() {
        let k = (events.count, events.last?.seq ?? 0)
        guard k != blockKey else { return }
        blockKey = k
        blockCache = CCBlock.build(events)
        imageCache = events.flatMap { e -> [String] in
            if e.kind == "user" { return e.images ?? [] }
            return e.type == "image" ? [e.file].compactMap { $0 } : []
        }
        unreadCache = computeUnread()
        let released = Set(events.flatMap { $0.kind == "released" ? ($0.seqs ?? []) : [] })
        heldCache = Set(events.filter { $0.kind == "user" && $0.held == true && !released.contains($0.seq) }.map(\.seq))
        // 每轮收尾那行（✻ Brewed for…）后面挂复制／分叉（10-30 寻：照 claude.ai，放字后边）：记下这一轮最后一段话
        var map: [Int: CCEvent] = [:], lastText: CCEvent? = nil
        for b in blockCache {
            switch b {
            case .text(let e): lastText = e
            case .end(let e): if let t = lastText { map[e.seq] = t }; lastText = nil
            default: break
            }
        }
        endTextCache = map
    }
    /// 这一轮（收尾行的 seq）最后一段话；没说话的轮次没有
    func turnText(_ endSeq: Int) -> CCEvent? {
        refreshCache()
        return endTextCache[endSeq]
    }
    private func computeUnread() -> Set<Int> {
        // 只看这一轮（最后一次 status=running 之后）发的插话：更早的轮早读过了（10-28 寻：旧插话没回执，全被排到了转星行下面）
        let start = events.last(where: { $0.kind == "status" && $0.state == "running" })?.seq ?? 0
        let read = Set(events.compactMap { $0.kind == "read" ? $0.ref : nil })
        return Set(events.filter { $0.seq > start && $0.kind == "user" && $0.interject == true && !read.contains($0.seq) }.map(\.seq))
    }

    func start() {
        if Preview.on { loadPreview(); return }
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            var fails = 0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let e = try await CCShiAPI.events(self.id, after: self.last)
                    self.meta = e.meta; self.absorb(e.events)
                    self.err = ""; fails = 0   // 接上了就收起「断线」——流一开就是一小时，不能等它结束才清
                    for try await ev in CCShiAPI.stream(self.id, after: self.last) { self.absorb([ev]) }
                    self.err = ""
                } catch {
                    if Task.isCancelled { return }
                    // 手机切后台、换网时流常断一下：头一次先悄悄重连，连着第二次还不通才亮提示（10-30 寻）
                    fails += 1
                    if fails >= 2 { self.err = "断线了，正在重连…" }
                    try? await Task.sleep(nanoseconds: fails == 1 ? 800_000_000 : 3_000_000_000)
                }
            }
        }
    }
    func stopStream() { streamTask?.cancel(); streamTask = nil }

    private func absorb(_ evs: [CCEvent]) {
        var grew = false
        for e in evs {
            if e.kind == "live" {
                var e = e
                // 整段落进正史和清草稿之间，服务端偶尔还送一份旧草稿：是刚落下那段的开头就不画（同网页 12-15）
                if let d = e.draft, !d.isEmpty, let lt = events.last(where: { $0.kind == "text" })?.text, lt.hasPrefix(d),
                   (events.last(where: { $0.kind == "text" })?.seq ?? 0) > (events.last(where: { $0.kind == "user" })?.seq ?? 0) { e.draft = nil }
                live = e; liveAt = Date(); syncDraft()
                if let n = e.now { liveOffset = n - Date().timeIntervalSince1970 }
                if let c = e.ctx { meta?.ctx = c }
                continue
            }
            guard e.seq > last else { continue }
            events.append(e); last = e.seq; grew = true
            if e.kind == "text" { live?.draft = nil; syncDraft() }   // 整段落进来了，流式那份让位
            if e.kind == "status" { meta?.status = e.state; if e.state == "idle" { live = nil; syncDraft() } }
            if e.kind == "compact", let p = e.post { meta?.ctx = p }
            if e.kind == "bg" { meta?.bg = e.tasks ?? [] }
        }
        if grew { onNew?() }
    }

    func send(_ text: String, images: [Data] = [], pastes: [Int] = []) async -> Bool {
        do {
            var names: [String] = []
            for d in images { names.append(try await CCShiAPI.upload(id, jpeg: d)) }
            try await CCShiAPI.send(id, text, images: names, pastes: pastes)
            err = ""; return true
        } catch { err = "没送出去，字留在输入框里"; return false }
    }
    func stop() { Task { await CCShiAPI.stop(id) } }
    func compact() { Task { await CCShiAPI.compact(id) } }
    func setWake(_ on: Bool) { meta?.wake_on_refresh = on; Task { if let s = await CCShiAPI.setWake(id, on) { meta?.wake_on_refresh = s.wake_on_refresh } } }
    func setModel(_ m: String) { Task { if let s = await CCShiAPI.setModel(id, m) { meta?.model = s.model } } }
    func markRead() { if !Preview.on, last > 0 { let s = last; Task { await CCShiAPI.markRead(id, seq: s) } } }

    private func loadPreview() {
        guard let d = Preview.json("preview_ccshi"), let p = try? JSONDecoder().decode(CCShiPreview.self, from: d) else { return }
        meta = p.sessions.first; events = p.events; last = p.events.last?.seq ?? 0
        if Preview.screen == "ccshiheld", let i = events.lastIndex(where: { $0.kind == "user" }) { events[i].held = true }   // 截图班：末句标「等额度」
        if Preview.screen == "ccshipaste" {   // 截图班（12-26）：她发的文件卡＋粘贴卡；流式那段
            let p = "def f(x):\n" + (0..<14).map { "    line \($0)" }.joined(separator: "\n")
            var u = CCEvent(seq: (events.last?.seq ?? 0) + 1, kind: "user")
            u.text = "帮我看看这段哪里错了\n\n" + p + "\n\n[寻放进 ~/Claude/给CC师读/开题报告（批注）.docx 了]"
            u.pastes = [p.unicodeScalars.count]; u.ts = TimeFmt.nowIso()
            events.append(u); last = u.seq
            var lv = CCEvent(seq: 0, kind: "live"); lv.verb = "Pondering"; lv.started = Date().timeIntervalSince1970 - 12
            lv.draft = "先看第 3 行：`return` 缩进对了，但"
            live = lv; meta?.status = "running"
        }
        if Preview.screen == "ccshitools", let t = p.tools { events = t; last = t.last?.seq ?? 0 }
        if Preview.screen.hasPrefix("ccshimd"), let t = p.md {   // ccshimd 底部、ccshimdtop 顶部、ccshimddark 深色底部（截图班用）
            events = t; last = t.last?.seq ?? 0
            if Preview.screen == "ccshimddark" {
                DispatchQueue.main.async {
                    for case let sc as UIWindowScene in UIApplication.shared.connectedScenes { sc.windows.forEach { $0.overrideUserInterfaceStyle = .dark } }
                }
            }
        }
        if Preview.screen == "ccshidocs" {   // 截图班：文件汇总多摆几份
            for (i, x) in [("pdf", "计量第五章讲义.pdf", ""), ("text", "开题报告初稿.md", ""), ("html", "按钮位置对比.html", ""), ("text", "分工.txt", ""), ("pdf", "大数据审计评分细则.pdf", ""), ("html", "文件汇总设计.html", ""), ("file", "分工.docx", "Word 版，存到文件里改")].enumerated() {
                var e = CCEvent(seq: 900 + i, kind: "show"); e.ts = "2026-12-0\(7 + i / 2)T1\(i):2\(i):00+08:00"; e.file = "x"; e.type = x.0; e.name = x.1; e.title = x.2
                events.append(e)
            }
        }
        if Preview.screen == "ccshiask" { events = p.events.filter { $0.seq <= 15 }; last = 15 }   // 选项卡还没答的样子（截图班用）
        if Preview.screen == "ccshirun" {
            meta?.status = "running"
            let now = Date().timeIntervalSince1970
            var lv = CCEvent(seq: 0, kind: "live")
            lv.verb = "Clauding"; lv.started = now - 83; lv.doing = "thinking"; lv.since = now - 12; lv.now = now; lv.out = 5700
            live = lv
        }
    }
}

/// 一轮里连着的东西排成「块」：她的话、我的思考、工具（调用＋结果配对）、正文、递来的文件、一轮收尾
private enum CCBlock: Identifiable {
    case user(CCEvent)
    case thinking(CCEvent)
    case tools([CCToolPair])
    case bgdone(CCEvent)
    case ask(CCEvent, Bool)
    case todo(CCEvent, Bool)
    case text(CCEvent)
    case show(CCEvent)
    case compact(CCEvent, Int?)   // 压缩那轮用了几秒（那轮的收尾行并进分隔线）
    case end(CCEvent)
    case error(CCEvent)
    var id: Int {
        switch self {
        case .user(let e), .thinking(let e), .text(let e), .show(let e), .compact(let e, _), .end(let e), .error(let e): return e.seq
        case .tools(let ps): return ps.first?.call.seq ?? 0
        case .bgdone(let e): return e.seq
        case .ask(let e, _), .todo(let e, _): return e.seq
        }
    }
    static let hidden: Set<String> = ["ToolSearch", "mcp__ccshi__show", "mcp__ccshi__title"]   // title：我给会话起名（11-24），不占一行
    static func build(_ evs: [CCEvent]) -> [CCBlock] {
        let latest = CCVers.latest(evs)
        var out: [CCBlock] = []
        var results: [String: CCEvent] = [:]
        for e in evs where e.kind == "tool_result" { if let i = e.id { results[i] = e } }
        // 子代理的工具（带 parent）收进父 Agent 那条行里；找不到父行的就不画（11-22 寻，照 Claude Code）
        var subs: [String: [CCToolPair]] = [:]
        for e in evs where e.kind == "tool" { if let par = e.parent { subs[par, default: []].append(CCToolPair(call: e, result: e.id.flatMap { results[$0] })) } }
        let lastTodo = evs.last(where: { $0.kind == "tool" && $0.name == "TodoWrite" })?.seq
        let lastUser = evs.last(where: { $0.kind == "user" })?.seq ?? 0
        // 压缩那轮（10-28 寻：三截不好看）：「（压缩上下文）」气泡、压缩行、空收尾行并成一条分隔线，照 Claude Code 的「═══ Conversation compacted ═══」。
        // 没压成（叫停、出错）的那次气泡照留
        var folded = Set<Int>()
        // 气泡里显示成「/compact」（10-30 寻：比「（压缩上下文）」好看）；10-30 前记的是那句中文，两种都认
        let isCompactAsk = { (t: String?) in t == "/compact" || ((t ?? "").hasPrefix("（") && (t ?? "").contains("压缩上下文")) }
        for (i, e) in evs.enumerated() where e.kind == "user" && isCompactAsk(e.text) {
            if evs[(i + 1)...].first(where: { $0.kind == "user" || $0.kind == "compact" })?.kind == "compact" { folded.insert(e.seq) }
        }
        // 读到了的插话排在「读到那一刻」（read 事件的位置），不回发出时的位置（10-30 寻）：她发出后到我读到之间
        // 我说的话、调的命令本来排在它上面，读到时它要是回到发出那格，那几行就一下跳到它下面去了
        var readAt: [Int: Int] = [:]
        for e in evs where e.kind == "read" { if let r = e.ref { readAt[r] = e.seq } }
        var interjects: [Int: CCEvent] = [:]
        for e in evs where e.kind == "user" && e.interject == true && readAt[e.seq] != nil { interjects[e.seq] = e }
        var afterCompact = false
        for e in evs {
            if e.kind != "status" && e.kind != "result" { afterCompact = false }
            switch e.kind {
            case "user":
                if !folded.contains(e.seq) && interjects[e.seq] == nil {
                    var u = e
                    if isCompactAsk(u.text) { u.text = "/compact" }
                    out.append(.user(u))
                }
            case "read": if let r = e.ref, let u = interjects[r] { out.append(.user(u)) }
            case "thinking": out.append(.thinking(e))
            case "tool":
                let n = e.name ?? ""
                if hidden.contains(n) || e.parent != nil { continue }
                if n.hasSuffix("__ask") { out.append(.ask(e, e.seq < lastUser)) }
                else if n == "TodoWrite" { out.append(.todo(e, e.seq == lastTodo)) }
                else {
                    let pair = CCToolPair(call: e, result: e.id.flatMap { results[$0] }, subs: e.id.flatMap { subs[$0] } ?? [])
                    if case .tools(let ps)? = out.last { out[out.count - 1] = .tools(ps + [pair]) } else { out.append(.tools([pair])) }
                }
            case "text": out.append(.text(e))
            case "show": if !CCVers.isOld(e, latest) { out.append(.show(e)) }   // 旧版不画卡，翻版本在预览里（12-17 寻，照 GPT）
            case "compact": out.append(.compact(e, nil)); afterCompact = true
            case "bgdone": out.append(.bgdone(e))
            case "result":
                if afterCompact, (e.out ?? 0) == 0, case .compact(let c, _)? = out.last {
                    out[out.count - 1] = .compact(c, Int(e.secs ?? 0)); afterCompact = false
                } else { out.append(.end(e)) }
            case "error": out.append(.error(e))
            default: break
            }
        }
        return out
    }
}

struct CCShiSessionScreen: View {
    var onBack: () -> Void
    var onOpen: (String) -> Void
    @StateObject private var m: CCShiSessionModel
    @State private var draft = ""
    @State private var focused = false
    @State private var pending: [UIImage] = []
    @State private var stripPick: [(id: String, img: UIImage)] = []   // 「+」面板里勾进来的（asset 号 ↔ 那张图），× 掉就不算勾
    @State private var files: [String] = Preview.screen == "ccshifile" ? ["给CC师读/分工.docx", "给CC师读/数据分析报告要求.pptx"] : []        // 已传进 给CC师读/ 的文件（发的时候附在话末尾告诉我）
    @State private var uploading = 0
    @State private var draggingImg: UIImage? = nil
    @State private var pastes: [String] = []   // 粘进来的大段（12-25 寻）：输入框上那排一张卡，发出去接在她打的字后面
    @State private var plusOpen = Preview.screen.hasPrefix("ccplus")   // 截图班 ccplus／ccplusplussel：「+」面板开着
    @State private var plusAtShow = false   // 键盘起之前面板就开着
    private func tapPlus() {
        focused = false
        withAnimation(.plusPanel) { plusOpen.toggle() }
    }
    @StateObject private var clawd = ClawdModel()
    @State private var holdStarted = false
    @State private var webDoc: CCWebDoc? = nil
    @State private var pin = CCPin()   // 她在不在底部（不触发重绘）
    @State private var far = false     // 离底了：亮回底钮（只在变化时写，10-28）
    @State private var shown = UIDevice.isPad ? 50 : 120     // 消息流只排最近这么多段（非懒列表，10-28）；iPad 的老芯片排不动太多，先 50（11-24 寻：卡）
    @ObservedObject private var rec = VoiceRecorder.shared
    @Environment(\.scenePhase) private var phase
    private var showBack = true    // iPad 分栏里不画返回（11-24）
    private var onSidebar: (() -> Void)? = nil   // iPad：会话栏收起时左上角放「展开」
    private var readWidth: CGFloat = .infinity   // iPad：消息流和输入框居中成一栏，顶栏照旧顶满左右（11-24 寻）
    /// 正开着的会话：前台来的同会话推送不弹（PushRegistrar willPresent，10-30 寻）
    static var openID: String? = nil

    init(id: String, onBack: @escaping () -> Void, onOpen: @escaping (String) -> Void = { _ in }, showBack: Bool = true, onSidebar: (() -> Void)? = nil, readWidth: CGFloat = .infinity) {
        self.onBack = onBack
        self.readWidth = readWidth
        self.showBack = showBack
        self.onSidebar = onSidebar
        self.onOpen = onOpen
        _m = StateObject(wrappedValue: CCShiSessionModel(id: id))
        _draft = State(initialValue: Preview.on ? "" : (UserDefaults.standard.string(forKey: "draft.ccshi.\(id)") ?? ""))   // 没发出去的字按会话留着，退出页面、App 被刷掉都还在（10-28 寻，同克那边）
    }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            KeyboardDock(open: plusOpen) {
            VStack(spacing: 0) {
                PadHeaderEdge { header }.zIndex(2)   // iPad：顶栏顶满会话栏右边，跟着一起滑（11-24 寻）；zIndex：顶栏里的 Clawd 画框超出顶栏，别被消息流盖住
                ZStack(alignment: .bottom) {
                    // 内容宽钉成滚动区的宽（12-26）：某段里撑不开的长行（Bash 命令、长路径）会把整个滚动区连同顶栏、输入框一起撑得比屏宽（12-23 寻截图）
                    GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView {
                            // 非懒（10-28 寻：起键盘偶发整页抬到白屏）：懒列表行高是估的，scrollTo 底会冲过头——克主页 09-05 同一个坑。
                            // 只排最近 shown 段，更早的点一下再往前加，长会话也不卡
                            let blocks = m.blocks
                            VStack(alignment: .leading, spacing: 0) {
                                if blocks.count > shown {
                                    Button { shown += 120 } label: {
                                        Text("更早的 \(blocks.count - shown) 段").font(Theme.round(12.5)).foregroundColor(Theme.muted)
                                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                                    }.buttonStyle(.plain)
                                }
                                // 还没被我读进去的插话排在转星那行下面，读到了（read 事件）才回到消息流里（10-28 寻：看得出我读没读）
                                let unread = m.running && m.live != nil ? m.unreadInterjects : []
                                ForEach(blocks.suffix(shown).filter { !unread.contains($0.id) }) { b in row(b) }
                                if m.running, !m.draftShown.isEmpty {
                                    CCTextRow(event: { var e = CCEvent(seq: -1, kind: "text"); e.text = m.draftShown; return e }(), onRewind: {}, live: true)   // 流式：跟落定那份同一个画法（12-26 寻：先撑开再缩回）   // 流式：正在写的这段（12-26），逐帧放字
                                }
                                if m.running, let lv = m.live {
                                    // 下面压着没读的插话时固定两行高：括号里「running 1 shell command」折两行、「thinking」一行，来回换插话就跟着上下跳（10-30 寻）
                                    CCLiveRow(live: lv, offset: m.liveOffset, liveAt: { m.liveAt }, offline: !m.err.isEmpty)
                                        .frame(minHeight: unread.isEmpty ? nil : ceil(Theme.uiMono(12.5).lineHeight * 2), alignment: .topLeading)
                                        .padding(.top, 6).padding(.bottom, 4)
                                }
                                ForEach(blocks.suffix(shown).filter { unread.contains($0.id) }) { b in row(b) }
                                Color.clear.frame(height: 8).id("bottom")
                            }
                            .padding(.horizontal, 18).padding(.top, 6)
                            .frame(maxWidth: readWidth, alignment: .leading).frame(width: geo.size.width, alignment: readWidth < geo.size.width ? .center : .leading)   // 撑出去的那块只往右出、截在自己那儿，左边不缩进屏外
                            // 同克主页那只观察者（10-28 寻：键盘起收太硬）：染指示条、键盘动画里逐帧钉底；顺带记她在不在底部——只认她亲手滚的
                            .background(ScrollObserver(name: "ccsess") { y, ch, vh in
                                // 往上翻到最上面四分之一就自动往前接 40 段（11-24 寻：别等点「更早的」）；接完把偏移补上新长出来的高，眼前的字不跳
                                if y < max(300, ch * 0.25), m.blocks.count > shown, !pin.loadingOlder, ScrollObserver.view("ccsess")?.isDragging == true || ScrollObserver.view("ccsess")?.isDecelerating == true {
                                    pin.loadingOlder = true
                                    let oldH = ch
                                    shown += 40
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                        if let sv = ScrollObserver.view("ccsess") {
                                            let d = sv.contentSize.height - oldH
                                            if d > 0 { sv.contentOffset.y += d }
                                        }
                                        pin.loadingOlder = false
                                    }
                                }
                                let near = ch - y - vh < 80
                                let sv = ScrollObserver.view("ccsess")
                                if sv?.isTracking == true || sv?.isDragging == true || sv?.isDecelerating == true || near {
                                    pin.atBottom = near
                                    if far == near { far = !near }
                                }
                                // 在底部时内容长高（流式出字、新一段）就顺着滑下去（11-24 寻：在底部消息不往下走）
                                if ch > pin.lastCh + 1, pin.atBottom, !pin.loadingOlder, let sv, !sv.isTracking, !sv.isDragging, !sv.isDecelerating {
                                    let target = max(0, ch - vh) - sv.adjustedContentInset.top
                                    if sv.contentOffset.y < target - 1 {
                                        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) { sv.contentOffset.y = target }
                                    }
                                }
                                pin.lastCh = ch
                            })
                        }
                        .scrollIndicators(.visible)
                        .scrollDismissesKeyboard(.interactively)
                        .onChange(of: m.events.count) { _ in toBottom(proxy) }   // 她往上翻着看就不拽回底（10-28 寻）
                        .onChange(of: m.running) { _ in toBottom(proxy) }
                        .onAppear { pin.atBottom = true; toBottom(proxy) }
                        // 收键盘落定后补一次到底（同克主页 keyboardDidHide；起收途中由 ScrollObserver 逐帧钉底）
                        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                            if pin.atBottom { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                        }
                        .overlay(alignment: .bottom) {   // 回底钮：同克那边（10-28 寻）
                            if far && !rec.recording {
                                Button {
                                    pin.atBottom = true; far = false
                                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
                                } label: {
                                    Image("chev-thin").renderingMode(.template).resizable().frame(width: 20, height: 20)   // 细线（11-24 寻）
                                        .foregroundColor(Theme.jumpArrow)
                                        .frame(width: 38, height: 38)
                                        .background(Theme.jumpBg, in: Circle())
                                        .overlay(Circle().stroke(Theme.jumpRing, lineWidth: 1))
                                        .shadow(color: Color.black.opacity(0.10), radius: 9, y: 6)
                                        .shadow(color: Color.black.opacity(0.14), radius: 4, y: 2)
                                }
                                .padding(.bottom, 10)
                                .transition(.opacity.combined(with: .scale(scale: 0.82)))
                            }
                        }
                    }
                    }
                    // 小 Clawd（11-24 寻：照搬克那页）：iPad 在正文两边留白溜达；手机蹲在顶栏圈圈左边（11-25 寻），我干活时打字、出错警觉
                    if UIDevice.isPad || Preview.screen.hasPrefix("ipad") {
                    GeometryReader { g in
                        Color.clear.onAppear { clawd.lanes = clawdLanes(g.size.width); clawd.layout(area: g.size, areaTop: g.frame(in: .global).minY) }
                            .onChange(of: g.size) { sz in clawd.lanes = clawdLanes(sz.width); clawd.layout(area: sz, areaTop: g.frame(in: .global).minY) }
                    }
                    .allowsHitTesting(false)
                    PadClawdFade { ClawdView(m: clawd) }.zIndex(5)
                    }
                    if rec.recording {
                        VStack(spacing: 0) {
                            LiveCard(rec: rec).padding(.bottom, 8)
                            HoldHints(rec: rec).padding(.bottom, 6)
                        }
                    }
                }
                .coordinateSpace(name: "clawdZone")
                .simultaneousGesture(TapGesture().onEnded { clawd.touched(); if plusOpen { withAnimation(.plusPanel) { plusOpen = false } } })
                if !m.err.isEmpty && !(m.running && m.live != nil) {   // 干活时断线由转星那行变红表示（同 Claude Code），这行只在闲着时出
                    Text(m.err).font(Theme.round(12)).foregroundColor(Theme.knockText).padding(.bottom, 4)
                }
                composer.background { if Preview.on { ProbeAnchor(screen: "ccshimotion") } }.frame(maxWidth: readWidth).frame(maxWidth: .infinity)
            }
            } panel: { attachPanel($0).frame(maxWidth: readWidth).frame(maxWidth: .infinity) }   // 「+」面板在输入卡下面的底座里（12-09）
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in plusAtShow = plusOpen }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in   // 键盘升完（已盖住面板）再收，不带动画；iPad 不收；键盘升到一半点了「+」不收（12-09）
            if plusAtShow && plusOpen && !UIDevice.isPad { plusOpen = false }
        }
        .onChange(of: plusOpen) { _ in ScrollObserver.panelMoved("ccsess") }   // 开合面板：原本在底就跟着钉底（11-28 寻）
        .background { if showBack { EdgeSwipe(onBack: onBack) } }   // iPad 分栏没有返回：左边缘留给拉会话栏
        .overlay(alignment: .topTrailing) {
            if infoOpen {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { withAnimation(.easeOut(duration: 0.15)) { infoOpen = false; modelOpen = false } }
                    PadHeaderEdge(leading: false) {
                    HStack(alignment: .top, spacing: 8) {
                        if modelOpen { modelCard.padding(.top, 70).transition(.opacity) }
                        infoCard
                    }
                    }
                    .padding(.top, 52).padding(.trailing, 14)
                        .transition(.scale(scale: 0.9, anchor: .topTrailing).combined(with: .opacity))
                }
            }
        }
        .ccDocSheet(item: $webDoc)
        .overlay(alignment: .topLeading) {
            if filesOpen {   // 点会话名：标题下弹小卡（12-09 寻选 B）
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { withAnimation(.easeOut(duration: 0.15)) { filesOpen = false } }
                    PadHeaderEdge(trailing: false) {
                        CCFilesPop(docs: { let l = CCVers.latest(m.events); return m.events.filter { $0.kind == "show" && $0.type != "image" && !CCVers.isOld($0, l) }.reversed() }()) { e in
                            Task { if let d = await CCShowCard.doc(m.id, e, vers: CCVers.all(e, in: m.events)) { webDoc = d } }
                        }
                    }
                    .padding(.top, 52).padding(.leading, showBack ? 40 : 56)
                }
                .transition(.scale(scale: 0.94, anchor: .topLeading).combined(with: .opacity))   // 过渡挂在条件里那一层才算数
            }
        }
        .animation(.easeOut(duration: 0.15), value: filesOpen)   // 推进来的页外层清掉了 withAnimation（见 KeyboardDock），开合动画在这里补
        .onAppear {
            if Preview.on && Preview.screen == "ccshimotion" {   // 12-09 截图班录屏：同克那页 plusmotion
                MotionProbe.shared.start()
                let steps: [(Double, String, () -> Void)] = [(6, "focus", { focused = true }), (8.5, "plus", { tapPlus() }), (11, "focus", { focused = true }),
                                                             (13.5, "blur", { focused = false }), (16, "plus", { tapPlus() }), (18.5, "close", { withAnimation(.plusPanel) { plusOpen = false } })]
                for (t, n, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t) { MotionProbe.shared.mark(n); f() } }
            }
            if Preview.on && Preview.screen.hasSuffix("ccql") {   // 截图班（12-26）：系统预览那页（iPad 上打不开 Word，看包法）
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { CCSave.quickLook("预览测试.txt", Data("系统预览测试页\n第二行".utf8)) }
            }
            if Preview.on && Preview.screen == "ccshipaste" { pastes = ["# 摘要\n" + (0..<12).map { "第 \($0) 行" }.joined(separator: "\n")] }
            if Preview.on && Preview.screen == "ccviewer" {   // 截图班：大图页右上的分享钮（12-26）
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    ImageViewer.shared.image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).image { c in
                        UIColor(red: 0.85, green: 0.6, blue: 0.5, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
                    }
                }
            }
            if Preview.on && Preview.screen == "ccshisave" {   // 截图班：预览页右上的存储钮（12-11）
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    webDoc = CCWebDoc(title: "开题报告初稿.md", data: Data(CCMdHTML.page("# 开题报告初稿\n\n这是一份示例。").utf8), mime: "text/html", name: "开题报告初稿.md")
                }
            }
            if Preview.on && ["ccshiinfo", "ccshiinfohit", "ccshiinfowake", "ccshimodel"].contains(Preview.screen) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { infoOpen = true; modelOpen = Preview.screen == "ccshimodel" }
            }
        }
        .onAppear { let model = m; model.onNew = { [weak model] in model?.markRead() }; model.start(); Self.openID = m.id }
        // 别的 App 递来的文件带进输入框（12-04）；会话开着时再转进来的也接着追加（12-06 寻报：一个个转，前面的不见了）
        .onReceive(IncomingFiles.shared.$paths) { p in if !p.isEmpty { DispatchQueue.main.async { files += IncomingFiles.shared.take() } } }
        .onDisappear { m.markRead(); m.stopStream(); if Self.openID == m.id { Self.openID = nil } }
        .onChange(of: phase) { p in if p == .active { m.start() } }
        // 「+」面板开着时点输入框不收面板，点消息区空白才收（11-24 寻）
        .onChange(of: m.running) { r in clawd.busy(r) }
        .onChange(of: m.err) { e in if !e.isEmpty { clawd.alert() } }
        .onChange(of: draft) { d in if !Preview.on { UserDefaults.standard.set(d, forKey: "draft.ccshi.\(m.id)") } }
    }

    /// iPad：正文栏两边的留白各一条道（Clawd 的框 150 宽；原先让 35 进栏，寻 11-25 看到蟹钳伸进正文，收到 10）
    private func clawdLanes(_ W: CGFloat) -> [ClosedRange<CGFloat>] {
        guard UIDevice.isPad, readWidth < W else { return [] }
        let side = (W - readWidth) / 2, slack: CGFloat = 10
        let l = max(8, -slack)...max(8, side - 150 + slack)
        let r = min(W - 158, W - side - slack)...(W - 158)
        return [l, r]
    }

    /// 钉底：懒列表头一回按估算高度定位，滚一次常停在半路（截图 435）——隔几拍再补两次
    private func toBottom(_ proxy: ScrollViewProxy) {
        if Preview.on && ["ccshitop", "ccshimdtop", "ccshimdagent"].contains(Preview.screen) { return }
        let pin = self.pin
        guard pin.atBottom else { return }
        for d in [0.05, 0.3, 0.8] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { if pin.atBottom { proxy.scrollTo("bottom", anchor: .bottom) } } }
    }

    // MARK: 顶栏：返回、会话名、模型；下面一行上下文（居中）＋压缩
    private var modelLabel: String {
        let a = CCFmt.modelShort(m.meta?.model)
        return a.isEmpty ? CCFmt.modelShort(m.meta?.model_actual) : a
    }
    @State private var infoOpen = false
    @State private var filesOpen = Preview.screen == "ccshidocs"   // 点会话名：这个窗口递过的文件（12-09 寻）
    @State private var usage: CCUsage? = nil
    private var ctxMax: Int { max(1, m.meta?.ctx_max ?? 200_000) }
    private var header: some View {
        HStack(spacing: 12) {
            if showBack { Button(action: onBack) { BackChevron() }.buttonStyle(.plain).padding(.leading, -8) }
            if let f = onSidebar { CCSidebarButton(action: f, collapsing: true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(m.meta?.title ?? "CC师").font(Theme.round(14, weight: UIDevice.isPad ? .medium : .regular))   // iPad 加粗一档（11-24 寻）
                    .foregroundColor(Theme.text).lineLimit(1)   // 手机也用深字，同 iPad（11-25 寻）
                    .contentShape(Rectangle()).onTapGesture { withAnimation(.easeOut(duration: 0.15)) { filesOpen.toggle(); infoOpen = false } }   // 点会话名看这个窗口递过的文件（12-09 寻：老翻来翻去找）
                // 门楣按时钟重算（12-03 寻：停在页面里过了刷新点红字不撤）
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    if let h = quotaHit { quotaRow(h, hit: true) }
                    else if let h = heldLine { quotaRow(h) }
                    else if let q = quotaFlash { quotaRow(q) }
                    else if let bg = m.meta?.bg, !bg.isEmpty { bgRow(bg) }   // 后台任务挂在会话名下（10-28 寻：放门楣，别占输入框上头）
                }
            }
            Spacer()
            if !UIDevice.isPad && !Preview.screen.hasPrefix("ipad") { HeaderClawd(m: clawd) }
            Button { withAnimation(.easeOut(duration: 0.15)) { infoOpen.toggle() } } label: { CCRing(used: m.meta?.ctx ?? 0, max: ctxMax) }
                .buttonStyle(.plain).fixedSize()   // 会话名下那行再长也不挤圆环（11-25 寻：到顶时显示不全）
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 6).frame(minHeight: 44)
        .onChange(of: m.events.last(where: { $0.kind == "quota" })?.seq) { _ in flashQuota() }
        .onAppear { if Preview.screen == "ccshiquota" { quotaFlash = "Approaching 5-hour limit · 90% · resets 20:00" } else { flashQuota() } }
        .task {   // 额度条一分钟一拉（12-03 寻：界面里不跟着变）
            while !Preview.on && !Task.isCancelled {
                if let u = await CCShiAPI.usage() { usage = u }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .task { if Preview.on { usage = CCUsage(five_hour: Preview.screen == "ccshiinfohit" ? 1 : 0.36, seven_day: Preview.screen == "ccshiinfohit" ? 0.93 : 0.62, seven_day_resets: Date().timeIntervalSince1970 + 3 * 86400, five_hour_resets: Date().timeIntervalSince1970 + 7800) } }
    }
    /// 点圆环出来的小卡：上下文、压缩、额度（寻 10-27：一行字＋按钮放顶上容易误点，收进圆环里）
    private var infoCard: some View {
        // 照 Claude App「Usage」（11-24 寻定 HTML 稿）：每项一行粗字＋右边数，一根条，下面一行小字；条子颜色同圆环
        let c = m.meta?.ctx ?? 0
        let cf = Double(c) / Double(ctxMax)
        return VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Context").font(Theme.mono(13, weight: .semibold)).foregroundColor(Theme.text)
                    Spacer(minLength: 6)
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { infoOpen = false; modelOpen = false }
                        m.compact()
                    } label: {
                        Text("Compact").font(Theme.mono(12.5, weight: .medium)).foregroundColor(m.running ? Theme.muted : Theme.accent)
                    }.buttonStyle(.plain).disabled(m.running)
                }
                usageBar(cf)
                HStack {
                    Text(CCFmt.kk(c) + " / " + CCFmt.kk(ctxMax)).font(Theme.mono(11)).foregroundColor(Theme.muted)   // 卡上全英文（11-24 寻：别写「万」）
                    Spacer()
                    Text("\(Int((cf * 100).rounded()))%").font(Theme.mono(11)).foregroundColor(Theme.muted)
                }
            }
            if let u = usage, let f = u.five_hour {
                usageSection("Current session", f, sub: Self.resetsIn(u.five_hour_resets))
            }
            if let u = usage, let w = u.seven_day {
                usageSection("Weekly", w, sub: Self.resetsAt(u.seven_day_resets))
            }
            // 到停线时发的话先攒着；开着就在额度回来时递进来叫醒这个会话，关着就跟下一句一起走（12-03 寻）
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Wake on reset").font(Theme.mono(13, weight: .semibold)).foregroundColor(Theme.text)
                    Spacer(minLength: 6)
                    // 文字开关，同 Compact（12-03 寻：滑钮不好看）
                    let on = m.meta?.wake_on_refresh == true || Preview.screen == "ccshiinfowake"
                    Button { m.setWake(!on) } label: {
                        Text(on ? "On" : "Off").font(Theme.mono(12.5, weight: .medium)).foregroundColor(on ? Theme.accent : Theme.muted)
                    }.buttonStyle(.plain)
                }
                Text("Held messages go out at reset").font(Theme.mono(11)).foregroundColor(Theme.muted).lineLimit(1)
            }
            VStack(spacing: 11) {
                Rectangle().fill(Theme.dyn(0x302D27, 0xFFFFFF).opacity(0.07)).frame(height: 1)
                // 在役模型；点开旁边弹小窗选别的
                Button { withAnimation(.easeOut(duration: 0.15)) { modelOpen.toggle() } } label: {
                    HStack(spacing: 6) {
                        Text(modelLabel.isEmpty ? "模型" : modelLabel).font(Theme.mono(12.5)).foregroundColor(Theme.text)
                        Spacer(minLength: 4)
                        Image("chev").renderingMode(.template).resizable().frame(width: 12, height: 12)
                            .rotationEffect(.degrees(modelOpen ? -90 : 90)).foregroundColor(Theme.muted)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
        .frame(width: 262)
        .background(Self.popBg)
        .shadow(color: .black.opacity(0.10), radius: 22, y: 8)
    }
    private func usageBar(_ f: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.dyn(0x302D27, 0xFFFFFF).opacity(0.08))
                Capsule().fill(CCRing.color(f)).frame(width: max(4, g.size.width * min(1, f)))
            }
        }
        .frame(height: 6).padding(.top, 7).padding(.bottom, 5)
    }
    static let quotaWarn = Theme.dyn(0xD9B44A, 0xE3C25E)   // 同条子／圆环的黄（11-25 寻：好看统一）
    static let quotaErr = Theme.dyn(0xC8483B, 0xDB6152)    // 同条子／圆环的红
    /// 一项额度：90% 起百分比黄；到顶右边写「Limit reached」红字，下行照旧几点刷新（11-25 寻：原先下行拼一长串被截断）
    private func usageSection(_ title: String, _ f: Double, sub: String) -> some View {
        let full = f >= 0.995
        let warn = Self.quotaWarn, err = Self.quotaErr
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Theme.mono(13, weight: .semibold)).foregroundColor(Theme.text)
                Spacer(minLength: 6)
                Text(full ? "Limit reached" : "\(Int((f * 100).rounded()))% used").font(Theme.mono(12)).foregroundColor(full ? err : f >= 0.9 ? warn : Theme.muted)
            }
            usageBar(f)
            Text(sub).font(Theme.mono(11)).foregroundColor(Theme.muted).lineLimit(1)
        }
    }
    static func resetsIn(_ r: Double?) -> String {
        guard let r else { return "" }
        let s = Int(r - Date().timeIntervalSince1970)
        if s <= 0 { return "Resets soon" }
        let h = s / 3600, mm = (s % 3600) / 60
        return "Resets in " + (h > 0 ? "\(h) hr \(mm) min" : "\(max(1, mm)) min")
    }
    static func resetsAt(_ r: Double?) -> String {
        guard let r else { return "" }
        let fm = DateFormatter(); fm.locale = Locale(identifier: "en_US"); fm.dateFormat = "EEE HH:mm"
        return "Resets " + fm.string(from: Date(timeIntervalSince1970: r))
    }
    @State private var modelOpen = false
    /// 换模型的小窗（贴在小卡左边）：一行一个，当前那个打勾；换了从下一轮起生效
    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(CCFmt.models.filter { !$0.0.isEmpty }, id: \.0) { mm in
                let on = modelLabel == mm.1
                Button {
                    m.setModel(mm.0)
                    withAnimation(.easeOut(duration: 0.15)) { modelOpen = false }
                } label: {
                    HStack(spacing: 8) {
                        Text(mm.1).font(Theme.mono(12.5)).foregroundColor(Theme.text)
                        Spacer(minLength: 4)
                        if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.accent) }
                    }
                    .padding(.horizontal, 14).frame(height: 38).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .frame(width: 150)
        .background(Self.popBg)
        .shadow(color: .black.opacity(0.10), radius: 22, y: 8)
    }
    private static var popBg: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.regularMaterial)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.bg.opacity(0.6)))
    }

    // MARK: 一块
    @ViewBuilder private func row(_ b: CCBlock) -> some View {
        switch b {
        case .user(let e):
            VStack(alignment: .trailing, spacing: 6) {
                if let imgs = e.images, !imgs.isEmpty {
                    HStack(spacing: 6) { ForEach(imgs, id: \.self) { n in CCFileImage(sid: m.id, name: n, maxW: 120, maxH: 120, all: m.imageNames) } }
                }
                let uf = CCUserFiles.split(e.text ?? "")
                let up = CCPaste.split(uf.text, e.pastes)
                ForEach(uf.files, id: \.self) { p in CCUserFileCard(path: p) { webDoc = $0 } }
                ForEach(Array(up.pastes.enumerated()), id: \.offset) { _, x in CCUserFileCard(path: "", paste: x) { webDoc = $0 } }
                UserRowView(text: (up.text == "（图）" && (e.images?.isEmpty == false || !uf.files.isEmpty)) ? "" : up.text, stamp: TimeFmt.stamp(e.ts), images: [], pick: m.heldSeqs.contains(e.seq) ? "等额度" : (e.interject == true ? "插话" : nil), size: 16)   // 干活时发的话＝插进那一轮
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.vertical, 12)
        case .thinking(let e):
            ThinkView(text: e.text ?? "", label: e.secs.map { "Thought for \(String(format: "%.1f", $0))s" } ?? "Thought").padding(.vertical, 3)
        case .tools(let ps):
            CCToolGroup(pairs: ps).equatable().padding(.vertical, 3)
        case .bgdone(let e):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle().fill(e.status == "completed" ? Theme.dyn(0x7FA36B, 0x8DB57A) : Theme.knockText).frame(width: 7, height: 7)
                Text(e.text?.isEmpty == false ? e.text! : "Background command \"\(e.desc ?? "")\" \(e.status ?? "")")
                    .font(Theme.mono(12)).foregroundColor(Theme.text)
            }
            .padding(.vertical, 5)
        case .ask:
            EmptyView()   // 寻 10-27：问题卡长在输入卡上，流里那行多余；她的回答气泡就是痕迹
        case .todo(let e, let latest):
            CCTodoCard(event: e, open: latest).padding(.vertical, 6)
        case .text(let e):
            CCTextRow(event: e, onRewind: { Task { if let s = await CCShiAPI.rewind(m.id, seq: e.seq) { onOpen(s.id) } } }).equatable()
        case .show(let e):
            CCShowCard(sid: m.id, event: e, onOpen: { webDoc = $0 }, all: m.imageNames, vers: CCVers.all(e, in: m.events)).padding(.vertical, 8)
        case .compact(let e, let secs):
            CCCompactDivider(event: e, secs: secs).padding(.vertical, 14)
        case .end(let e):
            // 照 Claude Code：整行灰，✻ 也灰；✻ 单用系统字（Cascadia 没有这个字形，画成了 *，截图 452）
            HStack(spacing: 4) {
                (Text("✻ ").font(.system(size: 12.5, weight: .semibold)) + Text(String(CCFmt.endLine(e).dropFirst(2))).font(Theme.mono(12)))
                    .foregroundColor(Theme.muted.opacity(0.85))
                if let t = m.turnText(e.seq) {
                    CCEndActions(text: t.text ?? "", onRewind: { Task { if let s = await CCShiAPI.rewind(m.id, seq: t.seq) { onOpen(s.id) } } })
                }
            }
            .padding(.top, 2).padding(.bottom, 10)
        case .error(let e):
            Text(e.text ?? "出错了").font(Theme.round(13)).foregroundColor(Theme.knockText).padding(.vertical, 6)
        }
    }

    // MARK: 输入卡（照搬克那边：同一张卡、投影、长按说话、+ 菜单、↑/■/声波钮）
    private var canSend: Bool { uploading == 0 && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty || !files.isEmpty) }

    private var composer: some View {
        VStack(spacing: 6) {
            if let a = activeAsk {
                CCAskPanel(qs: CCAsk.parse(a), step: $askStep, answers: $askAnswers, multi: $askMulti, onDone: { t in
                    askStep = 0; askAnswers = [:]; askMulti = []
                    Task { _ = await m.send(t) }
                })
            }
            if !pending.isEmpty || !files.isEmpty || uploading > 0 || !pastes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pastes.enumerated()), id: \.offset) { i, x in
                            ZStack(alignment: .topTrailing) {
                                CCFileCard(name: CCPaste.head(x), sub: "粘贴 · \(CCPaste.lines(x)) 行")
                                Button { pastes.remove(at: i) } label: {
                                    Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundColor(.white)
                                        .frame(width: 15, height: 15).background(Color.black.opacity(0.5), in: Circle())
                                        .padding(6).contentShape(Rectangle())
                                }.buttonStyle(.plain).offset(x: 9, y: -9)
                            }
                        }
                        // 文件卡和图一排、一样高（12-04 寻：原来那排小胶囊不好看）
                        ForEach(Array(files.enumerated()), id: \.offset) { i, f in
                            ZStack(alignment: .topTrailing) {
                                CCFileCard(name: (f as NSString).lastPathComponent, size: CCFileCard.sizes[f])
                                Button { files.remove(at: i) } label: {
                                    Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundColor(.white)
                                        .frame(width: 15, height: 15).background(Color.black.opacity(0.5), in: Circle())
                                        .padding(6).contentShape(Rectangle())   // 画小、点的范围照旧
                                }.buttonStyle(.plain).offset(x: 9, y: -9)
                            }
                        }
                        if uploading > 0 { CCFileCard(name: "", uploading: true) }
                        ForEach(Array(pending.enumerated()), id: \.offset) { i, img in
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: img).resizable().scaledToFill().frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .reorderable(img, in: $pending, dragging: $draggingImg)
                                Button { pending.remove(at: i) } label: {
                                    Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundColor(.white)
                                        .frame(width: 15, height: 15).background(Color.black.opacity(0.5), in: Circle())
                                        .padding(6).contentShape(Rectangle())   // 画小、点的范围照旧
                                }.buttonStyle(.plain).offset(x: 9, y: -9)
                            }
                        }
                    }.padding(.horizontal, 2).padding(.top, 4)
                }
                .bounceHorizontalIfNeeded()
            }
            ZStack {
                Composer(text: $draft, focused: $focused, placeholder: activeAsk != nil ? "都不是？直接说…" : (m.running ? "插一句…" : "Chat with CC师…"),
                         onBigPaste: { t in let x = t.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines); if !x.isEmpty { pastes.append(x) } })
                    .opacity(rec.recording ? 0 : 1)
                    .overlay {
                        if !focused && draft.isEmpty {
                            Color.clear.contentShape(Rectangle())
                                .onTapGesture { focused = true }
                                .gesture(LongPressGesture(minimumDuration: 0.2).sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                                    .onChanged { v in
                                        switch v {
                                        case .second(true, let drag):
                                            if !holdStarted { holdStarted = true; startHold() }
                                            let md = Self.holdMode(drag?.translation ?? .zero)
                                            let c = md == .cancel, e = md == .edit
                                            if rec.cancelHint != c || rec.editHint != e {
                                                rec.cancelHint = c; rec.editHint = e
                                                if c || e { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                                            }
                                        default: break
                                        }
                                    }
                                    .onEnded { v in
                                        holdStarted = false
                                        if case .second(true, let drag) = v { endHold(Self.holdMode(drag?.translation ?? .zero)) } else { endHold(.cancel) }
                                    })
                        }
                    }
                if rec.recording { RecordingBar(rec: rec) }
            }
            .padding(.top, 2).padding(.bottom, 4)
            HStack(spacing: 8) {
                Button { tapPlus() } label: {
                    Image("plus").renderingMode(.template).resizable().frame(width: 17, height: 17).foregroundColor(Theme.text)
                        .rotationEffect(.degrees(plusOpen ? 45 : 0))   // 开着时转成 ×，再点收起
                        .frame(width: 36, height: 36).background(Theme.attachBg, in: Circle())
                        .contentShape(PlusHit(typing: focused))
                }
                .buttonStyle(.plain)
                .padding(.leading, -4)
                Spacer()
                Button {
                    if canSend { sendNow() } else if m.running { m.stop() }
                } label: {
                    Group {
                        if canSend {
                            Text("↑").font(Theme.ui(17, weight: .medium)).foregroundColor(.white)
                        } else if m.running {
                            RoundedRectangle(cornerRadius: 3).fill(Theme.text).frame(width: 12, height: 12)
                        } else {
                            Image("wav").renderingMode(.template).resizable().frame(width: 25, height: 25).foregroundColor(Theme.sendIdleFg)
                        }
                    }
                    .frame(width: 36, height: 36)
                    .background(canSend ? Theme.accent : (m.running ? Theme.attachBg : Theme.sendIdle), in: Circle())
                    .animation(.easeInOut(duration: 0.2), value: canSend)
                }
                .buttonStyle(.plain)
            }
        }
        // 有附件时顶上收紧（12-04 寻：上端留太宽）
        .padding(EdgeInsets(top: (pending.isEmpty && files.isEmpty && uploading == 0) ? 18 : 10, leading: 18, bottom: 10, trailing: 14))
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.composer)
            .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
            .shadow(color: Color.black.opacity(0.09), radius: 19, y: 14))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Theme.hairRing, lineWidth: 1.5))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture { if !focused { focused = true } }
        .background(GeometryReader { g in   // 点输入卡里不收键盘（11-24 寻：iPad 上点输入框要粘贴，键盘却收了）
            Color.clear.onAppear { KeyboardDismisser.keep["cccomposer"] = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { r in KeyboardDismisser.keep["cccomposer"] = r }
                .onDisappear { KeyboardDismisser.keep["cccomposer"] = nil }
        })
        .padding(.horizontal, 10).padding(.top, 0).padding(.bottom, 8)
    }

    /// 「+」面板（11-24 寻定学小鲸鱼）：输入卡下面一排最近照片＋拍照／相册／文件
    private func attachPanel(_ active: Bool) -> some View {
        AttachPanel(max: 4 - pending.count, live: false,
                    selected: stripPick.filter { p in pending.contains { $0 === p.img } }.map(\.id),
                    onCamera: {
                        withAnimation(.plusPanel) { plusOpen = false }
                        CameraBridge.shared.present { img in if pending.count < 4 { withAnimation(.plusPanel) { pending.append(img) } } }
                    },
                    onAlbum: {
                        withAnimation(.plusPanel) { plusOpen = false }
                        PhotoPickerBridge.shared.present(max: 4 - pending.count, live: false) { imgs in withAnimation(.plusPanel) { pending.append(contentsOf: imgs.map(\.image).prefix(max(0, 4 - pending.count))) } }
                    },
                    onFile: {   // 任意文件，放进 给CC师读/（寻 10-27：和电脑上那个夹子同一个）
                        withAnimation(.plusPanel) { plusOpen = false }
                        DocPickerBridge.shared.present { urls in
                            for u in urls {
                                guard let d = try? Data(contentsOf: u) else { continue }
                                uploading += 1
                                Task {
                                    if let p = await CCShiAPI.fsUpload(name: u.lastPathComponent, data: d) { files.append(p) }
                                    else { m.err = "\(u.lastPathComponent) 没传上去" }
                                    uploading -= 1
                                }
                            }
                        }
                    },
                    onPick: { id, p in
                        guard pending.count < 4 else { return }
                        withAnimation(.plusPanel) { pending.append(p.image) }; stripPick.removeAll { $0.id == id }; stripPick.append((id, p.image))
                    },
                    onUnpick: { id in
                        if let e = stripPick.first(where: { $0.id == id }) { pending.removeAll { $0 === e.img } }
                        stripPick.removeAll { $0.id == id }
                    }, active: active)
    }

    @State private var bgOpen = false
    @State private var quotaFlash: String? = nil
    /// 额度到 90%（网关插一条 quota 事件）：会话名下那行亮 12 秒黄字再撤（11-24 寻：照 Claude Code，英文）；十分钟前的旧事件不再亮
    /// 到顶（state=hit）：红字一直挂到刷新点（11-24 寻：原处红字 limit reached，不另加中文）
    private var quotaHit: String? {
        if Preview.screen == "ccshiquotahit" { return "5-hour limit reached · resets 20:00" }
        guard let e = m.events.last(where: { $0.kind == "quota" }), e.state == "hit", (e.until ?? 0) > Date().timeIntervalSince1970 else { return nil }
        return e.text
    }
    /// 有攒着的话：会话名下挂黄字「Held · sends after HH:MM」，递出去就撤（12-03）
    private var heldLine: String? {
        if Preview.screen == "ccshiheld" { return "Held · sends after 20:00" }
        guard !m.heldSeqs.isEmpty else { return nil }
        let e = m.events.last(where: { $0.kind == "quota" && ($0.state == "held" || $0.state == "back") })
        return e?.text ?? "Held · sends when limit resets"
    }
    private func flashQuota() {
        guard let e = m.events.last(where: { $0.kind == "quota" }), e.state != "hit", e.state != "held", let t = e.text,
              let at = e.ts.flatMap(TimeFmt.parse), Date().timeIntervalSince(at) < 600 else { return }
        withAnimation(.easeOut(duration: 0.2)) { quotaFlash = t }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { if quotaFlash == t { withAnimation(.easeOut(duration: 0.4)) { quotaFlash = nil } } }
    }
    private func quotaRow(_ t: String, hit: Bool = false) -> some View {
        // 11-25 寻：黄红同条子；不要底色；手机上改短（原句被截成…看不到几点刷新）
        let c = hit ? Self.quotaErr : Self.quotaWarn
        return Text(UIDevice.isPad ? t : Self.shortQuota(t)).font(Theme.mono(10.5)).foregroundColor(c)
            .lineLimit(1).transition(.opacity)
    }
    /// 「Approaching 5-hour limit · 90% · resets 20:00」→「5h 90% · resets 20:00」；「Weekly limit reached · …」→「Week limit · …」
    static func shortQuota(_ t: String) -> String {
        var s = t
        for (a, b) in [("Approaching 5-hour limit ·", "5h"), ("Approaching weekly limit ·", "Week"),
                       ("5-hour limit reached", "5h limit"), ("Weekly limit reached", "Week limit")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        return s
    }
    /// 照 Claude Code「1 shell still running」：后台还有任务在跑；点开看是哪几个
    private func bgRow(_ bg: [CCBgTask]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.easeOut(duration: 0.15)) { bgOpen.toggle() } } label: {
                HStack(spacing: 5) {
                    Circle().fill(Theme.accent).frame(width: 5, height: 5)
                    Text("\(bg.count) \(bg.count == 1 ? "shell" : "shells") still running").font(Theme.mono(10.5)).foregroundColor(Theme.muted)
                    Image("chev").renderingMode(.template).resizable().frame(width: 9, height: 9)
                        .rotationEffect(.degrees(bgOpen ? 180 : 0)).foregroundColor(Theme.muted)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if bgOpen {
                ForEach(bg, id: \.self) { t in
                    Text("· " + (t.desc ?? t.id ?? "")).font(Theme.mono(10.5)).foregroundColor(Theme.muted).lineLimit(1).padding(.leading, 10)
                }
            }
        }
    }

    /// 还没答的那张问题卡：最后一次 ask 之后她还没说过话
    private var activeAsk: CCEvent? {
        guard let a = m.events.last(where: { $0.kind == "tool" && ($0.name ?? "").hasSuffix("__ask") }) else { return nil }
        return m.events.contains(where: { $0.kind == "user" && $0.seq > a.seq }) ? nil : a
    }
    @State private var askStep = 0
    @State private var askAnswers: [Int: String] = [:]
    @State private var askMulti: Set<Int> = []

    private func sendNow() {
        if let a = activeAsk {   // 问题卡开着时打的字＝这一题的「其他」
            let qs = CCAsk.parse(a)
            let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !typed.isEmpty, askStep < qs.count else { return }
            let q = qs[askStep]
            let picked = askMulti.sorted().map { q.options[$0].label }
            askAnswers[askStep] = (q.header.isEmpty ? q.question : q.header) + "：" + (picked + [typed]).joined(separator: "、")
            draft = ""; askMulti = []
            CCAskPanel.advance(qs: qs, step: $askStep, answers: askAnswers, onDone: { t in
                askStep = 0; askAnswers = [:]
                Task { _ = await m.send(t) }
            })
            return
        }
        var t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        var ps = pastes
        if !ps.isEmpty {
            if t.isEmpty { ps[0] = String(ps[0].drop { $0.isWhitespace }) }   // 服务器去整句开头空白，字数要对得上
            t = ([t] + ps).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        if !files.isEmpty {
            t += (t.isEmpty ? "" : "\n\n") + files.map { "[寻放进 ~/Claude/\($0) 了]" }.joined(separator: "\n")
        }
        let imgs = pending.compactMap { Self.jpeg($0) }
        let keepText = draft, keepImgs = pending, keepFiles = files, keepPastes = pastes
        pin.atBottom = true   // 自己发的话要看见
        draft = ""; pending = []; files = []; stripPick = []; pastes = []; focused = false
        if plusOpen { withAnimation(.plusPanel) { plusOpen = false } }   // 发出去就收「+」面板（寻 11-25）
        Task { if !(await m.send(t.isEmpty ? "（图）" : t, images: imgs, pastes: ps.map { $0.unicodeScalars.count })) { draft = keepText; pending = keepImgs; files = keepFiles; pastes = keepPastes } }
    }
    /// 长边 1568 的 jpeg（同克那边：Anthropic 最优尺寸）
    private static func jpeg(_ ui: UIImage) -> Data? {
        let L: CGFloat = 1568
        let s = min(1, L / max(ui.size.width, ui.size.height))
        let size = CGSize(width: (ui.size.width * s).rounded(), height: (ui.size.height * s).rounded())
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in ui.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.85)
    }

    // 语音：同克那边的手势（左滑取消、右滑编辑、松手发）；只要字，录音文件不上传、不写语气
    private func startHold() {
        guard !rec.recording else { return }
        focused = false
        Task {
            if await rec.requestPermission() {
                if !holdStarted { return }
                _ = rec.start()
            }
        }
    }
    enum HoldMode { case send, edit, cancel }
    private static func holdMode(_ t: CGSize) -> HoldMode { (t.width < -60 || t.height < -60) ? .cancel : (t.width > 60 ? .edit : .send) }
    private func endHold(_ mode: HoldMode) {
        guard rec.recording else { return }
        if mode == .cancel { rec.cancel(); UIImpactFeedbackGenerator(style: .light).impactOccurred(); return }
        Task {
            guard let r = await rec.finish() else { return }
            try? FileManager.default.removeItem(at: r.0)
            if mode == .send && !r.2.isEmpty {
                let imgs = pending.compactMap { Self.jpeg($0) }; pending = []; stripPick = []
                if plusOpen { withAnimation(.plusPanel) { plusOpen = false } }
                _ = await m.send(r.2, images: imgs)
            } else {
                draft = r.2; focused = true
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}

/// 会话页「她在不在底部」：类而不是 @State 值——滚动时每帧都在写，不能让它带着整页重算
final class CCPin { var atBottom = true; var loadingOlder = false; var lastCh: CGFloat = 0 }

/// 我的一段正文：圆体；长按复制／从这里重来（新开一个分叉，原会话不动）
struct CCTextRow: View {
    let event: CCEvent
    let onRewind: () -> Void
    var live = false   // 流式那段（12-26 寻：照克那边——写的时候和落定后同一套画法，落定不跳）：不进缓存、富文本按直播段改尾巴
    enum Part { case text(String); case table([String], [[String]]); case code(String, String); case quote(String); case rule }
    /// md 表格单拎出来画成格子（10-28 寻：表格要渲染），其余照旧一份富文本。判表格同 MD.parse：带 | 的行＋下一行是 |---| 分隔
    /// 引用（> 开头的连续行）带左边一道细线、分割线（--- / *** / ___）画成一根细线，也单拎（11-22 寻：标题不像标题、排版不好看）
    static func split(_ t: String) -> [Part] {
        let lines = t.components(separatedBy: "\n")
        func isSep(_ l: String) -> Bool { l.contains("-") && l.contains("|") && l.allSatisfy { " |:-".contains($0) } }
        func isRule(_ l: String) -> Bool {
            let s = l.replacingOccurrences(of: " ", with: "")
            guard s.count >= 3, let f = s.first, "-*_".contains(f) else { return false }
            return s.allSatisfy { $0 == f }
        }
        func quote(_ l: String) -> String? {
            let s = l.drop { $0 == " " }
            guard s.hasPrefix(">") else { return nil }
            var r = String(s.dropFirst()); if r.hasPrefix(" ") { r.removeFirst() }; return r
        }
        func cells(_ l: String) -> [String] {
            var r = l.trimmingCharacters(in: .whitespaces)
            if r.hasPrefix("|") { r.removeFirst() }
            if r.hasSuffix("|") { r.removeLast() }
            return r.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        var out: [Part] = [], buf: [String] = [], i = 0
        func flush() { if !buf.isEmpty { out.append(.text(buf.joined(separator: "\n"))); buf = [] } }
        while i < lines.count {
            // ``` 围栏代码（10-30 寻：原来不认，三个反引号原样印出来）；没收尾的围栏照普通字
            if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```"),
               let end = lines[(i + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }) {
                flush()
                let lang = String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst(3)).trimmingCharacters(in: .whitespaces)   // 围栏上写的语言（代码框顶上那行用，11-24）
                out.append(.code(lines[(i + 1)..<end].joined(separator: "\n"), lang)); i = end + 1; continue
            }
            if lines[i].contains("|"), i + 1 < lines.count, isSep(lines[i + 1]) {
                flush()
                let head = cells(lines[i]); var rows: [[String]] = []; i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { rows.append(cells(lines[i])); i += 1 }
                out.append(.table(head, rows)); continue
            }
            if isRule(lines[i]) { flush(); out.append(.rule); i += 1; continue }
            if quote(lines[i]) != nil {
                flush()
                var q: [String] = []
                while i < lines.count, let s = quote(lines[i]) { q.append(s); i += 1 }
                out.append(.quote(q.joined(separator: "\n"))); continue
            }
            buf.append(lines[i]); i += 1
        }
        flush()
        return out
    }
    var body: some View {
        let t = (event.text ?? "").replacingOccurrences(of: "\n[ \t]*\n+", with: "\n", options: .regularExpression)   // 空行不画成整行空白（截图 429）
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.split(t).enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let s): RichText(attr: CCMD.ns(s, cache: !live), live: live)
                case .table(let h, let r): MDTable(head: h, rows: r, round: true)
                case .code(let c, let l): MDCode(code: c, round: true, lang: l)
                case .quote(let s):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Theme.border).frame(width: 3)
                        RichText(attr: CCMD.ns(s, cache: !live), live: live)   // 字同正文，只留左边那道线（11-24 寻：浅色不好看）
                    }
                    .fixedSize(horizontal: false, vertical: true)
                case .rule: Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)
                }
            }
        }
        .padding(.vertical, 8)   // 长按＝选字复制（RichText 自带，同克那页）；整段复制和分叉挂在这一轮的收尾行后面（CCEndActions）
    }
}

/// CC师 正文的块级 markdown（11-22 寻）：原来整段只走行内（MD.ns），# 标题、- 列表原样印出来。
/// 这里逐行认：#～#### 标题（加大加粗、上面空一点）、- / * 列表（• 悬挂缩进）、1. 列表（原序号、悬挂缩进），前导空格算嵌套；
/// 其余行照旧 16/1.6、段后 8。合成一份富文本，选字照样跨行。
enum CCMD {
    private static let cache: NSCache<NSString, NSAttributedString> = { let c = NSCache<NSString, NSAttributedString>(); c.countLimit = 300; return c }()
    static func ns(_ s: String, color: UIColor = Theme.uiText, cache useCache: Bool = true) -> NSAttributedString {
        if !useCache { return build(s, color: color) }   // 流式半截不进缓存（同克那页 09-25）：一轮几百份半截会把排好的挤掉
        let key = "\(color.hash)|\(s)" as NSString
        if let c = cache.object(forKey: key) { return c }
        let r = build(s, color: color)
        cache.setObject(r, forKey: key)
        return r
    }
    private static func heading(_ l: String) -> (Int, String)? {
        var n = 0; var idx = l.startIndex
        while idx < l.endIndex, l[idx] == "#" { n += 1; idx = l.index(after: idx) }
        guard n >= 1, n <= 6, idx < l.endIndex, l[idx] == " " || l[idx] == "\t" else { return nil }
        let t = String(l[idx...]).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : (min(n, 4), t)
    }
    /// 列表项：(缩进层, 记号, 正文)；记号 nil＝无序
    private static func item(_ l: String) -> (Int, String?, String)? {
        let lead = l.prefix { $0 == " " || $0 == "\t" }
        let depth = min(3, lead.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2)
        let r = l.dropFirst(lead.count)
        func body(_ from: Substring.Index) -> String? {
            guard from < r.endIndex, r[from] == " " || r[from] == "\t" else { return nil }
            return String(r[from...]).trimmingCharacters(in: .whitespaces)
        }
        if let f = r.first, f == "-" || f == "*" || f == "+", let b = body(r.index(after: r.startIndex)) { return (depth, nil, b) }
        if let dot = r.firstIndex(where: { $0 == "." || $0 == ")" }), dot > r.startIndex, r[..<dot].count <= 3,
           r[..<dot].allSatisfy(\.isNumber), let b = body(r.index(after: dot)) { return (depth, String(r[...dot]), b) }
        return nil
    }
    private static func build(_ s: String, color: UIColor) -> NSAttributedString {
        let size: CGFloat = 16
        let out = NSMutableAttributedString()
        let lines = s.components(separatedBy: "\n")
        func restyle(_ ns: NSAttributedString, _ f: (NSMutableParagraphStyle) -> Void) -> NSAttributedString {
            let m = NSMutableAttributedString(attributedString: ns)
            m.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: m.length)) { v, r, _ in
                let p = (v as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                f(p); m.addAttribute(.paragraphStyle, value: p, range: r)
            }
            return m
        }
        // 列表（12-26 寻：编号老出错、接续段挂错地方）：有序项按层自己往下数；比项首缩进的普通行＝上一项接着写的，挂在它正文那一栏
        var counters: [Int: Int] = [:]
        var itemCol: CGFloat? = nil
        for (i, line) in lines.enumerated() {
            let nl = i < lines.count - 1 ? "\n" : ""
            let nextIsItem = i + 1 < lines.count && item(lines[i + 1]) != nil
            let leadN = line.prefix { $0 == " " || $0 == "\t" }.count
            if item(line) == nil, leadN >= 2, let col = itemCol, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                let ns = MD.ns(line.trimmingCharacters(in: .whitespaces) + nl, base: Theme.uiRound(size, casW: 360), bold: Theme.uiRound(size, weight: .semibold),
                               mono: Theme.uiMono(13, casW: 360), color: color, lineHeight: 1.6)
                out.append(restyle(ns) { p in p.firstLineHeadIndent = col; p.headIndent = col; p.paragraphSpacing = nextIsItem ? 3 : 8 })
                continue
            }
            if item(line) == nil { counters = [:]; itemCol = nil }
            if let (lv, t) = heading(line) {
                // # 20 / ## 18.5 / ### 17 / #### 16，一律半粗；上空 12～6，下空 4（照网页 h1–h4 的递减，克制些）
                let hs: CGFloat = [20, 18.5, 17, 16][lv - 1]
                let ns = MD.ns(t + nl, base: Theme.uiRound(hs, weight: .semibold), bold: Theme.uiRound(hs, weight: .bold),
                               mono: Theme.uiMono(hs * 0.82, weight: .semibold, casW: 500), color: color, lineHeight: 1.4)
                out.append(restyle(ns) { p in
                    p.paragraphSpacingBefore = i == 0 ? 0 : [12, 10, 8, 6][lv - 1]
                    p.paragraphSpacing = 4
                })
            } else if let (depth, mark0, t) = item(line) {
                var mark = mark0
                if let m = mark0, let n = Int(m.dropLast()) {
                    counters = counters.filter { $0.key <= depth }
                    let k = counters[depth].map { $0 + 1 } ?? n
                    counters[depth] = k; mark = "\(k)" + String(m.suffix(1))
                } else { counters = counters.filter { $0.key < depth } }
                let indent = CGFloat(depth) * 18
                let markW: CGFloat = mark == nil ? 16 : ((mark?.count ?? 0) > 2 ? 30 : 24)
                itemCol = indent + markW + 2
                let ns = NSMutableAttributedString()
                let lh = size * 1.6
                ns.append(NSAttributedString(string: (mark ?? (depth == 0 ? "•" : "◦")) + "\t",
                                             attributes: [.font: Theme.uiRound(size, casW: 360), .foregroundColor: Theme.uiMuted,
                                                          .baselineOffset: max(0, (lh - Theme.uiRound(size).lineHeight) / 2)]))
                ns.append(MD.ns(t + nl, base: Theme.uiRound(size, casW: 360), bold: Theme.uiRound(size, weight: .semibold),
                                mono: Theme.uiMono(13, casW: 360), color: color, lineHeight: 1.6))
                let p = NSMutableParagraphStyle()
                p.minimumLineHeight = lh; p.maximumLineHeight = lh
                p.firstLineHeadIndent = indent + 2
                p.headIndent = indent + markW + 2
                p.tabStops = [NSTextTab(textAlignment: .left, location: indent + markW + 2)]
                p.defaultTabInterval = 0
                p.paragraphSpacing = nextIsItem ? 3 : 8
                ns.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: ns.length))
                out.append(ns)
            } else {
                out.append(MD.ns(line + nl, base: Theme.uiRound(size, casW: 360), bold: Theme.uiRound(size, weight: .semibold),
                                 mono: Theme.uiMono(13, casW: 360), color: color, lineHeight: 1.6, paraSpacing: 8))
            }
        }
        return out
    }
}

/// 收尾行后面那两枚小图标：复制这一轮最后一段、从这里开分支（10-30 寻：照 claude.ai，缩小、放字后边）
struct CCEndActions: View {
    let text: String
    let onRewind: () -> Void
    @State private var copied = false
    var body: some View {
        HStack(spacing: 0) {
            icon(copied ? "tool-check" : "tool-copy", copied ? "已复制" : "复制") {
                UIPasteboard.general.string = text
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }
            icon("tool-git-branch", "从这里开分支", onRewind)
        }
    }
    private func icon(_ img: String, _ label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(img).renderingMode(.template).resizable().frame(width: 12.5, height: 12.5)
                .foregroundColor(Theme.muted.opacity(0.85))
                .frame(width: 26, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}

// MARK: - 干活中的那一行（照 Claude Code：「✻ Clauding… (1m 23s · ↓5.7k tokens · thinking)」，左顶格）
// ✻ 在 ·✢✳✶✻✽ 之间来回换（同 CC 的转星），动词上一道浅光从左往右扫；括号里跟着在干什么

/// 压缩分隔线：两边细线，中间一行灰字（照 Claude Code 的 ═══ Conversation compacted ═══）
struct CCCompactDivider: View {
    let event: CCEvent
    let secs: Int?
    var body: some View {
        // 双细线＝CLI 里的 ═（寻 10-28：英文好看）
        let line = VStack(spacing: 2) { ForEach(0..<2, id: \.self) { _ in Rectangle().fill(Theme.muted.opacity(0.35)).frame(height: 0.7) } }
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                line
                Text("Conversation compacted").font(Theme.mono(12.5)).foregroundColor(Theme.muted).fixedSize()
                line
            }
            Text(detail).font(Theme.mono(11)).foregroundColor(Theme.muted.opacity(0.75))
        }
        .frame(maxWidth: .infinity)
    }
    private var detail: String {
        var t = CCFmt.k(event.pre ?? 0) + " → " + CCFmt.k(event.post ?? 0)
        if let s = secs, s > 0 { t += " · " + CCFmt.dur(s) }
        if let d = TimeFmt.parse(event.ts ?? "") {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"
            t += " · " + f.string(from: d)
        }
        return t
    }
}

struct CCLiveRow: View {
    let live: CCEvent
    let offset: Double
    var liveAt: () -> Date = { Date() }
    var offline = false
    /// 卡住色（CLI 里读的 error rgb(171,43,63)）：离上次更新超过 10 秒，接下来 10 秒里从橙慢慢混成它；断线直接全红（10-28 寻）
    static let stalled = (r: 171.0, g: 43.0, b: 63.0)
    static func mix(_ k: Double) -> Color {
        Color(red: (215 + (stalled.r - 215) * k) / 255, green: (119 + (stalled.g - 119) * k) / 255, blue: (87 + (stalled.b - 87) * k) / 255)
    }
    // ✳ 后面要带 FE0E（文字样式）：不带的话 iOS 把它画成绿底 emoji ✳️（10-28 寻：绿绿的好突兀）。CLI 里它就是个橙色字
    static let stars = ["·", "✢", "✳\u{FE0E}", "✶", "✻", "✽", "✻", "✶", "✳\u{FE0E}", "✢"]
    /// Claude Code 主题里的两色（CLI 里读的：claude rgb(215,119,87)、claudeShimmer rgb(245,149,117)）
    static let claude = Color(red: 215/255, green: 119/255, blue: 87/255)
    static let shimmer = Color(red: 245/255, green: 149/255, blue: 117/255)
    @State private var chase = TokChase()
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05)) { ctx in
            let t = ctx.date.timeIntervalSince1970
            let now = t + offset
            let el = Int(max(0, now - (live.started ?? now)))
            let thinkFor = Int(max(0, now - (live.since ?? now)))
            let star = Self.stars[Int(t / 0.12) % Self.stars.count]
            let phase = CGFloat((t.truncatingRemainder(dividingBy: 2.0)) / 2.0) * 1.6 - 0.3   // -0.3 → 1.3，两秒扫一趟
            // 只在等模型时算卡住（想、写、或刚发出请求）；跑工具时 doing 是工具名、desc 是命令说明——那是在等工具，不算
            let quiet = ctx.date.timeIntervalSince(liveAt())
            let waitingModel = ["", "thinking", "writing"].contains(live.doing ?? "") && (live.desc ?? "").isEmpty
            let k = offline ? 1.0 : (waitingModel ? min(1, max(0, (quiet - 10) / 10)) : 0)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(star).font(.system(size: 14, weight: .semibold)).foregroundColor(Self.mix(k)).frame(width: 18, alignment: .leading)
                Text((live.verb ?? "Clauding") + "… ").font(Theme.mono(12.5))
                    .foregroundStyle(LinearGradient(stops: [.init(color: Self.mix(k), location: 0),
                                                            .init(color: Self.mix(k), location: max(0, phase - 0.15)),
                                                            .init(color: k > 0 ? Self.mix(k) : Self.shimmer, location: min(1, max(0, phase))),
                                                            .init(color: Self.mix(k), location: min(1, phase + 0.15)),
                                                            .init(color: Self.mix(k), location: 1)],
                                                    startPoint: .leading, endPoint: .trailing))
                Text(offline ? "(reconnecting… · check your network)"
                     : Self.tail(el, chase.step(to: live.out ?? 0, at: t), live.doing, thinkFor,
                               thought: (live.thought_at.map { now - $0 < 3 } ?? false) ? live.thought : nil, desc: live.desc)).font(Theme.mono(12.5))
                    .foregroundColor(offline ? Self.mix(1) : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)   // 括号长了折行，别截成「still think…」（截图 439）
            }
        }
    }
    /// ↓ 后面的数照 CC 追着真数跳（CLI 里那段：每 50ms 走一步，差得少一步一点、差得多一步一大截；11-15 寻）
    final class TokChase {
        var shown: Double = 0
        var at: Double = 0
        func step(to target: Int, at t: Double) -> Int {
            let goal = Double(target)
            if at == 0 || goal < shown - 2000 { shown = goal; at = t; return target }   // 头一帧、换了一轮：直接对上
            var n = Int((t - at) / 0.05)
            if n <= 0 { return Int(shown.rounded()) }
            at += Double(n) * 0.05
            n = min(n, 40)
            for _ in 0..<n {
                let d = goal - shown
                if d == 0 { break }
                let a = abs(d)
                let inc = a < 17 ? 0.75 : (a < 50 ? max(2, a * 0.15) : 12.5)   // CC 按字符算 3／15%／50，这里÷4 换成 token
                shown = d > 0 ? min(shown + inc, goal) : max(shown - inc, goal)
            }
            return Int(shown.rounded())
        }
    }
    /// (1m 23s · ↓5.7k tokens · still thinking)
    /// 括号里：thinking → 想久了 still thinking → 想完亮 3 秒 thought for Xs → 收（照 Claude Code）
    static func tail(_ el: Int, _ out: Int, _ doing: String?, _ thinkFor: Int, thought: Double? = nil, desc: String? = nil) -> String {
        var parts = [CCFmt.dur(el)]
        if out > 0 { parts.append("↓" + CCFmt.k(out)) }
        switch doing ?? "" {
        case "thinking": parts.append(thinkFor >= 8 ? "still thinking" : "thinking")
        case "compacting": parts.append("compacting")
        case "", "writing": if let t = thought { parts.append("thought for " + (t < 10 ? String(format: "%.1fs", t) : "\(Int(t))s")) }
        case "Bash": parts.append("running 1 shell command")     // 照 Claude Code 的说法
        case "Read": parts.append("reading")
        case "Edit", "MultiEdit", "Write", "NotebookEdit": parts.append("editing")
        case "Grep", "Glob": parts.append("searching")
        case "WebFetch", "WebSearch": parts.append("fetching")
        case "TodoWrite": parts.append("planning")
        case let d where d.hasSuffix("__ask"): parts.append("asking you")
        case let d where d.hasSuffix("__show"): parts.append("showing you")
        case let d: parts.append(d)
        }
        return "(" + parts.joined(separator: " · ") + ")"
    }
}

/// 上下文圆环：20 万为满，75% 起变赤陶
struct CCRing: View {
    let used: Int
    var max: Int = 200_000
    var size: CGFloat = 16
    /// 寻 10-27：绿→黄→橙→红表示还剩多少
    static func color(_ f: Double) -> Color {
        f < 0.5 ? Theme.dyn(0x7FA36B, 0x8DB57A) : f < 0.7 ? Theme.dyn(0xD9B44A, 0xE3C25E) : f < 0.85 ? Theme.dyn(0xE0893C, 0xE99A55) : Theme.dyn(0xC8483B, 0xDB6152)
    }
    var body: some View {
        let f = min(1, Double(used) / Double(Swift.max(1, max)))
        let w = size / 3.6
        ZStack {
            Circle().stroke(Theme.userBubble, lineWidth: w)
            Circle().trim(from: 0, to: Swift.max(0.02, f)).stroke(Self.color(f), style: StrokeStyle(lineWidth: w, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .frame(width: Swift.max(size, 30), height: Swift.max(size, 30))
        .contentShape(Rectangle())
    }
}

// MARK: - 工具组（照 Claude Code：读／搜收成一行灰字「Read 1 file, searched for 2 patterns」，点开看每一条；
// 命令、改文件各自摊开，还在跑的那条「● 在干嘛 running…」下一行「⎿ $ 命令」）

struct CCToolPair { let call: CCEvent; let result: CCEvent?; var subs: [CCToolPair] = [] }   // subs：Agent 行底下子代理的每一步

// 打字时整页会重算（10-30 寻：打字卡）：这两种行内容没变就不重画（比 seq 和长度，不比闭包）
extension CCTextRow: Equatable {
    static func == (a: CCTextRow, b: CCTextRow) -> Bool { a.event.seq == b.event.seq && a.event.text == b.event.text }
}
extension CCToolGroup: Equatable {
    static func == (a: CCToolGroup, b: CCToolGroup) -> Bool {
        a.pairs.count == b.pairs.count && zip(a.pairs, b.pairs).allSatisfy { $0.call.seq == $1.call.seq && $0.result?.seq == $1.result?.seq
            && $0.subs.count == $1.subs.count && $0.subs.filter { $0.result != nil }.count == $1.subs.filter { $0.result != nil }.count }
    }
}

struct CCToolGroup: View {
    let pairs: [CCToolPair]
    /// 照 Claude Code（11-15 寻）：连着的读文件／搜索／列目录收成一行「Read 2 files, searched for 1 pattern」，
    /// 跑命令、改文件、别的工具各自摊开（命令露前几行结果，改文件直接画红绿）。CLI 里同一个判断叫 isCollapsible
    private enum Run { case folded([CCToolPair]); case one(CCToolPair) }
    private var runs: [Run] {
        var out: [Run] = []
        for p in pairs {
            if p.result != nil, Self.collapsible(p.call) {
                if case .folded(let ps)? = out.last { out[out.count - 1] = .folded(ps + [p]) } else { out.append(.folded([p])) }
            } else { out.append(.one(p)) }
        }
        return out
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(runs.enumerated()), id: \.offset) { _, r in
                switch r {
                case .folded(let ps): CCFoldedRun(pairs: ps)
                case .one(let p):
                    if CCAgentRow.isAgent(p.call) { CCAgentRow(pair: p) } else { CCToolRow(call: p.call, result: p.result) }
                }
            }
        }
    }
    static func collapsible(_ call: CCEvent) -> Bool {
        switch kind(call.name ?? "") {
        case "read", "search", "list": return true
        case "bash": return bashKind(call) != nil
        default: return false
        }
    }
    /// 只读的 shell 命令（cat／grep／ls 这类，管道每一段都是）也算读或搜，CC 一样收起来
    static func bashKind(_ call: CCEvent) -> String? {
        guard let d = call.input?.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let c = j["command"] as? String, !c.contains(">"), !c.contains("$(") else { return nil }
        let reads: Set<String> = ["cat", "head", "tail", "wc", "file", "stat", "less", "jq", "sort", "uniq", "cut", "tr"]
        let searches: Set<String> = ["grep", "rg", "find", "egrep", "fgrep", "ag"]
        let lists: Set<String> = ["ls", "tree", "du"]
        var k: String?
        let segs = c.components(separatedBy: CharacterSet(charactersIn: "|;&\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for seg in segs {
            let w = String(seg.split(separator: " ").first ?? "")
            if w == "cd" { continue }
            if searches.contains(w) { k = "search" }
            else if lists.contains(w) { if k == nil { k = "list" } }
            else if reads.contains(w) { if k == nil || k == "list" { k = "read" } }
            else { return nil }
        }
        return k
    }
    /// Read 1 file, ran 2 shell commands（按第一次出现的顺序；首字母大写）
    static func summary(_ ps: [CCToolPair]) -> String {
        var order: [String] = []
        var n: [String: Int] = [:]
        for p in ps {
            let k0 = kind(p.call.name ?? "")
            let k = k0 == "bash" ? (bashKind(p.call) ?? k0) : k0
            if n[k] == nil { order.append(k) }
            n[k, default: 0] += 1
        }
        let parts = order.map { k -> String in
            let c = n[k] ?? 0
            switch k {
            case "bash": return "ran \(c) shell command" + (c > 1 ? "s" : "")
            case "read": return "read \(c) file" + (c > 1 ? "s" : "")
            case "edit": return "edited \(c) file" + (c > 1 ? "s" : "")
            case "write": return "wrote \(c) file" + (c > 1 ? "s" : "")
            // 措辞照 Claude Code 自己那段（CLI 里拼「Searched for N patterns, read N files, listed N directories」的函数）
            case "search": return "searched for \(c) pattern" + (c > 1 ? "s" : "")
            case "list": return "listed \(c) director" + (c > 1 ? "ies" : "y")
            case "web": return "fetched \(c) page" + (c > 1 ? "s" : "")
            default: return "used \(k)" + (c > 1 ? " ×\(c)" : "")
            }
        }
        let t = parts.joined(separator: ", ")
        return t.prefix(1).uppercased() + t.dropFirst()
    }
    static func kind(_ name: String) -> String {
        switch name {
        case "Bash": return "bash"
        case "Read": return "read"
        case "Edit", "MultiEdit", "NotebookEdit": return "edit"
        case "Write": return "write"
        case "Grep", "Glob": return "search"
        case "LS": return "list"
        case "WebFetch", "WebSearch": return "web"
        default: return name.replacingOccurrences(of: "mcp__", with: "")
        }
    }
}

// MARK: - 子代理（Agent／Task）：主对话只一行「Agent · 描述」，下面露最近两步＋「+N more tool uses」；跑完换成 Done＋结果摘要。
// 点一下展开全部子步骤（每步照收起那串的样子，再点看传了什么、回来了什么）和完整结果（11-22 寻，照 Claude Code）

struct CCAgentRow: View {
    let pair: CCToolPair
    @State private var open: Bool
    init(pair: CCToolPair) {
        self.pair = pair
        _open = State(initialValue: Preview.on && Preview.screen == "ccshimdagent" && pair.call.id == "a1")   // 截图班：展开那页
    }
    static func isAgent(_ e: CCEvent) -> Bool { e.name == "Agent" || e.name == "Task" }
    private static let green = Theme.dyn(0x7FA36B, 0x8DB57A)
    private static func step(_ p: CCToolPair) -> String {
        guard let s = p.call.input, let d = s.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return p.call.name ?? "?" }
        var b = (j["description"] as? String) ?? ((j["command"] as? String).map { String($0.split(separator: "\n", omittingEmptySubsequences: true).first ?? "") } ?? CCToolRow.brief(j))
        b = b.trimmingCharacters(in: .whitespaces)
        return b.isEmpty ? (p.call.name ?? "?") : "\(p.call.name ?? "?")(\(b))"
    }
    var body: some View {
        let j: [String: Any] = {
            guard let s = pair.call.input, let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
            return o
        }()
        let desc = (j["description"] as? String) ?? ""
        let kind = (j["subagent_type"] as? String).flatMap { ["general-purpose", ""].contains($0) ? nil : $0 }
        let done = pair.result != nil
        let failed = pair.result?.error == true
        let subs = pair.subs
        let out = (pair.result?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let gist = out.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }.prefix(2).joined(separator: " ")
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle().fill(!done ? Theme.muted.opacity(0.6) : (failed ? Theme.knockText : Self.green)).frame(width: 7, height: 7)
                Text((kind ?? "Agent") + (desc.isEmpty ? "" : " · " + desc)).font(Theme.mono(12.5)).foregroundColor(Theme.text).lineLimit(open ? nil : 2)
                if !done { Text("running…").font(Theme.mono(11.5)).foregroundColor(CCLiveRow.claude).fixedSize() }
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("⎿  ").font(Theme.mono(11.5)).foregroundColor(Theme.muted)
                VStack(alignment: .leading, spacing: 3) {
                    if open {
                        ForEach(Array(subs.enumerated()), id: \.offset) { _, p in CCToolRow(call: p.call, result: p.result, compact: true) }
                        if done {
                            Text(out.isEmpty ? "(No output)" : out).font(Theme.mono(11.5))
                                .foregroundColor(failed ? Theme.knockText : Theme.text.opacity(0.75)).textSelection(.enabled)
                                .padding(.top, subs.isEmpty ? 0 : 4)
                        }
                    } else if !done {
                        if subs.isEmpty { Text("Initializing…").font(Theme.mono(11.5)).foregroundColor(Theme.muted) }
                        ForEach(Array(subs.suffix(2).enumerated()), id: \.offset) { _, p in
                            Text(Self.step(p)).font(Theme.mono(11.5)).foregroundColor(Theme.text.opacity(0.75)).lineLimit(1).truncationMode(.tail)
                        }
                        if subs.count > 2 { Text("+\(subs.count - 2) more tool use" + (subs.count - 2 > 1 ? "s" : "")).font(Theme.mono(11.5)).foregroundColor(Theme.muted) }
                    } else {
                        Text(failed ? "Failed" : "Done" + (subs.isEmpty ? "" : " (\(subs.count) tool use" + (subs.count > 1 ? "s" : "") + ")"))
                            .font(Theme.mono(11.5)).foregroundColor(failed ? Theme.knockText : Theme.muted)
                        if !gist.isEmpty {
                            Text(gist).font(Theme.mono(11.5)).foregroundColor(Theme.text.opacity(0.75)).lineLimit(2).truncationMode(.tail)
                        }
                    }
                }
            }
            .padding(.leading, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } }
    }
}

// MARK: - 收起的一串读／搜：一行灰字，点开逐条看

struct CCFoldedRun: View {
    let pairs: [CCToolPair]
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CCToolGroup.summary(pairs))
                .font(Theme.mono(12.5)).foregroundColor(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } }
            if open { ForEach(Array(pairs.enumerated()), id: \.offset) { _, p in CCToolRow(call: p.call, result: p.result, compact: true) } }
        }
    }
}

// MARK: - 工具行。摊开的照 CC 画：「● 标题」下一行「⎿ 说明」，再露前几行结果（命令）或红绿对比（改文件），多的折成「… +N lines」，点一下全开；
// compact＝收起那串里的一条（线图标＋原名小字，点开看传了什么、回来了什么）

struct CCToolRow: View {
    let call: CCEvent
    let result: CCEvent?
    var compact = false
    @State private var open = false
    @State private var outWidth: CGFloat = 0   // 结果那栏的宽：收起时按屏上折出来的行算 3 行（照 CLI 按终端宽折，11-19 寻定）
    private var input: [String: Any] {
        guard let s = call.input, let d = s.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return j
    }
    private static let green = Theme.dyn(0x7FA36B, 0x8DB57A)
    var body: some View {
        if compact { compactBody } else { fullBody }
    }

    // 摊开的那种
    private var fullBody: some View {
        let j = input
        let n = call.name ?? "?"
        let file = ((j["file_path"] as? String) ?? "") as NSString
        let edits: [(String, String)] = {
            if let o = j["old_string"] as? String, let w = j["new_string"] as? String { return [(o, w)] }
            if let es = j["edits"] as? [[String: Any]] { return es.compactMap { e in (e["old_string"] as? String).flatMap { o in (e["new_string"] as? String).map { (o, $0) } } } }
            return []
        }()
        let isWrite = n == "Write" && j["content"] is String
        let title: String = {
            switch n {
            case "Bash": return (j["description"] as? String) ?? "Bash"
            case "Edit", "MultiEdit", "NotebookEdit": return "Update(\(file.lastPathComponent))"
            case "Write": return "Write(\(file.lastPathComponent))"
            default:
                let short = n.hasPrefix("mcp__") ? n.split(separator: "_", omittingEmptySubsequences: true).dropFirst(2).joined(separator: "_") : n
                let b = Self.brief(j)
                return b.isEmpty ? short : "\(short)(\(b))"
            }
        }()
        let failed = result?.error == true
        let diffs = edits.map { CCDiff.lines(old: $0.0, new: $0.1) } + (isWrite ? [CCDiff.lines(old: "", new: (j["content"] as? String) ?? "")] : [])
        let sub: String? = {
            if n == "Bash" { return "$ " + ((j["command"] as? String) ?? "") }
            if result == nil || failed { return nil }
            if isWrite { let c = ((j["content"] as? String) ?? "").components(separatedBy: "\n").count; return "Wrote \(c) line\(c == 1 ? "" : "s") to \(file.lastPathComponent)" }
            if !diffs.isEmpty {
                let all = diffs.flatMap { $0 }
                let add = all.filter { $0.sign == "+" }.count, del = all.filter { $0.sign == "-" }.count
                var parts: [String] = []
                if add > 0 { parts.append("Added \(add) line\(add == 1 ? "" : "s")") }
                if del > 0 { parts.append((parts.isEmpty ? "Removed" : "removed") + " \(del) line\(del == 1 ? "" : "s")") }
                return parts.isEmpty ? "No changes" : parts.joined(separator: ", ")
            }
            return nil
        }()
        let out = (result?.text ?? "").trimmingCharacters(in: .newlines)
        // 权限闸打回来的那一大段是写给 CC师 看的，收起时照 CLI 只留一行原因（11-16 寻：原来是这么长一段）
        let denied = failed ? Self.deniedReason(out) : nil
        let outLines = out.isEmpty ? [] : ((denied != nil && !open) ? [denied!] : out.components(separatedBy: "\n"))
        let showOut = result != nil && (diffs.isEmpty || failed) && !(n == "Write" && !failed)
        let cap = 3
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle().fill(result == nil ? Theme.muted.opacity(0.6) : (failed ? Theme.knockText : Self.green)).frame(width: 7, height: 7)
                Text(title).font(Theme.mono(12.5)).foregroundColor(Theme.text).lineLimit(open ? nil : 2)
                if result == nil { Text("running…").font(Theme.mono(11.5)).foregroundColor(CCLiveRow.claude).fixedSize() }
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                // 「⎿」单占一列，下面的字折行时跟字对齐，不顶回最左（截图 560）
                Text("⎿  ").font(Theme.mono(11.5)).foregroundColor(Theme.muted)
                    .opacity(sub != nil || (showOut && result != nil) || !diffs.isEmpty ? 1 : 0)
                VStack(alignment: .leading, spacing: 3) {
                    if let sub {
                        Text(sub).font(Theme.mono(11.5)).foregroundColor(Theme.muted).lineLimit(open ? nil : 2)
                    }
                    if showOut {
                        let shown = open ? outLines : Array(outLines.prefix(cap))
                        let rows = open ? 0 : Self.screenRows(outLines, width: outWidth)
                        Text(shown.isEmpty ? "(No output)" : shown.joined(separator: "\n"))
                            .font(Theme.mono(11.5)).foregroundColor(shown.isEmpty ? Theme.muted : (failed ? Theme.knockText : Theme.text.opacity(0.75)))
                            .lineLimit(open ? nil : cap)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(GeometryReader { g in Color.clear.onAppear { outWidth = g.size.width }.onChange(of: g.size.width) { outWidth = $0 } })
                        if !open && rows > cap {
                            Text("… +\(rows - cap) lines").font(Theme.mono(11.5)).foregroundColor(Theme.muted)
                        }
                    }
                    if result != nil && !failed {
                        ForEach(Array(diffs.enumerated()), id: \.offset) { _, d in
                            CCDiff(rows: d, limit: open ? nil : (isWrite ? 8 : 14)).padding(.top, 3)
                        }
                    }
                }
            }
            .padding(.leading, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { open.toggle() }
    }

    // 收起那串里的一条
    private var compactBody: some View {
        let j = input
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(Self.icon(call.name)).renderingMode(.template).resizable().frame(width: 14, height: 14)
                Text(call.name ?? "?").font(Theme.mono(12.5))
                Text(Self.brief(j)).font(Theme.mono(12)).lineLimit(1).truncationMode(.tail)
                if result?.error == true { Text(Self.deniedReason(result?.text ?? "") != nil ? "被拦下" : "失败").font(Theme.round(12)).foregroundColor(Theme.knockText) }
            }
            .foregroundColor(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { open.toggle() }
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    Text(call.name == "Bash" ? "$ " + ((j["command"] as? String) ?? "") : (call.input ?? "")).font(Theme.mono(11.5)).foregroundColor(Theme.text).textSelection(.enabled)
                    if let r = result?.text, !r.isEmpty {
                        Rectangle().fill(Theme.border).frame(height: 1)
                        Text(r).font(Theme.mono(11.5)).foregroundColor(Theme.muted).textSelection(.enabled)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
    /// 「Permission … denied by the Claude Code auto mode classifier. Reason: [X]. …」→「Denied by auto mode · X」；别的报错给 nil
    static func deniedReason(_ t: String) -> String? {
        guard t.hasPrefix("Permission for this action was denied") || t.hasPrefix("Permission to use") else { return nil }
        var why = ""
        if let r = t.range(of: "Reason: ") {
            let rest = t[r.upperBound...]
            why = String(rest.prefix { $0 != "\n" }.split(separator: ". ", maxSplits: 1).first ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]. "))
        }
        return why.isEmpty ? "Denied" : "Denied by auto mode · \(why)"
    }
    static func icon(_ n: String?) -> String {
        switch n ?? "" {
        case "Read": return "tool-book-open"
        case "Edit", "MultiEdit", "Write": return "tool-pencil"
        case "Grep", "Glob": return "search"
        case "WebFetch", "WebSearch": return "tool-globe"
        default: return "wrench"
        }
    }
    /// 工具名后面跟一截要点：Bash 的说明/命令、Read/Edit 的文件名、Grep 的关键词
    /// 这些行在这么宽的栏里折出几行（宽还没量到就按原行数）；只量前 200 行，再多的一行算一行
    static func screenRows(_ lines: [String], width: CGFloat) -> Int {
        guard width > 20 else { return lines.count }
        let font = Theme.uiMono(11.5)
        var n = max(0, lines.count - 200)
        for l in lines.prefix(200) {
            if l.isEmpty { n += 1; continue }
            let h = (l as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil).height
            n += max(1, Int((h / font.lineHeight).rounded()))
        }
        return n
    }

    static func brief(_ j: [String: Any]) -> String {
        if let c = j["description"] as? String { return c }
        if let p = j["file_path"] as? String { return (p as NSString).lastPathComponent }
        if let c = j["command"] as? String { return c }
        if let p = j["pattern"] as? String { return p }
        if let q = j["query"] as? String { return q }
        if let u = j["url"] as? String { return u }
        return ""
    }
}

/// 红绿对比：删掉的行淡红底「-」，加上的行淡绿底「+」；两段共有的头尾只留三行灰色上下文；limit 之外折成「… +N lines」
struct CCDiff: View {
    struct Line: Identifiable { let id: Int; let sign: String; let text: String }
    let rows: [Line]
    var limit: Int? = nil
    init(old: String, new: String) { rows = Self.lines(old: old, new: new) }
    init(rows: [Line], limit: Int? = nil) { self.rows = rows; self.limit = limit }
    static func lines(old: String, new: String) -> [Line] {
        let a = old.isEmpty ? [String]() : old.components(separatedBy: "\n")
        let b = new.components(separatedBy: "\n")
        var head = 0
        while head < min(a.count, b.count) && a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < min(a.count, b.count) - head && a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        var out: [Line] = []
        func add(_ s: String, _ t: String) { out.append(Line(id: out.count, sign: s, text: t)) }
        for l in a[max(0, head - 3)..<head] { add(" ", l) }
        for l in a[head..<(a.count - tail)] { add("-", l) }
        for l in b[head..<(b.count - tail)] { add("+", l) }
        for l in a[(a.count - tail)..<min(a.count, a.count - tail + 3)] { add(" ", l) }
        return out
    }
    var body: some View {
        let shown = limit.map { Array(rows.prefix($0)) } ?? rows
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { l in
                HStack(alignment: .top, spacing: 6) {
                    Text(l.sign).frame(width: 10, alignment: .leading)
                    Text(l.text.isEmpty ? " " : l.text).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(Theme.mono(11.5))
                .foregroundColor(l.sign == " " ? Theme.muted : Theme.text)
                .padding(.vertical, 1).padding(.horizontal, 4)
                .background(l.sign == "-" ? Theme.dyn(0xF6DEDA, 0x4A2E2A) : (l.sign == "+" ? Theme.dyn(0xDDEEDD, 0x2B4030) : Color.clear))
            }
            if shown.count < rows.count {
                Text("… +\(rows.count - shown.count) lines").font(Theme.mono(11.5)).foregroundColor(Theme.muted).padding(.top, 2)
            }
        }
        .textSelection(.enabled)
    }
}

// MARK: - 任务清单（TodoWrite）：最新那张展开，旧的折成一行

struct CCTodoCard: View {
    let event: CCEvent
    @State private var open: Bool
    init(event: CCEvent, open: Bool) { self.event = event; _open = State(initialValue: open) }
    private struct Todo { let content: String; let status: String }
    private var todos: [Todo] {
        guard let s = event.input, let d = s.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let arr = j["todos"] as? [[String: Any]] else { return [] }
        return arr.map { t in
            let st = t["status"] as? String ?? "pending"
            let txt = (st == "in_progress" ? t["activeForm"] as? String : nil) ?? (t["content"] as? String ?? "")
            return Todo(content: txt, status: st)
        }
    }
    var body: some View {
        let ts = todos
        let done = ts.filter { $0.status == "completed" }.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image("tool-bookmark").renderingMode(.template).resizable().frame(width: 14, height: 14)
                Text("任务清单 \(done)/\(ts.count)").font(Theme.mono(12.5))
            }
            .foregroundColor(Theme.muted)
            .contentShape(Rectangle())
            .onTapGesture { open.toggle() }
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(ts.enumerated()), id: \.offset) { _, t in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: t.status == "completed" ? "checkmark.circle.fill" : (t.status == "in_progress" ? "circle.dotted" : "circle"))
                                .font(.system(size: 13)).foregroundColor(t.status == "pending" ? Theme.muted : Theme.accent)
                            Text(t.content).font(Theme.round(14))
                                .foregroundColor(t.status == "completed" ? Theme.muted : Theme.text)
                                .strikethrough(t.status == "completed", color: Theme.muted)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}

// MARK: - 问题卡（我用 mcp__ccshi__ask 问她）：照克那边的选项卡，从输入卡上方长出来、和输入框同一张卡
// 一次一题：标题胶囊＋问句＋「1/2」；选项一行一个，序号坐在她气泡底色的小圆上；单选点一下就答、跳下一题；
// 多选打勾、右下箭头（原「好了」）；「其他」＝直接在下面输入框里打字发出。答完整张卡收起，流里只留一行「问过你：…」。

enum CCAsk {
    struct Opt { let label: String; let desc: String }
    struct Q { let header: String; let question: String; let options: [Opt]; let multi: Bool }
    static func parse(_ e: CCEvent) -> [Q] {
        guard let s = e.input, let d = s.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let arr = j["questions"] as? [[String: Any]] else { return [] }
        return arr.map { q in
            Q(header: q["header"] as? String ?? "", question: q["question"] as? String ?? "",
              options: (q["options"] as? [[String: Any]] ?? []).map { Opt(label: $0["label"] as? String ?? "", desc: $0["description"] as? String ?? "") },
              multi: q["multiSelect"] as? Bool ?? false)
        }
    }
}

struct CCAskPanel: View {
    let qs: [CCAsk.Q]
    @Binding var step: Int
    @Binding var answers: [Int: String]
    @Binding var multi: Set<Int>
    let onDone: (String) -> Void
    var body: some View {
        if step < qs.count {
            let q = qs[step]
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(q.question).font(Font(Theme.uiUser(16))).foregroundColor(Theme.text).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if qs.count > 1 {
                        HStack(spacing: 2) {
                            Button { if step > 0 { step -= 1; multi = [] } } label: { pagerArrow(90).opacity(step > 0 ? 1 : 0.3) }.buttonStyle(.plain)
                            Text("\(step + 1)/\(qs.count)").font(Theme.mono(12)).foregroundColor(Theme.muted)
                            Button { if step + 1 < qs.count { step += 1; multi = [] } } label: { pagerArrow(-90).opacity(step + 1 < qs.count ? 1 : 0.3) }.buttonStyle(.plain)
                        }
                        .padding(.trailing, 2)
                    }
                }
                .padding(.bottom, 4)
                ForEach(Array(q.options.enumerated()), id: \.offset) { i, o in
                    let on = multi.contains(i) || (!q.multi && answers[step] == (q.header.isEmpty ? q.question : q.header) + "：" + o.label)
                    HStack(alignment: .center, spacing: 12) {
                        Group {
                            if on {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                                    .frame(width: 26, height: 26).background(Theme.accent, in: Circle())
                            } else {
                                Text(Replies.mark(i)).font(Theme.mono(12.5, weight: .medium)).foregroundColor(Theme.text)
                                    .frame(width: 26, height: 26).background(Theme.userBubble, in: Circle())
                            }
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(o.label).font(Font(Theme.uiUser(16))).foregroundColor(Theme.text).fixedSize(horizontal: false, vertical: true)
                            if !o.desc.isEmpty {   // 细述一律全展开（10-30 寻：两行装不下的看不全）
                                Text(o.desc).font(Theme.round(12)).foregroundColor(Theme.muted).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !q.multi {
                            Image("chev").renderingMode(.template).resizable().frame(width: 13, height: 13).rotationEffect(.degrees(-90))
                                .foregroundColor(Theme.muted.opacity(0.7))
                        }
                    }
                    .padding(.horizontal, 2).padding(.vertical, 7)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if q.multi { if multi.contains(i) { multi.remove(i) } else { multi.insert(i) } }
                        else { answer(q, [o.label]) }
                    }
                }
                if q.multi {
                    HStack {
                        Spacer()
                        Button { answer(q, multi.sorted().map { q.options[$0].label }) } label: {
                            Image("arrow-right").renderingMode(.template).resizable().frame(width: 20, height: 20)   // 「好了」换 Lucide 箭头（10-30 寻）
                                .foregroundColor(multi.isEmpty ? Theme.muted : Theme.accent).padding(6).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(multi.isEmpty)
                    }
                }
            }
            .padding(.top, -4).padding(.bottom, 4)
        }
    }
    private func pagerArrow(_ deg: Double) -> some View {
        Image("chev").renderingMode(.template).resizable().frame(width: 13, height: 13).rotationEffect(.degrees(deg))
            .foregroundColor(Theme.muted).frame(width: 24, height: 24).contentShape(Rectangle())
    }
    /// 答一题：记下 → 跳到下一道没答的；都答了就一起发出去
    func answer(_ q: CCAsk.Q, _ picked: [String]) {
        answers[step] = (q.header.isEmpty ? q.question : q.header) + "：" + picked.joined(separator: "、")
        multi = []
        Self.advance(qs: qs, step: $step, answers: answers, onDone: onDone)
    }
    static func advance(qs: [CCAsk.Q], step: Binding<Int>, answers: [Int: String], onDone: (String) -> Void) {
        if let next = (0..<qs.count).first(where: { answers[$0] == nil && $0 > step.wrappedValue }) ?? (0..<qs.count).first(where: { answers[$0] == nil }) {
            step.wrappedValue = next
        } else {
            onDone((0..<qs.count).compactMap { answers[$0] }.joined(separator: "\n"))
        }
    }
}

// MARK: - 我递来的文件：图片就地画（点开看大图）；HTML/PDF/文本一张卡，点开整页预览

struct CCFileImage: View {
    let sid: String
    let name: String
    var maxW: CGFloat = 260
    var maxH: CGFloat = 320
    var all: [String] = []     // 这个会话里所有的图（按出现先后）：点开能左右翻（11-24 寻）
    @State private var img: UIImage? = nil
    var body: some View {
        Group {
            if let img {
                // 按图的长宽比算出框（11-24 寻：宽图上下留一大片空——scaledToFit＋maxHeight 会把框撑到 maxH）
                let ar = img.size.height > 0 ? img.size.width / img.size.height : 1
                let w = min(maxW, maxH * ar)
                Image(uiImage: img).resizable().scaledToFit().frame(width: w, height: w / ar)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onTapGesture {
                        if all.count > 1, let i = all.firstIndex(of: name) { ImageViewer.shared.cc = .init(sid: sid, names: all, index: i) }
                        else { ImageViewer.shared.image = img }
                    }
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.userBubble).frame(width: min(maxW, 120), height: min(maxH, 90))
            }
        }
        .task { if img == nil, let d = await CCShiAPI.file(sid, name) { img = UIImage(data: d) } }
    }
}

/// 大图里的一页：按需取（CCShiAPI.file 自带缓存），没到先垫淡底
struct CCFullImage: View {
    let sid: String
    let name: String
    @State private var img: UIImage? = nil
    var body: some View {
        Group {
            if let img { Image(uiImage: img).resizable().scaledToFit() }
            else { ProgressView().tint(.white) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: name) { if img == nil, let d = await CCShiAPI.file(sid, name) { img = UIImage(data: d) } }
    }
}

/// name/raw：存下来用的原名与原字节（md 预览的是排好版的 HTML，存的还是 md；12-11 寻）
struct CCWebDoc: Identifiable { let id = UUID(); let title: String; let data: Data; let mime: String; var name = ""; var raw: Data? = nil
    var sid = ""; var vers: [CCEvent] = []; var verIdx = 0   // 同一份文件的各版（旧→新）、正看第几版
}

/// 同一份文件改了再递（12-17 寻，照 GPT）：认原路径 src，更早没记的按文件名
enum CCVers {
    static func key(_ e: CCEvent) -> String { e.src ?? e.name ?? e.file ?? "" }
    /// 每份文件最新那次的 file 名
    static func latest(_ evs: [CCEvent]) -> [String: String] {
        var m: [String: String] = [:]
        for e in evs where e.kind == "show" && e.type != "image" { if let f = e.file { m[key(e)] = f } }
        return m
    }
    static func isOld(_ e: CCEvent, _ latest: [String: String]) -> Bool { e.type != "image" && e.file != nil && latest[key(e)] != e.file }
    static func all(_ e: CCEvent, in evs: [CCEvent]) -> [CCEvent] { evs.filter { $0.kind == "show" && $0.type != "image" && key($0) == key(e) } }
}

/// 存文件：写进临时目录（用原名）→ 系统分享单（存储到「文件」、隔空投送、微信…）；看不了的格式用系统预览（右上自带分享）（12-11 寻）
enum CCSave {
    static func url(_ name: String, _ data: Data) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ccshi-send/" + UUID().uuidString, isDirectory: true)
        let safe = name.replacingOccurrences(of: "/", with: "_")
        let u = dir.appendingPathComponent(safe.isEmpty ? "文件" : safe)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); try data.write(to: u) } catch { return nil }
        return u
    }
    @MainActor static func share(_ name: String, _ data: Data) {
        guard let u = url(name, data), let top = PhotoPickerBridge.topVC() else { return }
        let vc = UIActivityViewController(activityItems: [u], applicationActivities: nil)
        if let pop = vc.popoverPresentationController {   // iPad 要个锚
            pop.sourceView = top.view; pop.sourceRect = CGRect(x: top.view.bounds.maxX - 60, y: 50, width: 1, height: 1)
        }
        top.present(vc, animated: true)
    }
    @MainActor static func quickLook(_ name: String, _ data: Data) {
        guard let u = url(name, data), let top = PhotoPickerBridge.topVC() else { return }
        let ql = QLPreviewController(); let src = QLSource(u); ql.dataSource = src
        QLSource.current = src   // dataSource 是弱引用，留一份到下次打开
        let host = QLHost(ql, name: name, data: data)
        host.modalPresentationStyle = .fullScreen
        top.present(host, animated: true)
    }
    /// 系统预览套一层：叉和分享是我们自己的圆钮，钉在上面（12-25 寻：裸弹 QLPreviewController，点一下内容工具栏藏起来、叉就再也点不回来）
    final class QLHost: UIViewController, UIGestureRecognizerDelegate {
        let ql: QLPreviewController; let name: String; let data: Data
        private var chrome: [UIView] = []
        private var shown = true
        init(_ ql: QLPreviewController, name: String, data: Data) { self.ql = ql; self.name = name; self.data = data; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = UIColor(Theme.bg)
            addChild(ql)
            ql.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(ql.view)
            ql.didMove(toParent: self)
            let close = UIButton(type: .system), share = UIButton(type: .system)
            GlassButton.style(close, symbol: "xmark", size: 17, weight: .regular, fill: nil, fg: Theme.uiText)
            GlassButton.style(share, symbol: "square.and.arrow.up", size: 17, weight: .regular, fill: nil, fg: Theme.uiText)
            close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
            share.addAction(UIAction { [weak self] _ in self?.shareTap(share) }, for: .touchUpInside)
            for b in [close, share] { b.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(b) }
            chrome = [close, share]
            // 常规手感（12-26 寻）：点一下内容两只钮淡出、再点一下回来；跟系统预览自己的手势同时认，不抢它的翻页／缩放
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggle))
            tap.delegate = self; tap.cancelsTouchesInView = false
            view.addGestureRecognizer(tap)
            let g = view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                ql.view.topAnchor.constraint(equalTo: close.bottomAnchor, constant: 6),   // 内容从钮下面起，别被叉盖住（iPad 截图 12-26）
                ql.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                ql.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                ql.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                close.topAnchor.constraint(equalTo: g.topAnchor, constant: 6),
                close.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
                share.centerYAnchor.constraint(equalTo: close.centerYAnchor),
                share.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            ] + [close, share].flatMap { [$0.widthAnchor.constraint(equalToConstant: 42), $0.heightAnchor.constraint(equalToConstant: 42)] })
        }
        @objc private func toggle(_ g: UITapGestureRecognizer) {
            if chrome.contains(where: { $0.frame.insetBy(dx: -10, dy: -10).contains(g.location(in: view)) }) { return }   // 点在钮上不算
            shown.toggle()
            UIView.animate(withDuration: 0.2) { self.chrome.forEach { $0.alpha = self.shown ? 1 : 0 } }
            chrome.forEach { $0.isUserInteractionEnabled = shown }
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
        private func shareTap(_ b: UIButton) {
            guard let u = CCSave.url(name, data) else { return }
            let vc = UIActivityViewController(activityItems: [u], applicationActivities: nil)
            if let pop = vc.popoverPresentationController { pop.sourceView = b; pop.sourceRect = b.bounds }   // iPad 要个锚
            present(vc, animated: true)
        }
    }
    final class QLSource: NSObject, QLPreviewControllerDataSource {
        @MainActor static var current: QLSource?
        let u: URL
        init(_ u: URL) { self.u = u }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { u as NSURL }
    }
}

/// 文件白卡的大小（递来的、她发的同一套）。寻 10-27：别占满屏宽；11-24：再宽一点点；
/// 12-27：手机上切掉四分之一、上下略收、字小一号（窄了胖墩墩，收太扁字又显大）；iPad 照原来大小（窄了显得小）
enum CCFileCardSize {
    static let pad = UIDevice.isPad || Preview.screen.hasPrefix("ipad")
    static var width: CGFloat { pad ? min(UIScreen.main.bounds.width * 0.66, 280) : min(UIScreen.main.bounds.width * 0.5, 210) }
    static let padH: CGFloat = pad ? 14 : 13
    static let padV: CGFloat = pad ? 14 : 12   // 9 太扁、字显大（寻 12-27 晚）；字一起小一号
    static let radius: CGFloat = pad ? 16 : 14
    static let name: CGFloat = pad ? 14.5 : 13.5
    static let icon: CGFloat = pad ? 18 : 16
}

struct CCShowCard: View {
    let sid: String
    let event: CCEvent
    let onOpen: (CCWebDoc) -> Void
    var all: [String] = []
    var vers: [CCEvent] = []   // 这份文件的各版（只一版就空着）
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if event.type == "image", let f = event.file {
                CCFileImage(sid: sid, name: f, all: all).frame(maxWidth: .infinity)   // 递来的图居中（11-24 寻）
            } else {
                Button { Task { await open() } } label: {
                    HStack(spacing: 10) {
                        Image("tool-scroll").renderingMode(.template).resizable().frame(width: CCFileCardSize.icon, height: CCFileCardSize.icon).foregroundColor(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.name ?? "文件").font(Theme.round(CCFileCardSize.name, weight: .medium)).foregroundColor(Theme.text).lineLimit(1)
                            Text(Self.tag(event)).font(Theme.mono(11.5)).foregroundColor(Theme.muted)   // 只留格式（12-11 寻：「· 点开预览」冗余）
                        }
                        Spacer()
                    }
                    .padding(.horizontal, CCFileCardSize.padH).padding(.vertical, CCFileCardSize.padV)
                    .frame(width: CCFileCardSize.width)
                    .background(RoundedRectangle(cornerRadius: CCFileCardSize.radius, style: .continuous).fill(Theme.card)   // 寻 10-27：白卡＋一圈晕影（同输入卡那种软投影），不描边
                        .shadow(color: Color.black.opacity(0.05), radius: 3, y: 1)
                        .shadow(color: Color.black.opacity(0.08), radius: 12, y: 6))
                }.buttonStyle(.plain)
            }
            if let t = event.title, !t.isEmpty {
                let img = event.type == "image"   // 图下的说明跟着图居中（11-24 寻）
                Text(t).font(Theme.round(12.5)).foregroundColor(Theme.muted)
                    .multilineTextAlignment(img ? .center : .leading)
                    .frame(maxWidth: img ? .infinity : nil)
            }
        }
    }
    @MainActor private func open() async {
        if let d = await Self.doc(sid, event, vers: vers) { onOpen(d) }
    }
    /// 卡上的格式字：看不了的那类（type=file）报扩展名，DOCX、XLSX…
    static func tag(_ e: CCEvent) -> String {
        guard e.type == "file" else { return (e.type ?? "").uppercased() }
        let x = ((e.name ?? "") as NSString).pathExtension.uppercased()
        return x.isEmpty ? "FILE" : x
    }
    /// 取一份递来的文件、配好怎么看（聊天里的卡和文件汇总共用）；type=file（docx/xlsx/zip…）直接交给系统预览、不回 doc
    @MainActor static func doc(_ sid: String, _ event: CCEvent, vers: [CCEvent] = []) async -> CCWebDoc? {
        guard let f = event.file, let d = await CCShiAPI.file(sid, f) else { return nil }
        let name = event.name ?? f
        if event.type == "file" { CCSave.quickLook(name, d); return nil }
        let title = (event.title?.isEmpty == false ? event.title : event.name) ?? ""
        let vi = vers.firstIndex { $0.file == f } ?? 0
        // md 照文件页那样排版看（10-28 寻：递过来的 md 是裸字）；服务端把 .md/.txt 都记成 text，按文件名分
        if (event.name ?? "").lowercased().hasSuffix(".md"), let s = String(data: d, encoding: .utf8) {
            return CCWebDoc(title: title, data: Data(CCMdHTML.page(s).utf8), mime: "text/html", name: name, raw: d, sid: sid, vers: vers, verIdx: vi)
        }
        let mime = event.type == "html" ? "text/html" : (event.type == "pdf" ? "application/pdf" : "text/plain")
        return CCWebDoc(title: title, data: d, mime: mime, name: name, raw: d, sid: sid, vers: vers, verIdx: vi)
    }
}

/// 点会话名弹出的小卡：这个窗口递过的网页／PDF／文档，新的在前（12-09 寻选 B；图在大图里左右翻就够，不列）
/// 12-09 二版（寻选 A「紧凑一行」）：不透明白卡（毛玻璃透字显脏）、行高 36、格式只留赤陶小字且居中、按天分组（今天／月-日小标题，不画分隔线——寻嫌细线冷漠），右边只放钟点
/// 卡有高度上限、里面直接翻（右上角有总数，寻 12-09：不用渐隐）
struct CCFilesPop: View {
    let docs: [CCEvent]
    let onOpen: (CCEvent) -> Void
    private let rowH: CGFloat = 36, dayH: CGFloat = 22, maxH: CGFloat = 260
    var body: some View {
        let days = Self.group(docs)
        let shownH = visibleHeight(days)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Files").font(Theme.mono(13, weight: .semibold)).foregroundColor(Theme.text)
                Spacer(minLength: 6)
                if !docs.isEmpty { Text("\(docs.count)").font(Theme.mono(12)).foregroundColor(Theme.muted) }
            }
            if docs.isEmpty {
                Text("还没递过文件").font(Theme.round(13)).foregroundColor(Theme.muted).padding(.vertical, 6)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(days, id: \.label) { d in
                            Text(d.label).font(Theme.mono(10.5)).foregroundColor(Theme.muted)
                                .frame(height: dayH, alignment: .bottomLeading)
                            ForEach(d.items, id: \.seq) { e in row(e) }
                        }
                    }
                }
                .frame(height: shownH)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 8, trailing: 14))
        .frame(width: 272)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.13), radius: 15, y: 7)
    }
    /// 卡高截在最后一整行文件下面（寻 12-09：别把日期单挂在最底下、也不露半行），最高 maxH
    private func visibleHeight(_ days: [(label: String, items: [CCEvent])]) -> CGFloat {
        var h: CGFloat = 0, best: CGFloat = 0
        for d in days {
            h += dayH
            for _ in d.items {
                h += rowH
                if h <= maxH { best = h } else { return max(best, dayH + rowH) }
            }
        }
        return best
    }
    private func row(_ e: CCEvent) -> some View {
        Button { onOpen(e) } label: {
            HStack(spacing: 10) {
                Text(Self.kind(e)).font(Theme.mono(10, weight: .semibold)).foregroundColor(Theme.accent)
                    .frame(width: 36, alignment: .center)
                Text(Self.stem(e.name)).font(Theme.round(14.5)).foregroundColor(Theme.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(Self.hm(e.ts)).font(Theme.mono(11)).foregroundColor(Theme.muted)
            }
            .frame(height: rowH).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    /// 按天分组（docs 已是新的在前）：今天写「今天」，别的天写月-日
    static func group(_ docs: [CCEvent]) -> [(label: String, items: [CCEvent])] {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "Asia/Taipei")
        let today = f.string(from: Date())
        var out: [(label: String, items: [CCEvent])] = []
        for e in docs {
            let day = String((e.ts ?? "").prefix(10))
            let label = day == today ? "今天" : (day.count == 10 ? String(day.suffix(5)) : "更早")
            if out.last?.label == label { out[out.count - 1].items.append(e) } else { out.append((label, [e])) }
        }
        return out
    }
    static func hm(_ ts: String?) -> String {
        guard let t = ts, t.count >= 16 else { return "" }
        return String(t[t.index(t.startIndex, offsetBy: 11)..<t.index(t.startIndex, offsetBy: 16)])
    }
    /// 类型小标签用英文（寻：好看）；服务端把 md/txt 都记成 text，按后缀分
    static func kind(_ e: CCEvent) -> String {
        let ext = ((e.name ?? "") as NSString).pathExtension.lowercased()
        switch e.type ?? "" {
        case "html": return "HTML"
        case "pdf": return "PDF"
        default: return ext == "md" ? "MD" : (ext.isEmpty ? "TXT" : ext.uppercased())
        }
    }
    static func stem(_ name: String?) -> String {
        let n = name ?? "文件"; let st = (n as NSString).deletingPathExtension
        return st.isEmpty ? n : st
    }
}

extension View {
    /// 递来的文件：iPhone 照旧下拉卡片；iPad 上卡片只占中间一小块，改成铺满整屏（寻 11-26），右上「完成」关
    @ViewBuilder func ccDocSheet(item: Binding<CCWebDoc?>) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            self.fullScreenCover(item: item) { d in CCWebSheet(doc: d) }
        } else {
            self.sheet(item: item) { d in CCWebSheet(doc: d) }
        }
    }
}

struct CCWebSheet: View {
    @State private var doc: CCWebDoc
    init(doc: CCWebDoc) { _doc = State(initialValue: doc) }
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(doc.title).font(Theme.round(14)).foregroundColor(Theme.muted).lineLimit(1)
                Spacer()
                if doc.vers.count > 1 {   // 翻前几版（12-17 寻，照 GPT）
                    HStack(spacing: 0) {
                        verBtn(-1, "chev", 90)
                        Text("\(doc.verIdx + 1)/\(doc.vers.count)").font(Theme.mono(12)).foregroundColor(Theme.muted)
                        verBtn(1, "chev", -90)
                    }.padding(.trailing, 4)
                }
                if !doc.name.isEmpty {   // 存进「文件」／转电脑（12-11 寻）
                    Button { CCSave.share(doc.name, doc.raw ?? doc.data) } label: {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .medium)).foregroundColor(Theme.accent)
                            .frame(width: 36, height: 36).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.trailing, 6)
                }
                Button("完成") { dismiss() }.font(Theme.round(15)).foregroundColor(Theme.accent)
            }
            .padding(.horizontal, 18).frame(height: 50)
            CCWeb(doc: doc).id(doc.id)
        }
        .background(Theme.bg.ignoresSafeArea())
    }
    private func verBtn(_ d: Int, _ img: String, _ deg: Double) -> some View {
        let j = doc.verIdx + d, ok = doc.vers.indices.contains(j)
        return Button {
            guard ok else { return }
            let v = doc.vers, sid = doc.sid
            Task { if let n = await CCShowCard.doc(sid, v[j], vers: v) { doc = n } }
        } label: {
            Image(img).renderingMode(.template).resizable().frame(width: 13, height: 13).rotationEffect(.degrees(deg))
                .foregroundColor(Theme.muted.opacity(ok ? 1 : 0.3)).frame(width: 30, height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!ok)
    }
}

/// HTML 原样跑（不带网关口令；页面里的外链照常能开）；PDF/文本交给 WKWebView 自己画
struct CCWeb: UIViewRepresentable {
    let doc: CCWebDoc
    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView()
        w.isOpaque = false
        w.backgroundColor = .clear
        w.load(doc.data, mimeType: doc.mime, characterEncodingName: "utf-8", baseURL: URL(string: "about:blank")!)
        // 滚动条染赤陶，同别处（寻 11-15）。WKWebView 自己占着 scrollView 的 delegate，只能盯 contentOffset 补染；
        // 表格、代码块横滑那根是网页里另起的原生滚动视图（WKChildScrollView），找出来一样盯上
        let c = context.coordinator
        c.watch(w.scrollView, root: w.scrollView)
        for t in [0.6, 1.5] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak w] in if let w { c.hookInner(w.scrollView) } } }
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {}
    func makeCoordinator() -> Coord { Coord() }
    final class Coord {
        var obs: [ObjectIdentifier: NSKeyValueObservation] = [:]
        var lastHook = Date.distantPast
        func watch(_ sv: UIScrollView, root: UIScrollView?) {
            guard obs[ObjectIdentifier(sv)] == nil else { return }
            obs[ObjectIdentifier(sv)] = sv.observe(\.contentOffset) { [weak self] sv, _ in
                ScrollObserver.Coordinator.tintIndicator(sv)
                if let self, let root, sv === root, Date().timeIntervalSince(self.lastHook) > 0.5 { self.lastHook = Date(); self.hookInner(root) }   // 往下翻到新的表格时补挂（半秒最多翻一遍）
            }
        }
        func hookInner(_ v: UIView) {
            for s in v.subviews {
                if let sv = s as? UIScrollView { watch(sv, root: nil) }
                hookInner(s)
            }
        }
    }
}

// MARK: - 文件页（寻 10-27：看我的记忆、项目文档；「给CC师读」「临时给寻」一来一回）

struct CCFsItem: Decodable, Identifiable { var name: String; var dir: Bool; var size: Int?; var mtime: String?; var id: String { name } }
struct CCFsList: Decodable { var path: String; var items: [CCFsItem] }

extension CCShiAPI {
    static func fsList(_ path: String) async -> CCFsList? {
        if Preview.on {
            return path.isEmpty ? CCFsList(path: "", items: ["记忆", "项目", "给CC师读", "临时给寻"].map { CCFsItem(name: $0, dir: true) })
                : CCFsList(path: path, items: [CCFsItem(name: "工程日志", dir: true), CCFsItem(name: "项目总纲.md", dir: false, size: 30210, mtime: "2026-10-27T20:10:00+08:00"),
                                               CCFsItem(name: "项目维护手册.md", dir: false, size: 24876, mtime: "2026-10-27T20:10:00+08:00")])
        }
        let q = path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? ""
        return try? await get("fs/list?path=" + q)
    }
    static func fsFile(_ path: String) async -> Data? {
        guard let token = Keychain.token else { return nil }
        let q = path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? ""
        var r = URLRequest(url: url("fs/file?path=" + q))
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else { return nil }
        return d
    }
    /// 传文件给我：原样落进 给CC师读/，回「给CC师读/名字」
    static func fsUpload(name: String, data: Data) async -> String? {
        guard let token = Keychain.token else { return nil }
        var r = URLRequest(url: url("fs/upload"))
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        r.setValue(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file", forHTTPHeaderField: "X-Filename")
        r.httpBody = data
        r.timeoutInterval = 120
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        let p = j["path"] as? String
        if let p { await MainActor.run { CCFileCard.sizes[p] = data.count } }
        return p
    }
}

struct CCFilesScreen: View {
    let path: String
    var onBack: () -> Void
    var onOpenDir: (String) -> Void
    @State private var list: CCFsList? = nil
    @State private var doc: CCWebDoc? = nil
    @State private var err = ""
    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button(action: onBack) { BackChevron() }.buttonStyle(.plain).padding(.leading, -8)
                    Text(path.isEmpty ? "文件" : path).font(Theme.round(14)).foregroundColor(Theme.muted).lineLimit(1).truncationMode(.head)
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8).frame(minHeight: 52)
                OrangeScroll(name: "ccfs") {
                    VStack(spacing: 0) {
                        if !err.isEmpty { Text(err).font(Theme.round(13)).foregroundColor(Theme.knockText).padding(.vertical, 20) }
                        ForEach(list?.items ?? []) { it in
                            Button { tap(it) } label: {
                                HStack(spacing: 12) {
                                    Image(it.dir ? "tool-archive" : (it.name.hasSuffix(".md") ? "tool-scroll" : "tool-notebook"))
                                        .renderingMode(.template).resizable().frame(width: 16, height: 16).foregroundColor(it.dir ? Theme.accent : Theme.muted)
                                    Text(it.name).font(Theme.cjk(15)).foregroundColor(Theme.text).lineLimit(1)
                                    Spacer()
                                    if !it.dir { Text(TimeFmt.stamp(it.mtime)).font(Theme.round(11.5)).foregroundColor(Theme.muted) }
                                }
                                .padding(.vertical, 15).padding(.horizontal, 6)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Rectangle().fill(Theme.dyn(0x302D27, 0xFFFFFF).opacity(0.07)).frame(height: 1)
                        }
                    }
                    .padding(.horizontal, 18).padding(.bottom, 28)
                }
            }
        }
        .background(EdgeSwipe(onBack: onBack))
        .ccDocSheet(item: $doc)
        .task {
            list = await CCShiAPI.fsList(path)
            if list == nil { err = "打不开这个夹子" }
        }
    }
    private func tap(_ it: CCFsItem) {
        let p = path.isEmpty ? it.name : path + "/" + it.name
        if it.dir { onOpenDir(p); return }
        Task {
            guard let d = await CCShiAPI.fsFile(p) else { err = "看不了 \(it.name)"; return }
            if let w = Self.doc(it.name, d) { doc = w }
        }
    }
    /// 项目里的一份文件 → 预览页；docx/xlsx 这类看不了的直接交给系统预览、回 nil
    @MainActor static func doc(_ name: String, _ d: Data) -> CCWebDoc? {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "md", let s = String(data: d, encoding: .utf8) {
            return CCWebDoc(title: name, data: Data(CCMdHTML.page(s).utf8), mime: "text/html", name: name, raw: d)
        }
        let mime = ["html": "text/html", "htm": "text/html", "pdf": "application/pdf", "png": "image/png", "jpg": "image/jpeg",
                    "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "svg": "image/svg+xml"][ext]
        if mime == nil && String(data: d, encoding: .utf8) == nil { CCSave.quickLook(name, d); return nil }   // docx/xlsx 这类交给系统预览
        return CCWebDoc(title: name, data: d, mime: mime ?? "text/plain", name: name, raw: d)
    }
}

/// 她发的文件（12-20 寻）：话末尾「[寻放进 ~/Claude/给CC师读/x 了]」照旧发给我看，气泡里换成同 CCShowCard 的白卡，点开预览
enum CCUserFiles {
    static func split(_ t: String) -> (text: String, files: [String]) {
        var files: [String] = [], keep: [String] = []
        for l in t.components(separatedBy: "\n") {
            let s = l.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("[寻放进 ~/Claude/"), s.hasSuffix(" 了]") {
                files.append(String(s.dropFirst("[寻放进 ~/Claude/".count).dropLast(" 了]".count)))
            } else { keep.append(l) }
        }
        return files.isEmpty ? (t, []) : (keep.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), files)
    }
}
/// 粘贴的大段：她打的字在前，粘的几段按字数从末尾剥下来
enum CCPaste {
    static func split(_ t: String, _ lens: [Int]?) -> (text: String, pastes: [String]) {
        guard let lens, !lens.isEmpty else { return (t, []) }
        // 字数按码点（同服务器 Python len、网页 [...s].length），emoji 不会错位
        var rest = Array(t.unicodeScalars), out: [String] = []
        func str(_ a: ArraySlice<Unicode.Scalar>) -> String { var v = String.UnicodeScalarView(); v.append(contentsOf: a); return String(v) }
        for n in lens.reversed() {
            guard n <= rest.count else { return (t, []) }
            out.insert(str(rest[(rest.count - n)...]), at: 0)
            rest.removeLast(n)
            if rest.count >= 2, rest[rest.count - 1] == "\n", rest[rest.count - 2] == "\n" { rest.removeLast(2) }
        }
        return (str(rest[...]).trimmingCharacters(in: .whitespacesAndNewlines), out)
    }
    static func lines(_ x: String) -> Int { x.components(separatedBy: "\n").count }
    static func head(_ x: String) -> String {
        let l = x.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?.trimmingCharacters(in: .whitespaces) ?? ""
        return l.count > 24 ? String(l.prefix(24)) + "…" : l
    }
}
struct CCUserFileCard: View {
    let path: String
    var paste: String? = nil
    let onOpen: (CCWebDoc) -> Void
    @State private var busy = false
    var body: some View {
        let name = paste.map(CCPaste.head) ?? (path as NSString).lastPathComponent, ext = (name as NSString).pathExtension.uppercased()
        Button {
            if let x = paste { onOpen(CCWebDoc(title: "粘贴 · \(CCPaste.lines(x)) 行", data: Data(x.utf8), mime: "text/plain", name: "粘贴.txt", raw: Data(x.utf8))); return }
            guard !busy else { return }
            busy = true
            Task { if let d = await CCShiAPI.fsFile(path), let w = CCFilesScreen.doc(name, d) { onOpen(w) }; busy = false }
        } label: {
            HStack(spacing: 10) {
                Image("tool-scroll").renderingMode(.template).resizable().frame(width: CCFileCardSize.icon, height: CCFileCardSize.icon).foregroundColor(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(Theme.round(CCFileCardSize.name, weight: .medium)).foregroundColor(Theme.text).lineLimit(1)
                    Text(paste.map { "粘贴 · \(CCPaste.lines($0)) 行" } ?? (ext.isEmpty ? "FILE" : ext)).font(Theme.mono(11.5)).foregroundColor(Theme.muted)
                }
                Spacer()
            }
            .padding(.horizontal, CCFileCardSize.padH).padding(.vertical, CCFileCardSize.padV)
            .frame(width: CCFileCardSize.width)   // 同 CCShowCard
            .background(RoundedRectangle(cornerRadius: CCFileCardSize.radius, style: .continuous).fill(Theme.card)
                .shadow(color: Color.black.opacity(0.05), radius: 3, y: 1)
                .shadow(color: Color.black.opacity(0.08), radius: 12, y: 6))
            .opacity(busy ? 0.6 : 1)
        }.buttonStyle(.plain)
    }
}

/// md 在手机上排版看：最小 md→HTML（标题/列表/引用/代码/表格/粗体/行内代码），淡底同 App 配色；够读就行，不求全
enum CCMdHTML {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    static func inline(_ s: String) -> String {
        var t = esc(s)
        t = t.replacingOccurrences(of: "`([^`]+)`", with: "<code>$1</code>", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\*\\*([^*]+)\\*\\*", with: "<b>$1</b>", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[\\[([^\\]]+)\\]\\]", with: "<span class=l>$1</span>", options: .regularExpression)
        return t
    }
    static func page(_ md: String) -> String {
        var out: [String] = []
        var inCode = false, inList = false, inTable = false
        func close() {
            if inList { out.append("</ul>"); inList = false }
            if inTable { out.append("</table>"); inTable = false }
        }
        for raw in md.components(separatedBy: "\n") {
            let line = raw.replacingOccurrences(of: "\r", with: "")
            if line.hasPrefix("```") { close(); out.append(inCode ? "</pre>" : "<pre>"); inCode.toggle(); continue }
            if inCode { out.append(esc(line)); continue }
            let tr = line.trimmingCharacters(in: .whitespaces)
            if tr.hasPrefix("|") {
                if tr.replacingOccurrences(of: "[|:\\- ]", with: "", options: .regularExpression).isEmpty { continue }
                if !inTable { close(); out.append("<table>"); inTable = true }
                let cells = tr.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                out.append("<tr>" + cells.map { "<td>" + inline($0.trimmingCharacters(in: .whitespaces)) + "</td>" }.joined() + "</tr>")
                continue
            }
            if let r = tr.range(of: "^(#{1,4}) ", options: .regularExpression) {
                close(); let n = tr[r].count - 1
                out.append("<h\(n)>" + inline(String(tr[r.upperBound...])) + "</h\(n)>"); continue
            }
            if let r = tr.range(of: "^([-*]|\\d+\\.) ", options: .regularExpression) {
                if !inList { if inTable { out.append("</table>"); inTable = false }; out.append("<ul>"); inList = true }
                let indent = line.prefix(while: { $0 == " " }).count
                out.append("<li style='margin-left:\(indent * 8)px'>" + inline(String(tr[r.upperBound...])) + "</li>"); continue
            }
            close()
            if tr.hasPrefix(">") { out.append("<blockquote>" + inline(String(tr.drop(while: { $0 == ">" || $0 == " " }))) + "</blockquote>"); continue }
            if tr == "---" { out.append("<hr>"); continue }
            if tr.isEmpty { continue }
            out.append("<p>" + inline(tr) + "</p>")
        }
        close()
        let css = """
        body{font:15px/1.65 -apple-system,'PingFang SC';color:#302D27;background:#F9F9F7;padding:4px 18px 40px;word-wrap:break-word}
        @media(prefers-color-scheme:dark){body{color:#E8E2D6;background:#20201F}code,pre,td{background:#2A2A27!important}}
        h1,h2,h3,h4{line-height:1.35;margin:1.2em 0 .5em} h1{font-size:21px} h2{font-size:18px} h3{font-size:16px}
        code{font:12.5px ui-monospace,Menlo;background:#F2EDE3;padding:1px 4px;border-radius:4px}
        pre{font:12px/1.5 ui-monospace,Menlo;background:#F2EDE3;padding:10px;border-radius:10px;overflow-x:auto;white-space:pre}
        blockquote{margin:.6em 0;padding-left:12px;border-left:2px solid #C96442;color:#9B9183}
        table{border-collapse:collapse;font-size:13px;display:block;overflow-x:auto} table,pre{scrollbar-color:rgba(217,119,87,.4) transparent} td{border:1px solid #E4DDCF;padding:5px 8px;vertical-align:top}
        ul{padding-left:18px} li{margin:.25em 0} .l{color:#C96442} hr{border:0;border-top:1px solid #E4DDCF}
        """
        return "<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'><style>\(css)</style>" + out.joined(separator: "\n")
    }
}

/// 从「文件」App 挑任意文件（PDF、表格、文档……）
@MainActor final class DocPickerBridge: NSObject, UIDocumentPickerDelegate {
    static let shared = DocPickerBridge()
    private var done: (([URL]) -> Void)? = nil
    func present(done: @escaping ([URL]) -> Void) {
        guard let top = PhotoPickerBridge.topVC() else { return }
        let p = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        p.allowsMultipleSelection = true
        p.delegate = self
        p.view.tintColor = Theme.uiScrollTint
        self.done = done
        top.present(p, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done?(urls); done = nil }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done = nil }
}

/// 输入框上方的文件卡（12-04 寻照小鲸鱼）：左边文档图标，右边名字一行＋「DOCX 2.8MB」，上下压紧；
/// 白卡不带投影、陶土线条图标、不套灰块（寻 12-04：两层灰怪、带投影又突兀）
struct CCFileCard: View {
    let name: String
    var size: Int? = nil
    var uploading = false
    var sub: String? = nil     // 第二行自定（粘贴卡：「粘贴 · N 行」）
    var body: some View {
        let ext = (name as NSString).pathExtension.uppercased()
        HStack(spacing: 10) {
            ZStack {
                if uploading { ProgressView().scaleEffect(0.7) }
                else { Image("tool-scroll").renderingMode(.template).resizable().frame(width: 18, height: 18).foregroundColor(Theme.accent) }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(uploading ? "loading…" : (ext.isEmpty || sub != nil ? name : (name as NSString).deletingPathExtension))
                    .font(Theme.round(13.5, weight: .medium)).foregroundColor(uploading ? Theme.muted : Theme.text).lineLimit(1)
                if !uploading {
                    Text(sub ?? [ext.isEmpty ? "文件" : ext, size.map(Self.fmt) ?? ""].filter { !$0.isEmpty }.joined(separator: " "))
                        .font(Theme.round(11.5)).foregroundColor(Theme.muted).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 12).padding(.trailing, 12)
        .frame(width: 158, height: 54)   // 12-04 寻：一屏放满两张（试过 46，真机看还是 54 好）
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))   // 寻：白卡不要投影
    }
    static func fmt(_ b: Int) -> String {
        b >= 1_000_000 ? String(format: "%.1fMB", Double(b) / 1_000_000) : b >= 1000 ? "\(b / 1000)KB" : "\(b)B"
    }
    /// 传上去那刻记下大小（路径 → 字节），卡片第二行用
    @MainActor static var sizes: [String: Int] = Preview.screen == "ccshifile" ? ["给CC师读/分工.docx": 23_552, "给CC师读/数据分析报告要求.pptx": 2_770_000] : [:]
}
