import Foundation
import UIKit
import UniformTypeIdentifiers

/// Reads **every** text item from the pasteboard, in order.
///
/// `UIPasteboard.general.string` only returns the FIRST item's string. When an
/// app copies several messages at once — WeChat's multi-select copy puts one
/// pasteboard item per message — reading `.string` keeps the first message and
/// silently drops the rest. That looks exactly like the app losing the other
/// messages after the first one is analysed.
///
/// The items are joined with newlines, which is the shape `ChatTextParser`
/// expects: `昵称: 内容` lines, or one bare message per line.
enum PasteboardText {

    /// Representation identifiers worth reading, most specific first.
    private static let preferredTypes: [String] = [
        UTType.utf8PlainText.identifier,   // public.utf8-plain-text
        UTType.plainText.identifier,       // public.plain-text
        UTType.text.identifier,            // public.text
    ]

    /// Every text item on `pasteboard`, in pasteboard order.
    static func items(from pasteboard: UIPasteboard = .general) -> [String] {
        guard pasteboard.hasStrings else { return [] }
        return pasteboard.items.compactMap { text(in: $0) }
    }

    /// All text items joined with newlines. `nil` when the pasteboard holds no
    /// text at all (e.g. only an image).
    static func joined(from pasteboard: UIPasteboard = .general) -> String? {
        let parts = items(from: pasteboard)
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "\n")
    }

    private static func text(in item: [String: Any]) -> String? {
        for type in preferredTypes {
            if let value = item[type], let s = string(from: value) { return s }
        }
        // Some apps vend a custom UTI (e.g. a chat-specific one) whose payload
        // is still a plain string; accept any lone string rather than skip it.
        for (_, value) in item {
            if let s = string(from: value) { return s }
        }
        return nil
    }

    private static func string(from value: Any) -> String? {
        let s: String?
        switch value {
        case let raw as String:
            s = raw
        case let data as Data:
            s = String(data: data, encoding: .utf8)
        case let attributed as NSAttributedString:
            s = attributed.string
        default:
            s = nil
        }
        guard let s, !s.isEmpty else { return nil }
        return s
    }
}
