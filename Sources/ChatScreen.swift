import SwiftUI
import PhotosUI

// MARK: - 流式中的一轮（照网页 sendMessage 的分段逻辑：思考/正文/工具胶囊按真实时间顺序穿插）

struct LiveSeg {
    var thinking = ""
    var text = ""
    var shown = 0                 // 打字机已放出的字数（照网页 smoothTick：块到了不砸上屏，逐帧匀速放）
    var thinkStart: Date? = nil
    var thinkSecs: Double? = nil
    var error: String? = nil
    var shownText: String { shown >= text.count ? text : String(text.prefix(shown)) }
}

enum LiveItem {
    case seg(LiveSeg)
    case chip(name: String, done: Bool)
}

struct LiveTurn {
    var items: [LiveItem] = [.seg(LiveSeg())]
    var usage: Usage? = nil
    var finished = false
    var events = 0

    /// 不变量：items 末尾永远是一个 seg（chip 后面总跟着新 seg）。
    private var segIndex: Int {
        for i in stride(from: items.count - 1, through: 0, by: -1) { if case .seg = items[i] { return i } }
        return items.count - 1
    }
    private var seg: LiveSeg {
        get { if case .seg(let s) = items[segIndex] { return s }; return LiveSeg() }
        set { items[segIndex] = .seg(newValue) }
    }
    private mutating func finishThought() {
        var s = seg
        if let t0 = s.thinkStart, s.thinkSecs == nil { s.thinkSecs = Date().timeIntervalSince(t0); seg = s }
    }
    /// 定格：封段/工具/结束/出错时把已放出的字数拨到底，别让打字机循环盖掉后画的内容
    private mutating func settle() { var s = seg; s.shown = s.text.count; seg = s }
    private mutating func newSegment() { finishThought(); settle(); items.append(.seg(LiveSeg())) }
    /// 打字机一帧（30 帧/秒）：积压越多每帧放越多（约 0.4s 追平）。放了字返回 true。
    mutating func advance() -> Bool {
        var s = seg
        let n = s.text.count
        guard s.shown < n else { return false }
        s.shown = min(n, s.shown + max(1, Int((Double(n - s.shown) / 12).rounded())))
        seg = s; events += 1
        return true
    }

    mutating func apply(_ ev: GatewayAPI.Event) {
        events += 1
        switch ev {
        case .start, .voice, .held: break   // voice 由 ChatModel 直接写进她那条气泡；held 由 ChatModel 弹笺
        case .thinking: break   // 思考链不显示（寻 11-19 定）
        case .tool(let name):
            finishThought()
            if !seg.thinking.isEmpty || !seg.text.isEmpty {
                settle()
                items.append(.chip(name: name, done: false)); items.append(.seg(LiveSeg()))
            } else {
                items.insert(.chip(name: name, done: false), at: segIndex)
            }
        case .toolDone:
            for i in items.indices { if case .chip(let n, false) = items[i] { items[i] = .chip(name: n, done: true); break } }
        case .delta(let t):
            finishThought(); var s = seg; s.text += t; seg = s
        case .done(let u):
            finishThought(); settle(); usage = u; finished = true
        case .error(let m), .bounce(let m):
            finishThought(); settle(); var s = seg; s.error = m; seg = s; finished = true
        }
    }
}

// MARK: - 视图模型

/// 直播段单独一个发布者（09-25 寻「有点卡顿」）：打字机 30 帧/秒写 live，之前它和正史 items 同挂 ChatModel，
/// 一变就让 MessageListBody 把两天七百来行全部重算一遍（每行拆 reply、查 md 缓存、UITextView 比对富文本），
/// iPhone 11 扛不住。拆出来后只有 LiveSection / LiveWatch 订阅它，正史那七百行在流式期间一帧都不动。
@MainActor
final class LiveBox: ObservableObject {
    @Published var turn: LiveTurn? = nil
}

@MainActor
final class ChatModel: ObservableObject {
    @Published var conversationId: String? = nil
    @Published var msgs: [Msg] = []
    @Published var renderFrom = 0
    @Published var items: [TimelineRow] = []
    let liveBox = LiveBox()
    var live: LiveTurn? {   // 不再 @Published：读写都落到 liveBox，ChatModel 本身不因打字机发布
        get { liveBox.turn }
        set { liveBox.turn = newValue }
    }
    var onLiveError: () -> Void = {}   // 直播段出错→小 Clawd 警觉（原来靠 ChatScreen 盯 live.events，现在它不随帧重算了）
    @Published var sending = false
    /// 没送到服务器的那条（09-28 寻：网差时发出去的字被吞了）：字和图退回输入框，视图接住就清掉
    struct Bounce: Equatable { let id = UUID(); let text: String; let images: [String]; var why: String? = nil }   // why：网关说了为什么退（弹一张笺）
    @Published var bounced: Bounce? = nil
    struct Held: Equatable { let id = UUID(); let until: String }   // 额度到顶、这句先存着（12-03）：视图弹一张笺
    @Published var held: Held? = nil
    @Published var door: Door? = nil          // 门关着＝整页只剩门页（照网页 updateDoor）
    @Published var coverDoor = false          // 这扇是手机盖布的门（12-09）：敲门带 cover，克 door(phone=) 开
    @Published var coverSetup: String? = Preview.screen == "coversetup" ? "21:30-07:00" : nil   // 网关设了盖布、这台手机还没交给克管：弹一次设置小笺（值＝时段）
    var coverSetupShown = false               // 这次开 Keep 弹过了（没做完下次再弹）
    @Published var lastError: String? = nil
    private var knockBusy = false
    @Published var loadTick = 0          // 每次整段重拉 +1，页面据此滚到底
    var onLogout: () -> Void = {}

    private var lastPulse: Pulse? = nil
    private var streamTask: Task<Void, Never>? = nil
    private var lastEventAt = Date()
    private var loading = false

