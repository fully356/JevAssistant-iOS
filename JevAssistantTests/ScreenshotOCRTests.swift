import XCTest
@testable import JevAssistant

/// Screenshot capture is the one input path where the app has to *infer* the
/// conversation rather than being handed it, so the guards that keep non-chat
/// text out of the analysis are worth pinning down.
///
/// `OcrLine.box` uses Vision's coordinates: normalized, origin bottom-left.
final class ScreenshotOCRTests: XCTestCase {

    /// `y` is the box's BOTTOM edge, `height` its height, both normalized.
    private func line(_ text: String, y: CGFloat, height: CGFloat = 0.02,
                      x: CGFloat = 0.1, width: CGFloat = 0.5) -> OcrLine {
        OcrLine(text: text, box: CGRect(x: x, y: y, width: width, height: height))
    }

    /// The status bar is not a message. Leaving it in puts "22:24" and "62%"
    /// into the conversation.
    func testStatusBarIsExcluded() {
        let lines = [
            line("22:24", y: 0.965),
            line("62%", y: 0.965, x: 0.85, width: 0.1),
            line("张三：在吗", y: 0.80),
        ]
        let bubbles = ScreenshotOCR.groupIntoBubbles(lines)
        XCTAssertEqual(bubbles.count, 1)
        XCTAssertEqual(bubbles.first?.text, "张三：在吗")
    }

    /// The important one. The input bar sits BELOW the last real message, so
    /// leaving it in makes its placeholder the "latest message" — and the
    /// latest message is what Jev judges. The whole analysis would be about
    /// the text "发送消息".
    func testInputBarIsExcludedSoItCannotBecomeTheLatestMessage() {
        let lines = [
            line("对方：那你说啊", y: 0.35),
            line("我：在的", y: 0.28),
            line("发送消息", y: 0.05, x: 0.05, width: 0.3),
        ]
        let bubbles = ScreenshotOCR.groupIntoBubbles(lines)
        XCTAssertEqual(bubbles.map { $0.text }, ["对方：那你说啊", "我：在的"])
        XCTAssertEqual(bubbles.last?.text, "我：在的",
                       "the last real message must remain the latest, not the input placeholder")
    }

    /// A message that merely sits low in the visible area is still a message.
    func testMessagesJustAboveTheInputBarSurvive() {
        let lines = [line("对方：最后一句", y: 0.12)]
        XCTAssertEqual(ScreenshotOCR.groupIntoBubbles(lines).count, 1)
    }

    func testEmptyInputProducesNoBubbles() {
        XCTAssertTrue(ScreenshotOCR.groupIntoBubbles([]).isEmpty)
    }

    /// Everything filtered out must yield an empty result, not a crash or a
    /// phantom bubble.
    func testScreenWithNothingButChromeProducesNoBubbles() {
        let lines = [
            line("22:24", y: 0.965),
            line("发送消息", y: 0.04),
        ]
        XCTAssertTrue(ScreenshotOCR.groupIntoBubbles(lines).isEmpty)
    }

    // MARK: - Sides and grouping

    /// Lines close together are one message; a visible gap starts a new one.
    func testNearbyLinesJoinAndDistantLinesSplit() {
        let lines = [
            line("第一行", y: 0.60, height: 0.03),
            line("第二行", y: 0.575, height: 0.03),   // tight: same bubble
            line("另一条", y: 0.40, height: 0.03),   // gap: new bubble
        ]
        let bubbles = ScreenshotOCR.groupIntoBubbles(lines)
        XCTAssertEqual(bubbles.count, 2)
        XCTAssertEqual(bubbles.first?.text, "第一行\n第二行")
    }

    func testBubbleHuggingTheRightEdgeIsMine() {
        let mine = ScreenshotOCR.groupIntoBubbles([line("我说的", y: 0.5, x: 0.6, width: 0.35)])
        XCTAssertEqual(mine.first?.side, "me")

        let theirs = ScreenshotOCR.groupIntoBubbles([line("对方说的", y: 0.5, x: 0.05, width: 0.35)])
        XCTAssertEqual(theirs.first?.side, "other")
    }

    /// A full-width bubble has no side to read. Claiming it is ours would
    /// mislabel the other person's message as the user's — worse than admitting
    /// the ambiguity, which the caller surfaces as a confirmation prompt.
    func testAmbiguousWidthDefaultsToOther() {
        let bubbles = ScreenshotOCR.groupIntoBubbles([line("很长的消息", y: 0.5, x: 0.03, width: 0.94)])
        XCTAssertEqual(bubbles.first?.side, "other")
    }

    /// A long message's text centre drifts toward the middle of the screen, so
    /// side is decided by the bubble's own margins instead.
    func testLongRightAlignedMessageIsStillMine() {
        let bubbles = ScreenshotOCR.groupIntoBubbles([line("很长的一条", y: 0.5, x: 0.25, width: 0.72)])
        XCTAssertEqual(bubbles.first?.side, "me",
                       "a wide right-aligned bubble is still right-aligned")
    }
}
