import Foundation

/// Drafting styles ported from the official Jev builds (12 built-ins, 2 active
/// slots). Each entry states what tone to aim for AND what it must not become —
/// a one-word style label like "高情商" makes a chat model drift into prose.
struct StyleSpec: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let instruction: String
}

enum StyleLibrary {
    /// Marker stored in `Prefs.styleSlots` when a slot uses a custom instruction.
    static let customTag = "__custom__"
    static let slotCount = 2

    static let builtIn: [StyleSpec] = [
        .init(name: "高情商",
              instruction: "顾及对方感受、先接住情绪再给回应，措辞留有余地；不要说教、不要端着、不要假大空。"),
        .init(name: "贴吧老哥",
              instruction: "口语松弛、带点调侃和网感，像熟人互损；不要油腻、不要人身攻击、不要装腔。"),
        .init(name: "拒绝加班",
              instruction: "温和但明确地守住边界，给理由或替代方案，不把锅全揽下；不要生硬甩脸，也不要含糊到对方以为你答应了。"),
        .init(name: "卑微乙方",
              instruction: "姿态低一点、先致意再推进，把主动权交回对方；不要谄媚到失真，不要无底线认错。"),
        .init(name: "稳如老狗",
              instruction: "冷静、简短、有确定感，先给结论或安排；不要慌张追问，不要情绪化输出。"),
        .init(name: "已读乱回",
              instruction: "故意岔开一点点、用轻松的废话化解尴尬，不接对方的茬；不要真的答非所问到让人误会，不要冷暴力。"),
        .init(name: "鱼塘主",
              instruction: "松弛、略带分寸感的撩，留个话头让对方接；不要油腻、不要过度承诺、不要显得同时聊很多人。"),
        .init(name: "职场黑话",
              instruction: "用对齐、推进、拉齐、复盘这类职场语汇把话说圆；不要堆砌到看不懂，也别用在私人关系里。"),
        .init(name: "阴阳怪气",
              instruction: "表面客气、话里带一点刺，点到为止；不要恶毒、不要翻旧账、不要升级冲突。"),
        .init(name: "情绪价值",
              instruction: "先认可对方的感受和付出，让对方被看见，再补一句具体回应；不要空泛夸奖，不要抢话当主角。"),
        .init(name: "夸夸",
              instruction: "具体夸到细节，语气轻快真诚；不要浮夸、不要拍马屁、不要硬凑形容词。"),
        .init(name: "讨好型人格",
              instruction: "优先顺着对方、主动让步、语气软一点；不要委屈到自我否定，不要编造自己没做过的事。"),
    ]

    /// Resolve the two slots to concrete drafting instructions. Empty slots are
    /// skipped; a custom slot with no text is skipped rather than sending junk.
    static func instructions(slots: [String], custom: [String]) -> [String] {
        var out: [String] = []
        for i in 0..<min(slotCount, slots.count) {
            let id = slots[i]
            guard !id.isEmpty else { continue }
            if id == customTag {
                let text = i < custom.count ? custom[i] : ""
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    out.append("风格 \(i + 1)：\(trimmed)")
                }
            } else if let spec = builtIn.first(where: { $0.name == id }) {
                out.append("风格 \(i + 1)「\(spec.name)」：\(spec.instruction)")
            }
        }
        return out
    }

    /// Prompt block appended to the drafting system prompt.
    static func promptBlock(slots: [String], custom: [String]) -> String {
        let list = instructions(slots: slots, custom: custom)
        guard !list.isEmpty else { return "" }
        return "\n按下面生效的话术风格分别起草，每条候选对应一种风格，别混着来：\n" +
            list.joined(separator: "\n") + "\n"
    }

    /// A human-readable one-line summary for the settings footer.
    static func summary(slots: [String], custom: [String]) -> String {
        let labels = (0..<slotCount).compactMap { i -> String? in
            guard i < slots.count, !slots[i].isEmpty else { return nil }
            if slots[i] == customTag {
                let t = i < custom.count ? custom[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                return t.isEmpty ? nil : "自定义"
            }
            return builtIn.first { $0.name == slots[i] }?.name
        }
        return labels.isEmpty ? "未启用话术（自然口吻）" : labels.joined(separator: " + ")
    }

    static func isBuiltIn(_ name: String) -> Bool {
        builtIn.contains { $0.name == name }
    }
}

/// Language following: the reply should match the language of the other
/// person's last message instead of answering an English message in Chinese.
enum ReplyLanguage {
    static let auto = "auto"
    static let chinese = "zh"

    /// Detect the dominant language of a message. Deliberately conservative:
    /// ambiguous short messages fall back to Chinese, the app's base language.
    static func detect(_ text: String) -> String {
        var han = 0, latin = 0, kana = 0, hangul = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) { han += 1 }
            else if (0x3040...0x30FF).contains(v) { kana += 1 }
            else if (0xAC00...0xD7AF).contains(v) { hangul += 1 }
            else if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) { latin += 1 }
        }
        // Japanese and Korean routinely mix Han characters; any kana or hangul
        // in a short chat message is a stronger signal than character counts.
        if kana > 0 { return "日语" }
        if hangul > 0 { return "韩语" }
        if latin > 0 && latin > han * 2 { return "English" }
        return "中文"
    }

    /// The prompt instruction for a snapshot, or nil when forced to Chinese.
    static func hint(snapshot: ChatSnapshot, mode: String) -> String {
        if mode == chinese { return "候选回复一律用中文书写。" }
        guard let last = snapshot.messages.last(where: { $0.side != "me" }) else { return "" }
        let lang = detect(last.text)
        if lang == "中文" { return "候选回复用中文，与对方保持一致。" }
        return "对方最后一条消息是\(lang)，候选回复请用\(lang)书写，与对方保持一致；不要混为中文。"
    }
}
