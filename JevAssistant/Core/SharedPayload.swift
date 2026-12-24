import Foundation

/// The hand-off between the main app and the custom keyboard.
///
/// An app extension cannot read the host app's files or UserDefaults directly;
/// an App Group is the one sanctioned shared container. Only the latest ranked
/// candidate set is written — no keys, no knowledge base, no chat history.
enum SharedPayload {

    struct KeyboardReply: Codable, Equatable {
        var text: String
        var prob: Double
    }

    private struct Payload: Codable {
        var replies: [KeyboardReply]
        var analysisLine: String
        var savedAt: Double
    }

    private static let storageKey = "jev_keyboard_payload_v1"

    /// Both targets declare `JevAppGroup` in their Info.plist with the same
    /// build setting, so they cannot disagree about the container.
    static var groupID: String {
        Bundle.main.object(forInfoDictionaryKey: "JevAppGroup") as? String ?? ""
    }

    private static func store(suite: String?) -> UserDefaults? {
        let name = suite ?? groupID
        guard !name.isEmpty else { return nil }
        return UserDefaults(suiteName: name)
    }

    /// Publish the current candidates to the keyboard. Called after a fresh
    /// analysis and after "换一批"; a failed run never overwrites good ones.
    static func putReplies(
        _ replies: [(String, Double)],
        analysisLine: String = "",
        suite: String? = nil
    ) {
        guard let store = store(suite: suite) else { return }
        let payload = Payload(
            replies: replies.map { KeyboardReply(text: $0.0, prob: $0.1) },
            analysisLine: analysisLine,
            savedAt: Date().timeIntervalSince1970
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        store.set(data, forKey: storageKey)
    }

    /// `(replies, analysisLine, ageInSeconds)`. Age is 0 when nothing has been
    /// written yet, so the keyboard shows "还没有候选回复" rather than "太旧了".
    static func replies(suite: String? = nil) -> ([KeyboardReply], String, TimeInterval) {
        guard let store = store(suite: suite),
              let data = store.data(forKey: storageKey),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            return ([], "", 0)
        }
        let age = max(0, Date().timeIntervalSince1970 - payload.savedAt)
        return (payload.replies, payload.analysisLine, age)
    }

    static func clear(suite: String? = nil) {
        store(suite: suite)?.removeObject(forKey: storageKey)
    }
}