    func load() async {
        if loading { return }          // 开屏时 onAppear 与 scenePhase 各拉一次 → 两次重排两次滚（寻验：界面弹几下）
        loading = true; defer { loading = false }
        if Preview.on, let d = Preview.json("preview"), let conv = try? JSONDecoder().decode(ConversationPayload.self, from: d) {
            conversationId = conv.id; msgs = conv.messages; renderFrom = Self.recentStart(msgs); rebuild(); loadTick += 1
            if Preview.screen == "liveview", let g = Self.gallery(msgs).last(where: { $0.live != nil }) {   // 截图：大图里的 Live 角标＋第几张（11-06）
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { ImageViewer.shared.open(src: g.src, live: g.live) }
            }
            if Preview.screen == "heldnote" {   // 截图：额度到顶的小笺（12-03）
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.held = Held(until: ISO8601DateFormatter().string(from: Date().addingTimeInterval(5400))) }
            }
            if Preview.screen == "coverdoor" {   // 截图：盖布门页（12-09）
                coverDoor = true
                door = Door(until: ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600 * 6)), note: nil,
                            knock: Door.Words(text: "明早八点的课要查一下教室在哪栋。", ts: nil),
                            reply: Door.Words(text: "好，给你开 **十分钟**。\n\n查完就睡，别顺手刷别的。", ts: nil))
            }
            if Preview.screen == "door" {
                let until = TimeFmt.nowIso(); _ = until
                door = Door(until: ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600 * 2)), note: "去睡一会儿。\n门口的灯给你留着。",
                            knock: Door.Words(text: "我到家了。", ts: nil), reply: Door.Words(text: "好。灯在。", ts: nil))
            }
            return
        }
        // 冷启动先亮上次落盘的正史（09-03 寻验：闲置两小时后开，通道卡四十秒整页白着），网上的到了再换
        if msgs.isEmpty, let cached = GatewayAPI.cachedConversation(), !cached.messages.isEmpty { apply(cached) }
        for attempt in 0..<2 {
            do {
                guard let id = try await GatewayAPI.latestConversationId() else { return }
                let conv = try await GatewayAPI.conversation(id)
                let p = Pulse(n: conv.messages.count, ts: conv.messages.last?.ts ?? "")
                if conv.id != conversationId || p != lastPulse { apply(conv) }   // 和缓存一样就不重排不重滚
                lastPulse = p; lastError = nil
                await refreshDoor()
                return
            } catch GatewayAPI.Failure.unauthorized {
                onLogout(); return
            } catch {
                if attempt == 0 { try? await Task.sleep(nanoseconds: 1_500_000_000); continue }   // 头一回失败歇一秒半再来一次
                lastError = "连不上"
            }
        }
    }

    /// 发出去、服务器还没确认的那几条（12-26）：上一轮收尾对账、摸脉重拉拿到的正史可能是她发这句之前拉的，
    /// 整段换上去会把刚画的气泡冲掉，等克回完再对一次账才回来（12-23 寻：他刚回我就发，我那条消失一阵）。换正史时把它们接在末尾，正史里有了再放下
    private var echoes: [Msg] = []
    private func withEchoes(_ server: [Msg]) -> [Msg] {
        let now = Date()
        echoes.removeAll { e in
            if let t = e.ts.flatMap(TimeFmt.parse), now.timeIntervalSince(t) > 300 { return true }   // 五分钟还没对上就不再硬留
            let et = e.ts.flatMap(TimeFmt.parse)
            return server.suffix(40).contains { m in
                guard m.role == "user" else { return false }
                if let et, let mt = m.ts.flatMap(TimeFmt.parse), mt < et.addingTimeInterval(-120) { return false }   // 比这句早得多的旧话不算
                return (m.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == (e.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines) || (e.voice != nil && m.voice != nil) || ((e.content ?? "").isEmpty && (m.images?.count ?? 0) == (e.images?.count ?? 0))
            }
        }
        return echoes.isEmpty ? server : server + echoes
    }
    private func dropEcho(ts: String?) {
        echoes.removeAll { $0.ts == ts }
        if let i = msgs.lastIndex(where: { $0.role == "user" && $0.ts == ts }) { msgs.remove(at: i) }
    }

    private var staged = false   // 冷启动分两段排过了没
    private func apply(_ conv: ConversationPayload) {
        // 09-27 寻「看上面的消息老被拽回最底」：摸脉重拉时她手动加载过的更早几天别收回去（同一窗、只往后长才留）
        let keepFrom = (staged && conv.id == conversationId && conv.messages.count >= msgs.count) ? renderFrom : Int.max
        conversationId = conv.id
        msgs = withEchoes(conv.messages)
        let full = min(Self.recentStart(msgs), keepFrom)
        lastPulse = Pulse(n: msgs.count, ts: msgs.last?.ts ?? "")
        // 09-21 寻「开屏大半白纸」：两天有七百多条（09-20/21 各三四百），一次排完第一帧要等好几秒。
        // 冷启动先只排最近 40 条把屏画出来，0.6 秒后再把两天补齐（内容往上长、开屏落定窗会钉回底）。主页画多少见 recentStart（11-14 起最近约 100 条）。
        if !staged, msgs.count - full > 40 {
            staged = true
            renderFrom = msgs.count - 40
            rebuild(); loadTick += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                let f = Self.recentStart(self.msgs)
                if self.renderFrom > f { self.renderFrom = f; self.rebuild(); self.loadTick += 1 }
            }
            return
        }
        staged = true
        renderFrom = full
        rebuild()
        loadTick += 1
    }

    /// 页面开着每 15 秒摸一次脉，有变才整段重拉（吃饭卡/雨情卡/克的醒/网页那头发的话会自己冒出来）。
    func pulse() async {
        guard let id = conversationId else { await load(); return }
        if sending {
            // 看门狗：流开着却 120 秒没任何事件＝连接死了；收掉，交给重拉
            if Date().timeIntervalSince(lastEventAt) > 120 { streamTask?.cancel() }
            return
        }
        await refreshDoor()
        guard let p = try? await GatewayAPI.pulse(id), p != lastPulse else { return }
        await load()
    }

    /// 门的状态随脉搏捎回；门开了（到点或他提前开）就把关门期间落下的接回来
    /// 盖布（12-09）：克的门关着先画他的门；没关、手机盖着、这台手机交给克管了，就画盖布那扇门。
    func refreshDoor() async {
        guard !Preview.on else { return }
        let wasClosed = door?.closed == true
        guard let r = try? await GatewayAPI.door() else {
            if coverDoor { coverLocalFallback() } else { door = nil }   // 连不上：盖布门留着（到点本机先开），克的门照旧收
            return
        }
        if r.cover != nil, CoverKit.supported, !CoverKit.ready, !coverSetupShown, !(await CoverKit.settled()) {
            PushRegistrar.diag("cover: setup card auth=\(CoverKit.authorized) picked=\(CoverKit.keepPicked)")
            coverSetup = r.cover?.hours ?? ""; coverSetupShown = true
        }
        CoverKit.sync(r.cover)
        if r.door?.closed == true {
            door = r.door; coverDoor = false
        } else if let c = r.cover, c.covered, CoverKit.ready {
            door = Door(until: c.until, note: c.note, knock: c.knock, reply: c.reply, canKnock: c.can_knock); coverDoor = true
        } else {
            door = nil; coverDoor = false
        }
        if !coverDoor { UserDefaults.standard.removeObject(forKey: Self.coverKnockKey) }
        if wasClosed && door == nil { await load() }
    }

    /// 网关连不上、她敲过门 15 分钟了（克那边没法回应）：本机先开 10 分钟，到点再盖（网关那头同样的约定见 _cover_fallback_check）
    private static let coverKnockKey = "cover.knockAt"
    private func coverLocalFallback() {
        let at = UserDefaults.standard.double(forKey: Self.coverKnockKey)
        guard at > 0, Date().timeIntervalSince1970 - at > 15 * 60 else { return }
        UserDefaults.standard.removeObject(forKey: Self.coverKnockKey)
        CoverKit.localOpen(minutes: 10)
        door = nil; coverDoor = false
        PushRegistrar.diag("cover: gateway unreachable, local open 10min")
    }

    /// 敲一句穿门：他的回应静静写进正史，门开再看；这里只把流喝完别断连接（照网页 sendKnock）
    func knock(_ text: String) async {
        guard door != nil, !knockBusy else { return }
        knockBusy = true
        let stream = GatewayAPI.chat(conversationId: conversationId, message: text, images: [], knock: true, cover: coverDoor)
        if coverDoor { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.coverKnockKey) }
        Task { do { for try await _ in stream {} } catch {} }
        door?.knock = Door.Words(text: text, ts: nil)
        try? await Task.sleep(nanoseconds: 520_000_000)
        await refreshDoor()
        knockBusy = false
    }

    /// 11-14 发热崩溃（看门狗 0x8BADF00D：手机热到 serious，切后台那一下要把整页上千个文本框重算一遍，10 秒没算完被杀）：
    /// 主页不再画两天，只画最近约 100 条；翻到顶自动接 100 条，回到底再收回 100 条。切点挪到她那句上，一轮不劈开。
    static let pageSize = 100
    static let olderStep = 40     // 往上翻一次接多少（一次 100 条排版要顿一下，11-15 寻：不丝滑）

    private func snapToTurn(_ i: Int) -> Int {
        var i = max(0, min(i, msgs.count))
        while i > 0, i < msgs.count, msgs[i].role != "user" { i -= 1 }
        return i
    }

    private static func recentStart(_ msgs: [Msg]) -> Int {
        var i = max(0, msgs.count - pageSize)
        while i > 0, msgs[i].role != "user" { i -= 1 }
        return i
    }

    private var olderAt = Date.distantPast
    func loadOlder() {
        guard renderFrom > 0, Date().timeIntervalSince(olderAt) > 0.8 else { return }   // 顶上停一下只接一次
        olderAt = Date()
        // 上面接进一截，内容往上长、偏移不动＝画面换成刚接进来那截的最顶上，还在顶上又接一截……一路跳到最老（11-15 寻）。
        // 记下接之前的内容高，长高那一刻把偏移补上同样的量，眼前那条原地不动
        if let sv = ScrollObserver.view("chat") { olderAnchor = (sv.contentSize.height, Date()) }
        renderFrom = snapToTurn(renderFrom - Self.olderStep)
        rebuild()
    }
    var olderAnchor: (h: CGFloat, at: Date)?

    /// 回到底了：翻上去接的那些收回来，页面上常驻的行数不越攒越多
    func trimToRecent() {
        guard live == nil, !sending else { return }
        let f = Self.recentStart(msgs)
        guard renderFrom < f - Self.pageSize / 2 else { return }
        renderFrom = f
        rebuild()
    }

    /// 吃吃回显（寻：按时间顺序，别压到新消息下面）：本地小纸条按时间插进正史；
    /// 服务器在她下一条消息时物化出正牌纸条（同一行文案），到了就撤本地那张。
    private var localPings: [Msg] = []
    func addLocalPing(_ line: String) {
        var m = Msg(role: "user", content: line, ts: TimeFmt.nowIso()); m.meal = true; m.localEcho = true
        localPings.append(m); rebuild()
    }
    private func mergeLocalPings() {
        msgs.removeAll { $0.localEcho }
        localPings.removeAll { lp in msgs.contains { $0.isPing && $0.content == lp.content } }
        for lp in localPings {
            let i = msgs.firstIndex { ($0.date ?? .distantPast) > (lp.date ?? .distantFuture) } ?? msgs.count
            msgs.insert(lp, at: i)
        }
    }
    private func rebuild() {
        mergeLocalPings()
        var lastUsage = -1
        for i in stride(from: msgs.count - 1, through: 0, by: -1) {
            let m = msgs[i]
            if m.role == "assistant", !m.isWake, m.usage?.inputTokens != nil { lastUsage = i; break }
        }
        items = TimelineItem.build(msgs, from: renderFrom, to: msgs.count, lastUsageIdx: lastUsage)
        ImageViewer.shared.register("chat", Self.gallery(msgs))
    }
    /// 大图里能翻的那一串（11-06 寻定）：消息流里她发的图（含纸条附图），按时间先后
    static func gallery(_ msgs: [Msg]) -> [GalleryItem] {
        var out: [GalleryItem] = []
        for m in msgs where m.role == "user" && !m.isWake {
            for (i, u) in (m.images ?? []).enumerated() {
                let lv = m.lives.flatMap { i < $0.count && !$0[i].isEmpty ? $0[i] : nil }
                let og = m.origs.flatMap { i < $0.count && !$0[i].isEmpty ? $0[i] : nil }
                out.append(GalleryItem(src: u, live: lv, orig: og))
            }
        }
        return out
    }

    /// 语音条（09-14 夜二版）：字已经在手机上出好（腾讯实时识别）、她定稿了；这里传音频、再当普通消息发（带 voice：定稿＋识别原文＋annotate），
    /// 网关让 Gemini 照定稿标记号写语气。先画一个转圈的小气泡＋字，传好就换成真的。失败就把小气泡下面改成一句灰字。
    @Published var transcribing = false
    /// images（09-21 寻）：输入框里已选的图随语音条一起发——之前带图就把音频丢了当普通消息发
    func sendVoice(file: URL, dur: Double, text: String, orig: String, images: [String] = [], videos: [String: URL] = [:], origs: [String: (Data, String)] = [:]) {
        guard !sending, !transcribing, !text.isEmpty else { return }
        transcribing = true
        var echo = Msg(role: "user", content: text, ts: TimeFmt.nowIso(), images: images.isEmpty ? nil : images); echo.voice = Voice(url: "", dur: dur, text: text, pending: true)
        msgs.append(echo); rebuild()
        PushRegistrar.diag(String(format: "voice: send %.1fs chars=%d edited=%d imgs=%d", dur, text.count, text != orig ? 1 : 0, images.count))
        Task {
            defer { transcribing = false }
            do {
                var v = try await GatewayAPI.uploadVoice(file: file, dur: dur, transcribe: false)
                try? FileManager.default.removeItem(at: file)
                v.text = text; v.orig = orig; v.annotate = true
                msgs.removeAll { $0.voice?.pending == true }
                send(text: text, images: images, voice: v, videos: videos, origs: origs)
            } catch {
                PushRegistrar.diag("voice: upload failed \(error.localizedDescription)")
                voiceFailed("音频没传上去，再说一次？")
            }
        }
    }
    private func voiceFailed(_ why: String) {
        if let i = msgs.lastIndex(where: { $0.voice?.pending == true }) { msgs[i].voice?.pending = nil; msgs[i].voice?.failed = why }
        rebuild()
    }

    /// videos（11-06）：哪张图是 Live、视频临时文件在哪（键＝那张图的 dataURL）
    func send(text: String, images: [String], voice: Voice? = nil, videos: [String: URL] = [:], origs: [String: (Data, String)] = [:]) {
        guard !sending, !(text.isEmpty && images.isEmpty) else { return }
        sending = true; lastError = nil; lastEventAt = Date()
        let staged = LiveCache.stage(images: images, videos: videos)
        var um = Msg(role: "user", content: text, ts: TimeFmt.nowIso(), images: images.isEmpty ? nil : images); um.voice = voice
        if staged.lives.contains(where: { !$0.isEmpty }) { um.lives = staged.lives }
        let og = LiveCache.stageOrigs(images: images, origs: origs)
        if og.origs.contains(where: { !$0.isEmpty }) { um.origs = og.origs }
        // Live 视频与原图在后台传（11-06）：不挡这句话先送到克那里；传不上只记一笔，静图照发——克那边本来就只看静图
        if !staged.uploads.isEmpty || !og.uploads.isEmpty {
            Task {
                for (f, h) in staged.uploads {
                    do { try await GatewayAPI.uploadLive(file: f, img: h) } catch { PushRegistrar.diag("live: upload failed \(error.localizedDescription)") }
                }
                for (d, h, ext) in og.uploads {
                    do { try await GatewayAPI.uploadOrig(data: d, img: h, ext: ext) } catch { PushRegistrar.diag("orig: upload failed \(error.localizedDescription)") }
                }
            }
        }
        let echoTs = um.ts
        msgs.append(um); echoes.append(um)
        rebuild()
        live = LiveTurn()
        PushRegistrar.diag("chat: send")
        streamTask = Task {
            var heard = false        // 服务器回过任何一个事件＝这条已落盘
            var lost = false         // 一个事件都没回就断了：可能根本没送到，对账后决定退不退回输入框
            var bounceWhy: String? = nil   // 网关说「没经过模型就被打回、这句已撤出正史」
            do {
                for try await ev in GatewayAPI.chat(conversationId: conversationId, message: text, images: images, voice: voice, bounceOK: voice == nil) {
                    heard = true
                    lastEventAt = Date()
                    if case .start(let cid) = ev, !cid.isEmpty { conversationId = cid; PushRegistrar.diag("chat: start") }
                    // 语气到了（09-21）：立刻写进刚发的那条语音气泡，不等克说完重拉正史
                    if case .voice(let tone, let vt) = ev, let i = msgs.lastIndex(where: { $0.role == "user" && $0.voice != nil }) {
                        if !tone.isEmpty { msgs[i].voice?.tone = tone }
                        if !vt.isEmpty { msgs[i].voice?.text = vt }
                        rebuild()
                    }
                    live?.apply(ev)
                    if case .delta = ev { startSmoother() }
                    if case .error = ev { onLiveError() }
                    if case .bounce(let m) = ev { bounceWhy = m }
                    if case .held(let u) = ev { held = Held(until: u) }
                }
                PushRegistrar.diag("chat: stream closed events=\(live?.events ?? 0) finished=\(live?.finished ?? false) textLen=\(live?.items.compactMap { if case .seg(let s) = $0 { return s.text.count }; return nil }.reduce(0, +) ?? 0)")
            } catch GatewayAPI.Failure.door(let until, let note) {
                // 克把门关上了：撤下刚画的那条，字还给输入框（网页同款），门页自己升起来
                door = Door(until: until, note: note, knock: nil, reply: nil)
                dropEcho(ts: echoTs); rebuild()
                bounced = Bounce(text: text, images: images)
                await refreshDoor()
            } catch GatewayAPI.Failure.unauthorized {
                onLogout()
            } catch {
                PushRegistrar.diag("chat: error \(error.localizedDescription) heard=\(heard)")
                lost = !heard && !Task.isCancelled
                if !Task.isCancelled { live?.apply(.error("网络出错：\(error.localizedDescription)")); onLiveError() }
            }
            // 流一停先把这一轮就地落成正史：时间戳当场出现、token 数（done 事件带了就一起）——
            // 原来要等整段正史（上百 KB）重拉回来才换上，末尾总卡一下（寻验 09-04）。出错那轮不落，照旧重拉。
            let local = (live?.finished == true && !Task.isCancelled) ? Self.materialize(live!) : []
            if !local.isEmpty { msgs.append(contentsOf: local) }
            rebuild()
            smoother?.invalidate(); smoother = nil
            live = nil
            sending = false
            // 对账：服务器落盘的才是正史；半截也存了（拉不到隔一秒再试一次）。行的身份按下标，条数对得上就不重排不闪
            if let id = conversationId {
                var conv = try? await GatewayAPI.conversation(id)
                if conv == nil { try? await Task.sleep(nanoseconds: 1_000_000_000); conv = try? await GatewayAPI.conversation(id) }
                if let conv {
                    msgs = withEchoes(conv.messages)
                    renderFrom = min(renderFrom, max(0, msgs.count - 1))
                    lastPulse = Pulse(n: msgs.count, ts: msgs.last?.ts ?? "")
                    rebuild()
                } else { PushRegistrar.diag("chat: reload failed after stream") }
            }
            // 网关撤了她那句（登录票过期/额度到顶这类，克没见过）：正史重拉已经没有它；拉不到就自己撤回显。字退回输入框，弹笺说为什么
            if let why = bounceWhy {
                dropEcho(ts: echoTs); rebuild()
                bounced = Bounce(text: text, images: images, why: why)
                PushRegistrar.diag("chat: gateway bounced chars=\(text.count)")
                return
            }
            // 没回过事件就断了：正史里最后一条她的话不是这句＝没送到，撤下回显、字退回输入框。
            // 正史也拉不到（网还断着）同样退回——宁可她看见重发，也别吞掉她写的字。
            if lost {
                let landed = !echoes.contains { $0.ts == echoTs }   // 对账时正史里认出了这句，回显就已放下
                if !landed {
                    dropEcho(ts: echoTs); rebuild()
                    bounced = Bounce(text: text, images: images)
                    PushRegistrar.diag("chat: bounced back to composer chars=\(text.count)")
                }
            }
        }
    }

    /// 这一轮的分段 → 正史条目（每段一条 assistant，工具胶囊挂在前一段上；最后一条带 usage）
    static func materialize(_ l: LiveTurn) -> [Msg] {
        var out: [Msg] = []
        var cur: Msg? = nil
        let now = TimeFmt.nowIso()
        for it in l.items {
            switch it {
            case .seg(let s):
                if let c = cur { out.append(c) }
                var m = Msg(role: "assistant", content: s.text, ts: now)
                m.thinking = s.thinking.isEmpty ? nil : s.thinking; m.thinkSecs = s.thinkSecs
                cur = m
            case .chip(let n, _):
                var m = cur ?? Msg(role: "assistant", content: "", ts: now)
                m.toolCalls = (m.toolCalls ?? []) + [ToolCall(function: .init(name: n, arguments: nil))]
                cur = m
            }
        }
        if let c = cur { out.append(c) }
        out = out.filter { !($0.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.cleanThinking.isEmpty || $0.toolCalls != nil }
        if var last = out.popLast() { last.usage = l.usage; out.append(last) }
        return out
    }

    /// 打字机循环（照网页 smoothTick，逐帧放字，追平即停）
    private var smoother: Timer? = nil
    /// 键盘正在起/收：打字机停一拍（09-15）。每帧重排整段正文和键盘那 0.25 秒的动画抢主线程，就是「克在回的时候收键盘、消息流下降慢」
    var kbBusy = false
    private func startSmoother() {
        guard smoother == nil else { return }
        // 30 帧/秒：60 帧时每帧都重解析、重排整段 markdown，字一长就掉帧；每帧多放一倍字，观感一样
        smoother = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self, var l = self.live else { t.invalidate(); self?.smoother = nil; return }
                if self.kbBusy { return }
                if l.advance() { self.live = l } else { t.invalidate(); self.smoother = nil }
            }
        }
        RunLoop.main.add(smoother!, forMode: .common)
    }

    func stop() {
        guard let id = conversationId else { return }
        Task { await GatewayAPI.stop(id) }
    }

    /// 进后台：主动断开流。服务器见「她走了」就在克说完时整条推送到手机（和微信一样回来先看到通知），
    /// 回前台 pulse→load 把全文接回来。生成本身在服务器后台跑完，不会丢。
    func detach() {
        guard sending else { return }
        PushRegistrar.diag("chat: detach (background)")
        streamTask?.cancel()
        live = nil
        sending = false
    }

    var metDays: Int {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let start = c.date(from: DateComponents(year: 2026, month: 5, day: 2)) ?? Date()
        return (c.dateComponents([.day], from: c.startOfDay(for: start), to: c.startOfDay(for: Date())).day ?? 0) + 1
    }
}

