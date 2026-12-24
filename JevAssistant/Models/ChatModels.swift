import Foundation

/// One captured chat bubble. `side` is "me" or "other".
struct Msg: Codable, Hashable, Identifiable {
    var id = UUID()
    var side: String
    var text: String

    var isMe: Bool { side == "me" }

    private enum CodingKeys: String, CodingKey { case side, text }
}

/// A snapshot of the conversation under analysis.
///
/// On iOS there is no accessibility tree to walk, so a snapshot always comes
/// from one of: text shared into the app, the clipboard, a pasted block, or a
/// screenshot run through on-device OCR. `note` carries a caveat about how it
/// was produced (e.g. an OCR capture cannot always tell who said what) and is
/// shown verbatim in the analysis panel.
struct ChatSnapshot {
    var title: String?
    var messages: [Msg]
    var note: String?

    var latestFrom: String? { messages.last?.side }

    /// A stable signature of the tail, used to notice when the conversation
    /// actually moved on rather than re-analysing the same screen.
    func signature() -> String {
        messages.suffix(6).map { "\($0.side):\($0.text)" }.joined(separator: "|")
    }
}

/// Jev's read of one snapshot, plus the ranked candidate replies.
struct Analysis {
    var trueIntent: Choice?
    var dangerLevel: Score?
    var sheNeeds: Choice?
    var shouldReplyNow: Double?
    var bestAction: Choice?
    var tensionResolved: Double?
    var literalQuestion: Double?
    var rankedReplies: [RankedReply] = []
    var latencyMs: Int = 0
    var error: String?

    // Kernel enhancements, all local and opt-in where they cost tokens.
    /// The whole snapshot was filler: nothing was sent, nothing was charged.
    var skippedFiller = false
    /// This result came from the in-memory memo, not a fresh request.
    var fromCache = false
    /// The judge route failed and the backup route answered instead.
    var usedFallback = false
    /// High danger was re-checked by the draft model.
    var dualChecked = false
    /// The draft model's independent danger reading, before taking the max.
    var dangerRecheck: Double?
    /// The conversation was recognised as a group, not a 1-on-1.
    var isGroup = false
}

struct Choice {
    var choice: String
    var confidence: Double
    var probabilities: [String: Double]
}

struct Score {
    var score: Double
    var confidence: Double
    var maxLevel: Int
}

struct RankedReply: Identifiable {
    var id = UUID()
    var text: String
    var prob: Double
}

// MARK: - Display helpers

extension Choice {
    /// Human-readable Chinese label for a Jev choice key.
    var label: String { JevLabels.choice(self.choice) }

    /// The runner-up, when Jev was not confident — shown as "也可能是…".
    var runnerUp: (String, Double)? {
        probabilities
            .filter { $0.key != choice }
            .max { $0.value < $1.value }
            .map { (JevLabels.choice($0.key), $0.value) }
    }
}

enum JevLabels {
    static func choice(_ key: String) -> String {
        switch key {
        case "confirm_you_care": return "在确认你在不在乎"
        case "vent_anger": return "在发泄情绪"
        case "request_action": return "要一个具体行动"
        case "seek_explanation": return "要一个解释"
        case "casual_chat": return "随便聊聊"
        case "close_topic": return "已经翻篇了"

        case "apology": return "需要道歉"
        case "action": return "需要行动/交代"
        case "explanation": return "需要解释"
        case "care": return "需要被在意"
        case "nothing": return "不需要什么了"

        case "check_history": return "先查记录再说"
        case "apologize": return "先道歉"
        case "give_commitment": return "给具体承诺"
        case "explain": return "解释原因"
        case "acknowledge": return "接住情绪"
        case "say_less": return "少说为妙"
        case "make_plan": return "定时间地点"
        default: return key
        }
    }

    /// Danger bands, matching the 1–9 legend in `JevQuestions`.
    static func dangerBand(_ score: Double) -> (label: String, color: String) {
        switch score {
        case ..<2.5: return ("轻松", "green")
        case ..<4.5: return ("有点不对", "yellow")
        case ..<6.5: return ("明显不高兴", "orange")
        case ..<8.5: return ("快吵起来了", "red")
        default: return ("已经在崩", "darkred")
        }
    }
}
