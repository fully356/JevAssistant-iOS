import XCTest
@testable import JevAssistant

/// The prompt-based judge is the "one API key is enough" path: a general chat
/// model answers the same seven questions. It is a deliberate accuracy
/// downgrade, so the things worth pinning are that it asks the *same*
/// questions and that it can be trusted to parse what comes back.
final class JevChatJudgeTests: XCTestCase {

    private let snapshot = ChatSnapshot(title: "张三", messages: [
        Msg(side: "other", text: "你到底还记不记得"),
        Msg(side: "me", text: "记得"),
        Msg(side: "other", text: "那你说啊"),
    ])

    // MARK: - The prompt must carry the real question set

    /// The prompt is generated from `JevQuestions.judge()`, so every question
    /// and every option key must appear. If someone edits the question set and
    /// this path silently kept the old wording, the two judges would disagree.
    func testPromptContainsEveryQuestionAndOption() {
        let prompt = JevChatJudge.userPrompt(snapshot: snapshot, relationship: "伴侣")
        let questions = JevQuestions.judge()

        for key in JevQuestions.orderedKeys {
            XCTAssertTrue(prompt.contains(key), "prompt is missing question \(key)")
            guard let parts = JevQuestions.parts(for: key, in: questions) else {
                return XCTFail("no parts for \(key)")
            }
            for c in parts.criteria {
                XCTAssertTrue(prompt.contains(c.key),
                              "prompt is missing option \(c.key) of \(key)")
                XCTAssertTrue(prompt.contains(c.text),
                              "prompt is missing the criterion text for \(c.key)")
            }
            for level in parts.levels {
                XCTAssertTrue(prompt.contains(level), "prompt is missing a danger level")
            }
        }
    }

    /// The background note exists to keep Jev from penalizing a state field it
    /// does not understand. Inside a chat prompt that already has a labelled
    /// 背景 section it is noise, and repeating it seven times is worse.
    func testPromptDropsTheBackgroundNote() {
        let prompt = JevChatJudge.userPrompt(snapshot: snapshot, relationship: "伴侣")
        XCTAssertFalse(prompt.contains(JevQuestions.backgroundNote))
    }

    func testPromptIncludesConversationWithSides() {
        let prompt = JevChatJudge.userPrompt(snapshot: snapshot, relationship: "伴侣")
        XCTAssertTrue(prompt.contains("我：记得"))
        XCTAssertTrue(prompt.contains("对方：那你说啊"))
        XCTAssertTrue(prompt.contains("伴侣"))
    }

    func testPromptIncludesBackgroundAndHistoryWhenPresent() {
        let prompt = JevChatJudge.userPrompt(
            snapshot: snapshot, relationship: "伴侣",
            background: "关系：在一起三年",
            history: [LogEntry(side: "me", text: "上次说的电影", ts: 0, app: "ios")]
        )
        XCTAssertTrue(prompt.contains("在一起三年"))
        XCTAssertTrue(prompt.contains("上次说的电影"))
    }

    func testRankPromptCarriesAllThreeCandidates() {
        let prompt = JevChatJudge.rankPrompt(candidates: ["甲的回复", "乙的回复", "丙的回复"])
        for c in ["甲的回复", "乙的回复", "丙的回复"] {
            XCTAssertTrue(prompt.contains(c))
        }
        XCTAssertTrue(prompt.contains("reply_a"))
        XCTAssertTrue(prompt.contains("reply_c"))
    }

    // MARK: - Parsing whatever the model returns

    func testParsesAPlainJSONObject() {
        let raw = #"{"literal_question": {"noul": 0.2}, "true_intent": {"choice": "care"}}"#
        let out = JevChatJudge.parseAnswers(raw)
        XCTAssertEqual((out["true_intent"] as? [String: Any])?["choice"] as? String, "care")
    }

    /// Models like to wrap JSON in a code fence even when told not to.
    func testParsesJSONInsideACodeFence() {
        let raw = """
        ```json
        {"literal_question": {"noul": 0.9}}
        ```
        """
        let out = JevChatJudge.parseAnswers(raw)
        XCTAssertEqual((out["literal_question"] as? [String: Any])?["noul"] as? Double, 0.9)
    }

