import XCTest
@testable import JevAssistant

/// Pure logic behind the drafting enhancements ported from official Jev v1.7 /
/// the iOS keyboard build: style library, language following, variable candidate
/// count, dynamic ranking keys, judge presets, and the HTTP retry budget.
final class DraftingEnhancementTests: XCTestCase {

    // MARK: - Style library

    func testTwelveBuiltInStylesWithGuardrails() {
        XCTAssertEqual(StyleLibrary.builtIn.count, 12)
        XCTAssertEqual(Set(StyleLibrary.builtIn.map(\.name)).count, 12)
        for spec in StyleLibrary.builtIn {
            XCTAssertFalse(spec.instruction.isEmpty, "\(spec.name) has no instruction")
            XCTAssertTrue(spec.instruction.contains("不要"), "\(spec.name) lacks a negative guardrail")
        }
    }

    func testStyleSlotsResolveBuiltInAndCustom() {
        let resolved = StyleLibrary.instructions(
            slots: ["高情商", StyleLibrary.customTag],
            custom: ["", "简短但不敷衍，别用感叹号"]
        )
        XCTAssertEqual(resolved.count, 2)
        XCTAssertTrue(resolved[0].contains("高情商"))
        XCTAssertTrue(resolved[1].contains("简短但不敷衍"))
        let block = StyleLibrary.promptBlock(slots: ["高情商", ""], custom: ["", ""])
        XCTAssertTrue(block.contains("风格 1"))
        XCTAssertTrue(block.contains("高情商"))
        XCTAssertFalse(block.contains("风格 2"))
    }

    func testEmptyAndBlankCustomSlotsAreIgnored() {
        XCTAssertTrue(StyleLibrary.instructions(slots: ["", ""], custom: ["", ""]).isEmpty)
        XCTAssertTrue(StyleLibrary.instructions(
            slots: [StyleLibrary.customTag, StyleLibrary.customTag],
            custom: ["   ", ""]
        ).isEmpty)
        XCTAssertEqual(StyleLibrary.summary(slots: ["", ""], custom: ["", ""]),
                       "未启用话术（自然口吻）")
        XCTAssertEqual(StyleLibrary.summary(slots: ["高情商", StyleLibrary.customTag],
                                            custom: ["", "随意一点"]), "高情商 + 自定义")
    }

    // MARK: - Language following

    func testLanguageDetection() {
        XCTAssertEqual(ReplyLanguage.detect("明天十点开会，别迟到"), "中文")
        XCTAssertEqual(ReplyLanguage.detect("Are we still on for tomorrow?"), "English")
        XCTAssertEqual(ReplyLanguage.detect("明日は大丈夫ですか"), "日语")
        XCTAssertEqual(ReplyLanguage.detect("내일 괜찮아요?"), "韩语")
        XCTAssertEqual(ReplyLanguage.detect("..."), "中文")
    }

    func testLanguageHintUsesLastOtherMessage() {
        let snap = ChatSnapshot(title: nil, messages: [
            Msg(side: "other", text: "Are you free tonight?"),
            Msg(side: "me", text: "嗯"),
        ])
        XCTAssertTrue(ReplyLanguage.hint(snapshot: snap, mode: ReplyLanguage.auto).contains("English"))
        XCTAssertTrue(ReplyLanguage.hint(snapshot: snap, mode: ReplyLanguage.chinese).contains("中文"))
        XCTAssertFalse(ReplyLanguage.hint(snapshot: snap, mode: ReplyLanguage.chinese).contains("English"))
    }

    // MARK: - Candidate count & parsing

    func testParseCandidatesRespectsCount() {
        let json = "[\"第一条\",\"第二条\",\"第三条\",\"第四条\"]"
        XCTAssertEqual(ReplyClient.parseCandidates(json, count: 1), ["第一条"])
        XCTAssertEqual(ReplyClient.parseCandidates(json, count: 2), ["第一条", "第二条"])
        XCTAssertEqual(ReplyClient.parseThree(json).count, 3)

        let lines = "- 一\n- 二"
        XCTAssertEqual(ReplyClient.parseCandidates(lines, count: 2), ["一", "二"])
        // Missing candidates are padded so the caller always gets `count`.
        XCTAssertEqual(ReplyClient.parseCandidates(lines, count: 3).count, 3)
    }

    // MARK: - Dynamic ranking

    func testRankKeysAndQuestionScaleWithCandidateCount() {
        XCTAssertEqual(JevQuestions.rankKeys(for: 1), ["reply_a"])
        XCTAssertEqual(JevQuestions.rankKeys(for: 4), ["reply_a", "reply_b", "reply_c", "reply_d"])
        let q = JevQuestions.rankQuestion(candidates: ["甲", "乙"])["best_reply"] as? [String: Any]
        let criteria = q?["criteria"] as? [String: String]
        XCTAssertEqual(criteria?.count, 2)
        XCTAssertEqual(criteria?["reply_b"], "乙")
        XCTAssertTrue(JevChatJudge.rankPrompt(candidates: ["甲", "乙"]).contains("reply_b"))
    }

