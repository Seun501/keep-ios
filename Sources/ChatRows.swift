import SwiftUI
import ImageIO

/// 消息流里的一格。规则照网页 buildRangeFrag。
enum TimelineItem {
    case daySep(String)
    case user(text: String, stamp: String, images: [String], pick: String? = nil, voice: Voice? = nil, lives: [String] = [])   // pick＝这句是点了克给的哪个选项（A/B/C）；voice＝语音条
    case ai(index: Int, msg: Msg, showUsage: Bool)
    case toolChip(String, first: Bool)   // first＝上一行不是胶囊（网页 .toolchip 负边距只在连排的头一颗吃上边）
    case ping(Msg)
    case wakeChip(String)
    case knock(text: String, stamp: String)
}

/// 带稳定 id 的一格：id＝正史下标＋该条目内序号，重建后同一条还是同一个 id（ForEach 不抖）。
struct TimelineRow: Identifiable {
    let id: String
    let item: TimelineItem
}

extension TimelineItem {
    static func build(_ msgs: [Msg], from: Int, to: Int, lastUsageIdx: Int) -> [TimelineRow] {
        var rows: [TimelineRow] = []
        var out: [TimelineItem] = []
        var cur = from
        func flush() {
            for (k, it) in out.enumerated() { rows.append(TimelineRow(id: "\(cur)-\(k)", item: it)) }
            out.removeAll()
        }
        // 注意：这里不能用 defer——`return rows` 先求值、defer 后跑，最后一条永远进不了返回值
        //（构建 28 前一直如此：克的最新一条要等下一条来了才露面，寻验「克也不回复我」的病根）
        var prevDay = from > 0 ? msgs[from - 1].localDay : ""
        // 克最近一条话末尾给的选项（她点的那句要标序号）：从渲染起点往前找最近一条克的话
        var options: [String] = []
        if let prev = msgs[..<from].last(where: { $0.role == "assistant" && !$0.isWake }) { options = Replies.split(prev.content ?? "").options }
        for i in from..<to {
            flush(); cur = i
            let m = msgs[i]
            // 克主动敲她的话（knock 工具）：自由活动里、聊天回复里都浮成一张卡（12-04 寻：聊天里那张没上屏）
            let knocks: [String] = m.role == "assistant" ? (m.toolCalls ?? []).filter { $0.shortName == "knock" }.compactMap { tc in
                guard let a = tc.function?.arguments, let d = a.data(using: .utf8),
                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      let kc = (j["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !kc.isEmpty else { return nil }
                return kc
            } : []
            let d = m.localDay
            if m.isWake {
                // 自由活动整段不上屏；只有 knock 浮出来——日期线也跟着它走（12-04 寻：清早那张被算进了前一天）
                if !knocks.isEmpty, !d.isEmpty, d != prevDay { out.append(.daySep(d)); prevDay = d }
                for kc in knocks { out.append(.knock(text: kc, stamp: TimeFmt.stamp(m.ts))) }
                continue
            }
            if !d.isEmpty, d != prevDay { out.append(.daySep(d)); prevDay = d }
            if m.role == "assistant" {
                options = Replies.split(m.content ?? "").options
                let hasText = !(m.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                // 工具行画在 AI 行里（thought 下面），有工具调用的消息即使没字没思考也要有一行
                if hasText || !m.cleanThinking.isEmpty || !(m.toolCalls ?? []).isEmpty {
                    out.append(.ai(index: i, msg: m, showUsage: i == lastUsageIdx))
                }
                for kc in knocks { out.append(.knock(text: kc, stamp: TimeFmt.stamp(m.ts))) }
            } else if m.role == "user" {
                if m.isPing { out.append(.ping(m)) }
                else if m.knock == true {
                    out.append(.user(text: m.knockText ?? m.content ?? "", stamp: "Knock · " + TimeFmt.stamp(m.ts), images: []))   // 12-21 寻：同 Watch 放时间前
                } else if let v = m.voice {
                    // 语音条：气泡画转写的字（正史 content 是「字＋小注」，小注摘掉）；手表发的时间旁标 Watch（09-15）
                    let stamp = (m.via == "watch" ? "Watch · " : "") + TimeFmt.stamp(m.ts)   // 寻 09-15：「Watch · 15:14」
                    // 09-21 寻：输入框里有图时发语音，图随语音条一起走——图照旧站在气泡外上方
                    out.append(.user(text: v.text ?? Voice.stripNote(Msg.stripWatch(m.content ?? "")), stamp: stamp, images: m.images ?? [], voice: v, lives: m.lives ?? []))
                } else {
                    let stamp = (m.via == "watch" ? "Watch · " : "") + TimeFmt.stamp(m.ts)
                    out.append(.user(text: Msg.stripWatch(m.content ?? ""), stamp: stamp, images: m.images ?? [], pick: Replies.pick(of: m.content, options: options), lives: m.lives ?? []))
                }
            }
        }
        flush()
        return rows
    }
}

extension Notification.Name {
    static let keepThinkToggled = Notification.Name("keep.thinkToggled")
    static let keepImageLoaded = Notification.Name("keep.imageLoaded")   // 消息里的图从占位块换成真图（内容长高了）
}

struct DaySepView: View {
    let day: String
    var body: some View {
        Text("· \(day) ·").font(Theme.round(12)).tracking(1).foregroundColor(Theme.muted)
            .frame(maxWidth: .infinity)
    }
}

struct UserRowView: View {
    let text: String
    let stamp: String
    let images: [String]
    var lives: [String] = []          // 与 images 对齐的 Live 视频地址（空串＝不是 Live；11-06）
    var tagNo: String? = nil          // 档案馆条数开关：#N 贴时间旁（她的气泡时间顶右，编号从左边进）
    var flash = false                 // #N 直跳：编号闪几秒
    var highlight = ""                // 检索关键词标黄
    var pick: String? = nil           // 这句是点了克给的哪个选项：时间前标「B」（寻 09-14）
    var voice: Voice? = nil           // 语音条：播放钮＋秒数＋转写的字（09-14）
    var size: CGFloat = 18            // CC师 页用 16（10-28 寻：CC 小小的）
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {   // .meta.below margin-top 4
            // 照网页 .row.user > img.att：图站在气泡外上方、素着不加修饰、贴右、圆角 26 同她的气泡、点开看大图；图下空 6
            ForEach(Array(images.enumerated()), id: \.offset) { i, u in
                StreamImage(src: u, maxW: 200, maxH: 200, radius: 26, live: i < lives.count && !lives[i].isEmpty ? lives[i] : nil).padding(.bottom, 2)
            }
            // 语气行以气泡宽为限（寻 09-15：描述不要超过气泡的长度）：CapToFirst 把第二个子视图的宽度按第一个（气泡）提
            CapToFirst(spacing: 4) {
                if let v = voice {
                    VoiceBubble(voice: v, text: text, highlight: highlight)
                } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let attr = MD.xunNS(text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n"), size: size)   // 段间靠 paragraphSpacing 8，不空整行（寻验：段间太宽）
                    RichText(attr: highlight.isEmpty ? attr : ArchiveScreen.highlight(attr, highlight))
                        .padding(.horizontal, 16).padding(.vertical, 10)   // 行框改自然高后上下对称，照网页 10/16
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .textSelection(.enabled)
                }
                if !stamp.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let t = tagNo { NoTag(t, flash: flash) }
                        if let p = pick { Text(p).font(Theme.mono(12, weight: .medium)).foregroundColor(Theme.muted).fixedSize() }   // 11-07 寻：气泡窄时「插话」被挤成竖排
                        // 语音条的语气（Gemini 听的）：灰字放时间前，不带「语气：」，和时间之间只空一格不加「·」（寻 09-14/09-15 定）
                        if let tone = voice?.tone?.trimmingCharacters(in: .whitespacesAndNewlines), !tone.isEmpty, voice?.pending != true {
                            Text(tone).font(Theme.round(12)).foregroundColor(Theme.muted).multilineTextAlignment(.trailing)
                        }
                        Text(stamp).font(Theme.round(12)).foregroundColor(Theme.muted).fixedSize()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, UIScreen.main.bounds.width * 0.16)   // max-width 84%
    }
}

/// 两个子视图竖排靠右：第一个（气泡）按自然尺寸，第二个（语气＋时间那行）提的宽度以第一个为限——语气长了就在气泡宽度内折行，
/// 不会把整行撑得比气泡还宽（寻 09-15）。第二个自己带 fixedSize 的部分（时间）照旧不折。
struct CapToFirst: Layout {
    var spacing: CGFloat = 4
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let a = subviews.first else { return .zero }
        let sa = a.sizeThatFits(proposal)
        guard subviews.count > 1 else { return sa }
        let sb = subviews[1].sizeThatFits(ProposedViewSize(width: sa.width, height: nil))
        return CGSize(width: max(sa.width, sb.width), height: sa.height + spacing + sb.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let a = subviews.first else { return }
        let sa = a.sizeThatFits(proposal)
        a.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: proposal)
        guard subviews.count > 1 else { return }
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.minY + sa.height + spacing), anchor: .topTrailing,
                          proposal: ProposedViewSize(width: sa.width, height: nil))
    }
}