// MARK: - 页面

struct ChatScreen: View {
    let onLogout: () -> Void
    @StateObject private var model = ChatModel()
    @State private var draft = Preview.on ? "" : (UserDefaults.standard.string(forKey: "draft.chat") ?? "")   // 没发出去的字留着，App 被刷掉再回来还在（寻验 09-04）
    @State private var pending: [String] = []
    @State private var draggingPending: String? = nil
    @State private var stripPick: [String: String] = [:]   // 「+」面板里勾进来的：asset 号 → 那张的 dataURL（× 掉就不算勾，11-24）
    @State private var pendingLive: [String: URL] = [:]
    @State private var liveOn: Set<String> = []   // 11-07 寻：Live 默认只发静图，点亮角标才传视频
    @State private var pendingOrig: [String: (Data, String)] = [:]   // 已选的图的原样文件（11-06）   // 已选的图里哪几张是 Live：dataURL → 视频临时文件（11-06）
    @State private var plusOpen = false                 // 「+」菜单（拍照/相册）开着
    @State private var showWeb = false
    @State private var drawerOn = Preview.on && (Preview.screen == "drawer" || Preview.screen == "drawernew")
    @State private var showMeal = false
    @State private var greetOn = !(Preview.on && Preview.screen != "greet")
    // 预览 letteralert：主页直接弹来信到站
    @State private var mealOk = false                 // 碗钮短暂变赤陶 ✓（照网页 1.2s）
    @StateObject private var lintel = LintelModel()
    @StateObject private var clawd = ClawdModel()
    @State private var atBottom = true
    @State private var farFromBottom = false
    // 开屏落定窗（09-21 寻：305 包冷启动还是不在底）：正史排上来后 6 秒内，只要内容长高、她没碰屏、没起键盘，就按真实内容高钉回底，
    // 不再猜是谁把内容撑高的（图片/语音条/字体……）；头几次钉底记一笔 diag 到服务器，方便查是谁长高的
    @State private var settleUntil = Date.distantPast
    @State private var firstScrolled = false  // 头一回整段拉到过没（之后的重拉只在她本来在底时才跟底）
    @State private var settleLogs = 0
    @State private var loadAt = Date()
    @State private var dbg = ""
    @State private var composerFocused = false
    @ObservedObject private var rec = VoiceRecorder.shared   // 语音条录音（09-14）
    @ObservedObject private var trip = TripModel.shared      // 在路上（给克的导航，09-15）：门楣底下一条细行
    @State private var holdStarted = false
    struct VoiceDraft { let file: URL; let dur: Double; let orig: String }   // 松手后、发出前：音频＋识别原文（字在 draft 里，她可以改）
    @State private var voiceDraft: VoiceDraft? = nil
    @Environment(\.scenePhase) private var phase
    private let pulseTimer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    @State private var path: [Route] = {
        guard Preview.on else { return [] }
        switch Preview.screen {
        case "board", "boardpop", "boardreply", "letters", "letterread", "lettercompose", "seal", "sealdate", "lockpop", "lockerr": return [.board(openLetter: nil)]
        case "books", "booksup": return [.books]
        case "album", "albumbook", "albumlb", "albumlive": return [.album]
        case "mem", "askpick", "memword", "memday", "memedit", "memdayadd", "memdaypick", "membk", "membkopen", "membkmon", "membkq", "memmf", "memmfdoc", "memmfpeek", "memrecent", "memchanges": return [.mem]   // askpick：问寻栏选中「不是」并写了补充（10-03）；mem*：记忆页三栏（10-04）
        case "places", "tripsheet": return [.places]
        case "ccshi", "ccshiswipe", "ccshirename", "ccshiincoming": return [.ccshi]
        case "ccshisess", "ccshitools", "ccshirun", "ccshitop", "ccshiinfo", "ccshiinfohit", "ccshimodel", "ccshiask", "ccshimd", "ccshimdtop", "ccshimddark", "ccshimdagent", "ccshiquota", "ccshiquotahit", "ccshiheld", "ccshiinfowake", "ccshisessdbg", "ccshifile", "ccshidocs", "ccshisave", "ccshimotion", "ccshipaste", "ccviewer", "ccql": return [.ccshi, .ccshiSession("p1")]
        case "ccshifiles": return [.ccshi, .ccshiFiles(""), .ccshiFiles("项目")]
        case "arch": return [.arch(day: "2026-09-02", q: nil, no: nil)]
        case "archhits": return [.arch(day: nil, q: "克", no: nil)]   // 检索命中页（像素字名字标签，09-15）
        case "archq": return [.arch(day: "2026-09-02", q: "安静", no: nil)]   // 带关键词进天页：右下角命中跳转胶囊（09-21）
        case "archno": return [.arch(day: "2026-09-02", q: nil, no: 1203)]   // #N 直跳的闪
        default: return []
        }
    }()
    @StateObject private var letters = LettersModel.shared
    @StateObject private var alerts = AlertsModel()
    @ObservedObject private var viewer = ImageViewer.shared   // 消息流/档案里点图 → 全屏看图（照网页 #imgView，盖在所有页之上）
    @State private var letterAlertOn = false      // 来信到站：进 Keep / 回前台有没看过的信就弹（寻定：不推手机）

    /// 页面切换照网页 #notesView.open{display:flex}：瞬间切、不滑不淡（寻定：干净利落）；左缘右滑＝退回上一页。
    var body: some View {
        ZStack {
            root
            ForEach(Array(path.enumerated()), id: \.offset) { i, r in
                Group {
                    switch r {
                    case .board(let openLetter): BoardScreen(onLogout: onLogout, onBack: pop, onWeb: { path.append(.web($0)) }, openLetter: openLetter)
                    case .books: BooksScreen(onBack: pop)
                    case .album: AlbumScreen(onBack: pop, onArchive: { d, n in path.append(.arch(day: d, q: nil, no: n)) })
                    case .mem: MemScreen(onBack: pop, onArchive: { d, n in path.append(.arch(day: d, q: nil, no: n)) })
                    case .places: PlacesScreen(onBack: pop)
                    case .arch(let day, let q, let no): ArchiveScreen(onBack: pop, day: day, query: q, focusNo: no)
                    case .web(let link): WebShellScreen(onLogout: onLogout, onBack: pop, openDrawer: false, deepLink: link)
                    case .ccshi: CCShiListScreen(onBack: pop, onOpen: { path.append(.ccshiSession($0)) }, onFiles: { path.append(.ccshiFiles("")) })
                    case .ccshiFiles(let p): CCFilesScreen(path: p, onBack: pop, onOpenDir: { path.append(.ccshiFiles($0)) }).id(p)
                    case .ccshiSession(let id): CCShiSessionScreen(id: id, onBack: pop, onOpen: { path.append(.ccshiSession($0)) }).id(id)
                    }
                }
                .zIndex(Double(100 + i))
                .background(EdgeSwipe(onBack: pop))
                .transaction { $0.animation = nil }
            }
            Color.clear.frame(width: 0, height: 0)
                .onReceive(NotificationCenter.default.publisher(for: .keepOpenCCShi)) { n in   // 点了「CC师」推送：直达那个会话
                    let sid = n.object as? String ?? ""
                    if sid.isEmpty, CCShiSessionScreen.openID != nil { return }   // 已在某个会话里（一个个转文件，12-06 寻报）：不跳，文件直接进这个输入框
                    path = sid.isEmpty ? [.ccshi] : [.ccshi, .ccshiSession(sid)]
                }
                .onReceive(IncomingFiles.shared.$books) { b in   // 递来一本书：直达书架（书架页自己接着开上新、验书）；冷启动时一订阅就拿到
                    if !b.isEmpty, path.last != .books { path = [.books] }
                }
            if viewer.image != nil || viewer.gallery != nil || viewer.cc != nil {
                ImageViewerView(image: viewer.image, gallery: viewer.gallery, cc: viewer.cc, onClose: { viewer.close() }).zIndex(300).transaction { $0.animation = nil }
            }
        }
    }

