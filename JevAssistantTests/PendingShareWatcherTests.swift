import XCTest
@testable import JevAssistant

/// The last hop: a `jevassistant://` URL arriving at the app must actually put
/// the conversation in front of the analyzer.
///
/// `ShareHandoffTests` covers the format; this covers the wiring from a URL to
/// the published state the UI observes, which is the part that would fail
/// silently if `onOpenURL` were ever unhooked.
@MainActor
final class PendingShareWatcherTests: XCTestCase {

    private let watcher = PendingShareWatcher.shared

    override func setUp() {
        super.setUp()
        watcher.clear()
    }

    override func tearDown() {
        watcher.clear()
        super.tearDown()
    }

    func testInlineURLDeliversTextToTheUI() throws {
        let conversation = "张三：晚上吃什么\n我：随便你定"
        let url = try XCTUnwrap(ShareHandoff.inlineURL(for: conversation))

        XCTAssertTrue(watcher.receive(url: url), "a real hand-off must report success")
        XCTAssertEqual(watcher.incomingText, conversation)
        XCTAssertNil(watcher.incomingImage)
        XCTAssertEqual(watcher.source, .shareSheet)
    }

    func testClipboardURLDeliversThePasteboardText() throws {
        let conversation = "对方：在吗\n我：在的"
        let url = ShareHandoff.handOffViaClipboard(text: conversation)

        XCTAssertTrue(watcher.receive(url: url))
        XCTAssertEqual(watcher.incomingText, conversation)
    }

    /// A URL promising content the pasteboard no longer holds must report
    /// failure rather than handing the analyzer whatever is there now.
    func testClipboardURLWithStalePasteboardDeliversNothing() {
        let url = ShareHandoff.handOffViaClipboard(text: "分享的那段")
        UIPasteboard.general.string = "用户后复制的东西"

        XCTAssertFalse(watcher.receive(url: url))
        XCTAssertNil(watcher.incomingText)
    }

    /// A `jevassistant://` link that is not a share hand-off must be ignored,
    /// and must not consume the payload of a real one.
    func testUnrelatedURLIsIgnored() {
        XCTAssertFalse(watcher.receive(url: URL(string: "jevassistant://settings")!))
        XCTAssertFalse(watcher.receive(url: URL(string: "https://example.com")!))
        XCTAssertNil(watcher.incomingText)
    }

    func testImageURLDeliversImageData() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let url = ShareHandoff.handOffViaClipboard(image: image)

