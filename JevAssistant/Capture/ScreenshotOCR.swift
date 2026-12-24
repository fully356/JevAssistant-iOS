import Foundation
import Vision
import UIKit

/// One recognized line of text with where it sat in the image.
struct OcrLine {
    var text: String
    /// Normalized rect, origin bottom-left (Vision's convention).
    var box: CGRect
}

/// A run of lines judged to be one chat bubble.
struct OcrBubble {
    var text: String
    /// "me" when the bubble hugs the right edge, "other" otherwise.
    var side: String
    var box: CGRect
}

/// On-device OCR via Apple's Vision framework — the iOS counterpart to the
/// Android build's bundled ML Kit Chinese model.
///
/// Advantages over the ML Kit path it replaces: no model download, no ~15 MB
/// of app size, no Google services dependency, and it runs on the Neural
/// Engine. It recognizes Simplified and Traditional Chinese out of the box on
/// iOS 17 (`zh-Hans` / `zh-Hant` are in the default supported set).
enum ScreenshotOCR {

    /// Recognize every line of text in `image`, top to bottom.
    ///
    /// Vision returns observations in a normalized coordinate space with the
    /// origin at the BOTTOM-left, so results are sorted by descending `maxY`
    /// to read in the order a human would.
    static func recognize(_ image: UIImage, languages: [String] = ["zh-Hans", "en-US"]) async throws -> [OcrLine] {
        guard let cgImage = image.cgImage else { throw OcrError.badImage }

        return try await withCheckedThrowingContinuation { cont in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    cont.resume(throwing: OcrError.vision(error.localizedDescription))
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                let lines: [OcrLine] = observations.compactMap { obs in
                    guard let top = obs.topCandidates(1).first else { return nil }
                    return OcrLine(text: top.string, box: obs.boundingBox)
                }
                .sorted { $0.box.maxY > $1.box.maxY }   // top of the screen first
                cont.resume(returning: lines)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = languages

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do { try handler.perform([request]) }
                catch { cont.resume(throwing: OcrError.vision(error.localizedDescription)) }
            }
        }
    }

    /// A screenshot is the whole screen, so OCR reads things that are not
    /// messages: the clock and battery at the top, and the input box at the
    /// bottom (its placeholder — "发送消息", "Aa" — reads as text).
    ///
    /// The bottom band matters most. Jev judges the LATEST message, and the
    /// input bar sits below the last real one — so leaving it in makes the
    /// input placeholder the message being judged, which quietly ruins the
    /// whole analysis. Both bands are normalized fractions of image height,
    /// and no chat app puts a message in either.
    private static let statusBarBand: CGFloat = 0.94   // above this = status bar
    private static let inputBarBand: CGFloat = 0.10    // below this = input box

    /// A WeChat time separator, e.g. `20:41`, `昨天 20:41`, `10月31日 20:41`.
    /// These are drawn centred between bubbles and are not messages.
    private static let timestampOnly = try? NSRegularExpression(pattern:
        "^\\s*(?:(?:\\d{1,2}月\\d{1,2}日)\\s*)?" +
        "(?:(?:昨天|今天|前天|星期[一二三四五六日天])\\s*)?" +
        "(?:(?:上午|下午|晚上|中午|凌晨|早上)\\s*)?" +
        "\\d{1,2}:\\d{2}\\s*$")

    /// Group recognized lines into chat bubbles and decide which side each is on.
    ///
    /// Heuristic, and deliberately conservative — when the geometry is ambiguous
    /// every bubble comes back as "other" and the caller shows the "未分边" note,
    /// rather than confidently mislabelling the user's own messages.
    ///
    /// Rules:
    ///  - lines in the status-bar or input-bar bands are dropped, as are bare
    ///    time separators (`20:41`, `昨天 20:41`)
    ///  - consecutive lines closer than 0.55 line-heights vertically join
    ///  - a bubble's side comes from which screen margin it hugs, with the
    ///    margins estimated from the screenshot itself (see `assignSides`)
    static func groupIntoBubbles(_ lines: [OcrLine], appName: String? = nil) -> [OcrBubble] {
        let lines = lines.filter {
            $0.box.maxY <= statusBarBand && $0.box.minY >= inputBarBand
                && !isTimestampOnly($0.text)
        }
        guard !lines.isEmpty else { return [] }

        var bubbles: [OcrBubble] = []
        var current: [OcrLine] = [lines[0]]

        for line in lines.dropFirst() {
            let prev = current.last!
            let gap = prev.box.minY - line.box.maxY          // positive = line is below
            let height = max(prev.box.height, line.box.height)
            // Lines in the same bubble sit within about a line-height of each
            // other; a new bubble leaves a visibly larger gap. 0.9 merged
            // WeChat's adjacent bubbles (they are only about half a line
            // apart), and the merged box spanned both sides — which then read
            // as "can't tell who is who".
            //
            // The overlap test keeps two side-by-side items on one row apart —
            // without it OCR's "く" and "海龙哥" in the navigation bar merged
            // into a single two-line bubble.
            let overlapX = min(prev.box.maxX, line.box.maxX) - max(prev.box.minX, line.box.minX)
            if gap < height * 0.55 && overlapX > 0 {
                current.append(line)
            } else {
                bubbles.append(makeBubble(current))
                current = [line]
            }
        }
        bubbles.append(makeBubble(current))
        dropNavigationChrome(&bubbles)
        assignSides(&bubbles)
        return bubbles.filter { !$0.text.isEmpty }
    }

    private static func makeBubble(_ lines: [OcrLine]) -> OcrBubble {
        let text = lines.map { $0.text }.joined(separator: "\n")
        let box = lines.dropFirst().reduce(lines[0].box) { $0.union($1.box) }
        return OcrBubble(text: text, side: "other", box: box)
    }

    /// Decide each bubble's side from where it sits horizontally.
    ///
    /// In WeChat the user's own bubbles hug the right edge and the other
    /// party's hug the left. Comparing "distance to the left edge" with
    /// "distance to the right edge" per bubble is not enough: a long message of
    /// mine can start almost as far from the left as it ends from the right,
    /// and the old symmetric rule called that ambiguous and filed it as 对方.
    ///
    /// So the two margins are estimated from the screenshot itself — the 25th
    /// percentile, so one very wide message cannot define them — and a bubble
    /// counts as mine when it sits on the right margin and not on the left.
    private static func assignSides(_ bubbles: inout [OcrBubble]) {
        guard !bubbles.isEmpty else { return }
        let leftEdges = bubbles.map { $0.box.minX }.sorted()
        let rightEdges = bubbles.map { 1 - $0.box.maxX }.sorted()
        let leftMargin = percentile(leftEdges, 0.25)
        let rightMargin = percentile(rightEdges, 0.25)

        for i in bubbles.indices {
            let box = bubbles[i].box
            let distanceLeft = box.minX
            let distanceRight = 1 - box.maxX
            let hugsLeft = distanceLeft <= leftMargin + 0.035
            let hugsRight = distanceRight <= rightMargin + 0.035

            if hugsRight && !hugsLeft {
                bubbles[i].side = "me"
            } else if hugsLeft && !hugsRight {
                bubbles[i].side = "other"
            } else if distanceRight + 0.025 < distanceLeft {
                // One bubble only (or margins that cannot be told apart):
                // fall back to the raw edge distances.
                bubbles[i].side = "me"
            } else {
                bubbles[i].side = "other"   // ambiguous — never claim it is ours
            }
        }
    }

    private static func percentile(_ sorted: [CGFloat], _ p: Double) -> CGFloat {
        guard !sorted.isEmpty else { return 0 }
        let index = Int((Double(sorted.count - 1) * p).rounded())
        return sorted[min(max(index, 0), sorted.count - 1)]
    }

    /// WeChat's navigation bar — back arrow, conversation name, search and ⋯ —
    /// sits above the chat, and OCR happily reads it as text. Left in, it
    /// becomes a bogus first message, usually attributed to 对方.
    ///
    /// A short bubble near the top followed by a gap larger than one line is
    /// chrome. Real messages follow immediately, with only normal bubble
    /// spacing, and that gap test is what protects a short genuine message at
    /// the top of a cropped screenshot.
    private static func dropNavigationChrome(_ bubbles: inout [OcrBubble]) {
        guard bubbles.count > 1 else { return }
        var count = 0
        for bubble in bubbles {
            let short = bubble.text.count <= 24 && !bubble.text.contains("\n")
            guard short, bubble.box.minY >= 0.86 else { break }
            count += 1
        }
        guard count > 0, count < bubbles.count else { return }
        let lastChrome = bubbles[count - 1]
        let firstMessage = bubbles[count]
        let gap = lastChrome.box.minY - firstMessage.box.maxY
        // Compare against a single LINE's height, not the first message's
        // bubble height: a four-line opening message is ~0.09 tall and would
        // otherwise raise the threshold past any real gap.
        let height = min(lastChrome.box.height, firstMessage.box.height)
        if gap > height * 1.2 {
            bubbles.removeFirst(count)
        }
    }

    /// The conversation name in the navigation bar: a short, centred line near
    /// the top of the screen. Centred is what separates it from the back
    /// arrow and the ⋯ button.
    private static func navigationTitle(in lines: [OcrLine]) -> String? {
        for line in lines where line.box.minY >= 0.86 {
            guard line.text.count <= 24, !line.text.contains("\n") else { continue }
            let centered = abs(line.box.midX - 0.5) < 0.08 && line.box.width < 0.5
            if centered && !isTimestampOnly(line.text) { return line.text }
        }
        return nil
    }

    private static func isTimestampOnly(_ text: String) -> Bool {
        guard let re = timestampOnly else { return false }
        return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Full pipeline for one screenshot: OCR, group, and emit a snapshot.
    ///
    /// `expectedTitle` is matched against the topmost line: many chat apps put
    /// the conversation name in the navigation bar, and carrying it through
    /// lets the knowledge base match a contact.
    static func snapshot(
        from image: UIImage,
        hintTitle: String?,
        languages: [String] = ["zh-Hans", "en-US"]
    ) async throws -> ChatSnapshot {
        let lines = try await recognize(image, languages: languages)
        guard !lines.isEmpty else {
            return ChatSnapshot(title: hintTitle, messages: [],
                                note: "截图里没识别到文字")
        }
        var bubbles = groupIntoBubbles(lines)

        // The top bar holds the conversation title, not a message. Prefer the
        // centred navigation-bar line; fall back to a short first bubble that
        // sits well above the rest (screenshots cropped below the nav bar).
        var title = hintTitle
        if title == nil, let barTitle = navigationTitle(in: lines) {
            title = KbStore.displayName(barTitle)
        }
        if title == nil, let first = bubbles.first, bubbles.count > 1 {
            let second = bubbles[1]
            let isShort = !first.text.contains("\n") && first.text.count <= 24
            let gap = first.box.minY - second.box.maxY
            if isShort && gap > first.box.height * 1.5 {
                title = KbStore.displayName(first.text)
                bubbles.removeFirst()
            }
        }

        let messages = bubbles.map { Msg(side: $0.side, text: $0.text) }
        let note = "来自截图 OCR：左右分边是猜的，可能把你说的话认成对方说的"
        return ChatSnapshot(title: title, messages: messages, note: note)
    }

    enum OcrError: LocalizedError {
        case badImage
        case vision(String)

        var errorDescription: String? {
            switch self {
            case .badImage: return "这张图读不出来，换一张试试"
            case .vision(let m): return "识别失败：\(m)"
            }
        }
    }
}