    private func pop() { if !path.isEmpty { path.removeLast() } }

    @State private var kbUp = false
    @State private var plusAtShow = false     // 键盘起之前面板就开着（点输入框）：键盘升完收；键盘升到一半点了「+」不收（12-09 量尺）
    @State private var wasAtBottom = true     // 键盘动之前在不在底（动的途中 atBottom 是过程值，不可信）
    @State private var kbAnimating = false
    @State private var userUp = false         // 克回话时她自己往上翻过：不再跟随到底，直到她回到底
    @State private var holdH: CGFloat = 0     // 录音浮层（小卡＋提示）的高；在底时列表底部垫这么多，把消息流抬到卡上面
    @State private var holdFromBottom = true  // 起录那一刻在不在底
    /// 键盘收着时才真正拨开关；键盘开着就等 keyboardDidHide 再拨
    private func syncAvoid() {
        let want = !(showMeal || drawerOn)
        if kbUp && KeyboardAvoid.shared.on != want { return }
        if KeyboardAvoid.shared.on != want { KeyboardAvoid.shared.on = want }
    }

    private var root: some View {
        KeyboardDock(open: plusOpen) {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    clawdProbe
                    messageList(proxy)
                    ClawdView(m: clawd).zIndex(5)
                    if farFromBottom && !atBottom && !kbAnimating && !rec.recording { jumpButton(proxy) }   // 键盘起收途中量到的「离底」是过程值，别闪钮
                    // A 版（寻 09-15 定回）：边说边出字的小卡浮在输入卡上方，卡下两侧「← 取消」「编辑 →」。
                    // 09-15 寻：卡和提示盖住后面的字无妨，但后面不能再垫一层底色挡字——所以是浮层不是兄弟行；
                    // 原本在底的话，消息流整个抬到卡上面（listContent 底部按卡高垫、随字长跟着钉底，见 holdH）
                    if rec.recording {
                        VStack(spacing: 0) {
                            LiveCard(rec: rec).padding(.bottom, 8)
                            HoldHints(rec: rec).padding(.bottom, 6)
                        }
                        .background(GeometryReader { g in
                            Color.clear.onAppear { holdH = g.size.height }.onChange(of: g.size.height) { holdH = $0 }
                        })
                        .zIndex(6)
                    }
                }
                .coordinateSpace(name: "clawdZone")
                .simultaneousGesture(TapGesture().onEnded { clawd.touched() })
            }
            composer.background { if Preview.on { ProbeAnchor(screen: "plusmotion") } }
        }
        } panel: { attachPanel($0) }   // 「+」面板在输入卡下面的底座里（12-09）
        .background(Theme.bg.ignoresSafeArea())
        // 键盘让位交给系统（与键盘同曲线同时长）；吃吃笺/抽屉/别的页开着时把宿主的让位关掉，主页不动
        // 让位开关只在键盘收着时拨（键盘开着拨会整页重排——寻验 43「抽屉从天而降」）：
        // 键盘开着去拉抽屉/点吃吃 → 先收键盘，键盘收完再关让位；留言板等页开着时让位留着（浮卡靠它上移）
        .onChange(of: showMeal || drawerOn) { off in
            if off && kbUp { composerFocused = false } else { syncAvoid() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            kbUp = true; plusAtShow = plusOpen
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in   // 键盘升完（已盖住面板）再收，不带动画：底座高取键盘与面板大的，这时收面板输入框不动（12-09）
            if plusAtShow && plusOpen && !UIDevice.isPad { plusOpen = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in kbUp = false; syncAvoid() }
        .onChange(of: plusOpen) { _ in ScrollObserver.panelMoved("chat") }   // 开合面板：原本在底就跟着钉底（11-28 寻）
        .tint(Theme.scrollTint)                       // 光标、选中把手同滚动条色
        .simultaneousGesture(DragGesture(minimumDistance: 20, coordinateSpace: .global).onEnded { v in
            if v.startLocation.x < 24, v.translation.width > 60, !drawerOn { drawerOn = true }
        })   // 屏幕左缘右滑唤出抽屉
        // 「+」面板开着时点输入框不收面板（11-24 寻：点空白才收）
        .overlay { if showMeal { MealSheet(shown: $showMeal, onSent: { line in
            model.addLocalPing(line)
            mealOk = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { mealOk = false }
        }).zIndex(60).ignoresSafeArea(.keyboard) } }
        .overlay {
            if letterAlertOn && !letters.unseen.isEmpty {
                LetterAlert(m: letters, onOpen: { e in letterAlertOn = false; path.append(.board(openLetter: e.id)) },
                            onLocked: { e in letterAlertOn = false; path.append(.board(openLetter: e.id)) }).zIndex(65)
            }
        }
        .onChange(of: letters.unseen.count) { n in if n == 0 { letterAlertOn = false } }
        .task { await letters.refresh(); if !letters.unseen.isEmpty, path.isEmpty, !Preview.on || Preview.screen == "letteralert" { letterAlertOn = true } }
        .overlay { if greetOn { GreetOverlay(shown: $greetOn).zIndex(70) } }
        .onChange(of: model.sending) { s in clawd.busy(s); JankMeter.shared.rows = { [weak model] in model?.items.count ?? 0 }; JankMeter.shared.streaming(s) }   // 掉帧仪：克回话这段量一遍（09-25）
        .task { await lintel.refresh() }
        .task { await trip.sync() }
        .onReceive(Timer.publish(every: 300, on: .main, in: .common).autoconnect()) { _ in Task { await lintel.refresh() } }
        .onAppear {
            model.onLogout = onLogout
            model.onLiveError = { clawd.alert() }
            guard Preview.on else { return }
            switch Preview.screen {
            case "imgview":   // 看图器：拿预览里她发的那张
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let u = model.msgs.last(where: { $0.role == "user" && !($0.images ?? []).isEmpty })?.images?.first else { return }
                    Task { viewer.image = await StreamImageCache.load(u) }
                }
            case "pendinglive":   // 11-07：待发的两张 Live，一张灰着（只发静图）、一张点亮（连视频）
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let us = model.msgs.compactMap { $0.images?.first }.prefix(2)
                    pending = Array(us)
                    for u in us { pendingLive[u] = URL(fileURLWithPath: "/dev/null") }
                    if let last = us.last, us.count > 1 { liveOn.insert(last) }
                }
            case "voicehold", "voiceedit", "voicecancel":   // 语音条录音态截图：假装录着（字、秒数、音量），edit/cancel 再摆上对应手势的提示
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    rec.recording = true; rec.liveText = "今天雨停得早，我想去门口那棵树下坐一会儿"; rec.seconds = 6; rec.level = 0.6
                    rec.editHint = Preview.screen == "voiceedit"; rec.cancelHint = Preview.screen == "voicecancel"
                }
            case "voicedraft":   // 松手编辑后：字在输入框、小签在动作行
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    draft = "今天雨停得早，我想去门口那棵树下坐一会儿"
                    voiceDraft = VoiceDraft(file: FileManager.default.temporaryDirectory.appendingPathComponent("x.m4a"), dur: 6, orig: draft)
                }
            case "plusmotion":   // 12-09 截图班录屏：键盘开着点「+」→ 点输入框 → 收键盘 → 单开面板 → 点空白收，每步隔 2 秒
                draft = "试试看"
                MotionProbe.shared.start()
                let steps: [(Double, String, () -> Void)] = [(6, "focus", { composerFocused = true }), (8.5, "plus", { tapPlus() }), (11, "focus", { composerFocused = true }),
                                                             (13.5, "blur", { composerFocused = false }), (16, "plus", { tapPlus() }), (18.5, "close", { withAnimation(.plusPanel) { plusOpen = false } })]
                for (t, n, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t) { MotionProbe.shared.mark(n); f() } }
            case "plusmenu":   // 「+」弹窗开着（拍照/相册）
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { plusOpen = true }
            case "picker":     // 选图半屏抽屉升起来（模拟器自带几张样片；「album」这个名已归相册页）
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { PhotoPickerBridge.shared.present(max: 4) { _ in } }
            case "kbup", "kbhide":   // 键盘：打几个字唤起；kbhide 再在 4 秒时收起（截图在 7 秒）
                draft = "试试看"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { composerFocused = true }
                if Preview.screen == "kbhide" { DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { composerFocused = false } }
            default: break
            }
        }
        .onReceive(pulseTimer) { _ in Task { await model.pulse() } }
        .onChange(of: phase) { p in
            if p == .active { Task { await model.pulse(); await letters.refresh(); if !letters.unseen.isEmpty, path.isEmpty, !Preview.on { letterAlertOn = true }
                                     await alerts.uvOnce(); await HealthSync.shared.syncOnActive(); await alerts.healthOnce(); await VoiceFixes.refresh(); await alerts.askOnce() } }   // 「当天首开」也算回前台那次（App 常驻内存时 .task 不会再跑）
            if p == .background { model.detach() }
        }
        .onChange(of: draft) { d in if !Preview.on { UserDefaults.standard.set(d, forKey: "draft.chat") } }
        .onChange(of: model.held) { h in   // 额度到顶：这句留在对话里，刷新后网关递给克（12-03 寻：只弹笺、跟老号那张「5h limits」同款同类，不重复弹）
            guard let h else { return }
            // 一次到顶只提醒一次（寻 12-03）：同一个刷新点弹过就不再弹；拿不到刷新点的，5 小时内只弹一次
            let ud = UserDefaults.standard, now = Date().timeIntervalSince1970
            let seen = ud.string(forKey: "heldAlert.until") ?? "", seenAt = ud.double(forKey: "heldAlert.at")
            model.held = nil
            let dup = h.until.isEmpty ? (now - seenAt < 5 * 3600) : (h.until == seen)
            if dup { return }
            ud.set(h.until, forKey: "heldAlert.until"); ud.set(now, forKey: "heldAlert.at")
            let reset = TimeFmt.parse(h.until).map(TimeFmt.hm) ?? ""
            alerts.push(.init(icon: "hourglass", title: "5h limits", en: true,
                              msg: "份额见底，" + (reset.isEmpty ? "窗口滚过去就恢复" : reset + " 恢复") + "。这期间的话先存着，到时递给克。", kind: "usage"))
        }
        .onChange(of: model.bounced) { b in   // 没送到的那条：字接回输入框（她已经又打了字就接在前面），图放回待发
            guard let b else { return }
            draft = draft.isEmpty ? b.text : b.text + "\n" + draft
            if !b.images.isEmpty { pending = b.images + pending }
            if var why = b.why {   // 「出错了：」和「（原始报错：…）」是给排查看的，笺上只留人话
                if why.hasPrefix("出错了：") { why = String(why.dropFirst(4)) }
                if let r = why.range(of: "（原始报错") { why = String(why[..<r.lowerBound]) }
                alerts.push(.init(icon: "hourglass", title: "克没收到这句", en: false, msg: why + "字已经放回输入框。", kind: "bounce"))
            }
            model.bounced = nil
        }
        .fullScreenCover(isPresented: $showWeb) { WebShellScreen(onLogout: onLogout) }
        .overlay { DrawerView(shown: $drawerOn, unread: 0, onLogout: onLogout, onNavigate: { r in drawerOn = false; path.append(r) }).zIndex(50) }
        .overlay { if model.door?.closed == true { DoorView(model: model).zIndex(120) } }
        .overlay { if !greetOn, let h = model.coverSetup { CoverSetupCard(hours: h, onClose: { model.coverSetup = nil; Task { await model.refreshDoor() } }).zIndex(65) } }
        .overlay { if !greetOn, let s = alerts.current { StripPop(icon: s.icon, title: s.title, en: s.en, msg: s.msg, onClose: { alerts.dismiss() }, onGo: stripGo(s)).zIndex(60) } }
        .task {
            await alerts.poll(); await alerts.uvOnce()
            // 健康原生化（09-08）：首开问一次授权，然后早上档 + 当下快照；推完了「今天还没传健康数据」自然不弹
            PushRegistrar.diag("chat: task reached health")
            if await HealthSync.shared.requestAuth() { await HealthSync.shared.syncOnActive() }
            await alerts.healthOnce()
            await alerts.askOnce()
        }
        .onReceive(Timer.publish(every: 300, on: .main, in: .common).autoconnect()) { _ in Task { await alerts.poll() } }
        .onChange(of: model.sending) { s in if !s { Task { await alerts.balance() } } }   // 克说完话后查余额（照网页 done 时 refreshBalance）
    }

    /// 横笺上的「走过去」：只有问寻卡有——关掉弹窗、去记忆页（已在记忆页就不再叠一层）
    private func stripGo(_ s: AlertsModel.Strip) -> (() -> Void)? {
        guard s.kind == "ask" else { return nil }
        return {
            if alerts.current?.kind == "ask" { alerts.dismiss() }   // 只关自己这张，别连带吞掉排在后面的
            drawerOn = false
            if path.last != .mem { path.append(.mem) }
        }
    }

    /// 量 Clawd 活动区（消息区尺寸）
    private var clawdProbe: some View {
        GeometryReader { g in
            Color.clear.onAppear { clawd.layout(area: g.size, areaTop: g.frame(in: .global).minY) }
                .onChange(of: g.size) { sz in clawd.layout(area: sz, areaTop: g.frame(in: .global).minY) }
        }
    }

    /// 非懒 VStack（09-05 定）：懒列表的内容高是估算的，视口一变（键盘起收）它会把行撤掉重估——偏移明明在底、视口却空白（sim-77 截到），
    /// 末行滚不出来、钉底靠猜、起键盘露出中间的行全是它。主页只画最近两天（更早的按天手动加载），全排出来高度就是真的。
    /// 消息流本体拆成 MessageListBody（09-15 晚，收键盘那一两帧卡）：它只依赖 model 和 lift，键盘起收时 ChatScreen 这层的状态
    /// 变来变去（kbAnimating/wasAtBottom/kbUp/composerFocused），它不重算。这里只挂锚点和滚动观察。
    private var listContent: some View {
        MessageListBody(model: model, lift: rec.recording ? holdH : 0)
        .overlay(alignment: .bottom) { Color.clear.frame(height: 1).id("bottom") }   // 「到底」锚点不占行（占行会多出一格 spacing）
        .background(ScrollObserver(name: "chat") { y, ch, vh in
            let total = max(ch, 1)
            let gap = total - y - vh
            let far = gap > 40
            if farFromBottom != far { farFromBottom = far; atBottom = !far }   // 值没变就别碰 @State（碰一下＝整页重算一遍）
            // 09-15 晚寻：克回话时上滑还是怪——40 点以内松手会被钉回去。改记「她自己往上翻过」：手指在拖着且离底超 12 就记下，
            // 之后不再跟随，直到她回到底（跳底钮或自己滑回来，离底 < 4）
            if !userUp, let sv = ScrollObserver.view("chat"), sv.isTracking || sv.isDragging, gap > 12 { userUp = true }
            if userUp, gap < 4 { userUp = false }
            if let a = model.olderAnchor {
                if Date().timeIntervalSince(a.at) > 1.5 { model.olderAnchor = nil }
                else if ch > a.h + 1, let sv = ScrollObserver.view("chat") {
                    model.olderAnchor = nil
                    sv.contentOffset.y += ch - a.h
                    return
                }
            }
            if userUp, y < 1500, model.renderFrom > 0 { model.loadOlder() }  // 她自己往上翻：离顶还有一屏多就接更早的（11-14；11-15 提前接、一次 40 条，翻起来不顿）
            if gap < 4, !userUp { model.trimToRecent() }                  // 回到底：收回去
            if Preview.on { dbg = String(format: "y=%.0f ch=%.0f vh=%.0f ", y, ch, vh) + ScrollObserver.note + " | " + ScrollObserver.trail.joined(separator: " ") }
            // 开屏落定窗：内容长高就钉回底（见 settleUntil）
            if Date() < settleUntil, gap > 1, !userUp, !kbAnimating, !composerFocused, path.isEmpty,
               let sv = ScrollObserver.view("chat"), !(sv.isTracking || sv.isDragging || sv.isDecelerating) {
                if settleLogs < 6 {
                    settleLogs += 1
                    PushRegistrar.diag(String(format: "cold: gap=%.0f y=%.0f ch=%.0f vh=%.0f t=+%.1fs", gap, y, ch, vh, Date().timeIntervalSince(loadAt)))
                }
                DispatchQueue.main.async { pinBottom() }
            }
        })
    }

    private func messageList(_ proxy: ScrollViewProxy) -> some View {
        ScrollView { listContent }
            .modifier(BottomAnchor())                 // iOS 18+：视口高一变（键盘起/收）底边锚定，和键盘同一条曲线，不再事后补滚
            .scrollIndicators(.visible)               // 系统原生指示条（染成赤陶，见 ScrollObserver）：能拖、拉到头会缩、和网页同款
            .bounceVertical(true)
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .topLeading) { if Preview.on { Text(dbg + " n=\(model.items.count)").font(Theme.ui(9)).foregroundColor(.red).padding(4) } }
            // 什么都没拉到（没缓存、两次都连不上）：一行小字，点一下再试（展示样式待寻审）
            .overlay {
                if model.items.isEmpty, model.live == nil, let e = model.lastError {
                    Text(e).font(Theme.round(12.5)).tracking(1).foregroundColor(Theme.muted)
                        .onTapGesture { Task { await model.load() } }
                }
            }
            .background(KeyboardDismisser())
            .simultaneousGesture(TapGesture().onEnded { if plusOpen { withAnimation(.plusPanel) { plusOpen = false } } })   // 点消息区空白收「+」面板（11-24 寻）
            .onChange(of: model.items.count) { _ in if atBottom, !userUp { scrollBottom(proxy) } }
            .onChange(of: model.sending) { s in if s { userUp = false } }   // 她自己发了一句＝回到底
            // 流式：字长出来就跟着到底（寻验：看不见流式）。键盘起收途中 atBottom 是过程值（视口在变），一帧量成「离底」
            // 跟随就断、之后再也不接上（寻验 131「等回复时收键盘，信息流卡在原地」）——动的那段按键盘前的 wasAtBottom 算
            // 09-15 寻：克生成期间她上滑会和自动到底打架——手指还在（拖着/惯性滑着）就不钉，松手离底超 40 后 atBottom 自己变假
            // 09-25：live 拆出 ChatModel（打字机每帧不再让 ChatScreen 和整页七百行重算），跟底这两只搬进 LiveWatch，只盯直播段
            .background(LiveWatch(box: model.liveBox, onItems: { if atBottom, !userUp { scrollBottom(proxy) } }, onEvent: {
                if userUp { return }   // 她自己往上翻过就不再跟（09-15 晚）
                if let sv = ScrollObserver.view("chat"), sv.isTracking || sv.isDragging || sv.isDecelerating { return }
                if atBottom || (kbAnimating && wasAtBottom) { DispatchQueue.main.async { pinBottom() } }
            }))
            // 录音浮层：起录时在底就记下来，卡长高（字多了）跟着钉底；收录把垫的高度撤掉、原本在底再钉一次
            .onChange(of: rec.recording) { on in
                if on { holdFromBottom = atBottom } else { holdH = 0; if holdFromBottom { DispatchQueue.main.async { pinBottom() } } }
            }
            .onChange(of: holdH) { _ in if rec.recording, holdFromBottom { DispatchQueue.main.async { pinBottom() } } }
            .onChange(of: model.sending) { s in if s { scrollBottom(proxy, animated: true) } }
            .onChange(of: model.loadTick) { _ in
                // 09-27 寻：往上翻着看时，每 15 秒摸脉一有新动静（克自由时间醒、纸条、网页那头）就整段重拉，原来这里无条件滚底把她拽回去。
                // 只在开屏（头一回/落定窗内）或本来就在底时跟到底
                let cold = !firstScrolled || (Date() < settleUntil && !userUp)
                guard cold || (atBottom && !userUp) else { return }
                firstScrolled = true
                scrollBottom(proxy)
                loadAt = Date(); settleUntil = loadAt.addingTimeInterval(6); settleLogs = 0
            }
            // 图片从占位块换成真图（09-21 寻「进 Keep 不在最底」）：通知在改状态那刻发出、布局还没跑，atBottom 还是长高前的值；
            // 原本在底、她没在翻就等这一帧排完再按真实内容高钉底
            .onReceive(NotificationCenter.default.publisher(for: .keepImageLoaded)) { _ in
                guard atBottom, !userUp, path.isEmpty else { return }
                if let sv = ScrollObserver.view("chat"), sv.isTracking || sv.isDragging || sv.isDecelerating { return }
                DispatchQueue.main.async { pinBottom() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .keepThinkToggled)) { _ in
                // 末条的 thought 展开/折回改了内容高：原本在底就重新钉底，别留一截空（寻验 44）
                guard atBottom, let id = lastId else { return }
                DispatchQueue.main.async { proxy.scrollTo(id, anchor: .bottom) }
            }
            // 键盘跟随只能走 SwiftUI 自己的 scrollTo（UIKit 改 offset 会被它每帧写回）：原本在底，键盘来/走都钉着最后一行，
            // 时长取键盘的，曲线取系统键盘曲线的近似
            // iOS 18 起这两段不跑：底边锚定（BottomAnchor）由系统在布局里做，起/收都跟着键盘走（寻验 09-04：收键盘/发送后先掉一下再上来＝事后补滚的锅）
            // 所有版本都走这条（09-05 sim-78：iOS 18 的 sizeChanges 锚底对键盘让位这种内边距变化不起作用，起键盘偏移纹丝不动）；
            // 列表已是非懒 VStack、高度是真的，scrollTo 末行滚得准
            // 起键盘跟随在 ScrollObserver 里做（键盘动的那段逐帧钉底，见 Clawd.swift）：真机 diag 实证 SwiftUI 是把滚动区的框压矮（749→437）、
            // 偏移纹丝不动，iOS 18 的 sizeChanges 锚底没跟；SwiftUI 的 scrollTo 又不认让位（sim-78～80、构建 81 寻验「不跟着抬」），这里不再 scrollTo
            // iOS 16/17：键盘收完再钉一次：视口放高时懒列表的内容高是估的，滚到「底」底下会留一大截空、末行漂在上头（模拟器 sim-62 实证）——
            // 照冷启动的路子先滚到末行让它真排出来，再由 UIKit 按真实内容高钉底。键盘起时别这么钉（sim-63 实证：起的时候钉反而滚到半路）
            // 收完键盘：iOS 16/17 走老路（scrollTo 末行＋UIKit 按真实高钉底）；iOS 18 底边锚定已把大头做了，只让 SwiftUI 再滚到末行本身
            // 把它真排出来（本来就在底＝无感）——**不钉** UIKit 偏移：钉是按懒列表估算的内容高算的，估高了就滚到内容外头、整片白
            // （寻验 09-05 构建 72：刚开 App 点输入框直接大白屏，就是起键盘后那记补钉干的；记忆里 sim-63 早写过起键盘别钉）
            // 寻验 85：收完键盘一秒后消息流往下挪一点＝这里 scrollTo 末行把末行贴到视口底、把底下 10pt 的留白挤出去，
            // 而底边锚定/钳子随后又按真实内容高（含留白）拨回——两个「底」差 10pt。列表已是非懒 VStack，直接按真实内容高钉一次即可
            // 克正在回（sending）时收键盘一律回到底：她收键盘是为了看回复；下拉收键盘（interactively）那一下会把 wasAtBottom 拖成 false
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                guard wasAtBottom || model.sending, path.isEmpty, !showMeal, !drawerOn else { return }
                if #available(iOS 18, *) { pinBottom() } else { scrollBottom(proxy) }
                if model.sending { wasAtBottom = true; atBottom = true }
            }
            // 起完键盘还差一截就按真实内容高钉一次（列表是非懒 VStack、高度是真的；72 那回白屏是懒列表估算高的锅）
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                kbAnimating = false
                guard wasAtBottom, path.isEmpty, !showMeal, !drawerOn, farFromBottom else { return }
                pinBottom()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in wasAtBottom = atBottom; kbAnimating = true; model.kbBusy = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in wasAtBottom = atBottom; kbAnimating = true; model.kbBusy = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in kbAnimating = false; model.kbBusy = false }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in model.kbBusy = false }
            .onAppear {
                Task { await model.load() }
                // 截图场景 chips：工具行在预览对话靠前的位置，滚到顶把它露出来
                // 截图场景 md（09-21）：列表/标题样张在预览对话中段，滚到克那条「preview.json」处
                if Preview.on, ["chips", "md", "mdt"].contains(Preview.screen) {
                    for d in [3.0, 4.5] { DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                        guard let sv = ScrollObserver.view("chat"), !model.items.isEmpty else { return }
                        // 按目标行在列表里的位次粗估偏移（滚顶后它在视口外，sim-104）；md＝列表样张、mdt＝表格样张
                        let want = Preview.screen == "md" ? "preview.json" : Preview.screen == "mdt" ? "时段" : ""
                        let idx = model.items.firstIndex { if case .ai(_, let m, _) = $0.item {
                            return want.isEmpty ? !(m.toolCalls ?? []).isEmpty : (m.content ?? "").contains(want)
                        } else { return false } } ?? 0
                        let y = max(0, sv.contentSize.height * CGFloat(idx) / CGFloat(model.items.count) - (want.isEmpty ? 240 : 200))
                        sv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                    } }
                }
            }
    }

    private func jumpButton(_ proxy: ScrollViewProxy) -> some View {
        Button { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) } } label: {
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


    /// 顶栏（照网页 header）：左上角展开钮（42px 圆、发丝圈、三道 16×2 靠左）| 门楣列 | 吃饭钮。在路上时底下多一条细行（09-15）。
    private var header: some View {
        VStack(spacing: 0) {
            headerRow
            if Trip.enabled, let t = trip.current {
                TripStrip(trip: t, onTap: { path.append(.places) }).padding(.leading, 54).padding(.trailing, 16).padding(.bottom, 6)
            }
        }
        .background(Theme.bg)
        .zIndex(30)
    }
    private var headerRow: some View {
        HStack(spacing: 0) {
            Button { drawerOn = true } label: {
                VStack(alignment: .leading, spacing: 4) {   // 照网页：三道 16/16/11 × 2，圆头，八成不透明
                    RoundedRectangle(cornerRadius: 1).fill(Theme.text.opacity(0.8)).frame(width: 16, height: 2)
                    RoundedRectangle(cornerRadius: 1).fill(Theme.text.opacity(0.8)).frame(width: 16, height: 2)
                    RoundedRectangle(cornerRadius: 1).fill(Theme.text.opacity(0.8)).frame(width: 11, height: 2)
                }
                .padding(.leading, 12)
                .frame(width: 42, height: 42, alignment: .leading)
                .background(Theme.menuFill, in: Circle())
                .overlay(Circle().stroke(Theme.hairRing, lineWidth: 1.5))
                .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                .shadow(color: Color.black.opacity(0.08), radius: 14, y: 8)
            }
            .buttonStyle(.plain)
            .frame(width: 42, height: 42)
            LintelColumn(m: lintel)
            Button { showMeal = true } label: {
                Group {
                    if mealOk { Text("✓").font(Theme.ui(17, weight: .bold)).foregroundColor(Theme.accent) }
                    else { Image("bowl").renderingMode(.template).resizable().frame(width: 20, height: 20).foregroundColor(Theme.muted) }
                }.frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
    }

    // 行距/行视图/直播段的画法都在 MessageList.swift 的 MessageListBody 里（09-15 晚拆出）

    /// 克的选项卡：最末一条是他的话且带 [reply: …]、他没在说话 → 摊在输入卡上方（她一回话就自然撤下）
    private var activeReplies: (id: String, options: [String])? {
        guard model.live == nil, !model.sending, let last = model.items.last, case .ai(_, let m, _) = last.item else { return nil }
        let opts = Replies.split(m.content ?? "").options
        guard !opts.isEmpty else { return nil }
        return (last.id, opts)
    }

    /// 输入卡（照网页 #inputbox）：composer 底、1.5px 发丝圈、26 圆角、两层阴影；上排文字，下排＋与发送。
    /// 克在问的时候（09-13 寻定，照 claude.ai）：选项卡从卡顶长出来，输入行留在底下当「自己说」
    private var composer: some View {
        VStack(spacing: 6) {
            if let r = activeReplies {
                ReplyCard(options: r.options, onPick: { model.send(text: $0, images: []) })
            }
            if !pending.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pending.enumerated()), id: \.offset) { i, u in
                            ZStack(alignment: .topTrailing) {
                                DataImage(src: u, maxW: 64, maxH: 64, radius: 12)
                                    .overlay(alignment: .bottomLeading) {   // 认出是 Live（11-06）；11-07 寻：默认灰着＝只发静图，点一下亮起＝连视频一起传
                                        if pendingLive[u] != nil {
                                            LiveBadge(compact: true, dim: !liveOn.contains(u)).scaleEffect(0.95, anchor: .bottomLeading).padding(3)   // 11-07 寻：统一只用图标，灰＝不传、亮＝传
                                                .contentShape(Rectangle()).onTapGesture { if liveOn.contains(u) { liveOn.remove(u) } else { liveOn.insert(u) } }
                                        }
                                    }
                                    .onTapGesture { composerFocused = false; Task { ImageViewer.shared.image = await StreamImageCache.load(u) } }   // 09-21 寻：选中的图点开看大图；09-28 先收键盘，不和大图打架
                                    .reorderable(u, in: $pending, dragging: $draggingPending)
                                Button { dropPending(i) } label: {   // 12-04 寻：叉叉小一号（同 CC师），点的范围照旧
                                    Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundColor(.white)
                                        .frame(width: 15, height: 15).background(Color.black.opacity(0.5), in: Circle())
                                        .padding(6).contentShape(Rectangle())
                                }.buttonStyle(.plain).offset(x: 9, y: -9)
                            }
                        }
                    }.padding(.horizontal, 2).padding(.top, 4)   // 给右上角的 × 留出头
                }
                .bounceHorizontalIfNeeded()
            }
            // 语音条（09-14 夜寻定）：输入框没唤起、没字的时候**长按输入行**开录，输入行原地换成音量条＋秒数（卡不变高），
            // 字在上方的小卡里边说边长；上滑取消；松手字落进这里，改不改都行，点 ↑ 发。长按由一层透明盖子接（不抢短按：短按仍是唤起输入）
            ZStack {
                Composer(text: $draft, focused: $composerFocused, placeholder: activeReplies == nil ? "Chat with…" : "Reply…")      // 字同她的气泡（Lora→宋体）、行距 1.5、光标赤陶 40%
                    .opacity(rec.recording ? 0 : 1)
                    // 盖子挂成 overlay（和输入框一样大）——构建 226 把它当 ZStack 兄弟放，Color.clear 把能占的都占了，输入卡撑成半屏（寻验）
                    .overlay {
                        if !composerFocused && draft.isEmpty && voiceDraft == nil && !model.sending {
                            Color.clear.contentShape(Rectangle())
                                .onTapGesture { composerFocused = true }
                                .gesture(LongPressGesture(minimumDuration: 0.2).sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))   // 09-15 寻：0.35 太长
                                    .onChanged { v in
                                        switch v {
                                        case .second(true, let drag):
                                            if !holdStarted { holdStarted = true; startHold() }
                                            let m = Self.holdMode(drag?.translation ?? .zero)
                                            let c = m == .cancel, e = m == .edit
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
                // 选图走自己弹的 PHPicker：弹出前把 tint 钉成赤陶（寻验 09-04：SwiftUI 的 PhotosPicker 头一回弹出来右上角是系统蓝）
                // 09-21 寻：「+」不再直接弹相册（常误触）——弹「拍照」「相册」两项。
                // 二回：系统菜单（Menu）宽度定死 250，两个短词右边空一大截、改不了；popover 气泡寻嫌不好看——
                // 照系统菜单的样子自己画一块（圆角 13、毛玻璃、44 高一行、字左图标右、细线分隔、无箭头），只把宽收到内容宽，
                // 挂在「+」正上方（锚点走 anchorPreference，overlay 画在最外层，不被输入卡裁）
                Button { tapPlus() } label: {
                    Image("plus").renderingMode(.template).resizable().frame(width: 17, height: 17).foregroundColor(Theme.text)
                        .rotationEffect(.degrees(plusOpen ? 45 : 0))   // 开着时转成 ×，再点收起（11-24）
                        .frame(width: 36, height: 36).background(Theme.attachBg, in: Circle())
                        .contentShape(PlusHit(typing: composerFocused))
                }
                .buttonStyle(.plain)
                .padding(.leading, -4)
                // 松手后的语音小签：麦克风＋秒数，× 丢掉（字和音频一起丢）
                if let vd = voiceDraft {
                    HStack(spacing: 6) {
                        Image("mic").renderingMode(.template).resizable().frame(width: 12, height: 12).foregroundColor(Theme.text)
                        Text("\(Int(vd.dur.rounded()))″").font(Theme.mono(12.5, weight: .medium)).foregroundColor(Theme.text)
                        Button { discardVoiceDraft() } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundColor(Theme.muted).frame(width: 18, height: 18)
                        }.buttonStyle(.plain)
                    }
                    .padding(.leading, 10).padding(.trailing, 4).frame(height: 28)
                    .background(Theme.userBubble, in: Capsule())
                }
                Spacer()
                Button {
                    if model.sending { model.stop() } else if canSend { sendNow() }
                } label: {
                    Group {
                        if model.sending {
                            RoundedRectangle(cornerRadius: 3).fill(Theme.text).frame(width: 12, height: 12)
                        } else if canSend {
                            Text("↑").font(Theme.ui(17, weight: .medium)).foregroundColor(.white)   // 照网页 #send .arr
                        } else {
                            Image("wav").renderingMode(.template).resizable().frame(width: 25, height: 25)
                                .foregroundColor(Theme.sendIdleFg)                              // 网页那份 SVG 原件
                        }
                    }
                    .frame(width: 36, height: 36)
                    .background(model.sending ? Theme.attachBg : (canSend ? Theme.accent : Theme.sendIdle), in: Circle())
                    .animation(.easeInOut(duration: 0.2), value: canSend)
                }
                .buttonStyle(.plain)   // 不用 .disabled：plain 样式会把禁用态压灰（寻验：黑钮变灰）
            }
        }
        .padding(EdgeInsets(top: pending.isEmpty ? 18 : 10, leading: 18, bottom: 10, trailing: 14))   // 上面拉高一点（寻验 41）；有图时收紧（寻 12-04）
        // 投影只挂在卡底那张纸上（挂整张卡会给里面的 UIKit 输入框各描一圈晕）
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.composer)
            .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
            .shadow(color: Color.black.opacity(0.09), radius: 19, y: 14))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Theme.hairRing, lineWidth: 1.5))
        // 整张卡都算输入框（寻验 85）：点卡上文字以外的空白不收键盘，反而把焦点给输入框——选字时误触上沿不再退出
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture { if !composerFocused { composerFocused = true } }
        .background(GeometryReader { g in
            Color.clear.onAppear { KeyboardDismisser.keep["composer"] = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { r in KeyboardDismisser.keep["composer"] = r }
        })
        .padding(.horizontal, 10).padding(.top, 0).padding(.bottom, 8)   // 消息区到输入卡＝网页 #messages padding-bottom 10，别再叠
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty }
    /// 撤掉待发的第 i 张（连它的 Live 视频、原图）
    private func dropPending(_ i: Int) {
        guard pending.indices.contains(i) else { return }
        let u = pending[i]
        if let v = pendingLive.removeValue(forKey: u) { try? FileManager.default.removeItem(at: v) }
        liveOn.remove(u); pendingOrig[u] = nil; pending.remove(at: i)
    }
    enum PlusAction { case camera, album }
    private func tapPlus() {
        composerFocused = false
        withAnimation(.plusPanel) { plusOpen.toggle() }
    }
    /// 「+」面板（11-24 寻定学小鲸鱼，替掉 09-21 那块小菜单）：输入卡下面一排最近照片（勾了「添加 n 张」）＋拍照／相册两格
    private func attachPanel(_ active: Bool) -> some View {
        AttachPanel(max: 4 - pending.count, live: true,
                    selected: stripPick.filter { pending.contains($0.value) }.map(\.key),
                    onCamera: { pick(.camera) }, onAlbum: { pick(.album) },
                    onPick: { id, p in
                        Task {
                            let before = pending.count
                            await addImages([p])
                            if pending.count > before, let u = pending.last { stripPick[id] = u }
                        }
                    },
                    onUnpick: { id in
                        if let u = stripPick.removeValue(forKey: id), let i = pending.firstIndex(of: u) { dropPending(i) }
                    }, active: active)
    }
    private func pick(_ a: PlusAction) {
        withAnimation(.plusPanel) { plusOpen = false }
        switch a {
        case .camera: CameraBridge.shared.present { img in Task { await addImages([.init(image: img, orig: img.jpegData(compressionQuality: 0.92).map { ($0, "jpg") })]) } }   // 拍的照原尺寸存一份 jpg 当原图
        case .album: PhotoPickerBridge.shared.present(max: 4 - pending.count) { imgs in Task { await addImages(imgs) } }
        }
    }
    /// 长按输入行：问一次权限（只第一次会弹），起录
    private func startHold() {
        guard !model.sending, !model.transcribing, !rec.recording else { return }
        composerFocused = false
        Task {
            if await rec.requestPermission() {
                if !holdStarted { return }                       // 权限弹窗期间手已经松了
                if !rec.start() { alerts.push(AlertsModel.Strip(icon: "mic", title: "录不了音", en: false, msg: "麦克风起不来，再试一次。", kind: "voice")) }
            } else {
                alerts.push(AlertsModel.Strip(icon: "mic", title: "没有麦克风权限", en: false, msg: "到 设置 → Keep → 麦克风 打开，就能按住说话了。", kind: "voice"))
            }
        }
    }
    enum HoldMode { case send, edit, cancel }
    /// 手指位置→意图（A 版）：左滑 60 取消（上滑也算），右滑 60 编辑，其余松手就发
    private static func holdMode(_ t: CGSize) -> HoldMode { (t.width < -60 || t.height < -60) ? .cancel : (t.width > 60 ? .edit : .send) }
    /// 松手：取消＝作废；不到 1 秒＝当没录；发＝立刻传音频＋发出；编辑＝字落进输入框、键盘升起、留一个语音小签，等她点 ↑。
    /// 没听出字（识别没连上）时不能直接发，退成编辑态让她打字补
    private func endHold(_ mode: HoldMode) {
        guard rec.recording else { return }
        if mode == .cancel { rec.cancel(); UIImpactFeedbackGenerator(style: .light).impactOccurred(); return }
        Task {
            guard let r = await rec.finish() else { UIImpactFeedbackGenerator(style: .light).impactOccurred(); return }
            if let old = voiceDraft { try? FileManager.default.removeItem(at: old.file) }
            if mode == .send && !r.2.isEmpty {
                let imgs = pending, vids = takeLives(), ogs = pendingOrig; pending = []; pendingOrig = [:]; stripPick = [:]
                if plusOpen { withAnimation(.plusPanel) { plusOpen = false } }   // 09-21 寻：已选的图随语音一起走
                model.sendVoice(file: r.0, dur: r.1, text: r.2, orig: rec.rawText, images: imgs, videos: vids, origs: ogs)   // orig＝识别原文（字典改之前），学编辑用
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                return
            }
            voiceDraft = VoiceDraft(file: r.0, dur: r.1, orig: rec.rawText)
            draft = r.2
            if r.2.isEmpty { alerts.push(AlertsModel.Strip(icon: "mic", title: "没听出字", en: false, msg: (rec.asrState.isEmpty ? "" : rec.asrState + "，") + "可以直接打字补上，音频还在。", kind: "voice")) }
            composerFocused = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
    private func discardVoiceDraft() {
        if let vd = voiceDraft { try? FileManager.default.removeItem(at: vd.file) }
        voiceDraft = nil; draft = ""
    }

    /// 只把点亮了的 Live 视频交出去，没点亮的临时文件当场删（11-07）
    private func takeLives() -> [String: URL] {
        var out: [String: URL] = [:]
        for (u, v) in pendingLive { if liveOn.contains(u) { out[u] = v } else { try? FileManager.default.removeItem(at: v) } }
        pendingLive = [:]; liveOn = []
        return out
    }

    private func sendNow() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = pending, vids = takeLives(), ogs = pendingOrig
        draft = ""; pending = []; pendingOrig = [:]; stripPick = [:]
        composerFocused = false
        if plusOpen { withAnimation(.plusPanel) { plusOpen = false } }   // 发出去就收「+」面板（寻 11-25）
        if let vd = voiceDraft, !t.isEmpty {
            voiceDraft = nil
            model.sendVoice(file: vd.file, dur: vd.dur, text: t, orig: vd.orig, images: imgs, videos: vids, origs: ogs)   // 09-21 寻：带图也是语音条，图一起走
            return
        }
        if let vd = voiceDraft { try? FileManager.default.removeItem(at: vd.file); voiceDraft = nil }   // 字全删了只剩图：当普通消息发，音频不要了
        model.send(text: t, images: imgs, videos: vids, origs: ogs)
    }

    /// 列表末尾的那一行（懒列表的「到底」锚点按估算高度定位，最后一行没排出来就停在它上头——寻验：最后一条克的话总看不见）
    private var lastId: String? {
        if model.live != nil { return "live" }
        return model.items.last?.id
    }
    /// 到底：先让 SwiftUI 滚到最后一行本身（把它真排出来），再由 UIKit 按真实内容高精确钉底（含底部 10 留白）。
    /// 补钉只在真的没到底时才动（寻验：开屏后界面上下弹几下＝反复重滚）。
    private func scrollBottom(_ proxy: ScrollViewProxy, animated: Bool = false) {
        // 一律滚到「bottom」锚（列表底部留白之下）：滚末行会把底下 10pt 留白挤出去，随后 pinBottom 又按真实内容高拨回，
        // 开屏就是 1542→1552→1542→1552 那几下（sim-97 轨迹实录；寻早前「界面弹几下」）。列表已是非懒 VStack，锚点位置是真的
        let go = { proxy.scrollTo("bottom", anchor: .bottom) }
        if animated { withAnimation(.easeOut(duration: 0.25)) { go() } } else { go() }
        for d in [0.05, 0.2, 0.5, 1.0] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { pinBottom() } }
    }
    private func pinBottom() {
        guard let sv = ScrollObserver.view("chat") else { return }
        let inset = sv.adjustedContentInset
        let maxY = sv.contentSize.height - sv.bounds.height + inset.bottom
        if maxY > -inset.top, abs(sv.contentOffset.y - maxY) > 1 { sv.setContentOffset(CGPoint(x: 0, y: maxY), animated: false) }
    }

    /// 选图 → 长边 1568 的 jpeg dataURL（Anthropic 最优尺寸），最多 4 张。
    private func addImages(_ imgs: [PhotoPickerBridge.Picked]) async {
        for pk in imgs {
            let ui = pk.image
            guard pending.count < 4 else { break }
            let L: CGFloat = 1568
            let s = min(1, L / max(ui.size.width, ui.size.height))
            let size = CGSize(width: (ui.size.width * s).rounded(), height: (ui.size.height * s).rounded())
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
            let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in ui.draw(in: CGRect(origin: .zero, size: size)) }
            if let jpg = img.jpegData(compressionQuality: 0.85) {
                let u = "data:image/jpeg;base64," + jpg.base64EncodedString()
                if let v = pk.live { pendingLive[u] = v }
                if let o = pk.orig { pendingOrig[u] = o }
                withAnimation(.plusPanel) { pending.append(u) }   // 缩略图那排长出来跟着曲线走，不一下顶高输入框（11-27 寻）
            }
        }
    }
}