    func testParsesJSONAfterAProsePreamble() {
        let raw = """
        好的，我来分析这段对话。以下是判断结果：
        {"she_needs": {"choice": "care", "confidence": 0.8}}
        希望这个分析对你有帮助。
        """
        let out = JevChatJudge.parseAnswers(raw)
        XCTAssertEqual((out["she_needs"] as? [String: Any])?["choice"] as? String, "care")
    }

    /// A criterion or candidate containing a quote or brace must not truncate
    /// the scan — the extractor tracks string state for exactly this.
    func testBracesInsideStringsDoNotTruncateTheObject() {
        let raw = #"prose {"note": "他说 {这个} 不算", "true_intent": {"choice": "care"}} trailing"#
        let out = JevChatJudge.parseAnswers(raw)
        XCTAssertEqual((out["true_intent"] as? [String: Any])?["choice"] as? String, "care")
    }

    func testEscapedQuoteInsideStringIsHandled() {
        let raw = #"{"note": "他说 \"好\"", "she_needs": {"choice": "care"}}"#
        let out = JevChatJudge.parseAnswers(raw)
        XCTAssertEqual((out["she_needs"] as? [String: Any])?["choice"] as? String, "care")
    }

    func testUnparseableReplyYieldsEmptyAnswers() {
        XCTAssertTrue(JevChatJudge.parseAnswers("我无法分析这段对话。").isEmpty)
        XCTAssertTrue(JevChatJudge.parseAnswers("").isEmpty)
    }

    // MARK: - Reshaping into Jev's own answer format

    /// The danger legend is fixed by the question set, so it is injected rather
    /// than trusted from the model — a missing legend would silently make every
    /// score render out of the wrong maximum.
    func testDangerLegendIsInjectedSoMaxLevelIsRight() {
        let raw = #"{"danger_level": {"score": 6, "confidence": 0.7}}"#
        let out = JevChatJudge.parseAnswers(raw)
        let score = JudgeClient.parseScore(out["danger_level"] as? [String: Any])
        XCTAssertEqual(score?.maxLevel, 9)
        XCTAssertEqual(score?.score, 6)
    }

    /// The reshaped answers must feed the *same* parsers the Jev path uses —
    /// that is what keeps every downstream view identical between the modes.
    func testReshapedAnswersParseWithTheSharedParsers() {
        let raw = """
        {
          "true_intent": {"choice": "confirm_you_care", "confidence": 0.8,
                          "probabilities": {"confirm_you_care": 0.8, "vent_anger": 0.2}},
          "danger_level": {"score": 5},
          "she_needs": {"choice": "care", "confidence": 0.7, "probabilities": {}},
          "should_reply_now": {"noul": 0.1},
          "best_action": {"choice": "check_history", "confidence": 0.9, "probabilities": {}},
          "tension_resolved": {"noul": 0.3},
          "literal_question": {"noul": 0.2}
        }
        """
        let a = JevChatJudge.parseAnswers(raw)
        XCTAssertEqual(JudgeClient.parseChoice(a["true_intent"] as? [String: Any])?.choice,
                       "confirm_you_care")
        XCTAssertEqual(JudgeClient.parseChoice(a["true_intent"] as? [String: Any])?.confidence, 0.8)
        XCTAssertEqual(JudgeClient.parseChoice(a["best_action"] as? [String: Any])?.choice,
                       "check_history")
        XCTAssertEqual(JudgeClient.parseScore(a["danger_level"] as? [String: Any])?.maxLevel, 9)
        XCTAssertEqual((a["should_reply_now"] as? [String: Any])?["noul"] as? Double, 0.1)
        XCTAssertEqual((a["literal_question"] as? [String: Any])?["noul"] as? Double, 0.2)
    }

