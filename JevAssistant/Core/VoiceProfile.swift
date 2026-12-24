import Foundation

/// A small, local-only fingerprint of how the user actually writes.
///
/// The jailbroken build ships a six-layer "digital twin" that learns from
/// every message. That is both more machinery than an iOS app needs and more
/// data than should be kept here. This is the honest minimum: frequency counts
/// over messages the user already chose to store, turned into one instruction
/// line for the drafting model. No profile is written anywhere new.
struct VoiceProfile {

    var avgLength: Int = 0
    var emojiRate: Double = 0
    var openers: [String] = []
    var particles: [String] = []
    var samples: [String] = []

    /// One sentence for the reply model's system prompt. Nil means there is
    /// not enough evidence to say anything reliable — callers must then omit
    /// the line entirely rather than inject a guess.
    var promptHint: String? {
        guard avgLength > 0 else { return nil }
        var parts: [String] = ["平均句长约 \(avgLength) 字"]
        if !openers.isEmpty {
            parts.append("常用开头：\(openers.prefix(3).joined(separator: "、"))")
        }
        if !particles.isEmpty {
            parts.append("常用语气词：\(particles.prefix(4).joined(separator: "、"))")
        }
        if emojiRate >= 0.6 { parts.append("经常带 emoji") }
        else if emojiRate > 0.05 { parts.append("偶尔用 emoji") }
        else { parts.append("几乎不用 emoji") }

        var hint = "用户自己的说话习惯（从TA的历史消息统计）：\(parts.joined(separator: "；"))。"
        if !samples.isEmpty {
            hint += "例句：" + samples.prefix(3).map { "「\($0)」" }.joined(separator: " ")
        }
        hint += "模仿这个口吻，但不要照抄例句、不要堆砌语气词。"
        return hint
    }

    /// Fewer than 5 of the user's own lines is noise, not a profile.
    static func build(from logs: [LogEntry]) -> VoiceProfile? {
        let mine = logs
            .filter { $0.side == "me" }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0.count <= 120 }
        guard mine.count >= 5 else { return nil }

        let total = mine.reduce(0) { $0 + $1.count }
        let withEmoji = mine.filter { containsEmoji($0) }.count

        var openerCounts: [String: Int] = [:]
        var particleCounts: [String: Int] = [:]
        let particles = ["哈哈", "嗯", "哦", "吧", "呢", "呀", "啊", "嘛", "啦", "哈", "诶", "唉"]

        for text in mine {
            let chars = Array(text)
            if chars.count >= 2 {
                let opener = String(chars.prefix(2))
                openerCounts[opener, default: 0] += 1
            }
            for p in particles where text.contains(p) {
                particleCounts[p, default: 0] += 1
            }
        }

        let topOpeners = openerCounts
            .filter { $0.value >= 2 }
            .sorted { $0.value > $1.value }
            .prefix(3).map { $0.key }

        let topParticles = particleCounts
            .filter { Double($0.value) / Double(mine.count) >= 0.2 }
            .sorted { $0.value > $1.value }
            .prefix(4).map { $0.key }

        let samples = mine.suffix(3).map { String($0.prefix(40)) }

        return VoiceProfile(
            avgLength: total / mine.count,
            emojiRate: Double(withEmoji) / Double(mine.count),
            openers: topOpeners,
            particles: topParticles,
            samples: samples
        )
    }

    private static func containsEmoji(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x1F000...0x1FAFF).contains(v) || (0x2600...0x27BF).contains(v)
        }
    }
}