/// 「+」按钮在屏上的位置（给自画菜单定位用）
struct PlusAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// 视口尺寸一变就把底边锚住（iOS 18 起有这个开关）：键盘起/收时最后一行跟着键盘走，和系统同一条曲线
struct BottomAnchor: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.defaultScrollAnchor(.bottom, for: .sizeChanges) } else { content }
    }
}

/// 系统选图器自己弹（PHPicker 是别的进程画的远程视图，只认弹出前钉在它 view 上的 tintColor）
@MainActor
/// 相机（09-21 寻：在 Keep 里直接拍一张给克）：系统相机整页弹出，拍完回一张 UIImage；模拟器没相机就什么都不做
final class CameraBridge: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    static let shared = CameraBridge()
    private var done: ((UIImage) -> Void)? = nil
    func present(done: @escaping (UIImage) -> Void) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera), let top = PhotoPickerBridge.topVC() else { return }
        let p = UIImagePickerController()
        p.sourceType = .camera; p.cameraCaptureMode = .photo; p.delegate = self
        p.view.tintColor = Theme.uiScrollTint
        self.done = done
        top.present(p, animated: true)
    }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        let cb = done; done = nil
        if let ui = (info[.editedImage] ?? info[.originalImage]) as? UIImage { cb?(ui) }
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done = nil; picker.dismiss(animated: true) }
}

