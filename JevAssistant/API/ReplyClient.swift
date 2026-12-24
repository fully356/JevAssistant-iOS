import Foundation

/// The generative route: any OpenAI-compatible `/chat/completions` endpoint.
/// Drafts the 3 candidate replies, and condenses text for a contact summary.
/// Reads the reply route's config from `Prefs`.
struct ReplyClient {

    let config: ReplyConfig

    /// 1...3 varied candidate replies, optionally shaped by 1...2 speaking
    /// styles and the language of the other person's last message.
    ///
    /// With active styles, each style gets its own concurrent request (2
    /// candidates each, "前稳后放") so two styles stay genuinely distinct
    /// instead of collapsing into one blended prompt. A single style failing
    /// never kills the other; the whole call throws only if every style fails.
    ///
    /// When a knowledge context is present its background and history are
    /// prepended with an instruction to stay consistent with them and invent
    /// nothing beyond them.
    func draft(
        snapshot: ChatSnapshot,
        relationship: String,
        ctx: ChatContext?,
        voiceHint: String? = nil,
        batch: Int = 0,
        count: Int = 3,
        styles: [String] = [],
        customStyles: [String] = [],
        language: String = ReplyLanguage.auto
    ) async throws -> [String] {
        let n = min(max(count, 1), 3)
        let instructions = StyleLibrary.instructions(slots: styles, custom: customStyles)
        let langHint = ReplyLanguage.hint(snapshot: snapshot, mode: language)

        if instructions.isEmpty {
            return try await draftBatch(snapshot: snapshot, relationship: relationship, ctx: ctx,
                                        voiceHint: voiceHint, batch: batch, count: n,
                                        style: nil, langHint: langHint)
        }

        let perStyle = n == 1 ? 1 : 2
        var results = Array(repeating: [String](), count: instructions.count)
        var firstError: Error?
        try await withThrowingTaskGroup(of: (Int, Result<[String], Error>).self) { group in
            for (i, instruction) in instructions.enumerated() {
                group.addTask {
                    do {
                        let texts = try await self.draftBatch(
                            snapshot: snapshot, relationship: relationship, ctx: ctx,
                            voiceHint: voiceHint, batch: batch, count: perStyle,
                            style: instruction, langHint: langHint)
                        return (i, .success(texts))
                    } catch {
                        return (i, .failure(error))
                    }
                }
            }
            for try await (i, result) in group {
                switch result {
                case .success(let texts): results[i] = texts
                case .failure(let error): if firstError == nil { firstError = error }
                }
            }
        }
        let all = results.flatMap { $0 }
        guard !all.isEmpty else { throw firstError ?? ApiException(route: .reply, status: nil, snippet: "候选起草失败") }
        return Array(all.prefix(6))
    }

    private func draftBatch(
        snapshot: ChatSnapshot,
        relationship: String,
        ctx: ChatContext?,
        voiceHint: String?,
        batch: Int,
        count: Int,
        style: String?,
        langHint: String
    ) async throws -> [String] {
        let convo = snapshot.messages.suffix(10)
            .map { ($0.side == "me" ? "我" : "对方") + "：" + $0.text }
            .joined(separator: "\n")
        var sys = "你是即时通讯回复助手。只输出一个 JSON 数组，含且仅含 \(count) 条候选回复文本，" +
            "\(count) 条策略要有区别（例如：一条稳妥承接、一条给具体行动或承诺、一条简短低姿态）。" +
            "每条不超过 40 字，口语、自然、像真人在聊天软件里发消息。不要解释，不要加引号以外的内容，直接输出 JSON 数组。"
        if let style, !style.isEmpty {
            sys += "\n本次只按这一条话术起草：\(style)"
            if count == 2 { sys += "；第 1 条稳妥克制，第 2 条适度放开（前稳后放）。" }
        }
        if !langHint.isEmpty { sys += "\n" + langHint }
        if ctx?.isGroup == true {
            sys += "\n这是群聊，\"对方\"指群里最后发言的人，不要当成一对一私聊，不要使用亲密的私人称呼。"
        }
        if batch > 0 {
            sys += "\n这是第 \(batch + 1) 批候选：换几个不同角度，避免和常见套话雷同，不要解释这是换一批。"
        }
        // The voice hint is evidence from the user's own messages, not a
        // persona costume. It must never override the safety/relationship
        // instructions — hence appended last, as a preference.
        if let hint = voiceHint, !hint.isEmpty { sys += "\n" + hint }

        var user = knowledgeBlock(relationship: relationship, ctx: ctx)
        if ctx?.isGroup == true {
            user += "这是群聊，关系描述只作为背景，不要套用到群里每个人。\n"
        }
        user += "关系：\(relationship)\n\n最近对话：\n\(convo)\n\n请给出 \(count) 条候选回复。"
        let content = try await chat(system: sys, user: user, temperature: batch > 0 ? 1.0 : 0.8)
        return Self.parseCandidates(content, count: count)
    }

