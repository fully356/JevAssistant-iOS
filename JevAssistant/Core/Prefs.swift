import Foundation
import Combine

/// App config store, mirroring the Android build's `core/Prefs` field for field
/// so a user can carry their setup across.
///
/// Split by sensitivity: API keys go to the Keychain (see `Keychain.swift`),
/// everything else to UserDefaults. Keys are never logged.
@MainActor
final class Prefs: ObservableObject {

    static let shared = Prefs()

    private let d = UserDefaults.standard

    // MARK: - Judge route (Jev decisions)

    /// "openrouter" | "typesafe" | "custom"
    @Published var judgeProvider: String { didSet { d.set(judgeProvider, forKey: K.judgeProvider) } }
    @Published var judgeBaseUrl: String { didSet { d.set(judgeBaseUrl, forKey: K.judgeBase) } }
    @Published var judgeModel: String { didSet { d.set(judgeModel, forKey: K.judgeModel) } }
    /// "jevDecisions" (Jev's own API, calibrated) | "chatCompletions" (a chat
    /// model answering the same questions via a prompt, noticeably weaker).
    @Published var judgeMode: String { didSet { d.set(judgeMode, forKey: K.judgeMode) } }
    /// Keychain-backed; published only so the settings form re-renders.
    @Published var judgeKey: String { didSet { Keychain.set(judgeKey, for: K.judgeKey) } }

    // MARK: - Reply route (any OpenAI-compatible chat completions)

    @Published var replyBaseUrl: String { didSet { d.set(replyBaseUrl, forKey: K.replyBase) } }
    @Published var replyModel: String { didSet { d.set(replyModel, forKey: K.replyModel) } }
    /// Blank = fall back to `judgeKey`.
    @Published var replyKey: String { didSet { Keychain.set(replyKey, for: K.replyKey) } }

    // MARK: - Vision route

    /// Deliberately does NOT follow `replyBaseUrl`: a reply host like DeepSeek
    /// has no vision endpoint, so inheriting it would silently break OCR.
    @Published var visionBaseUrl: String { didSet { d.set(visionBaseUrl, forKey: K.visionBase) } }
    @Published var visionModel: String { didSet { d.set(visionModel, forKey: K.visionModel) } }
    /// Blank = fall back to `replyKey` then `judgeKey`.
    @Published var visionKey: String { didSet { Keychain.set(visionKey, for: K.visionKey) } }

    /// Which engine reads a screenshot. "ondevice" (Apple Vision, free, offline)
    /// or "vision" (the configured vision endpoint).
    @Published var ocrEngine: String { didSet { d.set(ocrEngine, forKey: K.ocrEngine) } }

    // MARK: - Context

    /// Record per-contact history and inject it into analysis. Default OFF:
    /// nothing about the user's chats is written to disk unless they opt in.
    @Published var contextEnabled: Bool { didSet { d.set(contextEnabled, forKey: K.ctxEnabled) } }
    /// How many recent history entries to inject.
    @Published var contextHistoryCount: Int { didSet { d.set(contextHistoryCount, forKey: K.ctxCount) } }

    // MARK: - Analysis

    /// Free-text describing who the other person is; goes into Jev's state.
    @Published var relationship: String { didSet { d.set(relationship, forKey: K.rel) } }
    /// Master on/off for running analysis at all.
    @Published var enabled: Bool { didSet { d.set(enabled, forKey: K.enabled) } }
    /// Nicknames that mean "me" when parsing a pasted or shared block. The
    /// single hardest thing to infer on iOS — an exported transcript gives
    /// display names, not sides — so the user states theirs once.
    @Published var myNames: [String] { didSet { d.set(myNames, forKey: K.myNames) } }
    /// Conversation titles the assistant is allowed to act on. Empty = all.
    @Published var whitelist: [String] { didSet { d.set(whitelist, forKey: K.whitelist) } }
    /// Watch the clipboard for newly copied transcripts when the app opens.
    @Published var clipboardWatch: Bool { didSet { d.set(clipboardWatch, forKey: K.clipWatch) } }

