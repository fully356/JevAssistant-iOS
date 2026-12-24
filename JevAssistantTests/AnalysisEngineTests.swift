import XCTest
@testable import JevAssistant

/// The clear button's contract: after it, the panel is genuinely back to the
/// empty state — no leftover analysis, no leftover error, and no leftover
/// conversation for the next run to be quietly measured against.
@MainActor
final class AnalysisEngineTests: XCTestCase {

    private func engineWithContent() -> AnalysisEngine {
        let e = AnalysisEngine()
        e.snapshot = ChatSnapshot(title: "张三", messages: [Msg(side: "other", text: "在吗")])
        e.current = Analysis(trueIntent: nil, dangerLevel: nil, sheNeeds: nil,
                             shouldReplyNow: nil, bestAction: nil, tensionResolved: nil,
                             literalQuestion: nil, rankedReplies: [], latencyMs: 42)
        return e
    }

    func testHasContentReflectsThePanel() {
        let e = AnalysisEngine()
        XCTAssertFalse(e.hasContent, "a fresh engine has nothing to clear")

        e.snapshot = ChatSnapshot(title: nil, messages: [Msg(side: "other", text: "在吗")])
        XCTAssertTrue(e.hasContent, "a conversation on screen is worth clearing")

        e.snapshot = nil
        e.errorText = "判断接口 HTTP 401"
        XCTAssertTrue(e.hasContent, "an error message is worth clearing too")
    }

    func testClearEmptiesEverything() {
        let e = engineWithContent()
        XCTAssertTrue(e.hasContent)

        e.clear()

        XCTAssertNil(e.current)
        XCTAssertNil(e.snapshot)
        XCTAssertNil(e.errorText)
        XCTAssertFalse(e.isRunning)
        XCTAssertTrue(e.progress.isEmpty)
        XCTAssertFalse(e.hasContent)
    }

    /// Clearing mid-run must stop the run, or the result would land on an
    /// emptied panel a moment later.
    func testClearStopsARunInFlight() {
        let e = engineWithContent()
        e.isRunning = true
        e.progress = "正在判断…"

        e.clear()

        XCTAssertFalse(e.isRunning)
        XCTAssertTrue(e.progress.isEmpty)
    }

    /// The whole point of the button: start over. Nothing from the previous run
    /// may leak into the next one.
    func testClearedEngineIsIndistinguishableFromFresh() {
        let used = engineWithContent()
        used.errorText = "上次的错误"
        used.clear()

        let fresh = AnalysisEngine()
        XCTAssertEqual(used.hasContent, fresh.hasContent)
        XCTAssertNil(used.current)
        XCTAssertNil(used.snapshot)
        XCTAssertNil(used.errorText)
    }
}