    /// Ranking returns a different shape with different keys, and must not be
    /// run through the legend injection.
    func testRankedAnswersParseWithTheSharedRanker() {
        let raw = """
        {"best_reply": {"choice": "reply_b", "confidence": 0.6,
                        "probabilities": {"reply_a": 0.2, "reply_b": 0.6, "reply_c": 0.2}}}
        """
        let best = JevChatJudge.extractJSONObject(raw)?["best_reply"] as? [String: Any]
        let ranked = JudgeClient.parseRanked(best, candidates: ["甲", "乙", "丙"])
        XCTAssertEqual(ranked.first?.text, "乙")
        XCTAssertEqual(ranked.first?.prob ?? 0, 0.6, accuracy: 0.0001)
        XCTAssertEqual(ranked.count, 3)
    }
}

/// The endpoint a mode resolves to — the mistake this prevents is a chat mode
/// pointed at Jev's `/alpha/decisions`, which fails with a confusing error.
@MainActor
final class JudgeModeRoutingTests: XCTestCase {

    /// Every value the judge request is built from must survive the trip from
    /// `Prefs` into `judgeConfig`.
    ///
    /// This exists because it did not: `mode` was added to the UI and to
    /// `JudgeConfig` but never threaded through `judgeConfig`, so the app sent
    /// Jev's request body to DeepSeek's chat endpoint and came back with
    /// "missing field `messages`". The endpoint was correct (that reads
    /// `judgeMode` directly) while the body was not, which made the error point
    /// nowhere near the actual cause.
    func testEveryJudgeSettingReachesTheConfig() {
        let prefs = Prefs.shared
        let saved = (prefs.judgeProvider, prefs.judgeBaseUrl, prefs.judgeModel, prefs.judgeMode)
        defer {
            prefs.judgeProvider = saved.0; prefs.judgeBaseUrl = saved.1
            prefs.judgeModel = saved.2; prefs.judgeMode = saved.3
        }

        prefs.judgeProvider = Presets.providerDeepSeek
        prefs.judgeBaseUrl = "https://api.deepseek.com/v1"
        prefs.judgeModel = "deepseek-chat"
        prefs.judgeMode = JudgeConfig.Mode.chatCompletions.rawValue

        let config = prefs.judgeConfig
        XCTAssertEqual(config.mode, .chatCompletions, "judgeMode did not reach the config")
        XCTAssertEqual(config.model, "deepseek-chat")
        XCTAssertEqual(config.endpoint, "https://api.deepseek.com/v1/chat/completions")
    }

    func testChatModeUsesChatCompletionsPath() {
        let prefs = Prefs.shared
        let savedMode = prefs.judgeMode
        let savedBase = prefs.judgeBaseUrl
        defer { prefs.judgeMode = savedMode; prefs.judgeBaseUrl = savedBase }

        prefs.judgeBaseUrl = "https://api.deepseek.com/v1"
        prefs.judgeMode = JudgeConfig.Mode.chatCompletions.rawValue
        XCTAssertEqual(prefs.judgeEndpoint(), "https://api.deepseek.com/v1/chat/completions")
    }

    func testJevModeStillUsesDecisionsPath() {
        let prefs = Prefs.shared
        let savedMode = prefs.judgeMode
        let savedBase = prefs.judgeBaseUrl
        let savedProvider = prefs.judgeProvider
        defer {
            prefs.judgeMode = savedMode; prefs.judgeBaseUrl = savedBase
            prefs.judgeProvider = savedProvider
        }

        prefs.judgeBaseUrl = "https://openrouter.ai/api"
        prefs.judgeProvider = Presets.providerOpenRouter
        prefs.judgeMode = JudgeConfig.Mode.jevDecisions.rawValue
        XCTAssertEqual(prefs.judgeEndpoint(), "https://openrouter.ai/api/alpha/decisions")
    }

    /// Every preset must carry a mode, and the DeepSeek one must be the chat
    /// mode — otherwise picking it would point a Jev request at DeepSeek.
    func testPresetsCarryTheRightMode() {
        for p in Presets.judgePresets {
            if p.provider == Presets.providerDeepSeek {
                XCTAssertEqual(p.mode, .chatCompletions, "DeepSeek must use the prompt path")
                XCTAssertEqual(p.model, "deepseek-chat")
            } else {
                XCTAssertEqual(p.mode, .jevDecisions, "\(p.name) should use Jev's own API")
            }
        }
    }
}
