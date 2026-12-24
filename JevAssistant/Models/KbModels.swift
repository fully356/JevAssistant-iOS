import Foundation

/// Local knowledge base data model, ported from the Android build's D stage.
///
/// Everything lives only in the app sandbox as plain JSON — no database, no
/// network, no export. The user can wipe all of it from settings, which deletes
/// that directory and nothing else (API keys live in the Keychain and survive).

/// Short unique IDs, shared by the knowledge base and the keyboard runtime.
/// Kept free of `KbStore` so this model file can compile into the keyboard
/// extension as well as the main app.
enum KbId {
    static func make() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
    }
}

/// One free-text knowledge note the user maintains by hand.
struct Note: Codable, Identifiable, Hashable {
    var id: String = KbId.make()
    var title: String = ""
    var content: String = ""
    var tags: [String] = []
    /// Always injected regardless of what the conversation is about.
    var alwaysOn: Bool = false
    var enabled: Bool = true
    var updatedAt: Double = Date().timeIntervalSince1970
}

/// One person (or group) the user chats with. `aliases` is what makes a contact
/// cross-app: the same person shows up under different conversation titles in
/// WeChat / QQ / Feishu, and each of those titles can be listed here.
struct Contact: Codable, Identifiable, Hashable {
    var id: String = KbId.make()
    var name: String = ""
    var aliases: [String] = []
    /// Chat apps this contact has been seen in (display only on iOS).
    var apps: [String] = []
    var relationship: String = ""
    var notes: String = ""
    /// Reserved for the (deferred) auto-summary; never written.
    var autoSummary: String = ""
    var updatedAt: Double = Date().timeIntervalSince1970
}

/// One remembered chat line. `side` is "me" / "other", matching `Msg`.
struct LogEntry: Codable, Hashable {
    var side: String
    var text: String
    var ts: Double
    var app: String
}

/// What one analysis gets to see beyond the on-screen messages: who the other
/// party is, older history for them, and the knowledge notes that matched.
struct ChatContext {
    var contact: Contact?
    var history: [LogEntry] = []
    var notes: [Note] = []
    /// Group chats are read differently: the "other person" is whoever spoke
    /// last, not one stable counterpart. Told to both routes so neither
    /// applies a one-on-one relationship to a twenty-person group.
    var isGroup = false
    /// Learned from the user's own stored messages; nil when there is too
    /// little evidence to imitate a style.
    var voiceHint: String?

    func isEmpty() -> Bool {
        history.isEmpty && notes.isEmpty &&
            (contact == nil || ((contact?.relationship ?? "").isEmpty &&
                                (contact?.notes ?? "").isEmpty &&
                                (contact?.autoSummary ?? "").isEmpty))
    }

    /// The `background` string injected into Jev's state and the reply prompt:
    /// relationship + contact notes + auto-summary + each matched note as
    /// "title: content". Blank when there is nothing to say — callers must then
    /// omit the field entirely rather than send an empty one.
    func background(defaultRelationship: String) -> String {
        var lines: [String] = []
        if let c = contact {
            let rel = c.relationship.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rel.isEmpty { lines.append("关系：\(rel)") }
            let notes = c.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty { lines.append("关于\(c.name)：\(notes)") }
            let summary = c.autoSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty { lines.append("过往摘要：\(summary)") }
        }
        for n in self.notes {
            lines.append("\(n.title.trimmingCharacters(in: .whitespacesAndNewlines)): \(n.content.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
