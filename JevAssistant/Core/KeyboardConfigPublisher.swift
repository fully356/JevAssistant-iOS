import Foundation

/// Main-app-only bridge: snapshots `Prefs` into the App Group config the
/// keyboard needs to analyze live-screen snapshots. Kept out of the keyboard
/// target because `Prefs` depends on UserDefaults.standard / Keychain / Combine.
enum KeyboardConfigPublisher {
    @MainActor
    static func publish(from prefs: Prefs, knowledgeText: String = "", voiceHint: String? = nil) {
        guard prefs.hasKey else { return }
        let id = SharedPayload.groupID
        guard !id.isEmpty, let store = UserDefaults(suiteName: id) else { return }
        let config = KeyboardConfig(
            judge: prefs.judgeConfig,
            reply: prefs.replyConfig,
            fallback: prefs.fallbackConfig,
            fallbackEnabled: prefs.fallbackEnabled,
            relationship: prefs.relationship,
            candidateCount: prefs.candidateCount,
            styleSlots: prefs.styleSlots,
            customStyles: prefs.customStyles,
            replyLanguage: prefs.replyLanguage,
            skipFiller: prefs.skipFiller,
            dualJudge: prefs.dualJudge,
            knowledgeText: knowledgeText,
            voiceHint: voiceHint
        )
        guard let data = try? JSONEncoder().encode(config) else { return }
        store.set(data, forKey: KeyboardRuntime.storageKey)
    }
}
