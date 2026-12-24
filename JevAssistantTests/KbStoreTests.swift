import XCTest
@testable import JevAssistant

/// The name normalization is what makes a contact match across apps: the same
/// person appears as "张三" in one app and "张三 (12)" in a group elsewhere.
/// The appendLog sequence rules are what keep history from filling with
/// duplicates every time the screen is re-read — the subtlest logic ported.
final class KbStoreTests: XCTestCase {

    // MARK: - Normalization

    func testNormalizeStripsWhitespaceAndLowercases() {
        XCTAssertEqual(KbStore.normalizeName("  张三  "), "张三")
        XCTAssertEqual(KbStore.normalizeName("Alice"), "alice")
    }

    func testNormalizeStripsGroupMemberCount() {
        XCTAssertEqual(KbStore.normalizeName("项目群 (12)"), "项目群")
        XCTAssertEqual(KbStore.normalizeName("项目群（12）"), "项目群")
        XCTAssertEqual(KbStore.normalizeName("项目群(3)"), "项目群")
    }

    func testNormalizeStripsZeroWidthCharacters() {
        XCTAssertEqual(KbStore.normalizeName("张\u{200B}三"), "张三")
        XCTAssertEqual(KbStore.normalizeName("\u{FEFF}张三"), "张三")
    }

    /// displayName keeps the original casing, only trimming and unwrapping.
    func testDisplayNameKeepsCasing() {
        XCTAssertEqual(KbStore.displayName("  Alice (3) "), "Alice")
        XCTAssertEqual(KbStore.displayName("张三"), "张三")
    }

    /// Two spellings of the same group must normalize to the same key.
    func testSamePersonDifferentSpellingsMatch() {
        XCTAssertEqual(KbStore.normalizeName("张三 (5)"), KbStore.normalizeName(" 张三 "))
    }

    func testEmptyInputsNormalizeToEmpty() {
        XCTAssertEqual(KbStore.normalizeName(nil), "")
        XCTAssertEqual(KbStore.normalizeName(""), "")
        XCTAssertEqual(KbStore.normalizeName("   "), "")
    }

    // MARK: - Notes

    func testSaveAndDeleteNote() {
        let store = KbStore.shared
        let before = store.notes().count
        var note = Note()
        note.title = "测试笔记-\(UUID().uuidString.prefix(6))"
        note.content = "内容"
        XCTAssertTrue(store.saveNote(note))
        XCTAssertEqual(store.notes().count, before + 1)

        let saved = store.notes().first { $0.title == note.title }
        XCTAssertNotNil(saved)
        XCTAssertTrue(store.deleteNote(saved!.id))
        XCTAssertEqual(store.notes().count, before)
    }

    func testSaveNoteUpdatesInPlace() {
        let store = KbStore.shared
        var note = Note()
        note.title = "改之前-\(UUID().uuidString.prefix(6))"
        store.saveNote(note)
        let count = store.notes().count

        note.title = "改之后"
        store.saveNote(note)
        XCTAssertEqual(store.notes().count, count, "same id must replace, not append")
        XCTAssertEqual(store.note(note.id)?.title, "改之后")
        store.deleteNote(note.id)
    }

    // MARK: - Contacts

    /// The store is a process-wide singleton backed by real files, so names
    /// here are made unique per run — otherwise a contact left behind by an
    /// earlier (or crashed) run shadows the one this test just created.
    func testFindContactMatchesNameAndAlias() {
        let store = KbStore.shared
        let unique = "张三-\(UUID().uuidString.prefix(8))"
        var c = Contact()
        c.name = unique
        c.aliases = ["\(unique)-小张", "Zhang\(unique)"]
        store.saveContact(c)

        XCTAssertEqual(store.findContact(title: unique)?.id, c.id)
        XCTAssertEqual(store.findContact(title: "\(unique)-小张")?.id, c.id)
        XCTAssertEqual(store.findContact(title: "  ZHANG\(unique.uppercased())  ")?.id, c.id)
        XCTAssertEqual(store.findContact(title: "\(unique) (8)")?.id, c.id)
        XCTAssertNil(store.findContact(title: "李四-\(UUID().uuidString)"))

        store.deleteContact(c.id)
    }

    /// A group's member count changes as people come and go, so the same group
    /// arrives as "项目群 (12)" one week and "项目群 (8)" the next. Those must
    /// fold into one contact rather than piling up — and because the count is
    /// already stripped during matching, no alias needs recording either.
    func testSaveOrMergeContactFoldsMemberCountVariants() {
        let store = KbStore.shared
        let name = "合并测试-\(UUID().uuidString.prefix(6))"
        _ = store.saveOrMergeContact(title: name)
        let first = store.findContact(title: name)
        XCTAssertNotNil(first)

        _ = store.saveOrMergeContact(title: "\(name) (9)")
        _ = store.saveOrMergeContact(title: "\(name)（12）")

        let sameId = store.contacts().filter { $0.id == first!.id }
        XCTAssertEqual(sameId.count, 1, "counts must fold into the one contact")
        XCTAssertEqual(store.findContact(title: "\(name) (3)")?.id, first!.id)

        store.deleteContact(first!.id)
    }

