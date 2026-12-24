import Foundation
import UIKit

/// Carries a shared conversation from the share extension into the main app.
///
/// The obvious channel for this is an App Group, and that is what this project
/// used at first. It does not work on a **free Apple ID**: a Personal Team
/// cannot provision the App Groups capability, and the build fails at signing
/// with `Provisioning profile doesn't include the App Groups capability`.
///
/// So the hand-off goes through the URL scheme instead — `openURL:` from the
/// extension, `onOpenURL` in the app. That needs no entitlement at all.
///
/// Two shapes, because URLs have a practical length limit and a conversation
/// can outgrow it:
///
///  - **Short text** rides in the URL itself (`?text=…`). Nothing else is
///    touched — in particular the user's clipboard is left alone.
///  - **Long text, or an image**, is placed on the pasteboard and the URL only
///    says so (`?via=clipboard`). The app reads it on open. This does clobber
///    the clipboard, which is why it is the fallback rather than the default.
///
/// If the app is upgraded to a paid team later, an App Group can be added back
/// as a faster path — see the README.
enum ShareHandoff {

    static let scheme = "jevassistant"
    static let host = "shared"

    /// Beyond this many characters of *encoded* text the URL gets unwieldy and
    /// the pasteboard is used instead. Comfortably under any platform limit.
    static let maxInlineChars = 6000

    /// Where the shared content actually is.
    enum Incoming: Equatable {
        case text(String)
        /// `fingerprint` identifies the text the extension put on the
        /// pasteboard, so the app can tell whether it is still there.
        case clipboard(fingerprint: String?)
        case clipboardImage
        case empty
    }

    // MARK: - Building (share extension side)

    /// A URL carrying the text inline, or nil when it is too long for one.
    static func inlineURL(for text: String) -> URL? {
        guard !text.isEmpty else { return nil }
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.queryItems = [URLQueryItem(name: "text", value: text)]
        guard let url = c.url, url.absoluteString.count <= maxInlineChars else { return nil }
        return url
    }

    /// A URL saying "look in the pasteboard for text with this fingerprint".
    static func clipboardURL(text: String) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.queryItems = [
            URLQueryItem(name: "via", value: "clipboard"),
            URLQueryItem(name: "fp", value: fingerprint(text)),
        ]
        return c.url!
    }

    /// A URL saying "look in the pasteboard for an image".
    static func clipboardURL(image: Bool) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.queryItems = [URLQueryItem(name: "via", value: "clipboard-image")]
        return c.url!
    }

    /// Park the text on the pasteboard and return the URL that points at it.
    static func handOffViaClipboard(text: String) -> URL {
        UIPasteboard.general.string = text
        return clipboardURL(text: text)
    }

    /// Park an image on the pasteboard and return the URL that points at it.
    static func handOffViaClipboard(image: UIImage) -> URL {
        UIPasteboard.general.image = image
        return clipboardURL(image: true)
    }

    // MARK: - Reading (main app side)

    /// What an incoming URL is asking for. Unknown URLs come back `.empty`
    /// rather than throwing — a stray `jevassistant://` should do nothing.
    static func parse(_ url: URL) -> Incoming {
        guard url.scheme?.lowercased() == scheme else { return .empty }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        if let via = items.first(where: { $0.name == "via" })?.value {
            switch via {
            case "clipboard":
                return .clipboard(fingerprint: items.first { $0.name == "fp" }?.value)
            case "clipboard-image":
                return .clipboardImage
            default:
                return .empty
            }
        }
        if let text = items.first(where: { $0.name == "text" })?.value, !text.isEmpty {
            return .text(text)
        }
        return .empty
    }

    /// Resolve an incoming request against the live pasteboard.
    ///
    /// For the clipboard routes this checks the fingerprint the extension
    /// recorded. If the pasteboard no longer holds that exact text, the user
    /// copied something else in between — and quietly analyzing whatever
    /// happens to be there is the one outcome worth avoiding, so this returns
    /// nil and the UI says nothing arrived.
    static func resolve(_ incoming: Incoming) -> (text: String?, image: Data?)? {
        switch incoming {
        case .text(let t):
            return (t, nil)

        case .clipboard(let expected):
            guard let s = UIPasteboard.general.string, !s.isEmpty else { return nil }
            // A URL with no fingerprint predates this check; accept it rather
            // than breaking an in-flight hand-off across an app update.
            if let expected, fingerprint(s) != expected { return nil }
            return (s, nil)

        case .clipboardImage:
            guard let img = UIPasteboard.general.image,
                  let data = img.pngData() else { return nil }
            return (nil, data)

        case .empty:
            return nil
        }
    }

    /// A cheap content fingerprint: length plus FNV-1a over the UTF-8 bytes.
    ///
    /// Not a security measure — it only needs to notice that the pasteboard
    /// holds different text than the extension put there.
    static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%llx-%d", hash, text.count)
    }
}