    // MARK: - Kernel enhancements
    ///
    /// Ported from the jailbroken jev-chat-for-wechat build. Those features
    /// need to hook WeChat and cannot exist in a sandbox iOS app; these are
    /// the ones that live entirely in the analysis pipeline. All default to
    /// the useful value — an existing install gets the improvements without
    /// hunting through settings.
    /// Skip "哈哈 / 嗯 / 收到 / bare emoji" locally: zero API calls.
    @Published var skipFiller: Bool { didSet { d.set(skipFiller, forKey: K.skipFiller) } }
    /// Reuse a result for an identical snapshot within this many minutes.
    @Published var cacheMinutes: Int { didSet { d.set(cacheMinutes, forKey: K.cacheMinutes) } }
    /// Danger >= 5 gets one more read from the reply model; keep the higher score.
    @Published var dualJudge: Bool { didSet { d.set(dualJudge, forKey: K.dualJudge) } }
    /// Learn the user's own phrasing from local history and inject it into drafting.
    @Published var voiceProfileEnabled: Bool { didSet { d.set(voiceProfileEnabled, forKey: K.voiceProfile) } }
    /// Treat "(12)" / "群" titles as groups and read the last speaker, not "the other".
    @Published var groupAware: Bool { didSet { d.set(groupAware, forKey: K.groupAware) } }
    /// On judge failure, retry once through an OpenAI-compatible backup route.
    @Published var fallbackEnabled: Bool { didSet { d.set(fallbackEnabled, forKey: K.fallbackEnabled) } }
    @Published var fallbackBaseUrl: String { didSet { d.set(fallbackBaseUrl, forKey: K.fallbackBase) } }
    @Published var fallbackModel: String { didSet { d.set(fallbackModel, forKey: K.fallbackModel) } }
    @Published var fallbackKey: String { didSet { Keychain.set(fallbackKey, for: K.fallbackKey) } }

    // MARK: - Drafting (ported from official Jev v1.7 / iOS keyboard)

    /// How many candidate replies to show: 1 / 2 / 3. A single candidate skips
    /// the ranking request entirely.
    @Published var candidateCount: Int { didSet { d.set(candidateCount, forKey: K.candidateCount) } }
    /// "auto" (follow the other person's language) | "zh" (always Chinese).
    @Published var replyLanguage: String { didSet { d.set(replyLanguage, forKey: K.replyLanguage) } }
    /// Two active speaking-style slots, each a built-in name, `StyleLibrary.customTag`, or "".
    @Published var styleSlots: [String] { didSet { d.set(styleSlots, forKey: K.styleSlots) } }
    /// Free-text instructions for the custom slots, parallel to `styleSlots`.
    @Published var customStyles: [String] { didSet { d.set(customStyles, forKey: K.customStyles) } }

    // MARK: - Init

