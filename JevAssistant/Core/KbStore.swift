import Foundation
import UIKit

/// Note / contact / history counts, for the settings screen.
struct KbCounts {
    var notes = 0
    var contacts = 0
    var logLines = 0
}

/// Everything the user wrote, in one portable value. Used only by the
/// explicit export/import buttons — the app never syncs or uploads it.
struct KbExport: Codable {
    var notes: [Note] = []
    var contacts: [Contact] = []
    var logs: [String: [LogEntry]] = [:]
}

/// The knowledge-base store: three kinds of JSON file under `Documents/kb`.
///
///   kb/notes.json          all notes
///   kb/contacts.json       all contacts
///   kb/logs/<contactId>.json  per-contact chat history (≤ 300 lines)
///
/// Single writer by construction: every read and write goes through one lock,
/// and writes land via a temp file + atomic replace so a kill mid-write can
/// never leave half a JSON document behind. Chat text never reaches the system
/// log — only counts and lengths.
///
/// iOS note: this directory is inside the app sandbox. It is *not* excluded
/// from iCloud/iTunes backup by default, but `contextEnabled` is off by default
/// so nothing is written until the user opts in, and "清空知识库与历史" removes
/// the whole directory in one step.
final class KbStore {

    static let shared = KbStore()

    /// At most this many lines are kept per contact.
    static let maxLog = 300

    private let lock = NSLock()

    private var root: URL { documents.appendingPathComponent("kb", isDirectory: true) }
    private var notesFile: URL { root.appendingPathComponent("notes.json") }
    private var contactsFile: URL { root.appendingPathComponent("contacts.json") }
    private func logFile(_ contactId: String) -> URL {
        root.appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("\(contactId).json")
    }
    private func screenFile(_ contactId: String) -> URL {
        root.appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("\(contactId).screen.json")
    }

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var notesCache: [Note]?
    private var contactsCache: [Contact]?
    private var logCache: [String: [LogEntry]] = [:]
    /// Per contact: the comparison keys of the last screen written.
    private var lastScreenCache: [String: [String]] = [:]
    /// Files that failed to parse and could not be preserved; never overwrite.
    private var unreadable = Set<String>()

    private init() {}

    // MARK: - Notes

    func notes() -> [Note] { lock.withLock { loadNotes() } }

    func note(_ id: String) -> Note? { lock.withLock { loadNotes().first { $0.id == id } } }

    @discardableResult
    func saveNote(_ note: Note) -> Bool {
        lock.withLock {
            var list = loadNotes()
            var stamped = note
            stamped.updatedAt = Date().timeIntervalSince1970
            if let i = list.firstIndex(where: { $0.id == note.id }) { list[i] = stamped }
            else { list.append(stamped) }
            let ok = writeAtomic(notesFile, encode(list))
            // The cache must end up agreeing with the disk: on success it holds
            // the new list, on failure it is dropped so the next read re-reads
            // the file rather than serving a write that never landed.
            notesCache = ok ? list : nil
            return ok
        }
    }

    @discardableResult
    func deleteNote(_ id: String) -> Bool {
        lock.withLock {
            var list = loadNotes()
            guard list.contains(where: { $0.id == id }) else { return true }
            list.removeAll { $0.id == id }
            let ok = writeAtomic(notesFile, encode(list))
            notesCache = ok ? list : nil
            return ok
        }
    }

    // MARK: - Contacts

    func contacts() -> [Contact] { lock.withLock { loadContacts() } }

    func contact(_ id: String) -> Contact? { lock.withLock { loadContacts().first { $0.id == id } } }

    @discardableResult
    func saveContact(_ c: Contact) -> Bool {
        lock.withLock {
            var list = loadContacts()
            var stamped = c
            stamped.updatedAt = Date().timeIntervalSince1970
            if let i = list.firstIndex(where: { $0.id == c.id }) { list[i] = stamped }
            else { list.append(stamped) }
            let ok = writeAtomic(contactsFile, encode(list))
            contactsCache = ok ? list : nil
            return ok
        }
    }

