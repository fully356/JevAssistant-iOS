import XCTest
@testable import JevAssistant

/// The share → app hand-off is the one seam iOS forces us to build by hand:
/// with no App Group available on a free Apple ID, the extension and the app
/// agree on a URL format instead. If the two sides ever disagree, sharing fails
/// with no error anywhere — the sheet closes and nothing happens.
final class ShareHandoffTests: XCTestCase {

    // MARK: - Round trip

    func testShortTextRoundTripsThroughTheURL() throws {
        let original = "张三：在吗\n我：在\n张三：那个事你记得吧"
        let url = try XCTUnwrap(ShareHandoff.inlineURL(for: original))
        XCTAssertEqual(ShareHandoff.parse(url), .text(original))
    }

    /// A conversation is full of characters that must survive URL encoding:
    /// Chinese, newlines, colons, and the odd ampersand or hash.
    func testAwkwardCharactersSurviveEncoding() throws {
        let original = "A&B: 100% #1\n对方：真的吗？\n我：C++ & C#"
        let url = try XCTUnwrap(ShareHandoff.inlineURL(for: original))
        guard case .text(let decoded) = ShareHandoff.parse(url) else {
            return XCTFail("expected text, got \(ShareHandoff.parse(url))")
        }
        XCTAssertEqual(decoded, original)
    }

    /// Nothing to hand over means no URL at all — opening the app for an empty
    /// payload would just show an empty analysis screen.
    func testEmptyTextProducesNoURL() {
        XCTAssertNil(ShareHandoff.inlineURL(for: ""))
    }

    // MARK: - Length fallback

    /// Past the inline limit the text must go to the pasteboard instead —
    /// silently truncating a conversation would be far worse than a banner.
    func testLongTextFallsBackToTheClipboard() {
        let long = String(repeating: "这是一段很长的对话。", count: 5000)
        XCTAssertNil(ShareHandoff.inlineURL(for: long),
                     "long text must not be squeezed into a URL")

        let url = ShareHandoff.handOffViaClipboard(text: long)
        XCTAssertEqual(ShareHandoff.parse(url), .clipboard(fingerprint: ShareHandoff.fingerprint(long)))
        XCTAssertEqual(UIPasteboard.general.string, long)
    }

    func testTextJustUnderTheLimitStillGoesInline() throws {
        // ASCII keeps the encoded length predictable (1 char per character).
        let text = String(repeating: "a", count: ShareHandoff.maxInlineChars - 200)
        XCTAssertNotNil(ShareHandoff.inlineURL(for: text))
    }

    // MARK: - Images

    func testImageGoesThroughTheClipboard() {
        let url = ShareHandoff.clipboardURL(image: true)
        XCTAssertEqual(ShareHandoff.parse(url), .clipboardImage)
    }

    // MARK: - Parsing rejects what is not ours

    func testForeignURLsParseToEmpty() {
        XCTAssertEqual(ShareHandoff.parse(URL(string: "https://example.com/shared?text=hi")!), .empty)
        XCTAssertEqual(ShareHandoff.parse(URL(string: "weixin://dl/chat")!), .empty)
    }

    /// A `jevassistant://` URL with nothing we recognize must do nothing,
    /// rather than opening the app and analyzing whatever was left over.
    func testOurSchemeWithNoPayloadIsEmpty() {
        XCTAssertEqual(ShareHandoff.parse(URL(string: "jevassistant://shared")!), .empty)
        XCTAssertEqual(ShareHandoff.parse(URL(string: "jevassistant://shared?via=nonsense")!), .empty)
        XCTAssertEqual(ShareHandoff.parse(URL(string: "jevassistant://other")!), .empty)
    }

    // MARK: - Resolving against the live pasteboard

    /// The pasteboard may be overwritten between the hand-off and the app
    /// opening. Analyzing the wrong text silently is worse than doing nothing,
    /// so a fingerprint mismatch must resolve to nil.
    func testClipboardResolveRejectsTextThatIsNotTheSharedOne() {
        let shared = "张三：在吗\n我：在"
        let url = ShareHandoff.handOffViaClipboard(text: shared)
        // The user copies something else before the app gets there.
        UIPasteboard.general.string = "完全不相干的东西"

        XCTAssertNil(ShareHandoff.resolve(ShareHandoff.parse(url)),
                     "must not hand back whatever happens to be on the pasteboard")
    }

    func testClipboardResolveAcceptsTheTextThatWasActuallyShared() throws {
        let shared = "张三：在吗\n我：在"
        let url = ShareHandoff.handOffViaClipboard(text: shared)
        let resolved = try XCTUnwrap(ShareHandoff.resolve(ShareHandoff.parse(url)))
        XCTAssertEqual(resolved.text, shared)
        XCTAssertNil(resolved.image)
    }

    /// A hand-off URL from before fingerprints existed has no `fp`; it should
    /// still work rather than breaking across an app update.
    func testClipboardResolveWithoutFingerprintStillWorks() throws {
        UIPasteboard.general.string = "老版本分享过来的"
        let resolved = try XCTUnwrap(ShareHandoff.resolve(.clipboard(fingerprint: nil)))
        XCTAssertEqual(resolved.text, "老版本分享过来的")
    }

    func testFingerprintDistinguishesDifferentText() {
        XCTAssertNotEqual(ShareHandoff.fingerprint("在吗"), ShareHandoff.fingerprint("在吗？"))
        XCTAssertEqual(ShareHandoff.fingerprint("一样的"), ShareHandoff.fingerprint("一样的"))
    }

    func testTextResolveNeedsNoPasteboard() throws {
        let resolved = try XCTUnwrap(ShareHandoff.resolve(.text("直接带过来的")))
        XCTAssertEqual(resolved.text, "直接带过来的")
    }

    func testEmptyResolvesToNothing() {
        XCTAssertNil(ShareHandoff.resolve(.empty))
    }
}

/// The hand-off feeds straight into the parser, so check the seam between them.
final class ShareToParserTests: XCTestCase {

    func testSharedTextParsesIntoMessages() throws {
        let shared = "张三：晚上吃什么\n我：随便你定\n张三：那火锅"
        let url = try XCTUnwrap(ShareHandoff.inlineURL(for: shared))
        guard case .text(let text) = ShareHandoff.parse(url),
              let payload = ShareHandoff.resolve(.text(text)) else {
            return XCTFail("hand-off did not survive the round trip")
        }
        let parsed = ChatTextParser.parse(payload.text ?? "", myNames: ["我"])
        XCTAssertEqual(parsed.messages.count, 3)
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "me", "other"])
        XCTAssertEqual(parsed.speakers, ["张三", "我"])
    }
}