    private init() {
        judgeProvider = d.string(forKey: K.judgeProvider) ?? Presets.defaultProvider
        judgeBaseUrl = d.string(forKey: K.judgeBase) ?? Presets.openRouterJudgeBase
        judgeModel = d.string(forKey: K.judgeModel) ?? Presets.openRouterJudgeModel
        judgeMode = d.string(forKey: K.judgeMode) ?? JudgeConfig.Mode.jevDecisions.rawValue
        replyBaseUrl = d.string(forKey: K.replyBase) ?? Presets.openRouterReplyBase
        replyModel = d.string(forKey: K.replyModel) ?? Presets.defaultReplyModel
        visionBaseUrl = d.string(forKey: K.visionBase) ?? Presets.openRouterReplyBase
        visionModel = d.string(forKey: K.visionModel) ?? Presets.defaultVisionModel
        ocrEngine = d.string(forKey: K.ocrEngine) ?? "ondevice"
        contextEnabled = d.bool(forKey: K.ctxEnabled)
        contextHistoryCount = d.object(forKey: K.ctxCount) as? Int ?? 30
        relationship = d.string(forKey: K.rel) ?? Presets.defaultRelationship
        enabled = d.object(forKey: K.enabled) as? Bool ?? true
        myNames = d.stringArray(forKey: K.myNames) ?? ["我", "me"]
        whitelist = d.stringArray(forKey: K.whitelist) ?? []
        clipboardWatch = d.object(forKey: K.clipWatch) as? Bool ?? true

        skipFiller = d.object(forKey: K.skipFiller) as? Bool ?? true
        cacheMinutes = d.object(forKey: K.cacheMinutes) as? Int ?? 5
        dualJudge = d.object(forKey: K.dualJudge) as? Bool ?? true
        voiceProfileEnabled = d.object(forKey: K.voiceProfile) as? Bool ?? true
        groupAware = d.object(forKey: K.groupAware) as? Bool ?? true
        fallbackEnabled = d.object(forKey: K.fallbackEnabled) as? Bool ?? false
        fallbackBaseUrl = d.string(forKey: K.fallbackBase) ?? ""
        fallbackModel = d.string(forKey: K.fallbackModel) ?? ""
        fallbackKey = Keychain.get(K.fallbackKey)

        candidateCount = min(max(d.object(forKey: K.candidateCount) as? Int ?? 3, 1), 3)
        replyLanguage = d.string(forKey: K.replyLanguage) ?? ReplyLanguage.auto
        styleSlots = d.stringArray(forKey: K.styleSlots) ?? Array(repeating: "", count: StyleLibrary.slotCount)
        customStyles = d.stringArray(forKey: K.customStyles) ?? Array(repeating: "", count: StyleLibrary.slotCount)

        judgeKey = Keychain.get(K.judgeKey)
        replyKey = Keychain.get(K.replyKey)
        visionKey = Keychain.get(K.visionKey)
        migrateLegacyKeyIfNeeded()
    }

    /// v1.2 -> v1.3 migration, carried over from the Android build: the single
    /// `openrouterKey` becomes the judge route's key. Runs exactly once, and a
    /// judge key the user has since cleared must not be resurrected.
    private func migrateLegacyKeyIfNeeded() {
        guard !d.bool(forKey: K.migratedV13) else { return }
        d.set(true, forKey: K.migratedV13)
        let legacy = d.string(forKey: K.legacyKey) ?? ""
        if judgeKey.isEmpty && !legacy.isEmpty {
            judgeKey = legacy
        }
        d.removeObject(forKey: K.legacyKey)
    }

    // MARK: - Derived

    /// Reply route key, falling back to the judge key.
    var effectiveReplyKey: String { replyKey.isEmpty ? judgeKey : replyKey }

    /// Vision route key, falling back to reply then judge.
    var effectiveVisionKey: String {
        if !visionKey.isEmpty { return visionKey }
        return effectiveReplyKey
    }

    /// Full POST URL for the judge call.
    ///
    /// In chat mode the base URL is an OpenAI-compatible host, so the path is
    /// `/chat/completions` regardless of provider — that is the whole point of
    /// the mode. In decisions mode the path is picked per provider.
    func judgeEndpoint() -> String {
        let raw = judgeBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if judgeMode == JudgeConfig.Mode.chatCompletions.rawValue {
            return "\(base)/chat/completions"
        }
        switch judgeProvider {
        case Presets.providerTypesafe, Presets.providerBocha, Presets.providerOpenCode:
            return "\(base)/v1/systemone"
        case Presets.providerVercel:
            return "\(base)/v1/evaluate"
        case Presets.providerCustom: return raw
        default: return "\(base)/alpha/decisions"
        }
    }

    /// Full POST URL for the OpenAI-compatible chat completions call.
    func replyEndpoint() -> String {
        let base = replyBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(base)/chat/completions"
    }

