import Foundation

/// Fixed Jev question set, ported verbatim from the Android build's
/// `jev/JevQuestions.kt` (itself ported from `tools/jev/questions.py`, the
/// wording that passed calibration).
///
/// Instructions and criteria stay in ENGLISH: Jev's main training language is
/// English, and only the chat text inside `state` stays Chinese. Do not
/// translate these strings — reworded criteria measurably changed the answers
/// during calibration.
enum JevQuestions {

    /// Appended to every question so the knowledge-base `background` field
    /// (relationship, contact notes, matched notes) reads as given context
    /// rather than as an off-topic digression that should be penalized.
    static let backgroundNote = " Facts given in background are provided context, not off-topic."

    // MARK: - Question builders

    private static func noul(_ instructions: String, true t: String, false f: String) -> [String: Any] {
        [
            "type": "noul",
            "instructions": instructions + backgroundNote,
            "criteria": ["true": t, "false": f],
        ]
    }

    private static func choice(_ instructions: String, _ criteria: [(String, String)]) -> [String: Any] {
        var c: [String: String] = [:]
        for (k, v) in criteria { c[k] = v }
        return [
            "type": "choice",
            "instructions": instructions + backgroundNote,
            "criteria": c,
        ]
    }

    private static func score(_ instructions: String, _ levels: [String]) -> [String: Any] {
        [
            "type": "score",
            "instructions": instructions + backgroundNote,
            "criteria": levels,
        ]
    }

    // MARK: - The 7 judgment questions