        XCTAssertTrue(watcher.receive(url: url))
        XCTAssertNotNil(watcher.incomingImage)
        XCTAssertNil(watcher.incomingText)
    }

    /// Clearing must reset both channels so a consumed payload is not
    /// re-analyzed when the view rebuilds.
    func testClearResetsThePayload() throws {
        let url = try XCTUnwrap(ShareHandoff.inlineURL(for: "对方：在吗"))
        watcher.receive(url: url)
        XCTAssertNotNil(watcher.incomingText)

        watcher.clear()
        XCTAssertNil(watcher.incomingText)
        XCTAssertNil(watcher.incomingImage)
    }

    // MARK: - Shortcuts entry point

    /// A Shortcut hands content over directly, with no URL and no pasteboard.
    /// This is the Back Tap → 截屏 → 分析截图 route.
    func testDirectImageDeliveryFromAShortcut() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let data = image.pngData()!

        watcher.receive(imageData: data, source: .shortcut)
        XCTAssertEqual(watcher.incomingImage, data)
        XCTAssertNil(watcher.incomingText)
        XCTAssertEqual(watcher.source, .shortcut)
        XCTAssertTrue(watcher.hasPending)
    }

    func testDirectTextDeliveryFromAShortcut() {
        watcher.receive(text: "张三：在吗\n我：在", source: .shortcut)
        XCTAssertEqual(watcher.incomingText, "张三：在吗\n我：在")
        XCTAssertNil(watcher.incomingImage)
        XCTAssertTrue(watcher.hasPending)
    }

    func testEmptyPayloadsAreIgnored() {
        watcher.receive(text: "", source: .shortcut)
        watcher.receive(imageData: Data(), source: .shortcut)
        XCTAssertFalse(watcher.hasPending)
    }

    /// `hasPending` is what the view's appear-time drain checks, and it must go
    /// false once the payload has been taken — otherwise a cold launch would
    /// re-analyze the same screenshot on every appear.
    func testHasPendingClearsWithThePayload() {
        watcher.receive(text: "对方：在吗", source: .shortcut)
        XCTAssertTrue(watcher.hasPending)
        watcher.clear()
        XCTAssertFalse(watcher.hasPending)
    }

    /// A screenshot Shortcut usually puts the image on the pasteboard as well.
    /// Delivering it directly must not also leave it looking like a fresh
    /// clipboard change, or the same capture gets analyzed twice.
    func testDirectDeliveryConsumesThePasteboardChange() async {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        UIPasteboard.general.image = image
        watcher.receive(imageData: image.pngData()!, source: .shortcut)
        watcher.clear()

        // Nothing new on the pasteboard since the hand-off, so nothing to notice.
        watcher.start(prefs: Prefs.shared)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(watcher.incomingText, "the pasteboard must not re-deliver what was just handed over")
    }

    /// The hand-off must survive the whole way into a snapshot the engine can
    /// analyze — URL → watcher → parser → messages with correct sides.
    func testHandOffReachesAParsableSnapshot() throws {
        let conversation = "张三：你到底还记不记得\n我：记得\n张三：那你说啊"
        let url = try XCTUnwrap(ShareHandoff.inlineURL(for: conversation))
        XCTAssertTrue(watcher.receive(url: url))

        let text = try XCTUnwrap(watcher.incomingText)
        let parsed = ChatTextParser.parse(text, myNames: ["我"])
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "me", "other"])
        XCTAssertEqual(parsed.messages.last?.text, "那你说啊")
    }
}

/// The clipboard gate decides what an ordinary copy is allowed to interrupt
/// with. Too strict and a shared message is silently swallowed; too loose and
/// every copied URL throws the analysis screen up.
@MainActor
final class ClipboardGateTests: XCTestCase {

    private let watcher = PendingShareWatcher.shared

    // MARK: - What must come through

    func testLabeledConversationIsDetected() {
        XCTAssertTrue(watcher.looksLikeConversation("张三：在吗\n我：在"))
    }

    func testSeveralBareLinesAreDetected() {
        XCTAssertTrue(watcher.looksLikeConversation("你最近怎么样\n还行\n周末有空吗\n到时候说"))
    }

    /// A single shared message — the shape WeChat produces when you share one
    /// message rather than several. This used to be dropped, so sharing
    /// appeared to do nothing at all.
    func testSingleChineseMessageIsDetected() {
        XCTAssertTrue(watcher.looksLikeConversation("你上次说的那个事到底还算不算数"))
    }

    // MARK: - What must not interrupt

    func testURLIsIgnored() {
        XCTAssertFalse(watcher.looksLikeConversation("https://example.com/some/path?a=1&b=2"))
    }

    func testPasswordIsIgnored() {
        XCTAssertFalse(watcher.looksLikeConversation("hunter2-Xk9!qZ"))
    }

    func testShortLineIsIgnored() {
        XCTAssertFalse(watcher.looksLikeConversation("好的"))
    }

    func testEmptyIsIgnored() {
        XCTAssertFalse(watcher.looksLikeConversation(""))
        XCTAssertFalse(watcher.looksLikeConversation("   \n  \n "))
    }

    /// English prose is not treated as a chat message — the single-line rule
    /// keys on CJK precisely so an English sentence or a line of code does not
    /// trigger an analysis.
    func testSingleEnglishLineIsIgnored() {
        XCTAssertFalse(watcher.looksLikeConversation("the quick brown fox jumps over the lazy dog"))
    }
}
