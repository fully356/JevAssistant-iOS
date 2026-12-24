import UIKit
import UniformTypeIdentifiers

/// The share-sheet entry point — the primary way a conversation gets into the
/// app on iOS, and the closest thing the platform offers to the Android build's
/// "read whatever chat is on screen".
///
/// The user selects messages in WeChat / QQ / Messages, taps Share, and picks
/// Jev. This extension extracts the text (or an image) and hands it to the main
/// app over the `jevassistant://` URL scheme.
///
/// It deliberately does NOT analyze anything itself: the API keys live in the
/// main app's Keychain, which is not shared with extensions, and keeping
/// network work out of the extension keeps it fast enough to stay clear of the
/// share sheet's memory watchdog.
class ShareViewController: UIViewController {

    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        buildUI()
        Task { await extractAndHandOff() }
    }

    private func buildUI() {
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "正在读取…"
        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.textColor = .secondaryLabel

        let stack = UIStackView(arrangedSubviews: [spinner, statusLabel])
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
        ])
    }

    // MARK: - Extraction

    private func extractAndHandOff() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.compactMap { $0.attachments }.flatMap { $0 }

        // An image first — a screenshot is the only input that carries which
        // side each bubble sits on, and iOS may also offer its Live Text as a
        // separate text item. Taking that text first throws the layout away and
        // every message comes back as "对方".
        if let image = await firstImage(from: providers) {
            await handOff(image: image)
            return
        }

        // Text: a shared transcript from the chat app itself.
        if let text = await firstText(from: providers), !text.isEmpty {
            await handOff(text: text)
            return
        }

        // A packaged file — WeChat bundles a multi-message selection into an
        // archive rather than handing over text. Name it, because "nothing
        // found" would send the user looking for a bug in the wrong place.
        if let file = await firstFile(from: providers) {
            let offered = offeredTypeIdentifiers(from: providers)
            await finish(message: """
                这个 App 分享过来的是一份文件，不是文字：
                \(file)

                微信多选消息分享给第三方 App 时会打包，Jev 读不了这种包。

                改用这两种方式之一：
                · 只长按一条消息 → 复制 → 切回 Jev
                · 或者长按消息 → 多选 → 逐条转发给自己，再复制

                （该 App 声明的类型：\(offered)）
                """, url: nil, success: false)
            return
        }

        // Nothing usable. Say what the app actually offered, because "can't
        // read it" on its own gives no way to tell a format gap from a bug —
        // WeChat in particular vends different types in different versions.
        let offered = offeredTypeIdentifiers(from: providers)
        await finish(message: "没读到文字或图片。\n\n这个 App 提供的内容类型是：\n\(offered)",
                     url: nil, success: false)
    }

    /// The name of a shared file, when the share is a file rather than text.
    private func firstFile(from providers: [NSItemProvider]) async -> String? {
        for type in [UTType.fileURL, .data, .zip, .archive] {
            for p in providers where p.hasItemConformingToTypeIdentifier(type.identifier) {
                // Prefer a suggested name; fall back to the type so the message
                // is still useful when the provider offers no filename.
                if let name = p.suggestedName, !name.isEmpty { return name }
                let url: URL? = await withCheckedContinuation { cont in
                    p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        cont.resume(returning: item as? URL)
                    }
                }
                if let url { return url.lastPathComponent }
                if type != .fileURL { return "（\(type.identifier)）" }
            }
        }
        return nil
    }

    /// Every type identifier the sharing app advertised, for the failure message.
    private func offeredTypeIdentifiers(from providers: [NSItemProvider]) -> String {
        let ids = providers.flatMap { $0.registeredTypeIdentifiers }
        if ids.isEmpty { return "（什么都没提供）" }
        return Set(ids).sorted().joined(separator: "\n")
    }

    /// Hand the conversation over through the pasteboard.
    ///
    /// Everything used to ride in a `jevassistant://` URL, which is cleaner —
    /// no clipboard to clobber, no paste prompt. But a URL only helps if the
    /// app actually opens, and from a share extension it does not: on iOS 26/27
    /// `NSExtensionContext.open` refuses and the private `openURL:` selector is
    /// gone, so the app never came forward and the payload died with the sheet.
    ///
    /// The pasteboard is the one channel that does not need us to launch
    /// anything: the app reads it when the user switches over. It costs the
    /// user's clipboard and a paste prompt, which is why the message says so.
    private func handOff(text: String) async {
        UIPasteboard.general.string = text
        let url = ShareHandoff.clipboardURL(text: text)
        if await openHostApp(url) { return }
        await finish(message: """
            已复制 \(text.count) 个字到剪贴板。

            没能自动打开 Jev 助手（iOS 不允许分享扩展启动 App）。
            请手动切到 Jev 助手，它会自动读取。
            """, url: nil, success: false, holdSeconds: 2.2)
    }

    /// Text types worth trying, most specific first.
    ///
    /// `public.plain-text` alone is not enough. `public.text` is its PARENT in
    /// the UTI hierarchy, so an app that advertises plain `public.text` does
    /// not satisfy a conformance check for `public.plain-text` — and WeChat is
    /// one of the apps that does this. Rich text is here for the same reason:
    /// some apps hand over an attributed string, which is not a `String` and
    /// has to be flattened.
    private static let textTypes: [UTType] = [
        .utf8PlainText, .plainText, .text, .rtf, .rtfd,
    ]

    private func firstText(from providers: [NSItemProvider]) async -> String? {
        for type in Self.textTypes {
            for p in providers where p.hasItemConformingToTypeIdentifier(type.identifier) {
                let text = await loadText(p, type)
                if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
            }
        }
        // Some apps only vend a URL; its absoluteString is often the message.
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let url: URL? = await withCheckedContinuation { cont in
                p.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    cont.resume(returning: item as? URL)
                }
            }
            if let url { return url.absoluteString }
        }
        return nil
    }

    private func loadText(_ provider: NSItemProvider, _ type: UTType) async -> String? {
        await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                switch item {
                case let s as String:
                    cont.resume(returning: s)
                case let a as NSAttributedString:
                    cont.resume(returning: a.string)
                case let d as Data:
                    // Try UTF-8, then fall back to a permissive decode rather
                    // than losing an otherwise fine conversation to one bad byte.
                    if let s = String(data: d, encoding: .utf8) { cont.resume(returning: s) }
                    else { cont.resume(returning: String(decoding: d, as: UTF8.self)) }
                case let url as URL:
                    cont.resume(returning: url.absoluteString)
                default:
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private func firstImage(from providers: [NSItemProvider]) async -> UIImage? {
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let image: UIImage? = await withCheckedContinuation { cont in
                p.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                    if let img = item as? UIImage { cont.resume(returning: img) }
                    else if let d = item as? Data { cont.resume(returning: UIImage(data: d)) }
                    else if let url = item as? URL, let d = try? Data(contentsOf: url) {
                        cont.resume(returning: UIImage(data: d))
                    } else { cont.resume(returning: nil) }
                }
            }
            if let image { return image }
        }
        return nil
    }

    // MARK: - Hand-off

    private func finish(message: String, url: URL?, success: Bool = true,
                        holdSeconds: Double = 1.6) async {
        statusLabel.text = message
        spinner.stopAnimating()

        guard success, let url else {
            try? await Task.sleep(nanoseconds: UInt64(holdSeconds * 1_000_000_000))
            complete()
            return
        }

        // Give the label a beat to render before the app switch.
        try? await Task.sleep(nanoseconds: 350_000_000)

        if await openHostApp(url) {
            // Deliberately NO completeRequest on this path.
            //
            // Completing the request tears the share sheet down; opening the
            // URL switches apps. Doing both at once leaves the host app being
            // dismissed by one path while the other has already moved on — in
            // WeChat that deadlocked its UI, which then had to be force-quit.
            // The app switch dismisses the sheet on its own.
            //
            // But `openURL:` returns immediately and says nothing about whether
            // it worked, so confirm the switch actually happened before
            // committing to this path — otherwise a silent failure would leave
            // the extension on screen forever with nothing to tap.
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if view.window == nil { return }   // we are gone; the app took over
        }

        // Could not hand off. The content is already somewhere retrievable
        // (in the URL, or on the pasteboard), so say what to do instead of
        // leaving the user staring at a sheet that did nothing.
        statusLabel.text = message + "\n\n没能自动打开 Jev 助手，请手动打开它。"
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        complete()
    }

    private func complete() {
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    /// Try to bring the app forward, using only public API.
    ///
    /// `UIApplication.shared` does not exist in an extension, and the
    /// responder-chain trick that reaches its private `openURL:` is gone — it
    /// did nothing on iOS 26/27, and calling it alongside `completeRequest` is
    /// what deadlocked WeChat's UI hard enough to need a force-quit. So this
    /// asks the one sanctioned API and takes no for an answer.
    ///
    /// Callers must already have put the payload somewhere the app can find it
    /// on its own, because this returning false is the normal case.
    private func openHostApp(_ url: URL) async -> Bool {
        guard let ctx = extensionContext else { return false }
        let opened = await withCheckedContinuation { cont in
            ctx.open(url) { success in cont.resume(returning: success) }
        }
        guard opened else { return false }

        // `open` reports success optimistically; confirm we actually left the
        // screen before skipping completeRequest, or a false positive would
        // leave the sheet up forever with nothing to tap.
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        return view.window == nil
    }

    private func handOff(image: UIImage) async {
        UIPasteboard.general.image = image
        let url = ShareHandoff.clipboardURL(image: true)
        if await openHostApp(url) { return }
        await finish(message: """
            已复制截图到剪贴板。

            没能自动打开 Jev 助手（iOS 不允许分享扩展启动 App）。
            请手动切到 Jev 助手，它会自动读取这张图。
            """, url: nil, success: false, holdSeconds: 2.2)
    }
}
