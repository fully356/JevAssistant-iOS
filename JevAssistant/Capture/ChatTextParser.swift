import Foundation

/// One parsed line-group, still carrying the speaker label it came from.
///
/// The label is kept rather than collapsed straight into `Msg.side` because the
/// user gets to overrule the side assignment before anything is analyzed — see
/// `SpeakerConfirmView`. `speaker` is nil for the bare-lines shape, where the
/// text carried no names at all.
struct ParsedItem {
    var speaker: String?
    var side: String
    var text: String
}

/// The result of reading a block of chat text.
struct ParsedChat {
    var title: String?
    var items: [ParsedItem]
    /// Distinct speaker labels, in order of first appearance. Empty for the
    /// bare-lines shape.
    var speakers: [String]
    /// Which shape was matched — drives the wording of the confirm screen.
    var shape: Shape
    /// Lines that could not be attributed and were dropped.
    var droppedLines: Int = 0

    enum Shape {
        case labeled          // 昵称: 内容
        case nameTimeContent  // 昵称 时间 内容 — WeChat multi-select copy
        case wechatExport     // 昵称 时间 / 正文
        case bareLines        // no speaker info
        case empty
    }

    var messages: [Msg] { items.map { Msg(side: $0.side, text: $0.text) } }
    var isEmpty: Bool { items.isEmpty }
}

/// Turns pasted / shared / OCR'd text into messages with a side.
///
/// This is the iOS stand-in for the Android build's per-app accessibility
/// adapters: the OS gives us no view tree to walk, so the conversation arrives
/// as text and has to be segmented here. Four shapes are recognized, in order:
///
///  1. `昵称: 内容`  — the common copy/export shape (half- or full-width colon)
///  2. `[昵称] 内容` / `昵称 说：内容`
///  3. WeChat's exported transcript — a `昵称 时间` header line, body after it
///  4. bare lines — no speaker information at all; every line becomes its own
///     message and the caller asks the user who is who
///
/// Nothing here guesses silently: `speakers` lists every distinct speaker found
/// (or `[]` for shape 4) so the UI can put a 我/对方 picker in front of the user
/// before anything is analyzed.
enum ChatTextParser {

    /// A WeChat-export header: `昵称 2024-01-01 10:00`, `昵称 上午 10:00`.
    private static let wechatHeader = try? NSRegularExpression(pattern:
        "^\\s*(.{1,32}?)\\s+(?:(?:\\d{4}[-/年]\\d{1,2}[-/月]\\d{1,2}日?)\\s+)?" +
        "(?:(?:上午|下午|晚上|中午|凌晨|早上)\\s*)?\\d{1,2}:\\d{2}(?::\\d{2})?\\s*$")

    /// A timestamp sitting on its own line, which is how WeChat's multi-select
    /// copy renders it: the sender on one line, the time on the next.
    ///
    /// `2026年10月31日 20:41`, `10月31日 20:41`, `昨天 20:41`,
    /// `星期三 20:41`, `上午 10:00`, `20:41`.
    private static let wechatTimestamp = try? NSRegularExpression(pattern:
        "^\\s*(?:" +
        "(?:\\d{4}[-/年]\\d{1,2}[-/月]\\d{1,2}日?)" +
        "|(?:\\d{1,2}[-/月]\\d{1,2}日?)" +
        "|(?:今天|昨天|前天|星期[一二三四五六日天]|周[一二三四五六日天])" +
        ")?\\s*" +
        "(?:(?:上午|下午|晚上|中午|凌晨|早上)\\s*)?" +
        "\\d{1,2}:\\d{2}(?::\\d{2})?\\s*$")

    /// `昵称: 内容` / `[昵称] 内容` / `昵称 说：内容`
    private static let labeled = try? NSRegularExpression(pattern:
        "^\\s*(?:\\[(?<br>[^\\]]{1,32})\\]|(?<pl>[^:：\\n]{1,32}?)\\s*说?\\s*[:：])\\s*(?<body>.+)$")

    /// `昵称 时间 内容` — WeChat's multi-select copy puts sender, time, and
    /// body all on one line, e.g. `张三 14:22 明天上午十点开会`. The time sits
    /// BETWEEN the name and the message, so it matches neither the label form
    /// (no colon) nor the export form (time at the end of its own line).
    private static let nameTimeContent = try? NSRegularExpression(pattern:
        "^\\s*(?<name>.{1,32}?)\\s+" +
        "(?<time>(?:上午|下午|晚上|中午|凌晨|早上)?\\d{1,2}:\\d{2}(?::\\d{2})?)\\s+" +
        "(?<body>.+?)\\s*$")

