import Foundation

/// Local, zero-cost guard against spending tokens on "哈哈 / 嗯 / 收到".
///
/// Ported from the jailbroken build's "应付消息不分析" switch. That build
/// looked at the single incoming message; here the unit is a SNAPSHOT, so
/// skipping on one short line would throw away a real conversation the moment
/// the other person replied "嗯" to it. Only a RUN of filler is skipped.
enum FillerFilter {

    /// A whole snapshot is filler when its last (incoming) line is filler and
    /// the two lines before it are filler too. A substantive line anywhere in
    /// the recent window keeps the analysis on.
    static func isFiller(_ messages: [Msg]) -> Bool {
        guard let last = messages.last, !last.isMe else { return false }
        guard isFillerText(last.text) else { return false }
        let prior = messages.dropLast().suffix(2)
        if prior.isEmpty { return true }
        return prior.allSatisfy { isFillerText($0.text) }
    }

    /// Normalize repeated characters ("嗯嗯嗯" -> "嗯") before matching, and
    /// accept the bracketed stickers WeChat pastes as text.
    static func isFillerText(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return true }

        let collapsed = collapseRepeats(s)
        if Self.fillerSet.contains(collapsed.lowercased()) { return true }
        if Self.stickerSet.contains(collapsed) { return true }

        // A sticker-only line: [微笑][呲牙]
        var rest = collapsed
        for sticker in Self.stickerSet {
            rest = rest.replacingOccurrences(of: sticker, with: "")
        }
        if rest.isEmpty { return true }

        if isPureEmoji(collapsed) { return true }

        // Pure punctuation / ellipsis carries no intent.
        let letters = collapsed.unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0) }
        if letters.isEmpty { return true }

        return false
    }

    /// True when every scalar belongs to an emoji block (plus variation
    /// selectors, ZWJ and skin-tone modifiers used to build composite emoji).
    static func isPureEmoji(_ s: String) -> Bool {
        var sawEmoji = false
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if (0x1F000...0x1FAFF).contains(v) || (0x2600...0x27BF).contains(v) ||
               (0x2190...0x21FF).contains(v) || (0x2B00...0x2BFF).contains(v) ||
               v == 0xFE0F || v == 0x200D || (0x1F3FB...0x1F3FF).contains(v) {
                sawEmoji = true
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            return false
        }
        return sawEmoji
    }

    private static func collapseRepeats(_ s: String) -> String {
        var out = ""
        var last: Character?
        for ch in s {
            if ch == last { continue }
            out.append(ch)
            last = ch
        }
        return out
    }

    private static let fillerSet: Set<String> = [
        "哈", "哈哈", "呵呵", "嘿", "嗯", "额", "呃", "哦", "噢", "好", "行",
        "ok", "收到", "嘞", "6", "666", "赞", "好滴", "好嘞", "好的", "行吧",
        "嗯呢", "嗯呐", "sure", "哈喽"
    ]

    private static let stickerSet: Set<String> = [
        "[微笑]", "[笑哭]", "[捂脸]", "[呲牙]", "[憨笑]", "[OK]", "[强]",
        "[赞]", "[Ok]", "[ok]", "[举手]", "[抱拳]", "[加油]", "[大笑]",
        "[调皮]", "[白眼]", "[ hey ]"
    ]
}
