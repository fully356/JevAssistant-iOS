import Foundation
import UIKit
import Combine

/// Notices conversation text arriving from outside the app.
///
/// Three sources, all requiring the user to have just done something
/// deliberate:
///
///  1. **Share sheet** — the user picked Jev from the share sheet in WeChat /
///     QQ / Messages. The extension hands the content over as a
///     `jevassistant://` URL, which arrives at `receive(url:)`.
///  2. **Clipboard** — either because the share was too long for a URL and went
///     through the pasteboard, or because the user simply copied messages
///     themselves.
///  3. **Screenshot** — picked from the photo library inside the app.
///
/// On the clipboard read: iOS 16+ shows a system paste banner when an app reads
/// the pasteboard, and reading it *without* that banner needs a declared
/// detection pattern. So the rule is: only read it when the user has switched
/// back to the app AND the change count moved since the last look. It can be
/// turned off entirely (`clipboardWatch`).
@MainActor
final class PendingShareWatcher: ObservableObject {

    static let shared = PendingShareWatcher()

    /// Content waiting to be analyzed; the UI observes these.
    @Published var incomingText: String?
    @Published var incomingImage: Data?
    /// Where the content came from, so the UI can say which.
    @Published var source: Source = .shareSheet

    /// Set when a share hand-off arrived but delivered nothing usable — almost
    /// always because the URL said "look on the pasteboard" and the read came
    /// back empty (a denied paste prompt, or the clipboard changed in between).
    /// Without this the app just opens and sits there, which reads as a crash.
    @Published var handoffProblem: String?

    enum Source { case shareSheet, clipboard, screenshot, shortcut }

    private var lastChangeCount = UIPasteboard.general.changeCount
    private var observers: [NSObjectProtocol] = []
    private var started = false

    private init() {}

    func start(prefs: Prefs) {
        guard !started else { return }
        started = true
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            // `assumeIsolated`, not a detached `Task`.
            //
            // The observer already runs on the main queue, so hopping through a
            // Task adds nothing but nondeterminism: the read then happens
            // whenever the scheduler gets to it, which is after the pasteboard
            // may have moved on and is not before the caller looks. Reading
            // inline means by the time `didBecomeActive` has been delivered,
            // the payload is there.
            MainActor.assumeIsolated {
                self?.checkClipboard(prefs: prefs)
            }
        })
    }

    /// A `jevassistant://shared…` URL from the share extension.
    ///
    /// Returns true when the URL was ours and something was delivered, so the
    /// caller can tell a real hand-off from an unrelated open.
    @discardableResult
    func receive(url: URL) -> Bool {
        let incoming = ShareHandoff.parse(url)
        guard incoming != .empty else { return false }
        guard let payload = ShareHandoff.resolve(incoming) else {
            // The URL promised content the pasteboard no longer holds — the user
            // probably copied something else in between, or the paste read was
            // declined. Say so rather than silently analyzing whatever is there.
            handoffProblem = """
            分享过来的内容没读到。

            如果刚才是分享一段较长的对话，它会被放进剪贴板再传过来；            系统可能弹了「允许粘贴」而没点允许，或者剪贴板中途被别的复制覆盖了。

            可以试试：重新分享一次；或者直接在聊天里复制那段对话，再切回本 App。
            """
            return false
        }
        if let text = payload.text, !text.isEmpty {
            incomingText = text
            incomingImage = nil
            // A pasteboard hand-off should not be re-read as a fresh clipboard
            // change the moment the app becomes active.
            lastChangeCount = UIPasteboard.general.changeCount
            source = .shareSheet
            return true
        }
        if let image = payload.image {
            incomingImage = image
            incomingText = nil
            lastChangeCount = UIPasteboard.general.changeCount
            source = .shareSheet
            return true
        }
        return false
    }

    /// Content handed over directly, from a Shortcuts action.
    ///
    /// A Shortcut that takes a screenshot and calls the intent produces no URL
    /// and touches no pasteboard, so it arrives here rather than through
    /// `receive(url:)`. The clipboard change count is still advanced: a
    /// screenshot Shortcut may well have put the image on the pasteboard too,
    /// and re-reading it as a fresh clipboard event would analyse it twice.
    func receive(text: String, source: Source) {
        guard !text.isEmpty else { return }
        incomingText = text
        incomingImage = nil
        lastChangeCount = UIPasteboard.general.changeCount
        self.source = source
    }

    func receive(imageData: Data, source: Source) {
        guard !imageData.isEmpty else { return }
        incomingImage = imageData
        incomingText = nil
        lastChangeCount = UIPasteboard.general.changeCount
        self.source = source
    }

    /// True when something is waiting to be analyzed.
    ///
    /// Exists for the cold-launch case: a Shortcut can start the app and hand
    /// over the payload before SwiftUI has mounted the view, and `onChange`
    /// never fires for a value that was already set. The view drains on appear
    /// through here instead.
    var hasPending: Bool { incomingText != nil || incomingImage != nil }

    /// Read the clipboard only when it changed since the last look.
    ///
    /// Internal rather than private so the gate can be tested directly, without
    /// going through a notification and a Task hop.
    func checkClipboard(prefs: Prefs) {
        guard prefs.clipboardWatch else { return }
        let pb = UIPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount

        // An image on the clipboard is unambiguous — nobody copies a picture by
        // accident — and it is how the share extension hands a screenshot over
        // now that it cannot launch the app itself.
        if let img = pb.image, let data = img.pngData() {
            incomingImage = data
            incomingText = nil
            source = .clipboard
            return
        }

        // Read EVERY text item, not just the first: a multi-select copy puts one
        // pasteboard item per message, and `.string` returns only the first.
        guard let s = PasteboardText.joined(), !s.isEmpty else { return }
        // Only offer it as a conversation if it plausibly is one — otherwise
        // every copied URL and password would pop the analysis screen.
        guard looksLikeConversation(s) else { return }
        incomingText = s
        incomingImage = nil
        source = .clipboard
    }

    /// A cheap gate, so an ordinary copy does not throw the analysis screen up.
    ///
    /// Internal rather than private so it can be tested directly. Going through
    /// `checkClipboard` in a test does not work: unit tests run inside the app,
    /// and the live AnalyzeView consumes `incomingText` the moment it is set —
    /// which is correct behaviour, but it means the test never sees the value.
    func looksLikeConversation(_ s: String) -> Bool {
        let lines = s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if lines.count >= 2 {
            let parsed = ChatTextParser.parse(s, myNames: [])
            return parsed.shape != .bareLines || lines.count >= 4
        }

        // A single line still counts when it reads as Chinese prose.
        //
        // The extension hands the conversation over through the pasteboard, so
        // there is no marker to check — and sharing one message is a normal
        // thing to do, which the two-line rule silently swallowed. Requiring
        // CJK is what keeps URLs, passwords and code out; the cost is that
        // copying a stray line of Chinese offers an analysis the user can
        // dismiss.
        if let only = lines.first {
            let hasCJK = only.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
            return hasCJK && only.count >= 6
        }
        return false
    }

    func clearHandoffProblem() { handoffProblem = nil }

    /// Called by the UI once it has taken the payload.
    func clear() {
        incomingText = nil
        incomingImage = nil
    }
}
