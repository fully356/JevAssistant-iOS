import Foundation

/// The Jev judgment route only: the 7 judgment questions in one call, and the
/// ranking question over already-drafted candidates. Reads the judge route's
/// provider / base URL / key / model from `Prefs`. Nothing generative here.
struct JudgeClient {

    let config: JudgeConfig

    /// The 7 judgment questions (fast, ~1s). Errors are returned on the
    /// `Analysis`, never thrown — the panel shows the reason inline.
    func judge(snapshot: ChatSnapshot, relationship: String, ctx: ChatContext?) async -> Analysis {
        let start = Date()
        do {
            let answers = try await postDecisions(
                snapshot: snapshot, relationship: relationship, ctx: ctx,
                questions: JevQuestions.judge()
            )
            return Analysis(
                trueIntent: Self.parseChoice(answers["true_intent"] as? [String: Any]),
                dangerLevel: Self.parseScore(answers["danger_level"] as? [String: Any]),
                sheNeeds: Self.parseChoice(answers["she_needs"] as? [String: Any]),
                shouldReplyNow: (answers["should_reply_now"] as? [String: Any])?["noul"] as? Double,
                bestAction: Self.parseChoice(answers["best_action"] as? [String: Any]),
                tensionResolved: (answers["tension_resolved"] as? [String: Any])?["noul"] as? Double,
                literalQuestion: (answers["literal_question"] as? [String: Any])?["noul"] as? Double,
                rankedReplies: [],
                latencyMs: Int(Date().timeIntervalSince(start) * 1000)
            )
        } catch {
            return Analysis(
                trueIntent: nil, dangerLevel: nil, sheNeeds: nil, shouldReplyNow: nil,
                bestAction: nil, tensionResolved: nil, literalQuestion: nil,
                rankedReplies: [],
                latencyMs: Int(Date().timeIntervalSince(start) * 1000),
                error: (error as? ApiException)?.errorDescription ?? error.localizedDescription
            )
        }
    }

    /// Ask the judge which of the candidate replies is best; throws on failure.
    func rank(
        snapshot: ChatSnapshot,
        relationship: String,
        candidates: [String],
        ctx: ChatContext?
    ) async throws -> [RankedReply] {
        guard (1...6).contains(candidates.count) else { return [] }
        switch config.mode {
        case .jevDecisions:
            let questions = JevQuestions.rankQuestion(candidates: candidates)
            let answers = try await postDecisions(
                snapshot: snapshot, relationship: relationship, ctx: ctx, questions: questions
            )
            return Self.parseRanked(answers["best_reply"] as? [String: Any], candidates: candidates)

        case .chatCompletions:
            // Ranking is its own prompt, not the judgment set — sending the
            // judgment prompt here would answer the wrong question entirely.
            let content = try await chatCompletion(
                system: JevChatJudge.systemPrompt,
                user: JevChatJudge.rankPrompt(candidates: candidates)
            )
            let best = JevChatJudge.extractJSONObject(content)?["best_reply"] as? [String: Any]
            return Self.parseRanked(best, candidates: candidates)
        }
    }

    // MARK: - Request

    /// POST one decisions request, with the knowledge fields when there are any.
    ///
    /// Defensive retry: whether the live `alpha/decisions` endpoint accepts the
    /// `background` / `history` state fields or rejects unknown ones with a 4xx
    /// is not verified against production. If a request carrying them comes back
    /// 4xx it is sent again once without them, so an unverified field can degrade
    /// the analysis but never break it.
    private func postDecisions(
        snapshot: ChatSnapshot,
        relationship: String,
        ctx: ChatContext?,
        questions: [String: Any]
    ) async throws -> [String: Any] {
        let background = ctx?.background(defaultRelationship: relationship) ?? ""
        let history = ctx?.history ?? []
        let enriched = !background.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !history.isEmpty
        do {
            return try await send(
                state: JevQuestions.buildState(snapshot: snapshot, relationship: relationship,
                                               background: background, history: history),
                questions: questions
            )
        } catch let e as ApiException {
            // The retry exists for one specific unknown: whether Jev's live
            // endpoint rejects the `background` / `history` state fields with a
            // 4xx. A chat endpoint has no such fields — they are folded into the
            // prompt — so a 4xx there means something else (bad key, bad model)
            // and resending without context would only hide it.
            if config.mode == .jevDecisions,
               enriched, let status = e.status, (400...499).contains(status) {
                return try await send(
                    state: JevQuestions.buildState(snapshot: snapshot, relationship: relationship),
                    questions: questions
                )
            }
            throw e
        }
    }