    func visionEndpoint() -> String {
        var base = visionBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = Presets.openRouterReplyBase }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(base)/chat/completions"
    }

    /// Backup judge route. Always chat-completions: a backup exists precisely
    /// because the primary Jev route is down, so it must speak a protocol any
    /// OpenAI-compatible host can answer.
    func fallbackEndpoint() -> String {
        let raw = fallbackBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return base.isEmpty ? "" : "\(base)/chat/completions"
    }

    var fallbackConfig: JudgeConfig {
        JudgeConfig(endpoint: fallbackEndpoint(), key: fallbackKey,
                    model: fallbackModel, mode: .chatCompletions)
    }

    var fallbackIsUsable: Bool { fallbackConfig.isUsable }

    /// Identifies the inputs that shape an analysis. A cached result is only
    /// valid while this string is unchanged — change the judge route, relation,
    /// history window or voice profile and the next analysis must be real.
    var analysisFingerprint: String {
        var h = Hasher()
        h.combine(judgeEndpoint()); h.combine(judgeModel); h.combine(judgeMode)
        h.combine(judgeKey); h.combine(relationship); h.combine(contextEnabled)
        h.combine(contextHistoryCount); h.combine(voiceProfileEnabled)
        h.combine(groupAware); h.combine(dualJudge)
        h.combine(candidateCount); h.combine(replyLanguage)
        h.combine(styleSlots); h.combine(customStyles)
        return String(h.finalize())
    }

    /// Readiness gate: the judge route is the one that must be configured.
    var hasKey: Bool { !judgeKey.isEmpty }

    func isAllowed(title: String?) -> Bool {
        if whitelist.isEmpty { return true }
        guard let title else { return false }
        return whitelist.contains { title.contains($0) }
    }

    // MARK: - Keys

    private enum K {
        static let legacyKey = "openrouter_key"
        static let migratedV13 = "prefs_migrated_v13"
        static let judgeProvider = "judge_provider"
        static let judgeBase = "judge_base_url"
        static let judgeModel = "judge_model"
        static let judgeMode = "judge_mode"
        // Keychain accounts
        static let judgeKey = "judge_key"
        static let replyKey = "reply_key"
        static let visionKey = "vision_key"

        static let replyBase = "reply_base_url"
        static let replyModel = "reply_model"
        static let visionBase = "vision_base_url"
        static let visionModel = "vision_model"
        static let ocrEngine = "ocr_engine"
        static let ctxEnabled = "context_enabled"
        static let ctxCount = "context_history_count"
        static let rel = "relationship"
        static let enabled = "enabled"
        static let myNames = "my_names"
        static let whitelist = "whitelist"
        static let clipWatch = "clipboard_watch"

        static let skipFiller = "skip_filler"
        static let cacheMinutes = "cache_minutes"
        static let dualJudge = "dual_judge"
        static let voiceProfile = "voice_profile"
        static let groupAware = "group_aware"
        static let fallbackEnabled = "fallback_enabled"
        static let fallbackBase = "fallback_base_url"
        static let fallbackModel = "fallback_model"
        static let fallbackKey = "fallback_key"
        static let candidateCount = "candidate_count"
        static let replyLanguage = "reply_language"
        static let styleSlots = "style_slots"
        static let customStyles = "custom_styles"
    }
}

/// Provider presets, matching the Android build's `Prefs` companion constants.
enum Presets {
    static let providerOpenRouter = "openrouter"
    static let providerTypesafe = "typesafe"
    static let providerBocha = "bocha"
    static let providerVercel = "vercel"
    static let providerOpenCode = "opencode"
    static let providerCustom = "custom"
    static let providerDeepSeek = "deepseek"
    static let defaultProvider = providerOpenRouter

    static let openRouterJudgeBase = "https://openrouter.ai/api"
    static let openRouterJudgeModel = "typesafe/jev-1.13"
    static let typesafeJudgeBase = "https://api.typesafe.ai"
    static let typesafeJudgeModel = "jev-latest"
    static let bochaJudgeBase = "https://jev.bocha.cn"
    static let bochaJudgeModel = "bocha-jev-v1"
    static let vercelJudgeBase = "https://ai-gateway.vercel.sh"
    static let vercelJudgeModel = "typesafe-ai/jev"
    static let openCodeJudgeBase = "https://opencode.ai/zen"
    static let openCodeJudgeModel = "jev-1.13"

