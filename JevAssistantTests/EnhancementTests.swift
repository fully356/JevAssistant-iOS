import XCTest
@testable import JevAssistant

/// Tests for the kernel features ported from jev-chat-for-wechat. All of these
/// are local logic — no network, no keychain, no UI.
final class EnhancementTests: XCTestCase {

    // MARK: - Filler

    func testFillerTexts() {
        XCTAssertTrue(FillerFilter.isFillerText("哈哈"))
        XCTAssertTrue(FillerFilter.isFillerText("嗯嗯嗯"))
        XCTAssertTrue(FillerFilter.isFillerText("😂😂"))
        XCTAssertTrue(FillerFilter.isFillerText("[微笑][微笑]"))
        XCTAssertTrue(FillerFilter.isFillerText("..."))
        XCTAssertFalse(FillerFilter.isFillerText("明天十点开会"))
        XCTAssertFalse(FillerFilter.isFillerText("在吗"))
        XCTAssertFalse(FillerFilter.isFillerText("我到了，你呢"))
    }

    /// One real line among the filler must keep the analysis on.
    func testOnlyAWholeRunOfFillerIsSkipped() {
        let run = [
            Msg(side: "other", text: "哈哈"),
            Msg(side: "me", text: "嗯"),
            Msg(side: "other", text: "好的"),
        ]
        XCTAssertTrue(FillerFilter.isFiller(run))

        let mixed = [
            Msg(side: "other", text: "明天十点开会"),
            Msg(side: "other", text: "嗯"),
            Msg(side: "other", text: "好的"),
        ]
        XCTAssertFalse(FillerFilter.isFiller(mixed))
    }

    // MARK: - Cache

    func testCacheHonoursFingerprintAndWindow() {
        let cache = AnalysisCache.shared
        cache.clear()
        let a = Analysis(latencyMs: 42)
        cache.put(signature: "sig", fingerprint: "cfg", analysis: a)

        XCTAssertEqual(cache.get(signature: "sig", fingerprint: "cfg", minutes: 5)?.latencyMs, 42)
        XCTAssertNil(cache.get(signature: "sig", fingerprint: "changed", minutes: 5))
        XCTAssertNil(cache.get(signature: "sig", fingerprint: "cfg", minutes: 0))
        XCTAssertNil(cache.get(signature: "other", fingerprint: "cfg", minutes: 5))
        cache.clear()
    }

    // MARK: - Voice profile

    func testNoProfileWithoutEvidence() {
        XCTAssertNil(VoiceProfile.build(from: []))
        let few = [LogEntry(side: "me", text: "好的呀", ts: 0, app: "ios")]
        XCTAssertNil(VoiceProfile.build(from: few))
    }

    func testProfileHintUsesOnlyMyLines() {
        let logs = (0..<8).map { i in
            LogEntry(side: "me", text: "好的呀，我\(i)点到😂", ts: 0, app: "ios")
        }
        // Their lines must not leak into my style.
        let profile = VoiceProfile.build(from: logs + [
            LogEntry(side: "other", text: "完全不同的说话方式！！！", ts: 0, app: "ios")
        ])
        XCTAssertNotNil(profile)
        XCTAssertGreaterThan(profile?.avgLength ?? 0, 0)
        XCTAssertTrue(profile?.promptHint?.contains("emoji") == true)
        XCTAssertFalse(profile?.promptHint?.contains("完全不同") == true)
    }

    // MARK: - Group detection

    @MainActor
    func testGroupTitles() {
        XCTAssertTrue(ContextBuilder.isGroupTitle("项目群 (12)"))
        XCTAssertTrue(ContextBuilder.isGroupTitle("一家人（5）"))
        // No 群 and no member count: do not guess from an ordinary name.
        XCTAssertFalse(ContextBuilder.isGroupTitle("相亲相爱一家人"))
        XCTAssertFalse(ContextBuilder.isGroupTitle("张三"))
        XCTAssertFalse(ContextBuilder.isGroupTitle(""))
    }

    // MARK: - Backup

    func testBackupRoundTrip() throws {
        var doc = BackupService.Document()
        doc.settings.judgeModel = "test-model"
        doc.settings.cacheMinutes = 12
        doc.settings.skipFiller = false
        doc.kb.notes = [Note(title: "忌口", content: "对花生过敏", tags: ["健康"])]

        let data = try BackupService.encode(doc)
        let back = try BackupService.decode(data)

        XCTAssertEqual(back.version, BackupService.currentVersion)
        XCTAssertEqual(back.settings.judgeModel, "test-model")
        XCTAssertEqual(back.settings.cacheMinutes, 12)
        XCTAssertFalse(back.settings.skipFiller)
        XCTAssertEqual(back.kb.notes.first?.content, "对花生过敏")
    }

    func testTemplateExportCarriesNoKeys() {
        // Keys are never part of a document made with includeKeys = false;
        // this is checked on the type itself so no live keychain is touched.
        var doc = BackupService.Document()
        XCTAssertFalse(doc.includeKeys)
        XCTAssertTrue(doc.settings.judgeKey.isEmpty)
        XCTAssertTrue(doc.settings.fallbackKey.isEmpty)
    }
}