    private func send(state: [String: Any], questions: [String: Any]) async throws -> [String: Any] {
        switch config.mode {
        case .jevDecisions:
            return try await sendDecisions(state: state, questions: questions)
        case .chatCompletions:
            return try await sendChat(state: state, questions: questions)
        }
    }

    /// Jev's own decisions API: one request, all questions, calibrated answers.
    private func sendDecisions(state: [String: Any], questions: [String: Any]) async throws -> [String: Any] {
        let url = config.endpoint
        let body: [String: Any] = [
            "model": config.model,
            "state": state,
            "questions": questions,
        ]
        let resp = try await HttpJson.post(url: url, key: config.key, body: body,
                                           route: .judge, extraHeaders: HttpJson.headersFor(url))
        return resp["answers"] as? [String: Any] ?? [:]
    }

    /// A plain chat model answering the same questions, via a prompt built from
    /// the same question set. `questions` is ignored — `JevChatJudge` renders
    /// the whole set itself, which is what keeps the two paths in step.
    private func sendChat(state: [String: Any], questions: [String: Any]) async throws -> [String: Any] {
        let chat = state["chat"] as? [String: Any] ?? [:]
        let messages = chat["messages"] as? [[String: String]] ?? []
        let snapshot = ChatSnapshot(
            title: nil,
            messages: messages.map { Msg(side: $0["from"] ?? "other", text: $0["text"] ?? "") }
        )
        let background = state["background"] as? String ?? ""
        let history = (state["history"] as? [[String: String]] ?? []).map {
            LogEntry(side: $0["from"] ?? "other", text: $0["text"] ?? "", ts: 0, app: "ios")
        }
        let relationship = chat["relationship"] as? String ?? ""

        let content = try await chatCompletion(
            system: JevChatJudge.systemPrompt,
            user: JevChatJudge.userPrompt(snapshot: snapshot, relationship: relationship,
                                          background: background, history: history)
        )
        return JevChatJudge.parseAnswers(content)
    }

    /// One chat round trip asking for JSON. `response_format` keeps models that
    /// support it from wrapping the object in prose; the parser handles the ones
    /// that ignore it.
    private func chatCompletion(system: String, user: String) async throws -> String {
        let url = config.endpoint
        let body: [String: Any] = [
            "model": config.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "temperature": 0,
            "response_format": ["type": "json_object"],
        ]
        let resp = try await HttpJson.post(url: url, key: config.key, body: body,
                                           route: .judge, extraHeaders: HttpJson.headersFor(url))
        let choices = resp["choices"] as? [[String: Any]]
        return (choices?.first?["message"] as? [String: Any])?["content"] as? String ?? ""
    }

    // MARK: - Parsing

    static func parseChoice(_ o: [String: Any]?) -> Choice? {
        guard let o else { return nil }
        var probs: [String: Double] = [:]
        if let p = o["probabilities"] as? [String: Any] {
            for (k, v) in p { probs[k] = (v as? NSNumber)?.doubleValue ?? 0 }
        }
        return Choice(
            choice: o["choice"] as? String ?? "",
            confidence: (o["confidence"] as? NSNumber)?.doubleValue ?? 0,
            probabilities: probs
        )
    }

    static func parseScore(_ o: [String: Any]?) -> Score? {
        guard let o else { return nil }
        var maxLevel = 9
        if let legend = o["legend"] as? [String: Any] {
            let levels = legend.keys.compactMap { Int($0) }
            if let m = levels.max() { maxLevel = m }
        }
        return Score(
            score: (o["score"] as? NSNumber)?.doubleValue ?? 0,
            confidence: (o["confidence"] as? NSNumber)?.doubleValue ?? 0,
            maxLevel: maxLevel
        )
    }

    static func parseRanked(_ o: [String: Any]?, candidates: [String]) -> [RankedReply] {
        let keys = JevQuestions.rankKeys(for: candidates.count)
        let probs = o?["probabilities"] as? [String: Any]
        let list = candidates.enumerated().map { i, text in
            RankedReply(text: text,
                        prob: (probs?[keys[i]] as? NSNumber)?.doubleValue ?? 0)
        }
        return list.sorted { $0.prob > $1.prob }
    }
}