    /// Removes the contact and its history file.
    @discardableResult
    func deleteContact(_ id: String) -> Bool {
        lock.withLock {
            var list = loadContacts()
            var ok = true
            if list.contains(where: { $0.id == id }) {
                list.removeAll { $0.id == id }
                ok = writeAtomic(contactsFile, encode(list))
                contactsCache = ok ? list : nil
            }
            logCache.removeValue(forKey: id)
            lastScreenCache.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: logFile(id))
            try? FileManager.default.removeItem(at: screenFile(id))
            return ok
        }
    }

    /// Match a conversation title to a contact by normalized name or alias.
    /// Never creates anything: an unknown title simply has no contact.
    func findContact(title: String, app: String = "") -> Contact? {
        lock.withLock {
            let want = Self.normalizeName(title)
            if want.isEmpty { return nil }
            let hits = loadContacts().filter { c in
                Self.normalizeName(c.name) == want ||
                    c.aliases.contains { Self.normalizeName($0) == want }
            }
            if hits.isEmpty { return nil }
            if !app.isEmpty, let preferred = hits.first(where: { $0.apps.contains(app) }) {
                return preferred
            }
            return hits.first
        }
    }

    /// Create a contact from a conversation title, or fold the title/app into
    /// the one that already matches. Returns a message for the UI.
    @discardableResult
    func saveOrMergeContact(title: String, app: String = "") -> String {
        let display = Self.displayName(title)
        if display.isEmpty { return "当前会话没有标题，存不了" }
        if let existing = findContact(title: title, app: app) {
            var apps = existing.apps
            if !app.isEmpty && !apps.contains(app) { apps.append(app) }
            var aliases = existing.aliases
            let raw = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let known = ([existing.name] + existing.aliases).map { Self.normalizeName($0) }
            if !raw.isEmpty && !known.contains(Self.normalizeName(raw)) { aliases.append(raw) }
            if apps == existing.apps && aliases == existing.aliases {
                return "联系人「\(existing.name)」已存在"
            }
            var updated = existing
            updated.apps = apps
            updated.aliases = aliases
            saveContact(updated)
            return "已并入联系人「\(existing.name)」"
        }
        var c = Contact()
        c.name = display
        if display != title.trimmingCharacters(in: .whitespacesAndNewlines) {
            c.aliases = [title.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        c.apps = app.isEmpty ? [] : [app]
        saveContact(c)
        return "已存为联系人「\(display)」"
    }

    // MARK: - History

    /// Append one screenful of messages, keeping only the newest `maxLog`.
    ///
    /// The unit is a SEQUENCE, not a set of lines. A capture gives us the whole
    /// visible screen S, top to bottom; P is whatever screen we last wrote for
    /// this contact. Two identical short lines on one screen are two positions
    /// and get two entries — they are not folded together.
    ///
    /// The rules, in order:
    ///  - S equals P                      → same screen again, write nothing.
    ///  - log is empty                    → write all of S.
    ///  - log tail matches S's first k    → screen scrolled by (S.count - k);
    ///                                      append only that new tail.
    ///  - k is 0 and S shares nothing
    ///    with P                           → user scrolled up into old
    ///                                      messages; write nothing rather than
    ///                                      duplicating history at the end.
    ///  - anything else                   → append all of S.
    @discardableResult
    func appendLog(contactId: String, entries: [LogEntry], screenBatch: Bool = true) -> Bool {
        if entries.isEmpty { return true }
        return lock.withLock {
            let screen = entries.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if screen.isEmpty { return true }
            var list = loadLog(contactId)
            let keys = screen.map { Self.key($0.side, $0.text) }
            let prev = screenBatch ? loadLastScreen(contactId) : []

            if screenBatch && !prev.isEmpty && prev == keys { return true }

            var k = 0
            let maxK = min(list.count, keys.count)
            if maxK > 0 {
                for cand in stride(from: maxK, through: 1, by: -1) {
                    var match = true
                    for i in 0..<cand {
                        let e = list[list.count - cand + i]
                        if Self.key(e.side, e.text) != keys[i] { match = false; break }
                    }
                    if match { k = cand; break }
                }
            }

            let tail: [LogEntry]
            if !screenBatch {
                tail = screen
            } else if list.isEmpty {
                tail = screen
            } else if k > 0 {
                tail = Array(screen.dropFirst(k))
            } else if !prev.isEmpty && !keys.contains(where: { prev.contains($0) }) {
                // Looking at older messages, not newer ones. Leave the log alone.
                return true
            } else {
                tail = screen
            }

            if tail.isEmpty {
                if screenBatch { saveLastScreen(contactId, keys: keys) }
                return true
            }

            list.append(contentsOf: tail)
            while list.count > Self.maxLog { list.removeFirst() }
            let ok = writeAtomic(logFile(contactId), encode(list))
            if ok { logCache[contactId] = list } else { logCache.removeValue(forKey: contactId) }
            if ok && screenBatch { saveLastScreen(contactId, keys: keys) }
            return ok
        }
    }

    /// The newest `n` entries, oldest first.
    func recentLog(contactId: String, n: Int) -> [LogEntry] {
        if n <= 0 { return [] }
        return lock.withLock {
            let list = loadLog(contactId)
            return list.count <= n ? list : Array(list.suffix(n))
        }
    }

    func logSize(contactId: String) -> Int { lock.withLock { loadLog(contactId).count } }

    func clearLog(contactId: String) {
        lock.withLock {
            logCache.removeValue(forKey: contactId)
            lastScreenCache.removeValue(forKey: contactId)
            try? FileManager.default.removeItem(at: logFile(contactId))
            try? FileManager.default.removeItem(at: screenFile(contactId))
        }
    }

    private func loadLastScreen(_ contactId: String) -> [String] {
        if let cached = lastScreenCache[contactId] { return cached }
        let loaded = readJSONArray(screenFile(contactId))
        let out = (loaded.array as? [String]) ?? []
        if loaded.trustworthy { lastScreenCache[contactId] = out }
        return out
    }

    private func saveLastScreen(_ contactId: String, keys: [String]) {
        lastScreenCache[contactId] = keys
        guard let data = try? JSONSerialization.data(withJSONObject: keys) else { return }
        if !writeAtomic(screenFile(contactId), data) {
            lastScreenCache.removeValue(forKey: contactId)
        }
    }

    // MARK: - Export / import

    /// A complete local snapshot. No API keys — those stay in the Keychain
    /// and are handled separately by `BackupService`.
    func exportAll() -> KbExport {
        lock.withLock {
            let people = loadContacts()
            var logs: [String: [LogEntry]] = [:]
            for c in people { logs[c.id] = loadLog(c.id) }
            return KbExport(notes: loadNotes(), contacts: people, logs: logs)
        }
    }

    /// Replace every knowledge-base file with the imported snapshot. Old log
    /// files are removed first so a contact that no longer exists cannot leave
    /// orphaned chat history behind. Returns false if any write failed.
    @discardableResult
    func replaceAll(_ data: KbExport) -> Bool {
        lock.withLock {
            var ok = writeAtomic(notesFile, encode(data.notes))
            ok = writeAtomic(contactsFile, encode(data.contacts)) && ok
            try? FileManager.default.removeItem(
                at: root.appendingPathComponent("logs", isDirectory: true))
            for (id, log) in data.logs {
                ok = writeAtomic(logFile(id), encode(log)) && ok
            }
            notesCache = ok ? data.notes : nil
            contactsCache = ok ? data.contacts : nil
            logCache = ok ? data.logs : [:]
            lastScreenCache.removeAll()
            return ok
        }
    }

    // MARK: - Admin

    func counts() -> KbCounts {
        lock.withLock {
            let contacts = loadContacts()
            var lines = 0
            for c in contacts { lines += loadLog(c.id).count }
            return KbCounts(notes: loadNotes().count, contacts: contacts.count, logLines: lines)
        }
    }

    /// Wipe every knowledge-base file. Deletes only `Documents/kb` — API keys
    /// in the Keychain and every UserDefaults value are untouched.
    func clearAll() {
        lock.withLock {
            notesCache = nil
            contactsCache = nil
            logCache.removeAll()
            lastScreenCache.removeAll()
            unreadable.removeAll()
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - Loading

    private func loadNotes() -> [Note] {
        if let c = notesCache { return c }
        let loaded = readJSONArray(notesFile)
        let list = (loaded.array as? [[String: Any]])?.map { o in
            Note(
                id: o["id"] as? String ?? Self.newId(),
                title: o["title"] as? String ?? "",
                content: o["content"] as? String ?? "",
                tags: o["tags"] as? [String] ?? [],
                alwaysOn: o["alwaysOn"] as? Bool ?? false,
                enabled: o["enabled"] as? Bool ?? true,
                updatedAt: (o["updatedAt"] as? NSNumber)?.doubleValue ?? 0
            )
        } ?? []
        if loaded.trustworthy { notesCache = list }
        return list
    }

    private func loadContacts() -> [Contact] {
        if let c = contactsCache { return c }
        let loaded = readJSONArray(contactsFile)
        let list = (loaded.array as? [[String: Any]])?.map { o in
            Contact(
                id: o["id"] as? String ?? Self.newId(),
                name: o["name"] as? String ?? "",
                aliases: o["aliases"] as? [String] ?? [],
                apps: o["apps"] as? [String] ?? [],
                relationship: o["relationship"] as? String ?? "",
                notes: o["notes"] as? String ?? "",
                autoSummary: o["autoSummary"] as? String ?? "",
                updatedAt: (o["updatedAt"] as? NSNumber)?.doubleValue ?? 0
            )
        } ?? []
        if loaded.trustworthy { contactsCache = list }
        return list
    }

    private func loadLog(_ contactId: String) -> [LogEntry] {
        if let c = logCache[contactId] { return c }
        let loaded = readJSONArray(logFile(contactId))
        let list = (loaded.array as? [[String: Any]])?.map { o in
            LogEntry(
                side: o["side"] as? String ?? "other",
                text: o["text"] as? String ?? "",
                ts: (o["ts"] as? NSNumber)?.doubleValue ?? 0,
                app: o["app"] as? String ?? ""
            )
        } ?? []
        if loaded.trustworthy { logCache[contactId] = list }
        return list
    }

    private func encode(_ notes: [Note]) -> Data {
        let arr: [[String: Any]] = notes.map {
            ["id": $0.id, "title": $0.title, "content": $0.content, "tags": $0.tags,
             "alwaysOn": $0.alwaysOn, "enabled": $0.enabled, "updatedAt": $0.updatedAt]
        }
        return (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8)
    }

    private func encode(_ contacts: [Contact]) -> Data {
        let arr: [[String: Any]] = contacts.map {
            ["id": $0.id, "name": $0.name, "aliases": $0.aliases, "apps": $0.apps,
             "relationship": $0.relationship, "notes": $0.notes,
             "autoSummary": $0.autoSummary, "updatedAt": $0.updatedAt]
        }
        return (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8)
    }

    private func encode(_ log: [LogEntry]) -> Data {
        let arr: [[String: Any]] = log.map {
            ["side": $0.side, "text": $0.text, "ts": $0.ts, "app": $0.app]
        }
        return (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8)
    }

    /// Result of reading one JSON file. `trustworthy` is false only in the one
    /// nasty case: the file exists, does not parse, AND could not be moved
    /// aside — then an empty array is a guess, so it must not be cached and
    /// must not be written over the user's data.
    private struct Loaded {
        var array: Any?
        var trustworthy: Bool
    }

    private func readJSONArray(_ url: URL) -> Loaded {
        guard FileManager.default.fileExists(atPath: url.path) else {
            unreadable.remove(url.path)
            return Loaded(array: nil, trustworthy: true)
        }
        do {
            let data = try Data(contentsOf: url)
            let obj = try JSONSerialization.jsonObject(with: data)
            unreadable.remove(url.path)
            return Loaded(array: obj, trustworthy: true)
        } catch {
            // Damaged file: set it aside under a dated name rather than let the
            // next save silently write over it. Starting empty is only safe once
            // the original is actually preserved.
            let backup = url.deletingLastPathComponent()
                .appendingPathComponent("\(url.lastPathComponent).corrupt.\(Int(Date().timeIntervalSince1970))")
            var kept = false
            if (try? FileManager.default.moveItem(at: url, to: backup)) != nil { kept = true }
            if kept { unreadable.remove(url.path) } else { unreadable.insert(url.path) }
            return Loaded(array: nil, trustworthy: kept)
        }
    }

    /// Temp file + atomic replace, so a crash never leaves a half-written
    /// document. Returns false when the data did not reach disk; callers drop
    /// their cache so the next read goes back to the file.
    private func writeAtomic(_ url: URL, _ data: Data) -> Bool {
        if unreadable.contains(url.path) { return false }
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".tmp")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: tmp, options: .atomic)

            // `replaceItemAt` requires the destination to already exist, so the
            // very first write of a file must go through `moveItem` instead.
            // Getting this wrong makes every first save silently fail while
            // every later one succeeds — which is exactly how it behaved.
            if FileManager.default.fileExists(atPath: url.path) {
                if (try? FileManager.default.replaceItemAt(url, withItemAt: tmp)) != nil { return true }
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
                return true
            }

            // Neither path should fail. If one somehow does, an in-place write
            // is the only way left — not atomic, so it is the last resort.
            try data.write(to: url, options: .atomic)
            try? FileManager.default.removeItem(at: tmp)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    // MARK: - Name normalization

    private static func key(_ side: String, _ text: String) -> String { side + "\u{0}" + text }

    private static let zeroWidth = try? NSRegularExpression(
        pattern: "[\u{200B}-\u{200D}\u{FEFF}]")

    private static let trailingCount = try? NSRegularExpression(
        pattern: "\\s*(?:\\(|\\uFF08)\\s*\\d+\\s*(?:\\)|\\uFF09)\\s*$")

    private static func stripZeroWidth(_ s: String) -> String {
        guard let re = zeroWidth else { return s }
        let range = NSRange(s.startIndex..., in: s)
        return re.stringByReplacingMatches(in: s, range: range, withTemplate: "")
    }

    private static func stripTrailingCount(_ s: String) -> String {
        guard let re = trailingCount else { return s }
        let range = NSRange(s.startIndex..., in: s)
        return re.stringByReplacingMatches(in: s, range: range, withTemplate: "")
    }

    /// Name key for matching: trimmed, zero-width characters removed, the group
    /// member count `(12)` (half- or full-width) dropped, lower-cased.
    static func normalizeName(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "" }
        return stripTrailingCount(stripZeroWidth(s).trimmingCharacters(in: .whitespacesAndNewlines))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// Same cleanup as `normalizeName` but keeps the original casing, for display.
    static func displayName(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "" }
        return stripTrailingCount(stripZeroWidth(s).trimmingCharacters(in: .whitespacesAndNewlines))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Loose key for substring matching (no member-count stripping).
    static func normalizeText(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "" }
        return stripZeroWidth(s).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func newId() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