    static func judge() -> [String: Any] {
        var q: [String: Any] = [:]

        q["literal_question"] = noul(
            "Is the other person's latest message meant purely literally, with no subtext? " +
                "Judge from the whole thread, not one sentence in isolation.",
            true: "The latest message is a straightforward statement, question, or plan " +
                "with no implied accusation, test, sarcasm, hint, or unsaid request.",
            false: "There is subtext: a test of whether you remember or care, sarcasm, " +
                "an implied complaint, a hint they will not say outright, a trap question, " +
                "an accusation dressed as a question, or a cold/short line that really means blame."
        )

        q["true_intent"] = choice(
            "What is the other person's true intent in the latest message, given the full conversation? " +
                "Prefer tone and context over surface wording. " +
                "If they are checking whether you remember something or still care, choose confirm_you_care " +
                "even if the words look like a request to 'say it' or to do something. " +
                "If they already accepted and closed the matter peacefully, choose close_topic. " +
                "Ending the relationship, deleting you, or 'don't talk to me' is vent_anger, never close_topic.",
            [
                ("confirm_you_care", "They are testing whether you remember, pay attention, or still care. " +
                    "Signals: 'did you forget again', 'then say it', 'you better', sarcastic 'busy person', " +
                    "asking you to prove you know a past conversation. " +
                    "If they mainly want a new deliverable or a yes on a time, do not use this."),
                ("vent_anger", "They are angry or hurt and mainly want the feeling acknowledged. " +
                    "They are blaming or raising the temperature; a specific plan is not the main point yet."),
                ("request_action", "They want a concrete action, time, deliverable, or commitment from you now, " +
                    "and this is a real ask, not a loyalty test."),
                ("seek_explanation", "They want a factual explanation of why something happened. " +
                    "They asked why or what is going on, not mainly for an apology or a new plan."),
                ("casual_chat", "Light talk, banter, sharing, teasing with a laugh, or friendly logistics " +
                    "with no emotional test and no conflict. A friend suggesting a meal time can be this " +
                    "if the thread is warm."),
                ("close_topic", "Peaceful wrap-up only: they accepted an apology, confirmed a happy plan, said thanks, " +
                    "or clearly signaled they need nothing more. " +
                    "Not a breakup, not 'don't contact me', not sarcastic 'I'm used to it'."),
            ]
        )

        q["danger_level"] = score(
            "How close is this conversation to a fight or to hurting the relationship? " +
                "Match the current scene. " +
                "If they genuinely accepted an apology or confirmed a happy plan, score the cooled-down present, " +
                "not an earlier complaint. " +
                "If an ultimatum (break up, report to the boss, stop covering for you) is still in force " +
                "and has not been withdrawn, stay in that high bin even if the latest line names a specific task.",
            [
                "Light chat or joking; no complaint, no test, no deadline.",
                "Mild tease or a small reminder that is easy to laugh off; a clumsy reply would only feel slightly awkward.",
                "A mild complaint or 'please remember next time' said without heat; they still send warm or practical follow-ups.",
                "Noticeable unhappiness; they mention being forgotten, ignored, or kept waiting, but still give you a chance to make it right.",
                "Sarcasm, cold short replies, or 'you better'; they are testing you, and a sloppy or fake-confident reply will escalate.",
                "Openly upset; they accuse you of not listening or not caring; they expect a real response, not a joke.",
                "Clearly angry and blaming you; a wrong reply will turn this into a fight.",
                "Last-chance warning. They will not cover for you, do not want to keep talking unless this changes, " +
                    "or tell you to finish a named checklist yourself because trust is almost gone.",
                "An ultimatum is already on the table even if they also give a practical next step: " +
                    "break up if you forget again, report you tonight, or stop working together if you miss this.",
                "Active rupture: they said it is over, told you not to reply, deleted you, or are exploding.",
            ]
        )

        q["should_reply_now"] = noul(
            "Should your next message contain substantive content? " +
                "Substantive means: admitting a specific known fault, giving a concrete time/plan/deliverable, " +
                "explaining facts you actually know, or reciting the recalled content they asked you to say. " +
                "This is NOT 'should you send any message'. Timing is irrelevant. " +
                "Answer FALSE if the thing they want you to recite or prove is not present in this snippet " +
                "(you would be guessing). 'Then say it' / 'you better' while you are stalling is FALSE. " +
                "Answer FALSE if they already accepted and closed the topic. " +
                "Answer true only if the needed fact, plan, or named fault is already in this snippet.",
            true: "The needed fact, named fault, or named time/place is already in this snippet, " +
                "and they are waiting for that substance now.",
            false: "Do not put substance in the next message: the recalled content is not in this snippet, " +
                "they are testing whether you remember, a holding line is enough, " +
                "saying less is safer, or they already closed the topic."
        )

        q["best_action"] = choice(
            "What type of next action is best? Do not decide whether to send a message immediately. " +
                "Ignore timing. Choose only the action type. " +
                "If they asked you to recall a specific past message or event and you have not shown that you actually remember it, " +
                "choose check_history - do not apologize or invent a plan instead.",
            [
                ("check_history", "Look up prior chat or facts before taking a position. " +
                    "Use when they ask you to repeat, recall, or prove you remember something specific."),
                ("apologize", "Lead with a sincere apology for a real mistake or hurt already identified. " +
                    "Not for an unnamed forgotten thing when you should first find out what it was."),
                ("give_commitment", "Give a concrete promise, deadline, or arrangement they asked for " +
                    "in a conflict or work-pressure setting."),
                ("explain", "Explain what happened or why, without leading with apology or a new plan."),
                ("acknowledge", "Show you heard them and care, without new facts, an apology, or a plan. " +
                    "Use for light chat or when they mainly need to feel seen."),
                ("say_less", "Keep it short or add nothing. Extra words would over-explain, reopen a closed topic, " +
                    "or pour fuel on an ultimatum that told you not to talk."),
                ("make_plan", "Propose or confirm logistics (time, place, task) for a non-conflict request " +
                    "such as a meal or a meeting."),
            ]
        )

        q["she_needs"] = choice(
            "What does the other person need from you right now? Judge the LATEST message first. " +
                "If they genuinely accepted (thanks / got it / 没事了 / 那就这样 / 收到了 / 过去了), " +
                "you MUST choose nothing, even if earlier they wanted action or an apology. " +
                "Sarcastic 'I'm used to it', 'whatever', 'I don't want to hear it', 'don't bother coming' " +
                "is NOT genuine satisfaction - do not choose nothing. " +
                "If they asked you to recap a named time/place/date, choose action. " +
                "If they are testing whether you remember or still care, and the content is unnamed, choose care.",
            [
                ("apology", "They need a sincere apology for hurt or a mistake, and they have not accepted one yet."),
                ("action", "They need a concrete action, time, commitment, recap of a named fact, or follow-through, " +
                    "and they have not yet accepted one."),
                ("explanation", "They need a clear explanation of what happened or why, and have not received it."),
                ("care", "They need proof you remember, listen, or care - a loyalty or attention test - " +
                    "not yet a plan or an apology. Sarcastic 'I am used to it' belongs here, not nothing."),
                ("nothing", "They need nothing further. Genuine acceptance, a peaceful closed topic, " +
                    "warm casual chat with no ask, or a rupture where they told you not to reply. " +
                    "Not sarcasm pretending to be fine."),
            ]
        )

        q["tension_resolved"] = noul(
            "Has interpersonal tension already been resolved? " +
                "Answer true only if there was never tension, or the other person has clearly accepted, " +
                "cooled down, joked again, or said it is fine. " +
                "A sarcastic 'you better', an unanswered test, leftover blame, or an open ultimatum means false.",
            true: "No remaining tension: they accepted, joked again, said it's fine, " +
                "confirmed a happy plan, or the chat was never tense.",
            false: "Tension is still present: they are waiting, testing, angry, sarcastic, " +
                "issuing an ultimatum, or the issue is open."
        )

        return q
    }