    static let openRouterReplyBase = "https://openrouter.ai/api/v1"
    static let defaultReplyModel = "deepseek/deepseek-chat-v3.1"
    static let deepseekBase = "https://api.deepseek.com/v1"
    static let deepseekModel = "deepseek-chat"
    static let dashscopeBase = "https://dashscope.aliyuncs.com/compatible-mode/v1"
    static let dashscopeModel = "qwen-plus"

    static let defaultVisionModel = "qwen/qwen2.5-vl-72b-instruct"
    static let dashscopeVisionModel = "qwen-vl-max"

    static let defaultRelationship = "对方是我的伴侣；from=me 的是我发的，from=other 的是对方发的"

    /// Judge-route presets. Each writes base URL and model atomically — a preset
    /// that changed only one of the two would leave a mismatched pair behind.
    struct JudgePreset: Identifiable {
        var id: String { name }
        let name: String
        let provider: String
        let baseUrl: String
        let model: String
        let mode: JudgeConfig.Mode
    }

    /// A judge preset also picks the mode: all Jev-compatible providers serve
    /// decisions-style answers, and only DeepSeek is offered as a prompted chat
    /// model. Bocha / Vercel / OpenCode Zen mirror official v1.7 presets.
    static let judgePresets: [JudgePreset] = [
        .init(name: "OpenRouter", provider: providerOpenRouter,
              baseUrl: openRouterJudgeBase, model: openRouterJudgeModel,
              mode: .jevDecisions),
        .init(name: "博查 Jev", provider: providerBocha,
              baseUrl: bochaJudgeBase, model: bochaJudgeModel,
              mode: .jevDecisions),
        .init(name: "TypeSafe 直连", provider: providerTypesafe,
              baseUrl: typesafeJudgeBase, model: typesafeJudgeModel,
              mode: .jevDecisions),
        .init(name: "Vercel Gateway", provider: providerVercel,
              baseUrl: vercelJudgeBase, model: vercelJudgeModel,
              mode: .jevDecisions),
        .init(name: "OpenCode Zen", provider: providerOpenCode,
              baseUrl: openCodeJudgeBase, model: openCodeJudgeModel,
              mode: .jevDecisions),
        .init(name: "DeepSeek 官方", provider: providerDeepSeek,
              baseUrl: deepseekBase, model: deepseekModel,
              mode: .chatCompletions),
    ]

    struct ReplyPreset: Identifiable {
        var id: String { name }
        let name: String
        let baseUrl: String
        let model: String
    }

    static let replyPresets: [ReplyPreset] = [
        .init(name: "OpenRouter", baseUrl: openRouterReplyBase, model: defaultReplyModel),
        .init(name: "DeepSeek 官方", baseUrl: deepseekBase, model: deepseekModel),
        .init(name: "通义兼容", baseUrl: dashscopeBase, model: dashscopeModel),
    ]

    static let visionPresets: [ReplyPreset] = [
        .init(name: "OpenRouter", baseUrl: openRouterReplyBase, model: defaultVisionModel),
        .init(name: "通义兼容", baseUrl: dashscopeBase, model: dashscopeVisionModel),
    ]
}

extension Prefs {
    var judgeConfig: JudgeConfig {
        JudgeConfig(endpoint: judgeEndpoint(), key: judgeKey, model: judgeModel,
                    mode: JudgeConfig.Mode(rawValue: judgeMode) ?? .jevDecisions)
    }

    var replyConfig: ReplyConfig {
        ReplyConfig(endpoint: replyEndpoint(), key: effectiveReplyKey,
                    model: replyModel, historyCount: contextHistoryCount)
    }

    var visionConfig: VisionConfig {
        VisionConfig(endpoint: visionEndpoint(), key: effectiveVisionKey, model: visionModel)
    }
}
