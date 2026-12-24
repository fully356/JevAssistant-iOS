import XCTest
@testable import JevAssistant

/// The parser is the iOS replacement for reading a chat app's view tree, so it
/// carries the burden the accessibility adapters used to. These tests cover the
/// four shapes it recognizes and, importantly, the cases where it must refuse
/// to guess.
final class ChatTextParserTests: XCTestCase {

    // MARK: - Shape 1: labeled

    func testLabeledLinesWithFullWidthColon() {
        let raw = """
        张三：晚上吃什么
        我：随便你定
        张三：那火锅
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.shape, .labeled)
        XCTAssertEqual(parsed.messages.count, 3)
        XCTAssertEqual(parsed.messages[0].side, "other")
        XCTAssertEqual(parsed.messages[1].side, "me")
        XCTAssertEqual(parsed.messages[2].side, "other")
        XCTAssertEqual(parsed.speakers, ["张三", "我"])
    }

    func testLabeledLinesWithHalfWidthColon() {
        let raw = """
        Alice: hey
        me: hi
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["me"])
        XCTAssertEqual(parsed.shape, .labeled)
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "me"])
    }

    /// A multi-line message keeps its internal line breaks.
    func testContinuationLinesJoinTheOpenBubble() {
        let raw = """
        张三：第一行
        第二行
        第三行
        我：好
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.messages.count, 2)
        XCTAssertEqual(parsed.messages[0].text, "第一行\n第二行\n第三行")
        XCTAssertEqual(parsed.messages[1].side, "me")
    }

    /// Consecutive lines from the same speaker are separate messages in the
    /// source but adjacent bubbles — they must not be merged into one.
    func testSameSpeakerTwiceIsTwoMessages() {
        let raw = """
        张三：在吗
        张三：在吗？
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.messages.count, 2)
    }

    /// A timestamp line must not be mistaken for a `昵称: 内容` label.
    func testTimestampLineIsNotTreatedAsALabel() {
        let raw = """
        张三：在吗
        10:30
        我：在
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.messages.count, 2)
        XCTAssertEqual(parsed.messages[0].text, "在吗\n10:30")
    }

    /// `昨天 17:24` looks exactly like `昵称: 内容` ("昨天 17" : "24"). Left in,
    /// every following line becomes that bubble's continuation and the whole
    /// conversation collapses into ONE message.
    func testDateTimeSeparatorDoesNotCollapseConversation() {
        let raw = """
        13:37
        海龙哥
        不知道咋回事，上次去医院检查开的药
        昨天 17:24
        缺酒。喝点小酒杀杀菌消消炎
        中
        """
        let parsed = ChatTextParser.parse(raw, myNames: [])
        XCTAssertNotEqual(parsed.shape, .labeled)
        XCTAssertEqual(parsed.messages.count, 4)   // 海龙哥 + 2 lines + 中
        XCTAssertFalse(parsed.messages.contains { $0.text.contains("17:24") })
    }

    // MARK: - Shape 3: WeChat export

    func testWeChatExportFormat() {
        let raw = """
        张三 2024-01-01 10:00
        你上次说的那个事
        我 2024-01-01 10:01
        哪个事
        张三 2024-01-01 10:02
        就那个
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.shape, .wechatExport)
        XCTAssertEqual(parsed.messages.count, 3)
        XCTAssertEqual(parsed.messages[0].side, "other")
        XCTAssertEqual(parsed.messages[1].side, "me")
        XCTAssertEqual(parsed.messages[2].text, "就那个")
    }

    /// A single timestamp-looking line is not enough to switch shapes — a
    /// message that merely resembles a header must not hijack the parse.
    func testSingleHeaderDoesNotTriggerExportShape() {
        let raw = """
        张三 10:00
        在吗
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertNotEqual(parsed.shape, .wechatExport)
    }

    // MARK: - Shape 3b: WeChat multi-select copy (sender line, time line)

    /// WeChat's multi-select copy puts the sender on one line and the timestamp
    /// on the next. This used to fall through to bareLines, so every message was
    /// treated as "对方" and the user's own lines were never recognised.
    func testWeChatTwoLineHeaderSplitsSenders() {
        let raw = """
        阿宴（招代理）
        2026年10月31日 20:41
        后面结余2000以下了不用给了分成哥

        阿宴（招代理）
        2026年10月31日 20:41
        不能白忙活

        A北京家教茜茜老师（招代理）
        2026年10月31日 20:42
        多少都得分点，意思意思，规矩不能乱。
        现在钱太少也没啥分的，都不说嫩多了，爆单了该咋算咋算。

        阿宴（招代理）
        2026年10月31日 20:43
        中哥 啥时候来了咱们说
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["A北京家教茜茜老师（招代理）"])
        XCTAssertEqual(parsed.shape, .wechatExport)
        XCTAssertEqual(parsed.messages.count, 4)
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "other", "me", "other"])
        XCTAssertEqual(parsed.speakers, ["阿宴（招代理）", "A北京家教茜茜老师（招代理）"])
        // A multi-line message keeps its internal line break.
        XCTAssertEqual(parsed.messages[2].text,
                       "多少都得分点，意思意思，规矩不能乱。\n现在钱太少也没啥分的，都不说嫩多了，爆单了该咋算咋算。")
    }

    /// Without the nickname in `myNames` nothing may be guessed: the sides come
    /// back as "other" and the UI is expected to ask who is who.
    func testWeChatTwoLineHeaderUnknownSelfDoesNotGuess() {
        let raw = """
        阿宴（招代理）
        2026年10月31日 20:41
        不能白忙活

        A北京家教茜茜老师（招代理）
        2026年10月31日 20:42
        多少都得分点
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.shape, .wechatExport)
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "other"])
        XCTAssertEqual(parsed.speakers.count, 2)
    }

    /// A lone name/time pair inside prose must not switch shapes.
    func testWeChatTwoLineHeaderNeedsTwoHeaders() {
        let raw = """
        明天见
        10:30
        好的
        """
        let parsed = ChatTextParser.parse(raw, myNames: [])
        XCTAssertNotEqual(parsed.shape, .wechatExport)
    }

    // MARK: - Shape 4: bare lines

    /// With no speaker information the parser must NOT invent sides — it
    /// returns bareLines so the UI asks, rather than silently guessing.
    func testBareLinesReportNoSpeakers() {
        let raw = """
        你最近怎么样
        还行
        周末有空吗
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.shape, .bareLines)
        XCTAssertTrue(parsed.speakers.isEmpty)
        XCTAssertEqual(parsed.messages.count, 3)
    }

    // MARK: - My names

    func testCustomNicknameIsRecognizedAsMe() {
        let raw = """
        张三：在吗
        小明：在的
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["小明"])
        XCTAssertEqual(parsed.messages[0].side, "other")
        XCTAssertEqual(parsed.messages[1].side, "me")
    }

    func testBuiltInMeAliases() {
        for alias in ["我", "me", "自己", "本人"] {
            let raw = "张三：在吗\n\(alias)：在的"
            let parsed = ChatTextParser.parse(raw, myNames: [])
            XCTAssertEqual(parsed.messages[1].side, "me", "\(alias) should read as me")
        }
    }

    /// Without a configured nickname, another person's name must not become us.
    func testUnknownNameIsOther() {
        let raw = "张三：在吗\n李四：在的"
        let parsed = ChatTextParser.parse(raw, myNames: ["王五"])
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "other"])
    }

    // MARK: - Empty & title

    func testEmptyInput() {
        XCTAssertEqual(ChatTextParser.parse("", myNames: []).shape, .empty)
        XCTAssertEqual(ChatTextParser.parse("   \n  \n", myNames: []).shape, .empty)
    }

    func testGuessTitleAcceptsAPlainFirstLine() {
        XCTAssertEqual(ChatTextParser.guessTitle(from: "张三\n你好"), "张三")
    }

    /// A first line that is itself a message is not a title.
    func testGuessTitleRejectsMessageShapedLines() {
        XCTAssertNil(ChatTextParser.guessTitle(from: "张三：你好\n我：在"))
        XCTAssertNil(ChatTextParser.guessTitle(from: "你好吗？\n我很好"))
    }
}

/// `ParsedChat.Shape` needs Equatable for the assertions above.
extension ParsedChat.Shape: Equatable {}

/// The WeChat multi-select copy format: `昵称 时间 内容` on one line per
/// message. This is the shape that made "copy several messages, only one shows
/// up" — before it was recognized, every line fell through to bare-lines and a
/// single-line conversation got collapsed.
final class NameTimeContentTests: XCTestCase {

    func testWeChatMultiSelectCopyFormat() {
        let raw = """
        张三 14:22 明天上午十点开会，带笔记本
        我 14:23 收到，在哪个会议室？
        张三 14:25 三楼大会议室
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.shape, .nameTimeContent)
        XCTAssertEqual(parsed.messages.count, 3)
        XCTAssertEqual(parsed.messages[0].side, "other")
        XCTAssertEqual(parsed.messages[0].text, "明天上午十点开会，带笔记本")
        XCTAssertEqual(parsed.messages[1].side, "me")
        XCTAssertEqual(parsed.messages[1].text, "收到，在哪个会议室？")
        XCTAssertEqual(parsed.messages[2].text, "三楼大会议室")
        XCTAssertEqual(parsed.speakers, ["张三", "我"])
    }

    func testWithSecondsInTheTime() {
        let raw = """
        张三 14:22:08 第一句
        李四 14:23:11 第二句
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.shape, .nameTimeContent)
        XCTAssertEqual(parsed.messages.map { $0.text }, ["第一句", "第二句"])
    }

    /// The time token and its surrounding spaces must be stripped from the body
    /// — they are metadata, not what the person said.
    func testTimeIsNotPartOfTheMessage() {
        let raw = """
        张三 14:22 在吗
        我 14:23 在的
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertFalse(parsed.messages[0].text.contains("14:22"))
        XCTAssertEqual(parsed.messages[0].text, "在吗")
    }

    /// A single message that merely contains a clock time must not hijack the
    /// parse — the same rule the WeChat-export shape enforces.
    func testSingleMessageWithATimeDoesNotTriggerTheShape() {
        let raw = "我们 14:22 见"
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertNotEqual(parsed.shape, .nameTimeContent)
    }

    func testEmptyBodyIsSkipped() {
        let raw = """
        张三 14:22 第一句
        李四 14:23
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["我"])
        XCTAssertEqual(parsed.messages.count, 1)
        XCTAssertEqual(parsed.droppedLines, 1)
    }
}

    // MARK: - Contacts (knowledge-base contacts pin down "对方")

    /// A 1-on-1 transcript whose other party matches a saved contact: the
    /// remaining speaker can only be the user, so the parser assigns it "me"
    /// and the analysis runs without asking.
    func testContactMakesTwoSpeakerChatAutoResolve() {
        let raw = """
        张三：晚上吃什么
        李四：随便你定
        张三：那火锅
        """
        let parsed = ChatTextParser.parse(raw, myNames: [], otherNames: ["张三"])
        XCTAssertEqual(parsed.shape, .labeled)
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "me", "other"])
    }

    /// Transcript names often carry a tag the saved contact does not
    /// ("阿宴（招代理）" vs a saved "阿宴"). A prefix match covers that.
    func testContactPrefixMatchHandlesTaggedNames() {
        let raw = """
        阿宴（招代理）
        2026年10月31日 20:41
        后面结余2000以下了不用给了分成哥

        A北京家教茜茜老师（招代理）
        2026年10月31日 20:42
        多少都得分点
        """
        let parsed = ChatTextParser.parse(raw, myNames: [], otherNames: ["阿宴"])
        XCTAssertEqual(parsed.shape, .wechatExport)
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "me"])
    }

    /// Two speakers neither of which is a saved contact: nothing may be
    /// guessed — the UI still asks who is who.
    func testTwoUnknownSpeakersStillAsk() {
        let raw = """
        张三：在吗
        李四：在的
        """
        let parsed = ChatTextParser.parse(raw, myNames: [], otherNames: ["王五"])
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "other"])
    }

    /// A three-way conversation with one contact is still ambiguous: the
    /// contact is known, but the other two speakers are not, so no "me" may be
    /// invented.
    func testThreeSpeakersWithContactStillAsk() {
        let raw = """
        张三：在吗
        李四：在的
        王五：都在
        """
        let parsed = ChatTextParser.parse(raw, myNames: [], otherNames: ["张三"])
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "other", "other"])
    }

    /// Both speakers are saved contacts: no side can be inferred.
    func testTwoContactsStillAsk() {
        let raw = """
        张三：晚上吃什么
        李四：随便你定
        """
        let parsed = ChatTextParser.parse(raw, myNames: [], otherNames: ["张三", "李四"])
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "other"])
    }

    /// A name in `myNames` is "me" even when it is also a saved contact.
    func testMyNamesWinOverContact() {
        let raw = """
        张三：在吗
        小明：在的
        """
        let parsed = ChatTextParser.parse(raw, myNames: ["小明"], otherNames: ["小明"])
        XCTAssertEqual(parsed.messages.map { $0.side }, ["other", "me"])
    }
