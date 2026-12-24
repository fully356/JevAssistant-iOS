import Foundation

/// Turns "what is on screen right now" into the extra context one analysis gets:
/// which contact this is, their older history, and which knowledge notes apply.
///
/// Deliberately dumb and cheap, matching the Android build: exact name/alias
/// matching, plain substring note matching, a hard character budget. No scoring,
/// no embeddings, no auto-created contacts, no network.
///
/// Main-actor bound because it reads `Prefs` and its callers (the analysis
/// engine) are already there. The file work it triggers is a handful of small
/// JSON reads through `KbStore`.
@MainActor
enum ContextBuilder {

    /// Notes + history together may not exceed this many characters.
    static let budgetChars = 1500
    /// At most this many matched (non-always-on) notes.
    static let maxHitNotes = 5
    /// Only the last few messages are searched for note keywords.
    private static let matchWindow = 6
    /// Identical on-screen copies this short are not worth de-duplicating.
    private static let dedupeMinLen = 4

    static func build(snapshot: ChatSnapshot, app: String, prefs: Prefs) -> ChatContext {
        let store = KbStore.shared
        let title = snapshot.title ?? ""

        // 1. Contact — matched only, never created here.
        let contact = store.findContact(title: title, app: app)

        // 2. History — recorded and injected only with the user's opt-in.
        let history: [LogEntry]
        if prefs.contextEnabled, let contact {
            history = historyFor(store: store, contact: contact, snapshot: snapshot,
                                 app: app, prefs: prefs)
        } else {
            history = []
        }

        // 3. Notes — always-on ones plus keyword hits.
        let enabled = store.notes().filter { $0.enabled }
        let alwaysOn = enabled.filter { $0.alwaysOn }
        let hits = matchNotes(enabled.filter { !$0.alwaysOn }, snapshot: snapshot)

        // 4. Group detection. The one-on-one relationship prompt is wrong for
        //    a group; label it for both routes instead of inventing a speaker.
        let group = prefs.groupAware && Self.isGroupTitle(title)

        // 5. Voice profile from the user's OWN stored lines. Deliberately read
        //    the full local log, not the trimmed history window — a style needs
        //    more samples than a judgment does.
        var voiceHint: String?
        if prefs.voiceProfileEnabled, let contact {
            voiceHint = VoiceProfile.build(
                from: store.recentLog(contactId: contact.id, n: KbStore.maxLog)
            )?.promptHint
        }

        // 4. Budget: always-on notes are exempt; the rest share budgetChars,
        //    dropping oldest history first, then whole notes (never half a note).
        var trimmedHistory = history
        var trimmedHits = hits
        while cost(trimmedHits, trimmedHistory) > budgetChars && !trimmedHistory.isEmpty {
            trimmedHistory.removeFirst()
        }
        while cost(trimmedHits, trimmedHistory) > budgetChars && !trimmedHits.isEmpty {
            trimmedHits.removeLast()
        }

        return ChatContext(contact: contact, history: trimmedHistory,
                           notes: alwaysOn + trimmedHits, isGroup: group, voiceHint: voiceHint)
    }

    /// WeChat group titles end with a member count — `项目群 (12)` — or simply
    /// contain 群 / 群聊. Do not treat a one-person name with parentheses as a
    /// group: require the digits.
    static func isGroupTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if t.contains("群") { return true }
        guard let re = try? NSRegularExpression(pattern: "[（(]\\s*\\d+\\s*[)）]\\s*$") else { return false }
        return re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// Record the visible messages, then read back the recent window minus the
    /// copies already on screen (only for lines long enough that an exact repeat
    /// is certainly the same message).
    private static func historyFor(
        store: KbStore,
        contact: Contact,
        snapshot: ChatSnapshot,
        app: String,
        prefs: Prefs
    ) -> [LogEntry] {
        let now = Date().timeIntervalSince1970
        store.appendLog(contactId: contact.id,
                        entries: snapshot.messages.map { LogEntry(side: $0.side, text: $0.text, ts: now, app: app) })
        let n = min(max(prefs.contextHistoryCount, 0), 100)
        if n == 0 { return [] }
        let onScreen = Set(
            snapshot.messages
                .filter { $0.text.count >= dedupeMinLen }
                .map { $0.side + " " + $0.text }
        )
        // Filter the widest window FIRST, then take n. The other order lets the
        // messages currently on screen eat into the quota — ask for 30 lines of
        // history, get 30 minus however many are already visible.
        return store.recentLog(contactId: contact.id, n: KbStore.maxLog)
            .filter { !onScreen.contains($0.side + " " + $0.text) }
            .suffix(n)
            .map { $0 }
    }

    /// A note matches when any of its tags, or its title, appears in the
    /// conversation title or in the last few messages. Newest notes win the
    /// `maxHitNotes` cap.
    private static func matchNotes(_ candidates: [Note], snapshot: ChatSnapshot) -> [Note] {
        if candidates.isEmpty { return [] }
        var haystack = KbStore.normalizeText(snapshot.title)
        for m in snapshot.messages.suffix(matchWindow) {
            haystack += "\n" + KbStore.normalizeText(m.text)
        }
        if haystack.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        return candidates
            .filter { note in
                (note.tags + [note.title]).contains { raw in
                    let needle = KbStore.normalizeText(raw)
                    return !needle.isEmpty && haystack.contains(needle)
                }
            }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(maxHitNotes)
            .map { $0 }
    }

    private static func cost(_ notes: [Note], _ history: [LogEntry]) -> Int {
        notes.reduce(0) { $0 + $1.title.count + $1.content.count + 2 } +
            history.reduce(0) { $0 + $1.text.count + 3 }
    }
}
