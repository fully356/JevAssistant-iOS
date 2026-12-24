import Foundation

/// Answers the seven judgment questions with a general chat model instead of
/// the Jev decisions endpoint.
///
/// **This exists so the app works with one API key, and it is a real downgrade.**
/// Jev is a purpose-built decision model: it returns calibrated probabilities
/// because it was trained to answer exactly these questions, and the wording in
/// `JevQuestions` was tuned against real conversations. A chat model reading the
/// same questions produces plausible answers and plausible-looking percentages
/// that carry no calibration — treat the confidence numbers as decorative.
///
/// The prompt is generated FROM `JevQuestions.judge()` rather than retyped here,
/// so the two paths cannot drift apart: edit a criterion once and both judges
/// see it.
enum JevChatJudge {

    // MARK: - Prompts

    static let systemPrompt = """
    你是中文对话分析助手，替用户判断聊天里对方真正的意思。
    你的输出会被程序直接解析，所以必须严格遵守：
    只输出一个 JSON 对象。不要 markdown 代码块，不要解释，不要任何 JSON 以外的文字。
    """

    /// The conversation plus every question, and the exact JSON shape back.
    static func userPrompt(
        snapshot: ChatSnapshot,
        relationship: String,
        background: String = "",
        history: [LogEntry] = []
    ) -> String {
        var s = ""

        if !background.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            s += "【背景与知识库】\n\(background)\n以下判断要与此一致。\n\n"
        }
        if !history.isEmpty {
            s += "【更早的聊天记录（越靠下越新）】\n"
            for e in history.suffix(30) {
                s += (e.side == "me" ? "我：" : "对方：") + e.text + "\n"
            }
            s += "\n"
        }

        s += "【关系】\n\(relationship)\n\n"
        s += "【最近对话（越靠下越新）】\n"
        for m in snapshot.messages.suffix(10) {
            s += (m.side == "me" ? "我：" : "对方：") + m.text + "\n"
        }
        s += "\n以上面最后一条消息为主，回答下面这些问题。\n\n"

        // Render the question set in the order it reads best.
        let questions = JevQuestions.judge()
        for (i, key) in JevQuestions.orderedKeys.enumerated() {
            guard let p = JevQuestions.parts(for: key, in: questions) else { continue }
            s += "\(i + 1). \(key)：\(p.instructions)\n"
            switch p.type {
            case "noul":
                for c in p.criteria {
                    s += "   \(c.key) = \(c.text)\n"
                }
            case "choice":
                for c in p.criteria {
                    s += "   \"\(c.key)\" = \(c.text)\n"
                }
            default:
                for (level, text) in p.levels.enumerated() {
                    s += "   \(level) = \(text)\n"
                }
            }
            s += "\n"
        }

        s += outputSchema
        return s
    }

    private static var outputSchema: String {
        """
        【输出格式】
        严格按下面的结构输出 JSON，键名一个字都不能改：

        {
          "literal_question": {"noul": <0 到 1 的小数>, "confidence": <0 到 1 的小数>},
          "true_intent": {"choice": "<上面列出的某个选项键>", "confidence": <0 到 1>,
                          "probabilities": {"<每个选项键>": <0 到 1，全部加起来等于 1>}},
          "danger_level": {"score": <0 到 9 的整数>, "confidence": <0 到 1>},
          "should_reply_now": {"noul": <0 到 1>, "confidence": <0 到 1>},
          "best_action": {"choice": "<选项键>", "confidence": <0 到 1>,
                          "probabilities": {"<每个选项键>": <0 到 1>}},
          "she_needs": {"choice": "<选项键>", "confidence": <0 到 1>,
                        "probabilities": {"<每个选项键>": <0 到 1>}},
          "tension_resolved": {"noul": <0 到 1>, "confidence": <0 到 1>}
        }

        说明：
        - noul 类型：1 表示「是」，0 表示「否」，中间值表示不确定。
        - choice 类型：probabilities 必须包含该题的每一个选项键。
        - danger_level 的 score 按上面给的 0–9 档位打分。
        - confidence 是你对这个答案的把握，不要一律填 1。
        """
    }

    /// The ranking question over 1...6 candidates.
    static func rankPrompt(candidates: [String]) -> String {
        let keys = JevQuestions.rankKeys(for: candidates.count)
        var s = "下面是一条聊天记录的 \(candidates.count) 条候选回复。哪一条最合适？\n\n"
        for (i, k) in keys.enumerated() {
            s += "\(k)：\(candidates[i])\n"
        }
        let probs = keys.map { "\"\($0)\": <0 到 1>" }.joined(separator: ", ")
        s += """

        最合适的意思是：贴合对方真正的需要和当下该做的动作；不敷衍、不过度承诺、不跑题。
        如果事实还没确认，宁可选那条去查证的，也不要假装记得或者泛泛道歉。

        只输出 JSON：
        {"best_reply": {"choice": "\(keys.first ?? "reply_a")", "confidence": <0 到 1>,
                        "probabilities": {\(probs)}}}
        """
        return s
    }

    // MARK: - Parsing

    /// Pull the JSON object out of whatever the model produced, and reshape it
    /// into exactly what Jev's own response looks like — so every downstream
    /// parser is shared between the two judges.
    static func parseAnswers(_ content: String) -> [String: Any] {
        guard let obj = extractJSONObject(content) else { return [:] }
        var out = obj

        // The danger legend is fixed by the question set; the model is not asked
        // to echo it, and would only get it wrong. Inject the real one so
        // `parseScore` reports the right maximum.
        if var danger = out["danger_level"] as? [String: Any] {
            let legend = JevQuestions.dangerLegend
            danger["legend"] = Dictionary(uniqueKeysWithValues:
                legend.enumerated().map { (String($0.offset), $0.element) })
            out["danger_level"] = danger
        }
        return out
    }

    /// Models wrap JSON in ``` fences, prefix it with a sentence, or both.
    /// Find the outermost balanced object rather than trusting the whole reply.
    static func extractJSONObject(_ content: String) -> [String: Any]? {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)

        // Fast path: the whole reply is the object.
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }

        // Otherwise scan for the first balanced {...}, ignoring braces inside
        // strings so a criterion containing "{" cannot truncate it.
        var depth = 0
        var start: String.Index?
        var inString = false
        var escaped = false
        for idx in text.indices {
            let c = text[idx]
            if escaped { escaped = false; continue }
            if c == "\\" && inString { escaped = true; continue }
            if c == "\"" { inString.toggle(); continue }
            if inString { continue }
            if c == "{" {
                if depth == 0 { start = idx }
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0, let s = start {
                    let slice = String(text[s...idx])
                    if let data = slice.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        return obj
                    }
                    start = nil
                }
            }
        }
        return nil
    }
}
