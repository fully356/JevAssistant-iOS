import Foundation
import Vision
import UIKit

/// On-device OCR via Apple's Vision framework — the iOS counterpart to the
/// Android build's bundled ML Kit Chinese model.
///
/// Advantages over the ML Kit path it replaces: no model download, no ~15 MB
/// of app size, no Google services dependency, and it runs on the Neural
/// Engine. It recognizes Simplified and Traditional Chinese out of the box on
/// iOS 17 (`zh-Hans` / `zh-Hant` are in the default supported set).
enum ScreenshotOCR {

    /// Recognize every line of text in `image`, top to bottom.
    ///
    /// Vision returns observations in a normalized coordinate space with the
    /// origin at the BOTTOM-left, so results are sorted by descending `maxY`
    /// to read in the order a human would.
    static func recognize(_ image: UIImage, languages: [String] = ["zh-Hans", "en-US"]) async throws -> [OcrLine] {
        guard let cgImage = image.cgImage else { throw OcrError.badImage }

        return try await withCheckedThrowingContinuation { cont in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    cont.resume(throwing: OcrError.vision(error.localizedDescription))
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                let lines: [OcrLine] = observations.compactMap { obs in
                    guard let top = obs.topCandidates(1).first else { return nil }
                    return OcrLine(text: top.string, box: obs.boundingBox)
                }
                .sorted { $0.box.maxY > $1.box.maxY }   // top of the screen first
                cont.resume(returning: lines)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = languages

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do { try handler.perform([request]) }
                catch { cont.resume(throwing: OcrError.vision(error.localizedDescription)) }
            }
        }
    }

    /// Grouping lives in `ChatBubbleLayout` so broadcast frames and static
    /// screenshots share one algorithm. This forwarding keeps existing callers
    /// and tests unchanged.
    static func groupIntoBubbles(_ lines: [OcrLine], appName: String? = nil) -> [OcrBubble] {
        ChatBubbleLayout.groupIntoBubbles(lines)
    }

    /// Full pipeline for one screenshot: OCR, group, and emit a snapshot.
    ///
    /// `expectedTitle` is matched against the topmost line: many chat apps put
    /// the conversation name in the navigation bar, and carrying it through
    /// lets the knowledge base match a contact.
    static func snapshot(
        from image: UIImage,
        hintTitle: String?,
        languages: [String] = ["zh-Hans", "en-US"]
    ) async throws -> ChatSnapshot {
        let lines = try await recognize(image, languages: languages)
        guard !lines.isEmpty else {
            return ChatSnapshot(title: hintTitle, messages: [],
                                note: "截图里没识别到文字")
        }
        var bubbles = groupIntoBubbles(lines)

        // The top bar holds the conversation title, not a message. Prefer the
        // centred navigation-bar line; fall back to a short first bubble that
        // sits well above the rest (screenshots cropped below the nav bar).
        var title = hintTitle
        if title == nil, let barTitle = ChatBubbleLayout.navigationTitle(in: lines) {
            title = KbStore.displayName(barTitle)
        }
        if title == nil, let first = bubbles.first, bubbles.count > 1 {
            let second = bubbles[1]
            let isShort = !first.text.contains("\n") && first.text.count <= 24
            let gap = first.box.minY - second.box.maxY
            if isShort && gap > first.box.height * 1.5 {
                title = KbStore.displayName(first.text)
                bubbles.removeFirst()
            }
        }

        let messages = bubbles.map { Msg(side: $0.side, text: $0.text) }
        let note = "来自截图 OCR：左右分边是猜的，可能把你说的话认成对方说的"
        return ChatSnapshot(title: title, messages: messages, note: note)
    }

    enum OcrError: LocalizedError {
        case badImage
        case vision(String)

        var errorDescription: String? {
            switch self {
            case .badImage: return "这张图读不出来，换一张试试"
            case .vision(let m): return "识别失败：\(m)"
            }
        }
    }
}
