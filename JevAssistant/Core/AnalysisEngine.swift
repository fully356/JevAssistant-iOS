import Foundation
import Combine

/// The pipeline, start to finish:
///
///     snapshot ──▶ context build ──┬──▶ Jev judge (7 questions)     ~1s
///                                  └──▶ reply draft (3 candidates)  ~3s
///                                            │
///                                            ▼
///                                  Jev rank the 3 candidates
///                                            │
///                                            ▼
///                                  Analysis ──▶ UI
///
/// The judge and the draft run CONCURRENTLY: they only need the snapshot and
/// the context, neither needs the other's output. On the Android build this
/// was a serial pair and the panel sat empty for the sum of both; run together
/// the user waits for the slower one. Ranking is inherently last — it ranks
/// candidates that must exist first.
@MainActor
final class AnalysisEngine: ObservableObject {

    @Published var current: Analysis?
    @Published var snapshot: ChatSnapshot?
    @Published var isRunning = false
    @Published var progress: String = ""
    @Published var errorText: String?

    private let prefs: Prefs
    private var task: Task<Void, Never>?
    /// Guards against re-analysing the same conversation state twice in a row.
    private var lastSignature: String?
    /// Increases on every "换一批" so the drafting prompt asks for a genuinely
    /// different set rather than the same three lines in another order.
    private var batch = 0

    init(prefs: Prefs = .shared) {
        self.prefs = prefs
    }

    var canRun: Bool { prefs.hasKey && prefs.enabled }

