import XCTest
@testable import JevAssistant

/// App Group payload round-trip. Uses a private test suite so the test target
/// needs no App Group entitlement and never touches the live keyboard payload.
final class SharedPayloadTests: XCTestCase {

    func testEmptyPayloadReportsFreshEmptyState() {
        let suite = "jev.test.\(UUID().uuidString)"
        let (items, line, age) = SharedPayload.replies(suite: suite)
        XCTAssertTrue(items.isEmpty)
        XCTAssertTrue(line.isEmpty)
        XCTAssertEqual(age, 0)
    }

    func testPutRepliesRoundTripAndClear() {
        let suite = "jev.test.\(UUID().uuidString)"
        SharedPayload.putReplies([("好的，我晚点回你", 0.8), ("稍等我看下", 0.2)],
                                 analysisLine: "风险 2 · 随便聊聊",
                                 suite: suite)

        let (items, line, age) = SharedPayload.replies(suite: suite)
        XCTAssertEqual(items.map(\.text), ["好的，我晚点回你", "稍等我看下"])
        XCTAssertEqual(items.first?.prob, 0.8)
        XCTAssertEqual(line, "风险 2 · 随便聊聊")
        XCTAssertLessThan(age, 5)

        SharedPayload.clear(suite: suite)
        XCTAssertTrue(SharedPayload.replies(suite: suite).0.isEmpty)
    }

    func testOverwriteReplacesOldCandidates() {
        let suite = "jev.test.\(UUID().uuidString)"
        SharedPayload.putReplies([("旧候选", 1)], suite: suite)
        SharedPayload.putReplies([("新候选 A", 0.6), ("新候选 B", 0.4)], suite: suite)
        XCTAssertEqual(SharedPayload.replies(suite: suite).0.map(\.text), ["新候选 A", "新候选 B"])
    }
}
