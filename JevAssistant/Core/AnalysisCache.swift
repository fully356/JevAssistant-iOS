import Foundation

/// Short-lived memo of analyses. The jailbroken build caches an identical
/// message for 5 minutes; here the key is the snapshot's tail signature, so
/// re-opening the same screen — or a share arriving twice — costs zero tokens.
///
/// In memory only: a cache that survives a restart would show stale advice
/// after the user changed a setting, and the privacy story is simpler when
/// analyses are never written to disk.
final class AnalysisCache {
    static let shared = AnalysisCache()

    private struct Entry {
        let analysis: Analysis
        let fingerprint: String
        let at: Date
    }

    private var store: [String: Entry] = [:]
    private let maxEntries = 24

    func get(signature: String, fingerprint: String, minutes: Int) -> Analysis? {
        guard minutes > 0, let e = store[signature] else { return nil }
        guard e.fingerprint == fingerprint else {
            store.removeValue(forKey: signature)
            return nil
        }
        guard Date().timeIntervalSince(e.at) <= Double(minutes) * 60 else {
            store.removeValue(forKey: signature)
            return nil
        }
        return e.analysis
    }

    func put(signature: String, fingerprint: String, analysis: Analysis) {
        if store.count >= maxEntries {
            let oldest = store.min { $0.value.at < $1.value.at }?.key
            if let oldest { store.removeValue(forKey: oldest) }
        }
        store[signature] = Entry(analysis: analysis, fingerprint: fingerprint, at: Date())
    }

    /// Called when any config that shapes an analysis changes. The fingerprint
    /// check already handles this on read; clearing just makes the behavior
    /// visible immediately and frees the memory.
    func clear() { store.removeAll() }
}
