import AppIntents
import UIKit

/// Shortcuts actions — how a screenshot taken outside the app gets in.
///
/// The Android build watched the screen and analysed on its own. iOS has no
/// such hook, so the trigger has to come from the user; Shortcuts (and Back Tap
/// behind it) is the sanctioned way to wire one up. Without these, the only
/// routes in are the share sheet and the clipboard.
///
/// These intents run **in the app's own process**, so they need no App Group to
/// hand data over — they can touch the same objects the UI observes. That is
/// also why `openAppWhenRun` is true: the point of asking for an analysis is to
/// read it.
struct AnalyzeImageIntent: AppIntent {

    static var title: LocalizedStringResource = "分析聊天截图"
    static var description = IntentDescription(
        "把一张聊天截图交给 Jev，识别出对话，给出危险等级、对方意图和候选回复。"
    )

    /// Bring the app forward: the analysis is the deliverable, and it needs a
    /// screen to appear on.
    static var openAppWhenRun: Bool = true

    @Parameter(title: "截图", description: "要分析的聊天截图")
    var image: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        let data = image.data
        guard !data.isEmpty, UIImage(data: data) != nil else {
            throw JevIntentError.notAnImage
        }
        PendingShareWatcher.shared.receive(imageData: data, source: .shortcut)
        return .result()
    }
}

/// Analyse whatever is on the clipboard right now.
///
/// Pairs with a Shortcut that copies a conversation, and with the Back Tap
/// gesture for people who would rather not use the share sheet at all.
struct AnalyzeClipboardIntent: AppIntent {

    static var title: LocalizedStringResource = "分析剪贴板里的对话"
    static var description = IntentDescription(
        "读取剪贴板里的聊天记录，交给 Jev 判断并给出候选回复。"
    )

    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let pb = UIPasteboard.general
        if let s = PasteboardText.joined(), !s.isEmpty {
            PendingShareWatcher.shared.receive(text: s, source: .shortcut)
            return .result()
        }
        // No text, but maybe a screenshot was copied.
        if let img = pb.image, let data = img.pngData() {
            PendingShareWatcher.shared.receive(imageData: data, source: .shortcut)
            return .result()
        }
        throw JevIntentError.nothingOnClipboard
    }
}

enum JevIntentError: Swift.Error, CustomLocalizedStringResourceConvertible {
    case notAnImage
    case nothingOnClipboard

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notAnImage:
            return "这个文件不是图片，分析不了。"
        case .nothingOnClipboard:
            return "剪贴板里没有文字也没有图片。"
        }
    }
}

/// Surfaces both actions in the Shortcuts app's gallery, so they can be found
/// by name instead of by scrolling the whole action list.
struct JevShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AnalyzeImageIntent(),
            phrases: [
                "用 \(.applicationName) 分析这张截图",
                "让 \(.applicationName) 看看这个截图",
            ],
            shortTitle: "分析截图",
            systemImageName: "photo.badge.magnifyingglass"
        )
        AppShortcut(
            intent: AnalyzeClipboardIntent(),
            phrases: [
                "用 \(.applicationName) 分析剪贴板",
            ],
            shortTitle: "分析剪贴板",
            systemImageName: "doc.on.clipboard"
        )
    }
}
