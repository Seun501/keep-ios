import Foundation

/// 网关接口。口令从钥匙串取；流式回复走 SSE（事件与网页同一套：start/thinking/tool/tool_done/delta/done/error）。
enum GatewayAPI {
    enum Failure: Error { case unauthorized, door(until: String, note: String), http(Int), offline }

    private static func request(_ path: String, method: String = "GET", body: Data? = nil) throws -> URLRequest {
        guard let token = Keychain.token else { throw Failure.unauthorized }
        var r = URLRequest(url: Gateway.home.appendingPathComponent(path))
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        r.timeoutInterval = 15      // 断流 15 秒就算失败（09-03：出站通道卡住时 30 秒太久，脉搏也被挡着）
        return r
    }

    private static func raw(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: try request(path, method: method, body: body))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw Failure.unauthorized }
        guard (200..<300).contains(code) else { throw Failure.http(code) }
        return data
    }

    private static func json<T: Decodable>(_ path: String, method: String = "GET", body: Data? = nil) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await raw(path, method: method, body: body))
    }

    static func latestConversationId() async throws -> String? {
        let p: ConversationsPayload = try await json("api/conversations")
        return p.conversations.first?.id
    }

    /// 门的状态（/api/notes 顺带捎回：门关着时前端画门页+拦发送）
    /// 盖布（12-09）：网关设了 PHONE_COVER_HOURS 才有；covered 时带门页那份（到几点、克挂的话、她敲的那声、他的回话）
    struct Cover: Decodable {
        var hours: String?
        var covered: Bool
        var open_until: String?
        var until: String?
        var note: String?
        var knock: Door.Words?
        var reply: Door.Words?
        var can_knock: Bool?      // 敲过了但克这会儿接不了话（额度到顶／通道全停）：网关放开再敲一声（盖布丙，12-26）
    }
    private struct DoorWrap: Decodable { var door: Door?; var cover: Cover? }
    static func door() async throws -> (door: Door?, cover: Cover?) {
        let w: DoorWrap = try await json("api/notes")
        return (w.door, w.cover)
    }

    /// 当前对话整段；解出来的同时落盘，下次冷启动先亮它
    static func conversation(_ id: String) async throws -> ConversationPayload {
        let d = try await raw("api/conversations/\(id)")
        let conv = try JSONDecoder().decode(ConversationPayload.self, from: d)
        DiskCache.write("conv.json", d)
        return conv
    }

    static func cachedConversation() -> ConversationPayload? {
        DiskCache.read("conv.json").flatMap { try? JSONDecoder().decode(ConversationPayload.self, from: $0) }
    }

    static func pulse(_ id: String) async throws -> Pulse {
        try await json("api/conversations/\(id)/pulse")
    }

    static func stop(_ id: String) async {
        let body = try? JSONSerialization.data(withJSONObject: ["conversation_id": id])
        _ = try? await URLSession.shared.data(for: try request("api/stop", method: "POST", body: body))
    }

    // MARK: - 流式聊天

    enum Event {
        case start(conversationId: String)
        case voice(tone: String, text: String)   // 语音条的语气（网关在克开口前先推，09-21）
        case thinking(String)
        case tool(String)
        case toolDone
        case delta(String)
        case done(Usage?)
        case error(String)
        case bounce(String)   // 没经过模型就被打回、网关已把她那句撤出正史：字退回输入框（10-04 寻定）
        case held(until: String)   // 额度到顶：她那句留在正史、刷新后网关递给克（12-03 寻定，只弹一张笺）
    }

    /// 发一条消息，事件按到达顺序吐出。HTTP 层的失败（401/423/其他）在第一次 yield 前以 Failure 抛出。
    /// 腾讯实时识别的连接票（签好名的 wss 地址，60 秒内用）——密钥只在网关
    private struct Ticket: Decodable { var url: String }
    static func voiceTicket() async throws -> URL {
        let t: Ticket = try await json("api/voice/ticket")
        guard let u = URL(string: t.url) else { throw Failure.http(0) }
        return u
    }

    /// 学编辑的纠错字典（原样字节，VoiceFixes 自己解、自己存）
    static func voiceFixes() async throws -> Data { try await raw("api/voice/fixes") }

    /// 语音条：m4a 整段 POST 上去落盘。transcribe=false（二版）：只存，回 {url, dur}；true（一版）：网关转写＋写语气
    static func uploadVoice(file: URL, dur: Double, transcribe: Bool = true) async throws -> Voice {
        // 秒数走 query（不能拼进 path：appendingPathComponent 会把 ? 转义成 %3F，网关 404——构建 216 寻第一条就撞上）
        guard let token = Keychain.token else { throw Failure.unauthorized }
        var comps = URLComponents(url: Gateway.home.appendingPathComponent("api/voice"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "dur", value: String(format: "%.1f", dur)), URLQueryItem(name: "transcribe", value: transcribe ? "1" : "0")]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try Data(contentsOf: file)
        req.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 60
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw Failure.unauthorized }
        guard (200..<300).contains(code) else { throw Failure.http(code) }
        return try JSONDecoder().decode(Voice.self, from: data)
    }

    static func chat(conversationId: String?, message: String, images: [String], knock: Bool = false, cover: Bool = false, voice: Voice? = nil, bounceOK: Bool = false) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var payload: [String: Any] = ["message": message, "images": images]
                    if let conversationId { payload["conversation_id"] = conversationId }
                    if knock { payload["knock"] = true }
                    if cover { payload["cover"] = true }   // 盖布门页上敲的那声（12-09）
                    if bounceOK { payload["bounce_ok"] = true }   // 告诉网关这边接得住退回；不带的（手表/网页）她那句照旧留在正史   // 敲门：门关着时寻唯一能递进来的一句（08-30 寻定）
                    if let v = voice {   // 语音条元信息随消息落正史；二版带 orig（识别原文）+annotate（让网关照定稿标记号）
                        var vd: [String: Any] = ["url": v.url, "dur": v.dur, "tone": v.tone ?? "", "text": v.text ?? message]
                        if v.annotate == true { vd["annotate"] = 1; vd["orig"] = v.orig ?? "" }
                        payload["voice"] = vd
                    }
                    let body = try JSONSerialization.data(withJSONObject: payload)
                    var req = try request("api/chat", method: "POST", body: body)
                    req.timeoutInterval = 600
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code == 401 { throw Failure.unauthorized }
                    if code == 423 {
                        var until = "", note = ""
                        var raw = Data()
                        for try await b in bytes { raw.append(b) }
                        if let j = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                           let d = j["detail"] as? [String: Any] {
                            until = d["until"] as? String ?? ""; note = d["note"] as? String ?? ""
                        }
                        throw Failure.door(until: until, note: note)
                    }
                    guard (200..<300).contains(code) else { throw Failure.http(code) }

                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: ") else { continue }
                        let jsonText = line.dropFirst(6)
                        guard let data = jsonText.data(using: .utf8),
                              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let type = d["type"] as? String else { continue }
                        switch type {
                        case "start": continuation.yield(.start(conversationId: d["conversation_id"] as? String ?? ""))
                        case "voice": continuation.yield(.voice(tone: d["tone"] as? String ?? "", text: d["text"] as? String ?? ""))
                        case "thinking": continuation.yield(.thinking(d["text"] as? String ?? ""))
                        case "tool": continuation.yield(.tool(d["name"] as? String ?? "?"))
                        case "tool_done": continuation.yield(.toolDone)
                        case "delta": continuation.yield(.delta(d["text"] as? String ?? ""))
                        case "done":
                            var u: Usage? = nil
                            if let ud = d["usage"], let udata = try? JSONSerialization.data(withJSONObject: ud) {
                                u = try? JSONDecoder().decode(Usage.self, from: udata)
                            }
                            continuation.yield(.done(u))
                        case "held": continuation.yield(.held(until: d["until"] as? String ?? ""))
                        case "error":
                            let m = d["message"] as? String ?? "出错了"
                            continuation.yield(d["bounce"] as? Bool == true ? .bounce(m) : .error(m))
                        default: break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