    /// Analyze a snapshot. Safe to call repeatedly; a run in flight is cancelled.
    func analyze(_ snapshot: ChatSnapshot, force: Bool = false) {
        guard prefs.hasKey else {
            errorText = "还没填密钥。到「设置 → 判断接口」填一把 OpenRouter 的 Key 就能用了。"
            return
        }
        guard prefs.enabled else { return }
        guard prefs.isAllowed(title: snapshot.title) else {
            errorText = "这个会话不在白名单里，已跳过。"
            return
        }
        guard !snapshot.messages.isEmpty else {
            errorText = "没有读到消息内容。"
            return
        }

        let sig = snapshot.signature()
        if !force, sig == lastSignature, current != nil { return }
        lastSignature = sig

        task?.cancel()
        self.snapshot = snapshot
        isRunning = true
        errorText = nil
        current = nil
        progress = "正在判断…"

        task = Task { [weak self] in
            await self?.run(snapshot)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
        progress = ""
    }

    /// Whether there is anything on screen worth clearing.
    var hasContent: Bool {
        current != nil || snapshot != nil || errorText != nil
    }

    /// Wipe the panel and go back to the empty state.
    ///
    /// `lastSignature` is reset along with everything else. The skip it drives
    /// is already guarded by `current != nil`, so a stale signature could not
    /// actually swallow the next analysis — but leaving one value from a
    /// cleared run behind is exactly the kind of inconsistency that stops being
    /// harmless the moment that guard changes.
    func clear() {
        task?.cancel()
        task = nil
        current = nil
        snapshot = nil
        errorText = nil
        progress = ""
        isRunning = false
        lastSignature = nil
        SharedPayload.clear()
    }

    // MARK: - The run

    private func run(_ snapshot: ChatSnapshot) async {
        let app = "ios"
        let sig = snapshot.signature()
        let fingerprint = prefs.analysisFingerprint

        // Keep the keyboard's runtime config and knowledge summary in sync
        // before any early return (filler / cache), so live-mode analysis from
        // the keyboard uses the same routes and voice settings as the app.
        let ctx = ContextBuilder.build(snapshot: snapshot, app: app, prefs: prefs)
        let knowledgeText = ctx.notes.map { "\($0.title): \($0.content)" }.joined(separator: "\n")
        KeyboardConfigPublisher.publish(from: prefs, knowledgeText: knowledgeText, voiceHint: ctx.voiceHint)

        // 0. Filler: a screen of "哈哈 / 嗯 / 收到" costs nothing to dismiss.
        if prefs.skipFiller && FillerFilter.isFiller(snapshot.messages) {
            if Task.isCancelled { return }
            current = Analysis(skippedFiller: true,
                               isGroup: prefs.groupAware && ContextBuilder.isGroupTitle(snapshot.title ?? ""))
            finish()
            return
        }

        // 1. Memo: same tail, same config, within the window. Re-opening a
        //    screen or a duplicate share should not be billed twice.
        if prefs.cacheMinutes > 0,
           let hit = AnalysisCache.shared.get(signature: sig, fingerprint: fingerprint,
                                              minutes: prefs.cacheMinutes) {
            if Task.isCancelled { return }
            var cached = hit
            cached.fromCache = true
            current = cached
            finish()
            return
        }

        let relationship = Self.relationship(for: ctx, base: prefs.relationship)

        // Snapshot the configs here, on the main actor, so the requests below
        // are built from a stable set of values.
        let judge = JudgeClient(config: prefs.judgeConfig)
        let backup = JudgeClient(config: prefs.fallbackConfig)
        let reply = ReplyClient(config: prefs.replyConfig)

        // Judge and draft are independent — start both, then await.
        async let judged = judge.judge(snapshot: snapshot, relationship: relationship, ctx: ctx)
        async let drafted = draftSafely(reply, snapshot: snapshot, relationship: relationship,
                                        ctx: ctx, voiceHint: ctx.voiceHint)
        let maxCandidates = prefs.candidateCount

        var analysis = await judged
        analysis.isGroup = ctx.isGroup

        // 2. Backup route. Only when the primary actually failed and a usable
        //    backup was configured; a successful judge is never re-run.
        if prefs.fallbackEnabled, analysis.error != nil, prefs.fallbackIsUsable {
            progress = "主判断线路失败，正在切换备用线路…"
            let retried = await backup.judge(snapshot: snapshot, relationship: relationship, ctx: ctx)
            if retried.error == nil {
                analysis = retried
                analysis.usedFallback = true
                analysis.isGroup = ctx.isGroup
            }
        }

        // Ranking needs the candidates, so it waits for the draft only.
        let candidates = await drafted
        if Task.isCancelled { return }

        if let candidates, !candidates.isEmpty {
            if candidates.count > 1 {
                progress = "正在排序候选…"
                let ranker = analysis.usedFallback ? backup : judge
                do {
                    let ranked = try await ranker.rank(snapshot: snapshot, relationship: relationship,
                                                       candidates: candidates, ctx: ctx)
                    analysis.rankedReplies = ranked
                } catch {
                    // Ranking is an enhancement; the unranked draft is still useful.
                    analysis.rankedReplies = candidates.map { RankedReply(text: $0, prob: 0) }
                    if analysis.error == nil {
                        analysis.error = "候选排序失败，按生成顺序列出：" +
                            ((error as? ApiException)?.errorDescription ?? error.localizedDescription)
                    }
                }
            } else {
                // One candidate: no ranking request at all, per official v1.7.
                analysis.rankedReplies = candidates.map { RankedReply(text: $0, prob: 0) }
            }
            analysis.rankedReplies = Array(analysis.rankedReplies.prefix(maxCandidates))
        }

        // 3. High-stakes second opinion. Paid for only when the judge says >= 5.
        if prefs.dualJudge, let danger = analysis.dangerLevel, danger.score >= 5 {
            progress = "高危消息，正在复核…"
            if let recheck = await reply.recheckDanger(snapshot: snapshot) {
                analysis.dangerRecheck = recheck
                if recheck > danger.score {
                    var raised = danger
                    raised.score = recheck
                    analysis.dangerLevel = raised
                    analysis.dualChecked = true
                }
            }
        }

        if Task.isCancelled { return }

        // Never memoize a failed run — the next attempt must be able to retry.
        if analysis.error == nil {
            AnalysisCache.shared.put(signature: sig, fingerprint: fingerprint, analysis: analysis)
        }
        current = analysis
        publishToKeyboard(analysis)
        finish()
    }

    /// Hand the ranked candidates to the custom keyboard through the App Group.
    /// Failure is silent: the main panel already has the result, and a keyboard
    /// without a payload simply shows its empty state.
    private func publishToKeyboard(_ analysis: Analysis) {
        guard !analysis.rankedReplies.isEmpty else { return }
        var parts: [String] = []
        if let danger = analysis.dangerLevel {
            parts.append("风险 \(Int(danger.score))")
        }
        if let intent = analysis.trueIntent {
            parts.append(intent.label)
        }
        SharedPayload.putReplies(
            analysis.rankedReplies.map { ($0.text, $0.prob) },
            analysisLine: parts.isEmpty ? "候选已就绪" : parts.joined(separator: " · ")
        )
    }

    /// Draft another three candidates without re-running the judgment. The
    /// cached judgment stays on screen while only the reply set is replaced.
    func regenerate() async {
        guard let snapshot, let existing = current, !isRunning else { return }
        batch += 1
        isRunning = true
        progress = "正在换一批…"
        errorText = nil
        defer { if !Task.isCancelled { finish() } }

        let ctx = ContextBuilder.build(snapshot: snapshot, app: "ios", prefs: prefs)
        let relationship = Self.relationship(for: ctx, base: prefs.relationship)
        let reply = ReplyClient(config: prefs.replyConfig)
        let judge = JudgeClient(config: prefs.judgeConfig)
        let maxCandidates = prefs.candidateCount

        do {
            let fresh = try await reply.draft(snapshot: snapshot, relationship: relationship,
                                              ctx: ctx, voiceHint: ctx.voiceHint, batch: batch,
                                              count: prefs.candidateCount,
                                              styles: prefs.styleSlots,
                                              customStyles: prefs.customStyles,
                                              language: prefs.replyLanguage)
            if Task.isCancelled { return }
            var updated = existing
            if !fresh.isEmpty {
                if fresh.count > 1 {
                    do {
                        updated.rankedReplies = try await judge.rank(
                            snapshot: snapshot, relationship: relationship,
                            candidates: fresh, ctx: ctx)
                    } catch {
                        updated.rankedReplies = fresh.map { RankedReply(text: $0, prob: 0) }
                    }
                } else {
                    updated.rankedReplies = fresh.map { RankedReply(text: $0, prob: 0) }
                }
                updated.rankedReplies = Array(updated.rankedReplies.prefix(maxCandidates))
            }
            current = updated
            publishToKeyboard(updated)
            // Keep the memo in step with what is on screen, otherwise the next
            // import of the same screen would show the pre-refresh candidates.
            if updated.error == nil {
                AnalysisCache.shared.put(signature: snapshot.signature(),
                                         fingerprint: prefs.analysisFingerprint,
                                         analysis: updated)
            }
        } catch {
            errorText = "换一批失败：" +
                ((error as? ApiException)?.errorDescription ?? error.localizedDescription)
        }
    }

    func finish() {
        isRunning = false
        progress = ""
    }

    /// Group context changes what "the other person" means. Appended to the
    /// free-text relationship field rather than touching a single calibrated
    /// Jev question string.
    private static func relationship(for ctx: ChatContext?, base: String) -> String {
        guard let ctx, ctx.isGroup else { return base }
        return base + "；这是群聊，\"对方\"指群里最后发言的人，不要当成一对一的伴侣关系。"
    }

    /// A draft failure must not take the judgment down with it: the danger level
    /// and intent are still worth showing on their own.
    private func draftSafely(
        _ client: ReplyClient,
        snapshot: ChatSnapshot,
        relationship: String,
        ctx: ChatContext?,
        voiceHint: String?
    ) async -> [String]? {
        do {
            return try await client.draft(snapshot: snapshot, relationship: relationship,
                                          ctx: ctx, voiceHint: voiceHint,
                                          count: prefs.candidateCount,
                                          styles: prefs.styleSlots,
                                          customStyles: prefs.customStyles,
                                          language: prefs.replyLanguage)
        } catch {
            return nil
        }
    }
}