    /// Parse `raw` into items, using `myNames` to decide which speaker is you.
    static func parse(_ raw: String, myNames: [String], otherNames: [String] = []) -> ParsedChat {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var rawLines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // A bare clock as the very first line is a screenshot's status bar (or
        // a leading separator), never a message. Drop it before shape detection
        // so a leading `13:37` does not break the first WeChat two-line header.
        // Bare times elsewhere stay: inside a bubble `10:30` can be the message.
        if let firstIndex = rawLines.firstIndex(where: { !$0.isEmpty }), isBareTime(rawLines[firstIndex]) {
            rawLines.remove(at: firstIndex)
        }
        guard rawLines.contains(where: { !$0.isEmpty }) else {
            return ParsedChat(title: nil, items: [], speakers: [], shape: .empty)
        }
        // Chat apps put `昨天 17:24` / `10月31日 20:41` between bubbles. For
        // the label-based shapes they must go BEFORE parsing: `昨天 17:24`
        // reads as `昵称: 内容` ("昨天 17" : "24") and every line after it
        // becomes that one bubble's continuation — the whole conversation
        // collapses into a single message. WeChat's two-line header
        // (`昵称` then `时间`) needs the timestamp line to survive, so
        // `parseWechatExport` gets the unfiltered lines instead.
        let lines = rawLines.filter { !isDateTimeSeparator($0) }

        let mine = Set(myNames.map { KbStore.normalizeName($0) }.filter { !$0.isEmpty })
        let others = knownOthersSet(otherNames)

        if let exported = parseWechatExport(rawLines, mine: mine, others: others) {
            return resolveAmbiguousMe(exported, others: others)
        }
        // `昵称 时间 内容` MUST be tried before labeled lines. The clock's colon
        // looks exactly like a label separator to the labeled regex — without
        // this order, "张三 14:22 明天开会" parses as speaker "张三 14" and body
        // "22 明天开会", and the WeChat multi-select format is silently wrong.
        if let nameTime = parseNameTimeContent(lines, mine: mine, others: others) {
            return resolveAmbiguousMe(nameTime, others: others)
        }
        if let labeledChat = parseLabeled(lines, mine: mine, others: others) {
            return resolveAmbiguousMe(labeledChat, others: others)
        }
        return parseBare(lines)
    }

    // MARK: - Shape 3: WeChat exported transcript

    /// `昵称 2024-01-01 10:00` on its own line, then the body until the next
    /// header. Detection requires at least two headers so a message that merely
    /// looks like one cannot hijack the whole parse.
    private static func parseWechatExport(_ lines: [String], mine: Set<String>, others: Set<String>) -> ParsedChat? {
        guard let oneLine = wechatHeader, wechatTimestamp != nil else { return nil }

        /// One sender's header plus where that message's body starts.
        struct Header {
            let index: Int
            let bodyStart: Int
            let speaker: String
        }
        var headers: [Header] = []

        var i = 0
        while i < lines.count {
            let line = lines[i]
            defer { i += 1 }
            guard !line.isEmpty else { continue }
            // A standalone separator (`昨天 17:24`) is not a header — as a
            // pure timestamp it must not become a speaker. Shape B consumes
            // its own timestamp via `i += 1`, so that line never arrives here.
            if isTimestampLine(line) { continue }

            // Shape A — `昵称 2024-01-01 10:00` all on one line.
            if let m = firstMatch(oneLine, line), m.numberOfRanges > 1,
               let r = Range(m.range(at: 1), in: line) {
                let name = String(line[r]).trimmingCharacters(in: .whitespaces)
                if isPlausibleHeaderName(name) {
                    headers.append(Header(index: i, bodyStart: i + 1, speaker: name))
                }
                continue
            }

            // Shape B — the sender on one line, the timestamp on the next.
            // That is what WeChat's multi-select copy produces. Requiring a
            // blank line (or the start of the text) before the sender keeps a
            // body line that merely precedes a time from becoming a header.
            guard i + 1 < lines.count,
                  i == 0 || lines[i - 1].isEmpty,
                  isPlausibleHeaderName(line),
                  isTimestampLine(lines[i + 1]) else { continue }
            headers.append(Header(index: i, bodyStart: i + 2, speaker: line))
            i += 1                      // the timestamp line belongs to this header
        }
        guard headers.count >= 2 else { return nil }

        var items: [ParsedItem] = []
        var speakers: [String] = []
        for (h, header) in headers.enumerated() {
            let bodyEnd = h + 1 < headers.count ? headers[h + 1].index : lines.count
            guard header.bodyStart < bodyEnd else { continue }
            let body = lines[header.bodyStart..<bodyEnd]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            // Distinct, in order of first appearance. `last !=` would add the
            // same person twice in an A/B/A conversation, and the confirm
            // screen keys rows by speaker name.
            if !speakers.contains(header.speaker) { speakers.append(header.speaker) }
            guard !body.isEmpty else { continue }
            items.append(ParsedItem(speaker: header.speaker,
                                    side: side(for: header.speaker, mine: mine, others: others),
                                    text: body))
        }
        guard !items.isEmpty else { return nil }
        return ParsedChat(title: nil, items: items, speakers: speakers, shape: .wechatExport)
    }

