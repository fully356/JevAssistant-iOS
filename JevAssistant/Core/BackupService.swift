import Foundation

/// Explicit, user-triggered backup of everything that lives on the device.
///
/// Two rules matter:
///  1. Keys are opt-in. A template export never contains a key, and importing
///     a template never wipes the keys already in this device's Keychain.
///  2. Nothing leaves the device unless the user shares the generated file.
enum BackupService {

    static let currentVersion = 1

    struct Settings: Codable {
        var judgeProvider = ""
        var judgeBaseUrl = ""
        var judgeModel = ""
        var judgeMode = ""
        var judgeKey = ""
        var replyBaseUrl = ""
        var replyModel = ""
        var replyKey = ""
        var visionBaseUrl = ""
        var visionModel = ""
        var visionKey = ""
        var ocrEngine = ""
        var contextEnabled = false
        var contextHistoryCount = 30
        var relationship = ""
        var enabled = true
        var myNames: [String] = []
        var whitelist: [String] = []
        var clipboardWatch = true
        var skipFiller = true
        var cacheMinutes = 5
        var dualJudge = true
        var voiceProfileEnabled = true
        var groupAware = true
        var fallbackEnabled = false
        var fallbackBaseUrl = ""
        var fallbackModel = ""
        var fallbackKey = ""
        var candidateCount = 3
        var replyLanguage = "auto"
        var styleSlots: [String] = ["", ""]
        var customStyles: [String] = ["", ""]
    }

    struct Document: Codable {
        var version = currentVersion
        var exportedAt: Double = 0
        /// False means every key field above is empty by construction.
        var includeKeys = false
        var settings = Settings()
        var kb = KbExport()
    }

    @MainActor
    static func makeDocument(prefs: Prefs, includeKeys: Bool) -> Document {
        let s = Settings(
            judgeProvider: prefs.judgeProvider,
            judgeBaseUrl: prefs.judgeBaseUrl,
            judgeModel: prefs.judgeModel,
            judgeMode: prefs.judgeMode,
            judgeKey: includeKeys ? prefs.judgeKey : "",
            replyBaseUrl: prefs.replyBaseUrl,
            replyModel: prefs.replyModel,
            replyKey: includeKeys ? prefs.replyKey : "",
            visionBaseUrl: prefs.visionBaseUrl,
            visionModel: prefs.visionModel,
            visionKey: includeKeys ? prefs.visionKey : "",
            ocrEngine: prefs.ocrEngine,
            contextEnabled: prefs.contextEnabled,
            contextHistoryCount: prefs.contextHistoryCount,
            relationship: prefs.relationship,
            enabled: prefs.enabled,
            myNames: prefs.myNames,
            whitelist: prefs.whitelist,
            clipboardWatch: prefs.clipboardWatch,
            skipFiller: prefs.skipFiller,
            cacheMinutes: prefs.cacheMinutes,
            dualJudge: prefs.dualJudge,
            voiceProfileEnabled: prefs.voiceProfileEnabled,
            groupAware: prefs.groupAware,
            fallbackEnabled: prefs.fallbackEnabled,
            fallbackBaseUrl: prefs.fallbackBaseUrl,
            fallbackModel: prefs.fallbackModel,
            fallbackKey: includeKeys ? prefs.fallbackKey : "",
            candidateCount: prefs.candidateCount,
            replyLanguage: prefs.replyLanguage,
            styleSlots: prefs.styleSlots,
            customStyles: prefs.customStyles
        )
        return Document(exportedAt: Date().timeIntervalSince1970,
                        includeKeys: includeKeys, settings: s,
                        kb: KbStore.shared.exportAll())
    }

    static func encode(_ doc: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(doc)
    }

    static func decode(_ data: Data) throws -> Document {
        try JSONDecoder().decode(Document.self, from: data)
    }

    /// Apply a document to the live app. Keys are only touched when the file
    /// actually carried them; this is what makes a shared template safe to
    /// import when the recipient already has their own keys configured.
    @MainActor
    @discardableResult
    static func apply(_ doc: Document, to prefs: Prefs) -> String {
        let s = doc.settings
        prefs.judgeProvider = s.judgeProvider
        prefs.judgeBaseUrl = s.judgeBaseUrl
        prefs.judgeModel = s.judgeModel
        prefs.judgeMode = s.judgeMode
        prefs.replyBaseUrl = s.replyBaseUrl
        prefs.replyModel = s.replyModel
        prefs.visionBaseUrl = s.visionBaseUrl
        prefs.visionModel = s.visionModel
        prefs.ocrEngine = s.ocrEngine
        prefs.contextEnabled = s.contextEnabled
        prefs.contextHistoryCount = s.contextHistoryCount
        prefs.relationship = s.relationship
        prefs.enabled = s.enabled
        prefs.myNames = s.myNames
        prefs.whitelist = s.whitelist
        prefs.clipboardWatch = s.clipboardWatch
        prefs.skipFiller = s.skipFiller
        prefs.cacheMinutes = s.cacheMinutes
        prefs.dualJudge = s.dualJudge
        prefs.voiceProfileEnabled = s.voiceProfileEnabled
        prefs.groupAware = s.groupAware
        prefs.fallbackEnabled = s.fallbackEnabled
        prefs.fallbackBaseUrl = s.fallbackBaseUrl
        prefs.fallbackModel = s.fallbackModel
        prefs.candidateCount = min(max(s.candidateCount, 1), 3)
        prefs.replyLanguage = s.replyLanguage
        prefs.styleSlots = s.styleSlots.isEmpty
            ? Array(repeating: "", count: StyleLibrary.slotCount)
            : Array(s.styleSlots.prefix(StyleLibrary.slotCount))
        prefs.customStyles = s.customStyles.isEmpty
            ? Array(repeating: "", count: StyleLibrary.slotCount)
            : Array(s.customStyles.prefix(StyleLibrary.slotCount))

        if doc.includeKeys {
            prefs.judgeKey = s.judgeKey
            prefs.replyKey = s.replyKey
            prefs.visionKey = s.visionKey
            prefs.fallbackKey = s.fallbackKey
        }

        let kbOK = KbStore.shared.replaceAll(doc.kb)
        AnalysisCache.shared.clear()

        let keyNote = doc.includeKeys ? "（含密钥）" : "（不含密钥，本机原有的 Key 保留）"
        return kbOK ? "导入完成\(keyNote)。设置、笔记、联系人和历史都已恢复。"
                    : "设置已恢复，但部分知识库文件写入失败，请检查可用空间。"
    }
}