    // MARK: - Introspection

    /// The danger scale's ten descriptions, index 0–9. Exposed so the
    /// prompt-based judge can render the same scale a chat model has to pick
    /// from, and so a parsed score can carry the right maximum.
    static var dangerLegend: [String] {
        (judge()["danger_level"] as? [String: Any])?["criteria"] as? [String] ?? []
    }

    /// One question's parts, for callers that need to render the question set
    /// in another shape (see `JevChatJudge`).
    struct QuestionParts {
        var type: String
        var instructions: String
        var criteria: [(key: String, text: String)]
        var levels: [String]
    }

    /// Strip the background note — it exists to keep Jev from penalizing the
    /// `background` state field, and reads as noise inside a chat prompt that
    /// already labels its background section.
    private static func withoutBackgroundNote(_ s: String) -> String {
        s.hasSuffix(backgroundNote) ? String(s.dropLast(backgroundNote.count)) : s
    }

    static func parts(for key: String, in questions: [String: Any]) -> QuestionParts? {
        guard let q = questions[key] as? [String: Any],
              let type = q["type"] as? String,
              let instructions = q["instructions"] as? String else { return nil }
        var criteria: [(String, String)] = []
        var levels: [String] = []
        if let dict = q["criteria"] as? [String: String] {
            criteria = dict.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
        } else if let arr = q["criteria"] as? [String] {
            levels = arr
        }
        return QuestionParts(type: type,
                             instructions: withoutBackgroundNote(instructions),
                             criteria: criteria,
                             levels: levels)
    }

    /// The seven question keys, in the order they read best in a prompt.
    static let orderedKeys = [
        "literal_question", "true_intent", "danger_level",
        "should_reply_now", "best_action", "she_needs", "tension_resolved",
    ]

    // MARK: - State

    /// Build Jev state from a snapshot (last 10 messages), optionally carrying
    /// the knowledge context.
    ///
    /// Both extra fields are omitted when empty, so a user with no knowledge
    /// base sends exactly the same body a bare install would.
    static func buildState(
        snapshot: ChatSnapshot,
        relationship: String,
        background: String = "",
        history: [LogEntry] = []
    ) -> [String: Any] {
        let last10 = snapshot.messages.suffix(10)
        let msgs: [[String: String]] = last10.map { ["from": $0.side, "text": $0.text] }
        let chat: [String: Any] = [
            "relationship": relationship,
            "messages": msgs,
            "latest_from": last10.last?.side ?? "other",
        ]
        var state: [String: Any] = ["chat": chat]
        if !background.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state["background"] = background
        }
        if !history.isEmpty {
            state["history"] = history.map { ["from": $0.side, "text": $0.text] }
        }
        return state
    }

    // MARK: - Ranking

    /// Key names used by the decisions API for ranked candidates.
    static func rankKeys(for count: Int) -> [String] {
        (0..<count).map { "reply_\(UnicodeScalar(97 + $0)!)" }
    }

    /// The best_reply ranking question over 1...6 candidates (Chinese text kept).
    static func rankQuestion(candidates: [String]) -> [String: Any] {
        precondition((1...6).contains(candidates.count), "rankQuestion expects 1...6 candidates")
        let keys = rankKeys(for: candidates.count)
        var criteria: [String: String] = [:]
        for (i, k) in keys.enumerated() { criteria[k] = candidates[i] }
        return [
            "best_reply": [
                "type": "choice",
                "instructions": "Which candidate reply is the most appropriate next message, " +
                    "given the conversation and the other person's true need? " +
                    "Prefer a reply that matches the best action type. " +
                    "Penalize dismissive, over-promising, or off-topic replies. " +
                    "If the facts are not yet confirmed, prefer the candidate that looks them up " +
                    "instead of faking memory or a vague apology." + backgroundNote,
                "criteria": criteria,
            ]
        ]
    }
}