    func testParseRankedHandlesTwoAndFourCandidates() {
        let probs: [String: Any] = ["reply_a": 0.2, "reply_b": 0.9,
                                    "reply_c": 0.1, "reply_d": 0.5]
        let two = JudgeClient.parseRanked(["probabilities": probs], candidates: ["甲", "乙"])
        XCTAssertEqual(two.map(\.text), ["乙", "甲"])
        let four = JudgeClient.parseRanked(["probabilities": probs], candidates: ["甲", "乙", "丙", "丁"])
        XCTAssertEqual(four.map(\.text), ["乙", "丁", "甲", "丙"])
    }

    // MARK: - HTTP budget

    func testRetryBudgetStopsBackoffBeforeDeadline() {
        XCTAssertEqual(HttpJson.backoffSeconds(attempt: 0), 1)
        XCTAssertEqual(HttpJson.backoffSeconds(attempt: 1), 2)
        XCTAssertTrue(HttpJson.retryAllowed(attempt: 0, elapsed: 1, budget: 38))
        XCTAssertFalse(HttpJson.retryAllowed(attempt: 1, elapsed: 36.5, budget: 38))
        XCTAssertFalse(HttpJson.retryAllowed(attempt: 2, elapsed: 0, budget: 38))
        XCTAssertEqual(HttpJson.perAttemptTimeout, 30)
        XCTAssertLessThan(HttpJson.defaultBudget, 3 * HttpJson.perAttemptTimeout + 3)
    }

    // MARK: - Judge presets

    @MainActor
    func testNewJudgePresetsAndEndpoints() {
        let prefs = Prefs.shared
        let saved = (prefs.judgeProvider, prefs.judgeBaseUrl, prefs.judgeModel, prefs.judgeMode)
        defer {
            prefs.judgeProvider = saved.0; prefs.judgeBaseUrl = saved.1
            prefs.judgeModel = saved.2; prefs.judgeMode = saved.3
        }
        XCTAssertEqual(Set(Presets.judgePresets.map(\.provider)).count, Presets.judgePresets.count)
        XCTAssertTrue(Presets.judgePresets.contains { $0.provider == Presets.providerBocha })
        XCTAssertTrue(Presets.judgePresets.contains { $0.provider == Presets.providerVercel })
        XCTAssertTrue(Presets.judgePresets.contains { $0.provider == Presets.providerOpenCode })

        prefs.judgeMode = JudgeConfig.Mode.jevDecisions.rawValue
        for preset in Presets.judgePresets where preset.mode == .jevDecisions {
            prefs.judgeProvider = preset.provider
            prefs.judgeBaseUrl = preset.baseUrl
            let endpoint = prefs.judgeEndpoint()
            XCTAssertTrue(endpoint.hasPrefix("https://"), "\(preset.name) endpoint: \(endpoint)")
            XCTAssertTrue(endpoint.contains("/v1/systemone") || endpoint.contains("/v1/evaluate")
                          || endpoint.contains("/alpha/decisions"),
                          "\(preset.name) missing action path: \(endpoint)")
        }
    }

    @MainActor
    func testDraftingSettingsAreInBackupAndFingerprint() {
        let prefs = Prefs.shared
        let saved = (prefs.candidateCount, prefs.replyLanguage, prefs.styleSlots, prefs.customStyles)
        defer {
            prefs.candidateCount = saved.0; prefs.replyLanguage = saved.1
            prefs.styleSlots = saved.2; prefs.customStyles = saved.3
        }

        prefs.candidateCount = 2
        prefs.replyLanguage = ReplyLanguage.chinese
        prefs.styleSlots = ["稳如老狗", StyleLibrary.customTag]
        prefs.customStyles = ["", "轻松一点"]
        let fp = prefs.analysisFingerprint

        let doc = BackupService.makeDocument(prefs: prefs, includeKeys: false)
        let data = try? BackupService.encode(doc)
        let back = try? BackupService.decode(data ?? Data())
        XCTAssertEqual(back?.settings.candidateCount, 2)
        XCTAssertEqual(back?.settings.replyLanguage, ReplyLanguage.chinese)
        XCTAssertEqual(back?.settings.styleSlots, ["稳如老狗", StyleLibrary.customTag])

        prefs.candidateCount = 3
        XCTAssertNotEqual(prefs.analysisFingerprint, fp, "candidateCount must invalidate cached analysis")
    }
}