/// 点开过的思考块（11-16 寻：生成中点开看，说完落成正史那条换了一个视图，又折回去了）：按思考开头的字认同一块。
enum ThinkOpened {
    private static var keys: [String] = []
    private static func key(_ t: String) -> String {
        String(t.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    }
    static func has(_ t: String) -> Bool {
        let k = key(t)
        return !k.isEmpty && keys.contains { k.hasPrefix($0) }
    }
    static func set(_ t: String, _ on: Bool) {
        let k = key(t)
        guard !k.isEmpty else { return }
        keys.removeAll { k.hasPrefix($0) || $0.hasPrefix(k) }   // 直播时点开记的是当时那几个字，后来长了照样认
        if on { keys.append(k); if keys.count > 30 { keys.removeFirst() } }
    }
}

/// 思考块：小时钟＋「Thought for Ns」，默认折叠，点开看全文。
struct ThinkView: View {
    let text: String
    let label: String
    @State private var open: Bool
    init(text: String, label: String) {
        self.text = text
        self.label = label
        _open = State(initialValue: ThinkOpened.has(text))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // 照网页 .think-head：小时钟＋一行字，没有箭头；整行都能点。不用 Button——按下会闪一下高亮（寻验 44：别花里胡哨）
            HStack(spacing: 7) {
                // 同一族线图标、同一尺寸（寻 09-09：album 和 Thought 离图标的距离不一样——SF 符号 12pt 满框、Lucide 24 视框自带 2 边距，
                // 12 框只画 10；两边都换成 14 框的 Lucide，网页 .think-head svg 也是 14）
                Image("tool-clock").renderingMode(.template).resizable().frame(width: 14, height: 14)
                Text(label).font(Theme.mono(12.5))   // 09-13 寻：和下面的工具行同款字（Cascadia），同一族两行别是两种字
            }
            .foregroundColor(Theme.muted)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                open.toggle()
                ThinkOpened.set(text, open)
                NotificationCenter.default.post(name: .keepThinkToggled, object: nil)   // 折回去时若在底，列表要跟着落回底（寻验 44）
            }
            if open {
                HStack(alignment: .top, spacing: 14) {
                    Rectangle().fill(Theme.border).frame(width: 1.5).padding(.leading, 4)
                    RichText(attr: MD.ns(text.trimmingCharacters(in: .whitespacesAndNewlines), base: Theme.uiSerif(14), bold: Theme.uiSerif(14, weight: .semibold),
                                          mono: Theme.uiMono(12, weight: .regular), color: Theme.uiMuted, lineHeight: 1.6))
                }
                .fixedSize(horizontal: false, vertical: true)   // 高度按字定，竖线跟着字走（11-24 寻 iPad：思考下面一大片留白、竖线拖到底）
                .padding(.vertical, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 档案馆的条数小签：赤陶橙实色、字号同时间戳 12、字重细一档（寻验 81）；直跳时一明一暗闪几秒；长按＝把「#N」抄进剪贴板（寻：记数字累）
struct NoTag: View {
    let t: String
    var flash: Bool
    @State private var dim = false
    @State private var copied = false
    init(_ t: String, flash: Bool) { self.t = t; self.flash = flash }
    var body: some View {
        Text(copied ? "已复制" : t).font(Theme.round(12, weight: .light)).foregroundColor(Theme.accent)
            .lineLimit(1).fixedSize()   // 12-02 寻：她的短气泡下，那行宽度按气泡提（CapToFirst），#N 被挤成一字一列、更短的整个没了；不换行、撑出去往左长
            .opacity(dim ? 0.2 : 1)
            // 闪用 .animation(value:) 驱动、且晚一拍再起：出现那一拍和推页/滚动同一笔事务，onAppear 里的 withAnimation 被吞掉，
            // 结果就是不闪、整段 25% 淡着待 4 秒再消失（寻验 81「颜色很惨淡、4 秒后消失」）。7 段收在暗、随后无动画回实色
            .animation(dim ? .easeInOut(duration: 0.5).repeatCount(7, autoreverses: true) : nil, value: dim)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.4) {
                UIPasteboard.general.string = t
                UISelectionFeedbackGenerator().selectionChanged()
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            }
            .onAppear {
                guard flash else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { dim = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.7) { dim = false }
            }
    }
}

struct AIRowView: View {
    let msg: Msg
    let showUsage: Bool
    var tagNo: String? = nil
    var flash = false
    var highlight = ""
    var afterTools = false   // 上一行是「只有工具行」的 AI 行（列表给的行距已收到 4/8）：正文顶不再 11
    var parseReplies = true  // 聊天页：末尾的 [reply: …] 摘掉不画（选项卡在输入卡上，她回过就没了，不留痕迹）；档案馆传 false＝原文照放（寻 09-14 定）
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {   // 照网页：.think 下空 4，.bubble 上下各 11，.metarow 再空 5
            let th = msg.cleanThinking
            if !th.isEmpty {
                ThinkView(text: th, label: msg.thinkSecs.map { "Thought for \(String(format: "%.1f", $0))s" } ?? "Thought")
                    .padding(.bottom, 4)
            }
            // 工具行紧贴在 thought 下面、同一族（寻 09-08：A 社式）——不再单独占一行列表项（那样上下各隔 22）
            let tools = msg.toolCalls ?? []
            let parsed = parseReplies ? Replies.split(msg.content ?? "") : Replies.Parsed(msg.content ?? "", [])
            let hasBody = !(msg.images ?? []).isEmpty || !parsed.text.isEmpty
            // 同一条里既有正文又有工具调用＝克先说了话再调工具（内容块顺序就是 text→tool_use），
            // 工具行画在正文**后面**（09-12 寻验：写到一半调的工具，行跑到正文上头去了，和直播时的顺序对不上）
            if hasBody {
                VStack(alignment: .leading, spacing: 8) {
                    // 照网页 .bubble img.att：克递来的相册照片 200 上限、圆角 12、点开看大图
                    ForEach(Array((msg.images ?? []).enumerated()), id: \.offset) { _, u in
                        StreamImage(src: u, maxW: 200, maxH: 200, radius: 12)
                    }
                    if !parsed.text.isEmpty {
                        let c = parsed.text
                        KeMarkdown(text: c, highlight: highlight)   // 有表格时拆成 富文本＋格子＋富文本（09-21）
                    }
                }
                // 上一行以工具行收尾：正文宋体行高+1.6 行距自带 ~13 顶空，行距 9-2+13≈20；正文后面还有工具行时下沿 9（寻 09-13：夹在文中的工具行上下太窄）
                .padding(.top, afterTools ? -2 : 11).padding(.bottom, tools.isEmpty ? 11 : 9)
            }
            // 间距（寻 09-08 夜）：离 thought 太近、离正文太远 → 两头都 10：thought 头自带 2+4，工具行再上 4；连排工具行之间照旧 4
            ForEach(Array(tools.enumerated()), id: \.offset) { i, tc in
                ToolChipView(name: tc.shortName, done: true, inRow: true)
                    .padding(.top, (i == 0 && !hasBody && !th.isEmpty) ? 4 : 0)
                    .padding(.bottom, i == tools.count - 1 ? 0 : 4)
            }
            if msg.toolCalls == nil {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(TimeFmt.stamp(msg.ts)).font(Theme.round(12)).foregroundColor(Theme.muted)
                    if let t = tagNo { NoTag(t, flash: flash) }
                    if showUsage, let u = msg.usage, let it = u.inputTokens {
                        (Text(String(it) + " tokens · ").foregroundColor(Theme.muted)   // 拼字符串：Text 插值 Int 会自动加千分逗号（寻：不要逗号）
                         + Text("cache " + String(u.cachedTokens ?? 0)).foregroundColor(Theme.cacheTint))
                            .font(Theme.round(11.5))
                    }
                }
                .padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 只有工具行、没正文的 AI 行（正史里工具调用和正文是两条，这是常态）：09-08 曾在这里吃 -31 负边距压掉列表行距 22——
        // 寻验 09-09「工具+思考+工具+思考 第三四段叠在一起」：后一条以 thought 打头时 22-31+2＝-7，thought 头压到工具行上。
        // 负边距废止：行距改由列表按「上一行是不是只有工具行」给（ChatScreen.gapBefore：thought 打头 8、正文打头 4）
    }
}

struct ToolChipView: View {
    let name: String
    let done: Bool
    var first = true
    var inRow = false   // true＝画在 AI 行里（thought 下面），不吃负边距；false＝直播段里单独一项
    /// 工具名 → 中文动作（寻 09-08：胶囊跟 thought 是同一族，A 社式一行小字；不认识的名字原样显示）
    static let labels: [String: String] = [
        "note": "翻了留言板", "breath": "回忆了一下", "hold": "记了一笔", "feel": "记了一点感受", "trace": "修了一条记忆",
        "digest": "回看了最近的记忆", "narrative": "翻了叙事", "root": "翻了笔记本", "album": "翻了相册", "surf": "去冲浪了",
        "web": "查了网页", "weather": "看了天气", "knock": "敲了敲她", "letter": "写了信", "book": "翻了书架",
        "darkroom": "进了暗室", "wake_me": "定了个闹钟", "health": "看了她的身体", "archive": "翻了档案馆",
        "diary": "翻了日记本", "door": "动了门", "greet": "换了开屏句",
    ]
    /// 每个工具一枚线图标（寻 09-08 点的「小扳手」：各工具找合适的 SVG；同 24 视框、1.7 描边一族），没对上的用扳手
    static let icons: [String: String] = [
        "note": "tabNotes", "letter": "tabLetters", "weather": "cloud", "health": "leaf",
        "web": "tool-globe", "breath": "tool-wind", "hold": "tool-bookmark", "feel": "tool-heart", "trace": "tool-pencil",
        "digest": "tool-book-open", "narrative": "tool-scroll", "root": "tool-notebook", "album": "tool-image",
        "surf": "tool-waves", "knock": "tool-bell", "darkroom": "tool-eye-off", "wake_me": "tool-alarm",
        "archive": "tool-archive", "diary": "tool-pen", "book": "tool-library", "door": "tool-door", "greet": "tool-smile",
    ]
    var body: some View {
        // 同 ThinkView 的 .think-head：线图标 + 一行 13 宋体灰字，没有底色（寻 09-08：和 thought 同一族）
        HStack(spacing: 7) {
            Image(Self.icons[name] ?? "wrench").renderingMode(.template).resizable().frame(width: 14, height: 14)   // 同 ThinkView 的 14
            Text(name + (done ? "" : "…"))   // 寻 09-08：不写中文，工具原名（labels 留着备用）
                .font(Theme.mono(12.5))   // 09-12 寻定：换成代码块那种字（SF Mono）
        }
        .foregroundColor(Theme.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 列表行距 22 对一行小字太空：上下各吃 12 → 离上下内容 10；连排只吃一次（同网页 .toolchip 的负边距思路）
        .padding(.top, inRow ? 0 : (first ? -12 : 0)).padding(.bottom, inRow ? 0 : -12)
    }
}

/// 吃吃/睡眠/雨情小纸条（09-03 寻挑的「时间线」款）：不要底色，一行小字、前头一个线图标、两边各一截短线；
/// 图在字下面。多行时把宽度收到「行数不变的最窄」——最后一行不会只剩两三个字（寻问的）。
struct PingChipView: View {
    let msg: Msg
    var forceMeal = false
    private static let font = Theme.round(12.5)
    private static let uiFont: UIFont = Theme.uiRound(12.5)   // 09-13：Cascadia → 圆体（与 font 同源）

    private var isMeal: Bool { msg.meal == true || forceMeal }
    private var icon: String { msg.bookNote == true ? "tool-book-open" : msg.rainNote == true ? "cloud" : (msg.placeNote == true ? "pin" : (isMeal ? "bowl" : "moon")) }

    /// 文案：吃吃「12:40-寻吃了午餐：一碗豆花饭」→「12:40 午餐 · 一碗豆花饭」；雨情去掉自带的 🌧/🌤 头；
    /// 到离「14:02-寻到了学校」→「14:02 到了学校」
    private var line: String {
        let raw = (msg.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if msg.placeNote == true, let r = raw.range(of: #"^\d{1,2}:\d{2}-寻"#, options: .regularExpression) {
            return String(raw[..<r.upperBound].dropLast(2)) + " " + String(raw[r.upperBound...])
        }
        if isMeal, raw.range(of: #"^\d{1,2}:\d{2}-寻吃"#, options: .regularExpression) != nil, let dash = raw.firstIndex(of: "-") {
            let time = String(raw[..<dash])
            var rest = String(raw[raw.index(after: dash)...])      // 寻吃了午餐：… / 寻吃过了：…
            var note = ""
            if let c = rest.firstIndex(of: "：") { note = String(rest[rest.index(after: c)...]); rest = String(rest[..<c]) }
            let kind = rest.hasPrefix("寻吃了") ? String(rest.dropFirst(3)) : "吃过了"
            return time + " " + kind + (note.isEmpty ? "" : " · " + note)
        }
        var s = raw
        while let f = s.unicodeScalars.first, (f.properties.isEmoji && f.value > 0x2000) || f.value == 0xFE0F || f.value == 0x200D || f == " " {
            s.unicodeScalars.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// 行数不变的最窄宽度（二分）：字排得均匀，最后一行不孤零零
    private func balancedWidth(_ text: String, max maxW: CGFloat) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.uiFont]
        func lines(_ w: CGFloat) -> Int {
            let h = (text as NSString).boundingRect(with: CGSize(width: w, height: .greatestFiniteMagnitude),
                                                     options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil).height
            return max(1, Int((h / Self.uiFont.lineHeight).rounded()))
        }
        let n = lines(maxW)
        if n == 1 {   // 一行：就用它本来的宽，短线贴着字
            let w = (text as NSString).boundingRect(with: CGSize(width: maxW, height: .greatestFiniteMagnitude),
                                                     options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil).width
            return ceil(w) + 1
        }
        var lo = maxW * 0.45, hi = maxW
        for _ in 0..<12 {
            let mid = (lo + hi) / 2
            if lines(mid) > n { lo = mid } else { hi = mid }
        }
        return ceil(hi) + 1
    }

    var body: some View {
        let text = line
        let maxW = min(UIScreen.main.bounds.width, 430) * 0.88 - 32 - 48 - 23   // 消息区留白、两截短线、图标
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Rectangle().fill(Theme.border).frame(width: 14, height: 1)
                Image(icon).renderingMode(.template).resizable().frame(width: 13, height: 13).foregroundColor(Theme.muted)
                Text(text).font(Self.font).foregroundColor(Theme.muted).multilineTextAlignment(.center)
                    .frame(width: balancedWidth(text, max: maxW))
                Rectangle().fill(Theme.border).frame(width: 14, height: 1)
            }
            .fixedSize()
            if let u = msg.images?.first {   // 照网页 .pingchip img：宽 140 上限、圆角 10、点开看大图
                StreamImage(src: u, maxW: 140, maxH: 420, radius: 10, live: msg.lives?.first.flatMap { $0.isEmpty ? nil : $0 })
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// 各页左上角的返回键（09-13 寻验：字符「‹」在行里偏高，和旁边的日期、# 不在一条线上）：
/// 改用同族 Lucide 线条箭头（chev 转向），和档案馆翻天的细箭头一家，靠框居中对齐
struct BackChevron: View {
    var body: some View {
        Image("chev").renderingMode(.template).resizable().frame(width: 20, height: 20).rotationEffect(.degrees(90))
            .foregroundColor(Theme.muted).frame(width: 34, height: 34)
    }
}

struct WakeChipView: View {
    let hm: String
    var body: some View {
        VStack(spacing: 2) {
            Text("——··自由时间··——").font(Theme.round(12)).tracking(1.5)
            if !hm.isEmpty { Text(hm).font(Theme.round(11)) }
        }
        .foregroundColor(Theme.muted.opacity(0.85))
        .frame(maxWidth: .infinity)
    }
}

/// 克敲她的话：按空行拆成多条气泡，靠左，淡陶土底。
struct KnockRowView: View {
    let text: String
    let stamp: String
    var body: some View {
        let segs = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array((segs.isEmpty ? [text] : segs).enumerated()), id: \.offset) { _, s in
                // 行内 md 跟克正文同一路（keNS＋RichText，*斜体* 靠 TextKit 1 倾斜）（寻 12-01：knock 里斜体没出）
                RichText(attr: MD.keNS(s, size: 16, weight: .regular, color: Theme.uiKnockText))   // 12-04 寻：同 CC师 页她的气泡一样大
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.knockBg, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            if !stamp.isEmpty { Text(stamp).font(Theme.round(11)).foregroundColor(Theme.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 56)
    }
}

/// 图：dataURL 直接解，路径拼网关地址、走 GatewayImageCache 带口令头（11-07 起 /uploads 要口令，AsyncImage 带不了头）。
struct RemoteImage: View {
    let src: String
    @State private var remote: UIImage?
    var body: some View {
        if src.hasPrefix("data:"), let comma = src.firstIndex(of: ","),
           let data = Data(base64Encoded: String(src[src.index(after: comma)...])), let ui = UIImage(data: data) {
            Image(uiImage: ui).resizable().scaledToFit()
        } else if let url = URL(string: src, relativeTo: Gateway.home) {
            Group {
                if let remote { Image(uiImage: remote).resizable().scaledToFit() }
                else { Theme.panel }
            }
            .task(id: src) { remote = await GatewayImageCache.load(url) }
        } else {
            Theme.panel
        }
    }
}


/// 消息流里的图（她发的、克递的、纸条附图）：先拿到真图再按真实比例装进 maxW×maxH，圆角贴图边、贴右不居中；
/// 点一下全屏看（照网页 openImgView）。dataURL 直接解，/uploads 路径拼网关地址带口令头；解完进缓存不重解。
struct StreamImage: View {
    let src: String
    var maxW: CGFloat = 200
    var maxH: CGFloat = 200
    var radius: CGFloat = 26
    var live: String? = nil           // Live 图视频（11-06）：有就角标＋按住播
    @State private var ui: UIImage?
    init(src: String, maxW: CGFloat = 200, maxH: CGFloat = 200, radius: CGFloat = 26, live: String? = nil) {
        self.src = src; self.maxW = maxW; self.maxH = maxH; self.radius = radius; self.live = live
        _ui = State(initialValue: StreamImageCache.peek(src: src, maxPixel: max(maxW, maxH) * 3))   // 缓存里有就第一帧直接画（LazyVStack 滚回来重建行，别闪占位块）
    }
    var body: some View {
        Group {
            if let ui {
                let s = min(maxW / max(ui.size.width, 1), maxH / max(ui.size.height, 1), 1)
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                Image(uiImage: ui).resizable()
                    .frame(width: ui.size.width * s, height: ui.size.height * s)
                    .clipShape(shape).contentShape(shape)
                    .onTapGesture { ImageViewer.shared.open(src: src, live: live) }
                    .modifier(LiveHold(live: live, radius: radius))
            } else {
                Theme.panel.frame(width: min(maxW, 120), height: min(maxH, 90))
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
        }
        .task(id: src) {
            let px = max(maxW, maxH) * 3   // 按显示尺寸解（11-06）
            if let c = StreamImageCache.peek(src: src, maxPixel: px) { ui = c; return }
            ui = await StreamImageCache.load(src, maxPixel: px)
            // 09-21 寻：「进 Keep 界面不在最底」——占位块 120×90、真图最大 200×200，冷启动图片最后才到、内容长高偏移不动。
            // 通知主页：原本在底就再钉一次
            if ui != nil { NotificationCenter.default.post(name: .keepImageLoaded, object: nil) }
        }
    }
}

/// 消息流的图缓存（11-06 起按尺寸解码＋设内存上限）：气泡只按显示尺寸的 3 倍解（200pt → 600px），看大图才解整张；
/// 网关上的图走 GatewayImageCache（磁盘缓存＋内存上限 180MB）；dataURL 图在这里解，上限 80MB。
/// 此前每张小图都按 1568 整张解、只限 200 张不限内存——满了能到一两个 G，手机一热最先被杀（寻 11-06「发热时 Keep 容易被挂掉」）
enum StreamImageCache {
    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 300; c.totalCostLimit = 80 * 1024 * 1024; return c }()
    private static func key(_ src: String, _ px: CGFloat) -> NSString { "\(src)#\(Int(px))" as NSString }
    static func peek(src: String, maxPixel: CGFloat = 0) -> UIImage? {
        if !src.hasPrefix("data:"), let url = URL(string: src, relativeTo: Gateway.home) { return GatewayImageCache.peek(url, maxPixel: maxPixel) }
        return cache.object(forKey: key(src, maxPixel))
    }
    static func load(_ src: String, maxPixel: CGFloat = 0) async -> UIImage? {
        if !src.hasPrefix("data:") {
            guard let url = URL(string: src, relativeTo: Gateway.home) else { return nil }
            return await GatewayImageCache.load(url, maxPixel: maxPixel)
        }
        if let c = cache.object(forKey: key(src, maxPixel)) { return c }
        guard let comma = src.firstIndex(of: ",") else { return nil }
        let b64 = String(src[src.index(after: comma)...])
        let ui = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let d = Data(base64Encoded: b64) else { return nil }
            guard maxPixel > 0, let s = CGImageSourceCreateWithData(d as CFData, nil) else { return UIImage(data: d) }
            let o: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                                      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
            return CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary).map { UIImage(cgImage: $0) } ?? UIImage(data: d)
        }.value
        if let ui { cache.setObject(ui, forKey: key(src, maxPixel), cost: Int(ui.size.width * ui.size.height * ui.scale * ui.scale * 4)) }
        return ui
    }
}

/// 图片查看器（照网页 #imgView）：黑底 93%、图按原比例装满屏、轻点任意处关、左缘右滑关；捏合缩放同相册的看图。
/// 11-06 起能左右翻：各页把「能翻的那一串」登记进来（聊天＝她发的图、档案馆＝当天），点哪张就在含它的那串里翻；
/// 不在任何一串里的（克递的图、CC师 页的图）照旧单张看。
@MainActor
final class ImageViewer: ObservableObject {
    static let shared = ImageViewer()
    struct Gallery { var items: [GalleryItem]; var index: Int }
    @Published var image: UIImage? = nil       // 单张（CC师 页、输入框里选好的图）
    @Published var gallery: Gallery? = nil
    struct CCGallery { var sid: String; var names: [String]; var index: Int }
    @Published var cc: CCGallery? = nil        // CC师 会话里的图：整个会话连成一串左右翻（11-24 寻）
    private var scopes: [(key: String, items: [GalleryItem])] = []
    /// 登记一串（先登记的排前、后登记的先找：档案馆盖在聊天上时点档案里的图，在当天那串里翻）。
    /// 已登记过的就地换内容不挪位——聊天每次重排都会重登，不能因此跑到档案馆前头去
    func register(_ key: String, _ items: [GalleryItem]) {
        if let i = scopes.firstIndex(where: { $0.key == key }) { scopes[i].items = items } else { scopes.append((key, items)) }
    }
    func unregister(_ key: String) { scopes.removeAll { $0.key == key } }
    func open(src: String, live: String?) {
        for s in scopes.reversed() {
            if let i = s.items.firstIndex(where: { $0.src == src }) { gallery = Gallery(items: s.items, index: i); return }
        }
        gallery = Gallery(items: [GalleryItem(src: src, live: live)], index: 0)
    }
    func close() { image = nil; gallery = nil; cc = nil }
}

struct ImageViewerView: View {
    var image: UIImage? = nil
    var gallery: ImageViewer.Gallery? = nil
    var cc: ImageViewer.CCGallery? = nil
    var onClose: () -> Void
    @State private var index = 0
    @State private var drop: CGFloat = 0   // 往下拖退出的距离（黑底跟着淡）
    var body: some View {
        let items = gallery?.items ?? []
        ZStack {
            Color.black.opacity(0.93 * (1 - min(drop / 320, 1) * 0.75)).ignoresSafeArea()
            if let cc {
                ZoomPager(count: cc.names.count, index: $index, live: { _ in nil }, onTap: onClose) { i in
                    CCFullImage(sid: cc.sid, name: cc.names[i])
                }.ignoresSafeArea()
            } else if let image {
                ZoomPager(count: 1, index: .constant(0), live: { _ in nil }, onTap: onClose) { _ in
                    Image(uiImage: image).resizable().scaledToFit()
                }.ignoresSafeArea()
            } else if !items.isEmpty {
                ZoomPager(count: items.count, index: $index, live: { items[min($0, items.count - 1)].live }, onTap: onClose) { i in
                    StreamFullImage(src: items[i].src, orig: items[i].orig)
                }.ignoresSafeArea()
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            // CC师 递来的图能存进相册（12-23 寻）：右上一只分享钮，系统分享单里有「存储图像」
            if cc != nil || image != nil {
                Button { Task { await share() } } label: {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .regular)).foregroundColor(.white.opacity(0.92))
                        .frame(width: 42, height: 42).background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain).padding(.trailing, 16).padding(.top, 6)
                .opacity(1 - min(drop / 160, 1))
            }
        }
        .onPreferenceChange(ViewerDismissKey.self) { drop = $0 }
        .onAppear { index = cc?.index ?? gallery?.index ?? 0 }
        .background(EdgeSwipe(onBack: onClose))
    }
}

extension ImageViewerView {
    @MainActor func share() async {
        var img = image
        if let cc, cc.names.indices.contains(index), let d = await CCShiAPI.file(cc.sid, cc.names[index]) { img = UIImage(data: d) }
        guard let img, let top = PhotoPickerBridge.topVC() else { return }
        let vc = UIActivityViewController(activityItems: [img], applicationActivities: nil)
        if let pop = vc.popoverPresentationController { pop.sourceView = top.view; pop.sourceRect = CGRect(x: top.view.bounds.maxX - 40, y: 60, width: 1, height: 1) }   // iPad 要个锚
        top.present(vc, animated: true)
    }
}

/// dataURL 图按真实比例装进 maxW×maxH 的框里再切圆角（圆角贴着图边，不是贴着框）。
struct DataImage: View {
    let src: String
    var maxW: CGFloat = 200
    var maxH: CGFloat = 200
    var radius: CGFloat = 26
    var body: some View {
        if src.hasPrefix("data:"), let comma = src.firstIndex(of: ","),
           let data = Data(base64Encoded: String(src[src.index(after: comma)...])), let ui = UIImage(data: data) {
            let s = min(maxW / max(ui.size.width, 1), maxH / max(ui.size.height, 1), 1)
            Image(uiImage: ui).resizable()
                .frame(width: ui.size.width * s, height: ui.size.height * s)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            RemoteImage(src: src).frame(maxWidth: maxW, maxHeight: maxH)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }
}