    /// The name half of a header must look like a name — not a timestamp, a URL,
    /// or a sentence that happens to sit above a time.
    private static func isPlausibleHeaderName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 32 else { return false }
        if name.rangeOfCharacter(from: CharacterSet(charactersIn: "。！？!?，,；;")) != nil { return false }
        if name.contains("//") { return false }
        if let re = timeOnly, re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil {
            return false
        }
        return true
    }

    private static func isTimestampLine(_ line: String) -> Bool {
        guard let re = wechatTimestamp else { return false }
        return re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    /// A separator with a date part: `昨天 17:24`, `10月31日 20:41`,
    /// `2026年10月31日 20:41`. A bare `10:30` is deliberately NOT matched —
    /// inside a bubble it can be the message itself, and as a label it is
    /// already rejected because "10" is all digits.
    private static let dateTimeSeparator = try? NSRegularExpression(pattern:
        "^\\s*(?:" +
        "(?:\\d{4}[-/年]\\d{1,2}[-/月]\\d{1,2}日?)" +
        "|(?:\\d{1,2}[-/月]\\d{1,2}日?)" +
        "|(?:今天|昨天|前天|星期[一二三四五六日天]|周[一二三四五六日天])" +
        ")\\s*(?:(?:上午|下午|晚上|中午|凌晨|早上)\\s*)?" +
        "\\d{1,2}:\\d{2}(?::\\d{2})?\\s*$")

    private static func isDateTimeSeparator(_ line: String) -> Bool {
        guard !line.isEmpty, let re = dateTimeSeparator else { return false }
        return re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    private static func isBareTime(_ line: String) -> Bool {
        guard !line.isEmpty, let re = timeOnly else { return false }
        return re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    // MARK: - Shape 1 & 2: labeled lines

    private static func parseLabeled(_ lines: [String], mine: Set<String>, others: Set<String>) -> ParsedChat? {
        guard let re = labeled else { return nil }
        var items: [ParsedItem] = []
        var speakers: [String] = []
        var currentSpeaker: String?
        var buffer: [String] = []
        var dropped = 0
        var sawLabel = false

        func flush() {
            guard let sp = currentSpeaker else { return }
            let body = buffer.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = []
            guard !body.isEmpty else { return }
            items.append(ParsedItem(speaker: sp, side: side(for: sp, mine: mine, others: others), text: body))
        }

        for line in lines {
            // A `昵称 时间` header (multi-select copy with an empty body) is not
            // a label: the clock colon would otherwise split it into a speaker
            // and a message. It is dropped here so the count stays honest.
            if !line.isEmpty, looksLikeNameTimeLine(line) {
                dropped += 1
                continue
            }
            if line.isEmpty {
                // A blank line inside a bubble is a paragraph; between bubbles
                // it is nothing. Keep it only while a speaker is open.
                if currentSpeaker != nil { buffer.append("") }
                continue
            }
            if let m = firstMatch(re, line), let labelled = label(from: m, in: line) {
                sawLabel = true
                // A labelled line ALWAYS starts a new message, even when the
                // speaker repeats: "张三：在吗" then "张三：在吗？" is two
                // messages that happen to share an author. Only unlabelled
                // lines continue the open bubble.
                flush()
                currentSpeaker = labelled.name
                if !speakers.contains(labelled.name) { speakers.append(labelled.name) }
                buffer.append(labelled.body)
            } else if currentSpeaker != nil {
                buffer.append(line)     // continuation of the open bubble
            } else {
                dropped += 1
            }
        }
        flush()

        guard sawLabel, !items.isEmpty else { return nil }
        return ParsedChat(title: nil, items: items, speakers: speakers,
                          shape: .labeled, droppedLines: dropped)
    }

    // MARK: - Shape 2.5: 昵称 时间 内容

    /// One message per line, `昵称 时间 内容`, all on the same line.
    ///
    /// Like `parseWechatExport`, detection requires at least two matching lines
    /// so a single ordinary message that happens to contain a clock time
    /// (`我们 14:22 见`) cannot hijack the whole parse.
    private static func parseNameTimeContent(_ lines: [String], mine: Set<String>, others: Set<String>) -> ParsedChat? {
        guard let re = nameTimeContent else { return nil }
        var items: [ParsedItem] = []
        var speakers: [String] = []
        var dropped = 0
        var matched = 0
        for line in lines {
            guard !line.isEmpty, let m = firstMatch(re, line),
                  let name = substring(line, m.range(withName: "name"))?
                      .trimmingCharacters(in: .whitespaces),
                  let body = substring(line, m.range(withName: "body"))?
                      .trimmingCharacters(in: .whitespaces) else {
                if !line.isEmpty { dropped += 1 }
                continue
            }
            if !isPlausibleName(name) { dropped += 1; continue }
            matched += 1
            if !speakers.contains(name) { speakers.append(name) }
            items.append(ParsedItem(speaker: name, side: side(for: name, mine: mine, others: others), text: body))
        }
        // Two clean matches prove the shape. One match plus a line that did
        // NOT match (a bodyless `昵称 时间` header, or a continuation) is also
        // proof: a lone `我们 14:22 见` with nothing else stays unclaimed and
        // falls through, as the single-message test requires.
        guard !items.isEmpty, matched >= 2 || (matched >= 1 && dropped >= 1) else { return nil }
        return ParsedChat(title: nil, items: items, speakers: speakers,
                          shape: .nameTimeContent, droppedLines: dropped)
    }

    /// The name part of `昵称 时间 内容` must look like a name, not a stray
    /// timestamp or a piece of prose that happened to contain a colon of time.
    private static func isPlausibleName(_ name: String) -> Bool {
        if name.isEmpty || name.count > 32 { return false }
        if name.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" || $0 == "/" }) { return false }
        // A colon here means the line is a `昵称: 内容` label, not a
        // `昵称 时间 内容` header. Without this, labeled lines whose name is
        // followed by a clock get eaten by the wrong shape.
        if name.contains(":") || name.contains("：") { return false }
        if name.rangeOfCharacter(from: CharacterSet(charactersIn: "。！？!?，,；;")) != nil { return false }
        return true
    }

    /// True for both `昵称 14:22 内容` and a bodyless `昵称 14:23`. Used by the
    /// labeled parser to refuse lines that belong to the name-time shape.
    private static func looksLikeNameTimeLine(_ line: String) -> Bool {
        if let re = nameTimeContent, let m = firstMatch(re, line),
           let name = substring(line, m.range(withName: "name"))?
               .trimmingCharacters(in: .whitespaces),
           isPlausibleName(name) { return true }
        if let re = wechatHeader, firstMatch(re, line) != nil { return true }
        return false
    }

    // MARK: - Shape 4: bare lines

    /// No speaker information. Every non-empty line becomes a message and
    /// `speakers` comes back empty so the caller knows to ask.
    private static func parseBare(_ lines: [String]) -> ParsedChat {
        let items = lines
            .filter { !$0.isEmpty }
            .map { ParsedItem(speaker: nil, side: "other", text: $0) }
        return ParsedChat(title: nil, items: items, speakers: [], shape: .bareLines)
    }

    // MARK: - Helpers

    /// Pull a speaker name and body out of a matched label line, or nil when the
    /// match is not really a label.
    ///
    /// The rejection matters more than the extraction: `10:30` and
    /// `https://example.com` both look like `name: value` to a regex, and
    /// accepting them turns a timestamp into a person and eats the line.
    private static func label(from m: NSTextCheckingResult, in line: String) -> (name: String, body: String)? {
        let bracketRange = m.range(withName: "br")
        let plainRange = m.range(withName: "pl")
        let raw = (substring(line, bracketRange) ?? substring(line, plainRange) ?? "")
            .trimmingCharacters(in: .whitespaces)
        let body = (substring(line, m.range(withName: "body")) ?? "")
            .trimmingCharacters(in: .whitespaces)

        guard !raw.isEmpty, raw.count <= 32 else { return nil }
        // A name that is only digits, or itself a time, is a timestamp.
        if raw.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" || $0 == "/" }) { return nil }
        if timeOnly?.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil { return nil }
        // `scheme://` in the "name" position means this is a URL, not a chat line.
        if raw.contains("//") { return nil }
        // A name carrying sentence punctuation is prose that happens to contain
        // a colon ("我觉得吧：这事…").
        if raw.rangeOfCharacter(from: CharacterSet(charactersIn: "。！？!?，,；;")) != nil { return nil }
        return (raw, body)
    }

    /// Matches a bare clock time, used to reject timestamp-shaped labels.
    private static let timeOnly = try? NSRegularExpression(pattern:
        "^\\s*(?:(?:\\d{4}[-/年]\\d{1,2}[-/月]\\d{1,2}日?)\\s*)?" +
        "(?:(?:上午|下午|晚上|中午|凌晨|早上)\\s*)?\\d{1,2}:\\d{2}(?::\\d{2})?\\s*$")

    /// Which side a speaker label means. Unmatched names default to "other" and
    /// are surfaced to the user for confirmation before analysis.
    private static func side(for speaker: String, mine: Set<String>, others: Set<String>) -> String {
        let n = KbStore.normalizeName(speaker)
        if mine.contains(n) { return "me" }
        if ["我", "me", "自己", "本人", "myself"].contains(n) { return "me" }
        // Known contacts are "other" — as is everything unmatched, which the
        // caller treats as a guess and may ask about. `resolveAmbiguousMe`
        // re-reads the speakers against `others` to tell a *known* other from
        // a *guessed* one.
        return "other"
    }

    /// Normalize the contact list (names + aliases) into a match set.
    private static func knownOthersSet(_ otherNames: [String]) -> Set<String> {
        Set(otherNames.map { KbStore.normalizeName($0) }.filter { !$0.isEmpty })
    }

    /// True when a normalized speaker name is a saved contact.
    ///
    /// Exact match first. Then a prefix fallback: a transcript name often
    /// carries a tag the contact entry does not ("阿宴（招代理）" vs a saved
    /// "阿宴"). Requiring a 2+ character prefix keeps a one-character contact
    /// name from swallowing unrelated speakers.
    private static func isKnownOther(_ n: String, _ others: Set<String>) -> Bool {
        guard !n.isEmpty else { return false }
        if others.contains(n) { return true }
        return others.contains { $0.count >= 2 && n.hasPrefix($0) }
    }

    /// A 1-on-1 chat has exactly two speakers. When one of them is a saved
    /// contact and the other is not, the other one can only be the user —
    /// reassign its messages to "me" so the analysis runs without asking.
    ///
    /// Anything else (three speakers, two contacts, two unknowns, or a "me"
    /// already found) stays as parsed and the caller decides whether to ask.
    private static func resolveAmbiguousMe(_ parsed: ParsedChat, others: Set<String>) -> ParsedChat {
        guard parsed.speakers.count == 2,
              !parsed.items.contains(where: { $0.side == "me" }) else { return parsed }
        let known = parsed.speakers.filter { isKnownOther(KbStore.normalizeName($0), others) }
        let unknown = parsed.speakers.filter { !isKnownOther(KbStore.normalizeName($0), others) }
        guard known.count == 1, unknown.count == 1 else { return parsed }
        let meSpeaker = unknown[0]
        var items = parsed.items
        for i in items.indices where items[i].speaker == meSpeaker {
            items[i].side = "me"
        }
        return ParsedChat(title: parsed.title, items: items, speakers: parsed.speakers,
                          shape: parsed.shape, droppedLines: parsed.droppedLines)
    }

    private static func firstMatch(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }

    private static func substring(_ s: String, _ r: NSRange) -> String? {
        guard r.location != NSNotFound, let range = Range(r, in: s) else { return nil }
        return String(s[range])
    }

    /// Guess a conversation title from the first line, when the share sheet or
    /// OCR produced one. Returns nil rather than inventing one.
    static func guessTitle(from raw: String) -> String? {
        let first = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let first, first.count <= 24 else { return nil }
        if let re = labeled, firstMatch(re, first) != nil { return nil }
        if let re = wechatHeader, firstMatch(re, first) != nil { return nil }
        if let last = first.last, "。！？!?，,；;".contains(last) { return nil }
        return first
    }
}
