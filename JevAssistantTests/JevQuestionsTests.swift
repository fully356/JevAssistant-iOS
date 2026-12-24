import XCTest
@testable import JevAssistant

/// The Jev question set is the calibrated core of the whole app: the exact
/// English wording is what passed calibration on the original project, and
/// reworded criteria measurably changed the answers. These tests pin the
/// structure so a future edit cannot silently drift.
final class JevQuestionsTests: XCTestCase {

    func testJudgeReturnsAllSevenQuestions() {
        let q = JevQuestions.judge()
        XCTAssertEqual(Set(q.keys), [
            "literal_question", "true_intent", "danger_level",
            "should_reply_now", "best_action", "she_needs", "tension_resolved",
        ])
    }

    func testQuestionTypesMatchTheCalibratedSet() {
        let q = JevQuestions.judge()
        XCTAssertEqual(field(q, "literal_question", "type") as? String, "noul")
        XCTAssertEqual(field(q, "true_intent", "type") as? String, "choice")
        XCTAssertEqual(field(q, "danger_level", "type") as? String, "score")
        XCTAssertEqual(field(q, "should_reply_now", "type") as? String, "noul")
        XCTAssertEqual(field(q, "best_action", "type") as? String, "choice")
        XCTAssertEqual(field(q, "she_needs", "type") as? String, "choice")
        XCTAssertEqual(field(q, "tension_resolved", "type") as? String, "noul")
    }

    /// The six/five/seven option keys must match exactly — Jev returns one of
    /// these strings and everything downstream maps them to Chinese labels.
    func testChoiceOptionKeys() {
        let q = JevQuestions.judge()
        let intent = criteriaKeys(q, "true_intent")
        XCTAssertEqual(intent, ["casual_chat", "close_topic", "confirm_you_care",
                                "request_action", "seek_explanation", "vent_anger"])
        let action = criteriaKeys(q, "best_action")
        XCTAssertEqual(action, ["acknowledge", "apologize", "check_history", "explain",
                                "give_commitment", "make_plan", "say_less"])
        let needs = criteriaKeys(q, "she_needs")
        XCTAssertEqual(needs, ["action", "apology", "care", "explanation", "nothing"])
    }

    /// The danger legend is a 10-entry array (levels 0–9 on the wire; the UI
    /// shows 1–9). Losing an entry would silently shift every score.
    func testDangerLegendHasTenLevels() {
        let q = JevQuestions.judge()
        let criteria = (q["danger_level"] as? [String: Any])?["criteria"] as? [String]
        XCTAssertEqual(criteria?.count, 10)
    }

    /// Every question carries the background note, so knowledge-base context is
    /// never read as an off-topic digression.
    func testEveryQuestionHasTheBackgroundNote() {
        for (key, value) in JevQuestions.judge() {
            guard let dict = value as? [String: Any],
                  let instructions = dict["instructions"] as? String else {
                XCTFail("\(key) has no instructions"); continue
            }
            XCTAssertTrue(instructions.hasSuffix(JevQuestions.backgroundNote),
                          "\(key) is missing the background note")
        }
    }

    func testNoulCriteriaHaveTrueAndFalse() {
        let q = JevQuestions.judge()
        for key in ["literal_question", "should_reply_now", "tension_resolved"] {
            let criteria = (q[key] as? [String: Any])?["criteria"] as? [String: Any]
            XCTAssertEqual(Set(criteria?.keys.map { $0 } ?? []), ["true", "false"], key)
        }
    }

    // MARK: - State

    func testStateCarriesOnlyTheLastTenMessages() {
        let msgs = (1...15).map { Msg(side: $0.isMultiple(of: 2) ? "me" : "other", text: "m\($0)") }
        let state = JevQuestions.buildState(snapshot: ChatSnapshot(title: "T", messages: msgs),
                                            relationship: "伴侣")
        let chat = state["chat"] as? [String: Any]
        let sent = chat?["messages"] as? [[String: String]]
        XCTAssertEqual(sent?.count, 10)
        XCTAssertEqual(sent?.first?["text"], "m6")
        XCTAssertEqual(sent?.first?["from"], "me")
        XCTAssertEqual(chat?["latest_from"] as? String, "other")
    }

    /// The knowledge fields are omitted entirely when empty — a user with no
    /// knowledge base must send exactly the body a bare install sends.
    func testEmptyContextOmitsBackgroundAndHistory() {
        let snap = ChatSnapshot(title: "T", messages: [Msg(side: "other", text: "在吗")])
        let state = JevQuestions.buildState(snapshot: snap, relationship: "伴侣")
        XCTAssertNil(state["background"])
        XCTAssertNil(state["history"])
    }

    func testNonEmptyContextIncludesBackgroundAndHistory() {
        let snap = ChatSnapshot(title: "T", messages: [Msg(side: "other", text: "在吗")])
        let state = JevQuestions.buildState(
            snapshot: snap, relationship: "伴侣",
            background: "关系：伴侣",
            history: [LogEntry(side: "me", text: "在", ts: 0, app: "ios")]
        )
        XCTAssertEqual(state["background"] as? String, "关系：伴侣")
        XCTAssertEqual((state["history"] as? [[String: String]])?.count, 1)
    }

    // MARK: - Ranking

    func testRankQuestionKeepsCandidatesVerbatim() {
        let candidates = ["第一条", "第二条", "第三条"]
        let q = JevQuestions.rankQuestion(candidates: candidates)
        let best = q["best_reply"] as? [String: Any]
        let criteria = best?["criteria"] as? [String: String]
        XCTAssertEqual(criteria?["reply_a"], "第一条")
        XCTAssertEqual(criteria?["reply_b"], "第二条")
        XCTAssertEqual(criteria?["reply_c"], "第三条")
        XCTAssertEqual(best?["type"] as? String, "choice")
    }

    // MARK: - Helpers

    private func criteriaKeys(_ q: [String: Any], _ name: String) -> [String] {
        let criteria = field(q, name, "criteria") as? [String: Any]
        // Sorted for a stable comparison; insertion order is not meaningful here.
        return (criteria?.keys.map { $0 } ?? []).sorted()
    }

    /// Read `q[question][key]` without a pile of nested casts at each call site.
    private func field(_ q: [String: Any], _ question: String, _ key: String) -> Any? {
        (q[question] as? [String: Any])?[key]
    }
}