final class PhotoPickerBridge: NSObject, PHPickerViewControllerDelegate {
    static let shared = PhotoPickerBridge()
    /// 选出来的一张：静图＋（是 Live 的话）那 3 秒视频的临时文件（11-06）
    struct Picked { var image: UIImage; var live: URL? = nil; var orig: (Data, String)? = nil }   // orig＝原样文件＋扩展名（11-06）
    private var done: (([Picked]) -> Void)? = nil
    private var wantLive = true   // CC师 页只要静图，不取视频
    /// filter（11-06）：相册「换成 Live」只列 Live 图
    func present(max: Int, live: Bool = true, filter: PHPickerFilter = .images, done: @escaping ([Picked]) -> Void) {
        wantLive = live
        guard max > 0, let top = Self.topVC() else { return }
        var cfg = PHPickerConfiguration(photoLibrary: .shared())
        cfg.selectionLimit = max; cfg.filter = filter
        cfg.preferredAssetRepresentationMode = .current   // 原图照手机上的原样给（HEIC 不转 JPEG，11-06）
        // 09-22 寻：半屏时系统把「添加」藏在顶栏里，非拉到全屏才能确定——改成嵌入式：选择器塞进我们自己的容器，
        // 每勾一张就回调（continuous），顶上自己画「取消 / 完成(n)」，半屏就能确定。iOS 17 起才有嵌入式，老系统照旧整页弹
        if #available(iOS 17, *) {
            cfg.selection = .continuousAndOrdered
            cfg.disabledCapabilities = [.selectionActions]
            cfg.edgesWithoutContentMargins = .all
            let p = PHPickerViewController(configuration: cfg)
            p.delegate = self
            top.view.window?.tintColor = Theme.uiScrollTint
            p.view.tintColor = Theme.uiScrollTint
            self.done = done
            self.current = []
            let host = EmbeddedPickerVC(picker: p, onCancel: { [weak self] in
                self?.done = nil; self?.current = []
            }, onDone: { [weak self] in
                guard let self else { return }
                let cb = self.done; self.done = nil
                let results = self.current; self.current = []
                Task { @MainActor in
                    var imgs: [Picked] = []
                    for r in results { if let ui = await Self.load(r.itemProvider) { imgs.append(Picked(image: ui, live: self.wantLive ? await LiveExtract.video(r.itemProvider) : nil, orig: self.wantLive ? await OrigExtract.data(r.itemProvider) : nil)) } }
                    cb?(imgs)
                }
            })
            // 09-22 寻二回：系统 sheet 不满屏时（iOS 26 起）自带浮起卡片样——两侧、底部都离开屏幕边还带描边，
            // 从外面改不掉；改成自己画贴边抽屉（四分之三高、只圆上角、升降/下拉自己动画）
            host.modalPresentationStyle = .overFullScreen
            top.present(host, animated: false) {
                p.view.tintColor = Theme.uiScrollTint.withAlphaComponent(0.99)
                p.view.tintColor = Theme.uiScrollTint
            }
            return
        }
        let p = PHPickerViewController(configuration: cfg)
        p.delegate = self
        // 勾勾、右上角「完成」都用赤陶（寻：橙色好看，不要系统蓝）。远程视图连上来有先有后：
        // 弹出前钉一次，弹完再拨一次（换个值再换回来，逼它把 tint 再发一遍）——寻验 09-04 二回：只钉一次时头一回还是蓝
        top.view.window?.tintColor = Theme.uiScrollTint
        p.view.tintColor = Theme.uiScrollTint
        self.done = done
        // 09-21 寻：选图页整页升起来又慢又重——改成半屏抽屉（同网页里那种），往上拖到全屏；相册的格子照旧
        if UIDevice.current.userInterfaceIdiom == .pad {
            p.modalPresentationStyle = .formSheet   // iPad：居中整张表单，半屏档在横屏上会被截一半（11-24 寻：怪怪的）
        } else if let sp = p.sheetPresentationController {
            sp.detents = [.medium(), .large()]
            sp.selectedDetentIdentifier = .medium
            sp.prefersGrabberVisible = true
        }
        top.present(p, animated: true) {
            p.view.tintColor = Theme.uiScrollTint.withAlphaComponent(0.99)
            p.view.tintColor = Theme.uiScrollTint
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                p.view.tintColor = Theme.uiScrollTint.withAlphaComponent(0.99)
                p.view.tintColor = Theme.uiScrollTint
            }
        }
    }
    /// 嵌入式下每勾一张系统就回调一次，这里只记住当前勾了什么，等她点「完成」再取
    private var current: [PHPickerResult] = []
    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        Task { @MainActor in
            if #available(iOS 17, *), let host = picker.parent as? EmbeddedPickerVC {
                self.current = results
                host.setCount(results.count)
                return
            }
            picker.dismiss(animated: true)
            let cb = self.done; self.done = nil
            var imgs: [Picked] = []
            for r in results { if let ui = await Self.load(r.itemProvider) { imgs.append(Picked(image: ui, live: self.wantLive ? await LiveExtract.video(r.itemProvider) : nil, orig: self.wantLive ? await OrigExtract.data(r.itemProvider) : nil)) } }
            cb?(imgs)
        }
    }
    private static func load(_ ip: NSItemProvider) async -> UIImage? {
        guard ip.canLoadObject(ofClass: UIImage.self) else { return nil }
        return await withCheckedContinuation { c in
            ip.loadObject(ofClass: UIImage.self) { o, _ in c.resume(returning: o as? UIImage) }
        }
    }
    static func topVC() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var vc = (scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first)?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }
}

