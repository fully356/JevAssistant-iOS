import Foundation

/// Immutable snapshots of each route's configuration.
///
/// The API clients take these rather than the live `Prefs` object on purpose:
/// `Prefs` is main-actor bound (it drives the UI), while a request is built and
/// sent off the main actor. Snapshotting the handful of values a request needs
/// is what lets the network work stay off the main thread without the clients
/// reaching back into observable state — and it means a change to the settings
/// mid-flight cannot alter a request that is already being assembled.
struct JudgeConfig {
    var endpoint: String
    var key: String
    var model: String
    /// Which protocol this endpoint speaks. See `Mode`.
    var mode: Mode = .jevDecisions

    /// Jev's own `/decisions` API returns calibrated answers; a plain
    /// OpenAI-compatible chat endpoint is prompted for the same answers and is
    /// noticeably less reliable. The mode is explicit rather than sniffed from
    /// the URL so the user can see which one they are running.
    enum Mode: String, CaseIterable, Identifiable {
        case jevDecisions
        case chatCompletions

        var id: String { rawValue }
        var label: String {
            switch self {
            case .jevDecisions: return "Jev 判断接口"
            case .chatCompletions: return "通用模型"
            }
        }
    }

    var isUsable: Bool { !key.isEmpty && !endpoint.isEmpty && !model.isEmpty }
}

struct ReplyConfig {
    var endpoint: String
    var key: String
    var model: String
    var historyCount: Int

    var isUsable: Bool { !key.isEmpty && !endpoint.isEmpty && !model.isEmpty }
}

struct VisionConfig {
    var endpoint: String
    var key: String
    var model: String

    var isUsable: Bool { !key.isEmpty && !endpoint.isEmpty && !model.isEmpty }
}

@MainActor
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
