import Foundation

/// 主 App → 键盘扩展的运行配置。
///
/// 键盘要能「读屏幕点一下就出候选」，就必须能跑判断与起草；而键盘读不到主 App
/// 的 UserDefaults 和 Keychain，所以由主 App 在分析前把必要的路由配置和知识库
/// 摘要通过 App Group 同步过来。这里只放分析所需的最小集合，不放聊天日志全文。
struct KeyboardConfig: Codable {
    var judge: JudgeConfig
    var reply: ReplyConfig
    var fallback: JudgeConfig?
    var fallbackEnabled: Bool
    var relationship: String
    var candidateCount: Int
    var styleSlots: [String]
    var customStyles: [String]
    var replyLanguage: String
    var skipFiller: Bool
    var dualJudge: Bool
    /// 联系人档案 + 常驻/命中笔记拼成的背景文本，作为一条 Note 注入起草提示。
    var knowledgeText: String
    var voiceHint: String?
    var savedAt: Date = Date()
}

/// 配置发布与键盘侧分析运行时（主 App + 键盘两个 target 共用）。
enum KeyboardRuntime {

    static let storageKey = "jev.keyboard.config.v1"
    /// 配置超过一天视为过期，避免键盘拿旧密钥一直发请求。
    static let maxAge: TimeInterval = 86400

    private static var store: UserDefaults? {
        let id = SharedPayload.groupID
        return id.isEmpty ? nil : UserDefaults(suiteName: id)
    }

    static func load() -> KeyboardConfig? {
        guard let data = store?.data(forKey: storageKey),
              let config = try? JSONDecoder().decode(KeyboardConfig.self, from: data),
              Date().timeIntervalSince(config.savedAt) < maxAge,
              config.judge.isUsable, config.reply.isUsable else { return nil }
        return config
    }

    static func clear() {
        store?.removeObject(forKey: storageKey)
    }
}

struct KeyboardAnalysisFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// 键盘侧分析：复用主 App 完全相同的一套判断/起草/排序客户端，
/// 只是输入来自屏幕 OCR 快照，输出直接写进 App Group 供键盘卡片显示。
enum KeyboardAnalyzer {

    static func analyze(
        target: String,
        context: String?,
        config: KeyboardConfig
    ) async -> Result<[SharedPayload.KeyboardReply], KeyboardAnalysisFailure> {
        let snapshot = makeSnapshot(target: target, context: context)
        var ctx = ChatContext()
        if !config.knowledgeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ctx.notes = [Note(title: "背景", content: config.knowledgeText)]
        }
        ctx.voiceHint = config.voiceHint

        let judge = JudgeClient(config: config.judge)
        let reply = ReplyClient(config: config.reply)
        let backup = JudgeClient(config: config.fallback ?? config.judge)

        async let judged = judge.judge(snapshot: snapshot, relationship: config.relationship, ctx: ctx)
        async let drafted = draftSafely(reply, snapshot: snapshot, relationship: config.relationship,
                                        ctx: ctx, config: config)
        var analysis = await judged
        if config.fallbackEnabled, analysis.error != nil,
           let fb = config.fallback, fb.isUsable {
            let retried = await backup.judge(snapshot: snapshot, relationship: config.relationship, ctx: ctx)
            if retried.error == nil { analysis = retried }
        }

        let candidates = await drafted
        if Task.isCancelled { return .failure(KeyboardAnalysisFailure(message: "已取消")) }
        guard let candidates, !candidates.isEmpty else {
            return .failure(KeyboardAnalysisFailure(
                message: analysis.error ?? "候选生成失败，检查生成层配置"))
        }

        var ranked: [RankedReply]
        if candidates.count > 1 {
            do {
                ranked = try await judge.rank(snapshot: snapshot, relationship: config.relationship,
                                              candidates: candidates, ctx: ctx)
            } catch {
                ranked = candidates.map { RankedReply(text: $0, prob: 0) }
            }
        } else {
            ranked = candidates.map { RankedReply(text: $0, prob: 0) }
        }
        ranked = Array(ranked.prefix(config.candidateCount))

        if config.dualJudge, let danger = analysis.dangerLevel, danger.score >= 5,
           let recheck = await reply.recheckDanger(snapshot: snapshot), recheck > danger.score {
            // Only the candidate set is handed to the keyboard; danger only
            // shapes the header line.
            var raised = danger
            raised.score = recheck
            analysis.dangerLevel = raised
        }

        let replies = ranked.map { ($0.text, $0.prob) }
        var parts: [String] = []
        if let danger = analysis.dangerLevel { parts.append("风险 \(Int(danger.score))") }
        if let intent = analysis.trueIntent { parts.append(intent.label) }
        SharedPayload.putReplies(replies,
                                 analysisLine: parts.isEmpty ? "读屏候选" : parts.joined(separator: " · "))
        return .success(replies.map { SharedPayload.KeyboardReply(text: $0.0, prob: $0.1) })
    }

    private static func makeSnapshot(target: String, context: String?) -> ChatSnapshot {
        var messages: [Msg] = []
        if let context {
            for raw in context.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.hasPrefix("我：") {
                    messages.append(Msg(side: "me", text: String(line.dropFirst(2))))
                } else if line.hasPrefix("对方：") {
                    messages.append(Msg(side: "other", text: String(line.dropFirst(3))))
                } else if !line.isEmpty {
                    messages.append(Msg(side: "other", text: line))
                }
            }
        }
        messages.append(Msg(side: "other", text: target))
        return ChatSnapshot(title: nil, messages: messages,
                            note: "来自屏幕直播 OCR：左右分边是猜的，可能把你说的话认成对方说的")
    }

    private static func draftSafely(
        _ client: ReplyClient,
        snapshot: ChatSnapshot,
        relationship: String,
        ctx: ChatContext,
        config: KeyboardConfig
    ) async -> [String]? {
        do {
            return try await client.draft(snapshot: snapshot, relationship: relationship,
                                          ctx: ctx, voiceHint: ctx.voiceHint,
                                          count: config.candidateCount,
                                          styles: config.styleSlots,
                                          customStyles: config.customStyles,
                                          language: config.replyLanguage)
        } catch {
            return nil
        }
    }
}