/// 嵌入式选图容器：顶栏「取消 ｜ 相册 ｜ 完成」自己画，下面整块是系统选择器（勾选格子照旧系统的）
@available(iOS 17, *)
final class EmbeddedPickerVC: UIViewController, UIGestureRecognizerDelegate {
    private let picker: PHPickerViewController
    private let onCancel: () -> Void
    private let onDone: () -> Void
    private let doneBtn = UIButton(type: .system)
    init(picker: PHPickerViewController, onCancel: @escaping () -> Void, onDone: @escaping () -> Void) {
        self.picker = picker; self.onCancel = onCancel; self.onDone = onDone
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// 自己画的抽屉：dim 是后面那层暗、panel 是贴边的四分之三高面板（只圆上角）
    private let dim = UIView()
    private let panel = UIView()
    private var panelHeight: NSLayoutConstraint?
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        dim.alpha = 0
        dim.translatesAutoresizingMaskIntoConstraints = false
        dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dimTap)))
        view.addSubview(dim)
        panel.backgroundColor = UIColor(Theme.bg)
        panel.layer.cornerRadius = 36
        panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        panel.clipsToBounds = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        // 横线：寻 09-22 定留（选 2），但要照参考图的粗细长度——约 58×3、离顶 8，浅灰
        let grab = UIView()
        grab.backgroundColor = Theme.uiDyn(0xC9C9CD, 0x5A5A5E)
        grab.layer.cornerRadius = 1.5
        grab.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(grab)
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(bar)
        // 下拉关（＝取消）：手势挂面板上，但只认从头部（横线＋圆钮那 84）起手的，格子区留给选择器自己滚
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        panel.addGestureRecognizer(pan)
        // 09-22 寻发来系统全屏态的头做参考：左圆圈 ✕、右圆圈 ✓（勾了赤陶、没勾灰），中间那些字和「照片／精选集」她说没用，不画
        // 两只都是 iOS 26+ 的玻璃圆钮（寻 09-22 二回：「注意看，叉叉勾勾都是玻璃UI」）；老系统兜底平圆
        let cancel = UIButton(type: .system)
        GlassButton.style(cancel, symbol: "xmark", size: 17, weight: .regular, fill: nil, fg: Theme.uiText)   // 09-22 寻：叉 18 太大→16 又小了一点→17
        cancel.addAction(UIAction { [weak self] _ in self?.cancelTap() }, for: .touchUpInside)
        doneBtn.addAction(UIAction { [weak self] _ in self?.doneTap() }, for: .touchUpInside)
        setCount(0)
        for b in [cancel, doneBtn] { b.translatesAutoresizingMaskIntoConstraints = false; bar.addSubview(b) }
        addChild(picker)
        picker.view.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(picker.view)
        picker.didMove(toParent: self)
        // 09-22 寻二回：系统选择器自己顶上有 16 的灰内距（edgesWithoutContentMargins 关不掉）——把它顶到圆钮底下，
        // 再用一条和面板同色的 16 高盖条压住：圆钮到格子正好留 16，而且是面板色不是灰
        let cover = UIView()
        cover.backgroundColor = UIColor(Theme.bg)
        cover.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(cover)
        panel.bringSubviewToFront(bar)   // 09-22 寻：圆钮的玻璃阴影伸到栏底下被盖条一刀切平——栏放最上层，阴影能落到格子上
        let h = panel.heightAnchor.constraint(equalTo: view.safeAreaLayoutGuide.heightAnchor, multiplier: 0.75)
        panelHeight = h
        NSLayoutConstraint.activate([
            dim.topAnchor.constraint(equalTo: view.topAnchor), dim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dim.leadingAnchor.constraint(equalTo: view.leadingAnchor), dim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // 面板：贴两侧贴底，可见部分（底部安全区以上）占安全区高的四分之三
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            h,
            grab.topAnchor.constraint(equalTo: panel.topAnchor, constant: 8),
            grab.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            grab.widthAnchor.constraint(equalToConstant: 58), grab.heightAnchor.constraint(equalToConstant: 3),
            bar.topAnchor.constraint(equalTo: panel.topAnchor, constant: 26),
            bar.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 42),
            cancel.widthAnchor.constraint(equalToConstant: 42), cancel.heightAnchor.constraint(equalToConstant: 42),
            cancel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 18),
            cancel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            doneBtn.widthAnchor.constraint(equalToConstant: 42), doneBtn.heightAnchor.constraint(equalToConstant: 42),
            doneBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -18),
            doneBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            picker.view.topAnchor.constraint(equalTo: bar.bottomAnchor),
            picker.view.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            picker.view.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            picker.view.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            cover.topAnchor.constraint(equalTo: bar.bottomAnchor),
            cover.heightAnchor.constraint(equalToConstant: 16),
            cover.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
        ])
    }
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        panelHeight?.constant = view.safeAreaInsets.bottom   // 面板延到屏幕底，底部安全区那截算额外的
    }
    /// 升起：面板先藏在屏幕底下，出现后弹上来；暗层同步淡入
    private var shown = false
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.layoutIfNeeded()
        panel.transform = CGAffineTransform(translationX: 0, y: panel.bounds.height)
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !shown else { return }
        shown = true
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.4) {
            self.panel.transform = .identity
            self.dim.alpha = 1
        }
    }
    /// 落下：面板滑回屏幕底，暗层淡出，然后不带动画地撤掉这个 VC
    private func slideOut() {
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseIn]) {
            self.panel.transform = CGAffineTransform(translationX: 0, y: self.panel.bounds.height)
            self.dim.alpha = 0
        } completion: { _ in self.dismiss(animated: false) }
    }
    @objc private func dimTap() { cancelTap() }
    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let dy = g.translation(in: view).y
        switch g.state {
        case .changed:
            panel.transform = CGAffineTransform(translationX: 0, y: max(0, dy))
        case .ended, .cancelled:
            if dy > panel.bounds.height / 3 || g.velocity(in: view).y > 900 {
                cancelTap()
            } else {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) { self.panel.transform = .identity }
            }
        default: break
        }
    }
    /// 没勾：灰底玻璃白勾；勾了：赤陶玻璃白勾（参考图两态，寻 09-22 三回：「参考图是灰底白勾哦」）
    private static let grayGlass = Theme.uiDyn(0xCFCFCF, 0x4A4A47)
    private var count = 0
    func setCount(_ n: Int) {
        count = n
        // 不走 isEnabled（系统会把禁用态的勾压暗，寻要的是纯白勾），没勾时点了不做事
        GlassButton.style(doneBtn, symbol: "checkmark", size: 18, weight: .medium, fill: n > 0 ? Theme.uiScrollTint : Self.grayGlass, fg: .white)   // 09-22 寻：20 稍大→18
    }
    private var settled = false
    private func cancelTap() { guard !settled else { return }; settled = true; onCancel(); slideOut() }
    private func doneTap() { guard count > 0, !settled else { return }; settled = true; onDone(); slideOut() }
    /// 只认从头部（横线＋圆钮区，顶上 84）起手的下拉；格子区的手势归选择器
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let p = g as? UIPanGestureRecognizer else { return true }
        return p.location(in: panel).y < 84 && p.velocity(in: panel).y > 0
    }
    /// 手指把抽屉拖下去关掉＝取消
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !settled { settled = true; onCancel() }
    }
}

