import XCTest
@testable import JevAssistant

/// Broadcast OCR produced by the live extension is consumed by the keyboard
/// and the main app through a shared App Group snapshot. These are the pure
/// functions that decide what lands in that snapshot — kept dependency-free
/// so they are testable without a real ReplayKit broadcast.
final class LiveCaptureTests: XCTestCase {

    private func line(_ text: String, y: CGFloat, x: CGFloat, width: CGFloat = 0.3,
                      height: CGFloat = 0.03) -> OcrLine {
        OcrLine(text: text, box: CGRect(x: x, y: y, width: width, height: height))
    }

    private func snap(_ lines: [LiveLine], recent: [String] = []) -> LiveSnapshot {
        let now = Date()
        return LiveSnapshot(updatedAt: now, changedAt: now, lines: lines,
                            frameCount: 1, recent: recent)
    }

    // MARK: - Parsing & cleaning

    func testUiTokensAndTimestampsAreDropped() {
        let lines = [
            line("20:31", y: 0.70, x: 0.46, width: 0.08),
            line("发送", y: 0.02, x: 0.45, width: 0.1),
            line("读屏幕分析", y: 0.10, x: 0.1, width: 0.3),
            line("读屏 开", y: 0.11, x: 0.1, width: 0.2),
            line("读屏分析已关", y: 0.12, x: 0.1, width: 0.3),
            line("在吗，周末的方案看了没", y: 0.55, x: 0.05, width: 0.4),
        ]
        let parsed = LiveParser.parse(lines)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed.first?.text, "在吗，周末的方案看了没")
        XCTAssertEqual(parsed.first?.side, "other")
    }

    func testKeyboardLiveEnabledDefaultsOn() {
        XCTAssertTrue(LiveStore.keyboardLiveEnabled)
    }

    func testTwoSidedChatIsDetected() {
        let lines = [
            LiveLine(side: "other", text: "在吗"),
            LiveLine(side: "me", text: "在的"),
        ]
        XCTAssertTrue(LiveParser.looksLikeConversation(lines))
        XCTAssertFalse(LiveParser.looksLikeConversation([LiveLine(side: "me", text: "在的在的")]))
    }

    func testConversationExtensionOverlap() {
        let prev = [LiveLine(side: "other", text: "周末去哪"), LiveLine(side: "me", text: "还没定")]
        let scrolled = [LiveLine(side: "other", text: "周末去哪"), LiveLine(side: "other", text: "上次那家店")]
        let unrelated = [LiveLine(side: "other", text: "相册"), LiveLine(side: "me", text: "设置")]
        XCTAssertTrue(LiveParser.extendsConversation(scrolled, previous: prev))
        XCTAssertFalse(LiveParser.extendsConversation(unrelated, previous: prev))
    }

    // MARK: - Fuzzy dedup

    func testSameMessageVariants() {
        XCTAssertTrue(LiveParser.areSameMessage("拉一 把", "拉一把"))
        XCTAssertTrue(LiveParser.areSameMessage("周五之前给你一版完整的，带预算表", "周五之前给你一版完整的"))
        XCTAssertFalse(LiveParser.areSameMessage("好的", "好的呀"))
        XCTAssertEqual(LiveParser.levenshtein("wizard", "wizzard"), 1)
    }

    func testMergingRecentKeepsFullerVersionAndCaps() {
        let merged = LiveStore.mergingRecent(
            existing: ["周五之前给你一版完整的", "在吗"],
            found: ["周五之前给你一版完整的，带预算表", "在吗"],
            cap: 6
        )
        XCTAssertEqual(merged, ["周五之前给你一版完整的，带预算表", "在吗"])
        let capped = LiveStore.mergingRecent(existing: [], found: (1...10).map { "第\($0)条消息内容" }, cap: 6)
        XCTAssertEqual(capped.count, 6)
    }

    // MARK: - Snapshot semantics

    func testLatestIncomingAndContext() {
        let s = snap([
            LiveLine(side: "me", text: "我先看一眼"),
            LiveLine(side: "other", text: "在吗"),
            LiveLine(side: "me", text: "在的"),
            LiveLine(side: "other", text: "方案看了没"),
            LiveLine(side: "other", text: "记得带报价"),
        ])
        XCTAssertEqual(s.latestIncoming, "方案看了没\n记得带报价")
        XCTAssertEqual(s.contextText, "我：我先看一眼\n对方：在吗\n我：在的")
    }

    func testLatestIncomingIsNilWhenLastBubbleIsMine() {
        let s = snap([
            LiveLine(side: "other", text: "在吗"),
            LiveLine(side: "me", text: "在的"),
        ])
        XCTAssertNil(s.latestIncoming)
        XCTAssertNil(s.contextText)
    }

    func testSnapshotConvertsToChatSnapshotForPipeline() {
        let s = snap([
            LiveLine(side: "other", text: "在吗"),
            LiveLine(side: "me", text: "在的"),
        ])
        let chat = s.toChatSnapshot()
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertEqual(chat.messages.last?.side, "me")
        XCTAssertEqual(chat.messages.last?.text, "在的")
    }

    func testFreshnessUsesHeartbeatWindow() {
        let now = Date()
        let fresh = LiveSnapshot(updatedAt: now, changedAt: now, lines: [], frameCount: 1)
        let stale = LiveSnapshot(updatedAt: now.addingTimeInterval(-200),
                                 changedAt: now.addingTimeInterval(-200), lines: [], frameCount: 1)
        XCTAssertTrue(LiveStore.isFresh(fresh))
        XCTAssertFalse(LiveStore.isFresh(stale))
    }

    func testIncomingClusters() {
        let clusters = LiveParser.incomingClusters(in: [
            LiveLine(side: "other", text: "第一句"),
            LiveLine(side: "other", text: "第二句"),
            LiveLine(side: "me", text: "我回的"),
            LiveLine(side: "other", text: "更早的一条"),
        ])
        XCTAssertEqual(clusters, ["更早的一条", "第一句\n第二句"])
    }

    // MARK: - Keyboard config round trip

    func testKeyboardConfigRoundTrip() {
        let cfg = KeyboardConfig(
            judge: JudgeConfig(endpoint: "https://example.com/judge", key: "k",
                               model: "jev", mode: .jevDecisions),
            reply: ReplyConfig(endpoint: "https://example.com/chat", key: "r",
                               model: "m", historyCount: 10),
            fallback: nil,
            fallbackEnabled: false,
            relationship: "伴侣",
            candidateCount: 2,
            styleSlots: ["高情商", ""],
            customStyles: ["", ""],
            replyLanguage: "auto",
            skipFiller: true,
            dualJudge: true,
            knowledgeText: "忌口：花生",
            voiceHint: "偏好短句"
        )
        let data = try! JSONEncoder().encode(cfg)
        let decoded = try! JSONDecoder().decode(KeyboardConfig.self, from: data)
        XCTAssertEqual(decoded.judge.endpoint, cfg.judge.endpoint)
        XCTAssertEqual(decoded.styleSlots, cfg.styleSlots)
        XCTAssertEqual(decoded.knowledgeText, "忌口：花生")
        XCTAssertEqual(decoded.candidateCount, 2)
    }
}
