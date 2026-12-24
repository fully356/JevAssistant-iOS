import Foundation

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

/// Pure geometry for turning OCR lines into chat bubbles.
///
/// Kept free of UIKit, Vision and the knowledge base so the exact same grouping
/// can be compiled into the main app, the keyboard and the broadcast extension.
/// `ScreenshotOCR` (static screenshots) and `LiveCapture` (broadcast frames) both
/// call this — one algorithm, one set of tests, no drift between the two paths.
enum ChatBubbleLayout {

    private static let statusBarBand: CGFloat = 0.94   // above this = status bar
    private static let inputBarBand: CGFloat = 0.10    // below this = input box

    /// A WeChat time separator, e.g. `20:41`, `昨天 20:41`, `10月31日 20:41`.
    private static let timestampOnly = try? NSRegularExpression(pattern:
        "^\\s*(?:(?:\\d{1,2}月\\d{1,2}日)\\s*)?" +
        "(?:(?:昨天|今天|前天|星期[一二三四五六日天])\\s*)?" +
        "(?:(?:上午|下午|晚上|中午|凌晨|早上)\\s*)?" +
        "\\d{1,2}:\\d{2}\\s*$")

    /// Group recognized lines into chat bubbles and decide which side each is on.
    ///
    /// `bottomCut` overrides the input-bar band (broadcast raises it when the
    /// custom keyboard covers part of the screen). `uiTokens` drops exact-match
    /// UI strings from our own app so a broadcast frame cannot feed our own
    /// labels back into the conversation.
    static func groupIntoBubbles(
        _ lines: [OcrLine],
        bottomCut: CGFloat = inputBarBand,
        uiTokens: Set<String> = []
    ) -> [OcrBubble] {
        let lines = lines.filter {
            $0.box.maxY <= statusBarBand && $0.box.minY >= bottomCut
                && !isTimestampOnly($0.text)
                && !uiTokens.contains($0.text.trimmingCharacters(in: .whitespacesAndNewlines))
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
    /// party's hug the left. The two margins are estimated from the screenshot
    /// itself — the 25th percentile, so one very wide message cannot define
    /// them — and a bubble counts as mine when it sits on the right margin and
    /// not on the left.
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
    /// sits above the chat, and OCR happily reads it as text.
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
        let height = min(lastChrome.box.height, firstMessage.box.height)
        if gap > height * 1.2 {
            bubbles.removeFirst(count)
        }
    }

    /// The conversation name in the navigation bar: a short, centred line near
    /// the top of the screen.
    static func navigationTitle(in lines: [OcrLine]) -> String? {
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
}