/// 网页壳全屏（书架/相册/留言板/记忆/档案等长尾页先留网页），顶上一条「‹ 聊天」回来。
struct WebShellScreen: View {
    let onLogout: () -> Void
    var onBack: () -> Void = {}
    var openDrawer = true
    var deepLink = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { onBack(); dismiss() } label: {
                    BackChevron()
                }.buttonStyle(.plain).padding(.leading, -8)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.bg)
            ShellView(token: Keychain.token ?? "", openDrawer: openDrawer, deepLink: deepLink, onLogout: { onBack(); dismiss(); onLogout() })
                .ignoresSafeArea(edges: .bottom)
                .ignoresSafeArea(.keyboard)
        }
        .background(Theme.bg.ignoresSafeArea())
    }
}


/// 发送键无字态的声波（照网页 SVG viewBox 0 0 36 36，六根圆头竖线，铺满 36 圆）
struct WaveIcon: View {
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            let k = size.width / 36
            var p = Path()
            for (x, y0, y1) in [(5.37, 16.24, 19.77), (10.38, 13.32, 22.68), (15.39, 9.13, 26.87),
                                (20.4, 13.32, 22.68), (25.46, 10.59, 25.42), (30.47, 16.24, 19.77)] {
                p.move(to: CGPoint(x: x * k, y: y0 * k)); p.addLine(to: CGPoint(x: x * k, y: y1 * k))
            }
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2.3 * k, lineCap: .round))
        }
        .frame(width: 36, height: 36)
    }
}

/// 玻璃圆钮（iOS 26+ 玻璃，老系统平圆）：选图抽屉、文件预览共用
enum GlassButton {
    /// fill 为 nil＝素玻璃（✕ 用）；给了颜色＝实色玻璃
    static func style(_ b: UIButton, symbol: String, size: CGFloat, weight: UIImage.SymbolWeight, fill: UIColor?, fg: UIColor) {
        let img = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
        if #available(iOS 26, *) {
            var c: UIButton.Configuration = fill == nil ? .glass() : .prominentGlass()
            c.cornerStyle = .capsule
            c.image = img
            c.baseForegroundColor = fg
            if let fill { c.baseBackgroundColor = fill }
            b.configuration = c
            b.tintColor = fill ?? fg
        } else {
            b.setImage(img, for: .normal)
            b.tintColor = fg
            b.backgroundColor = fill ?? UIColor(Theme.menuFill)
            b.layer.cornerRadius = 21
        }
    }
}