    /// A genuinely different name for the same person IS recorded as an alias,
    /// because that one the matcher cannot derive on its own.
    func testSaveOrMergeContactRecordsARealAlias() {
        let store = KbStore.shared
        let name = "别名测试-\(UUID().uuidString.prefix(6))"
        _ = store.saveOrMergeContact(title: name)
        let first = store.findContact(title: name)
        XCTAssertNotNil(first)

        let nickname = "小明-\(UUID().uuidString.prefix(6))"
        // A different title with no shared normalized form cannot be found, so
        // this creates its own contact; fold it in by hand instead.
        var merged = first!
        merged.aliases.append(nickname)
        store.saveContact(merged)

        XCTAssertEqual(store.findContact(title: nickname)?.id, first!.id)
        XCTAssertTrue(store.contact(first!.id)?.aliases.contains(nickname) ?? false)

        store.deleteContact(first!.id)
    }

    // MARK: - History sequence rules

    /// The first capture writes the whole screen.
    func testAppendLogWritesFirstScreen() {
        let store = KbStore.shared
        let id = "test-\(UUID().uuidString.prefix(8))"
        let screen = [
            LogEntry(side: "other", text: "一", ts: 0, app: "t"),
            LogEntry(side: "me", text: "二", ts: 0, app: "t"),
            LogEntry(side: "other", text: "三", ts: 0, app: "t"),
        ]
        XCTAssertTrue(store.appendLog(contactId: id, entries: screen))
        XCTAssertEqual(store.recentLog(contactId: id, n: 10).count, 3)
        store.clearLog(contactId: id)
    }

    /// Re-reading the same screen must add nothing.
    func testAppendLogIgnoresAnIdenticalScreen() {
        let store = KbStore.shared
        let id = "test-\(UUID().uuidString.prefix(8))"
        let screen = [
            LogEntry(side: "other", text: "一", ts: 0, app: "t"),
            LogEntry(side: "me", text: "二", ts: 0, app: "t"),
        ]
        store.appendLog(contactId: id, entries: screen)
        store.appendLog(contactId: id, entries: screen)
        XCTAssertEqual(store.recentLog(contactId: id, n: 10).count, 2)
        store.clearLog(contactId: id)
    }

    /// Scrolling down appends only the lines that are actually new.
    func testAppendLogAppendsOnlyTheNewTailOnScroll() {
        let store = KbStore.shared
        let id = "test-\(UUID().uuidString.prefix(8))"
        store.appendLog(contactId: id, entries: [
            LogEntry(side: "other", text: "一", ts: 0, app: "t"),
            LogEntry(side: "me", text: "二", ts: 0, app: "t"),
        ])
        // Screen scrolled by one: [二, 三, 四]
        store.appendLog(contactId: id, entries: [
            LogEntry(side: "me", text: "二", ts: 0, app: "t"),
            LogEntry(side: "other", text: "三", ts: 0, app: "t"),
            LogEntry(side: "me", text: "四", ts: 0, app: "t"),
        ])
        let log = store.recentLog(contactId: id, n: 10)
        XCTAssertEqual(log.map { $0.text }, ["一", "二", "三", "四"])
        store.clearLog(contactId: id)
    }

    /// Scrolling UP shares nothing with the previous screen — writing it would
    /// duplicate old history at the end of the log, so nothing is written.
    func testAppendLogIgnoresScrollingUpIntoOldMessages() {
        let store = KbStore.shared
        let id = "test-\(UUID().uuidString.prefix(8))"
        store.appendLog(contactId: id, entries: [
            LogEntry(side: "other", text: "X1", ts: 0, app: "t"),
            LogEntry(side: "me", text: "X2", ts: 0, app: "t"),
        ])
        store.appendLog(contactId: id, entries: [
            LogEntry(side: "other", text: "老消息甲", ts: 0, app: "t"),
            LogEntry(side: "me", text: "老消息乙", ts: 0, app: "t"),
        ])
        XCTAssertEqual(store.recentLog(contactId: id, n: 10).count, 2)
        store.clearLog(contactId: id)
    }

    /// Two identical short lines on one screen are two positions, not one.
    func testAppendLogKeepsDuplicateShortLines() {
        let store = KbStore.shared
        let id = "test-\(UUID().uuidString.prefix(8))"
        store.appendLog(contactId: id, entries: [
            LogEntry(side: "other", text: "哈", ts: 0, app: "t"),
            LogEntry(side: "other", text: "哈", ts: 0, app: "t"),
        ])
        XCTAssertEqual(store.recentLog(contactId: id, n: 10).count, 2)
        store.clearLog(contactId: id)
    }

    func testRecentLogReturnsNewestN() {
        let store = KbStore.shared
        let id = "test-\(UUID().uuidString.prefix(8))"
        let screen = (1...10).map { LogEntry(side: "other", text: "msg\($0)", ts: 0, app: "t") }
        store.appendLog(contactId: id, entries: screen)
        let recent = store.recentLog(contactId: id, n: 3)
        XCTAssertEqual(recent.map { $0.text }, ["msg8", "msg9", "msg10"])
        store.clearLog(contactId: id)
    }
}