    /// Independent second reading of danger. Called only when the judge put
    /// the conversation at >= 5 — a second opinion is worth a request there,
    /// and never at low stakes. Failure is silent; the judge's score stands.
    func recheckDanger(snapshot: ChatSnapshot) async -> Double? {
        let convo = snapshot.messages.suffix(8)
            .map { ($0.side == "me" ? "我" : "对方") + "：" + $0.text }
            .joined(separator: "\n")
        let sys = "你是关系风险评估员。只输出一个 1 到 9 的整数：数字越大，这段对话越接近争吵或关系受损。" +
            "只输出数字，不要任何解释、标点或单位。"
        do {
            let content = try await chat(system: sys, user: convo, temperature: 0.0)
            let digits = content.components(separatedBy: CharacterSet.decimalDigits.inverted)
                .filter { !$0.isEmpty }
            guard let first = digits.first, let n = Int(first), (1...9).contains(n) else { return nil }
            return Double(n)
        } catch {
            return nil
        }
    }

    /// The background + history preamble; empty string when there is no context.
    private func knowledgeBlock(relationship: String, ctx: ChatContext?) -> String {
        guard let ctx else { return "" }
        let background = ctx.background(defaultRelationship: relationship)
        let history = ctx.history
        if background.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && history.isEmpty {
            return ""
        }
        var sb = "以下是关于我和对方的背景与知识库，回复必须与之一致，可以直接引用其中事实，不要编造知识库里没有的事实。\n"
        if !background.isEmpty { sb += background + "\n" }
        if !history.isEmpty {
            sb += "\n更早的聊天记录（越靠下越新）：\n"
            let n = min(max(config.historyCount, 0), 100)
            for e in history.suffix(n) {
                sb += (e.side == "me" ? "我：" : "对方：") + e.text + "\n"
            }
        }
        sb += "\n"
        return sb
    }

    /// One plain chat round trip for the settings connectivity test.
    func ping() async throws -> String {
        let content = try await chat(system: "你是连通性测试助手，只按要求回答，不要解释。",
                                     user: "请只回复两个字：收到", temperature: 0.0)
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Condense a block of text (used by the contact auto-summary).
    func summarize(_ text: String) async throws -> String {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        let sys = "你是中文摘要助手。把给到的聊天记录压缩成不超过 120 字的第三人称要点摘要，" +
            "只保留事实、偏好、承诺和待办，不要评论，不要编造。直接输出摘要正文。"
        let content = try await chat(system: sys, user: text, temperature: 0.2)
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One chat-completions round trip; returns the assistant message content.
    private func chat(system: String, user: String, temperature: Double) async throws -> String {
        let url = config.endpoint
        let body: [String: Any] = [
            "model": config.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "temperature": temperature,
        ]
        let resp = try await HttpJson.post(url: url, key: config.key, body: body,
                                           route: .reply, extraHeaders: HttpJson.headersFor(url))
        let choices = resp["choices"] as? [[String: Any]]
        return (choices?.first?["message"] as? [String: Any])?["content"] as? String ?? ""
    }

    /// Pull `count` strings out of whatever the model produced: a JSON array if
    /// it obeyed, otherwise the first `count` non-empty lines.
    static func parseCandidates(_ content: String, count: Int = 3) -> [String] {
        let n = min(max(count, 1), 6)
        if let start = content.firstIndex(of: "["), let end = content.lastIndex(of: "]"), start < end {
            let slice = String(content[start...end])
            if let data = slice.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
                var out = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if out.count >= n { return Array(out.prefix(n)) }
                while out.count < n { out.append("（稍等，我看下）") }
                return out
            }
        }
        let junk = CharacterSet(charactersIn: "-*123. \"'")
        var lines = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: junk)
                    .trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        lines = Array(lines.prefix(n))
        while lines.count < n { lines.append("（稍等，我看下）") }
        return lines
    }

    static func parseThree(_ content: String) -> [String] {
        parseCandidates(content, count: 3)
    }
}
