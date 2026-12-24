import Foundation

/// The vision route: an OpenAI-compatible `/chat/completions` endpoint that
/// accepts `image_url` content parts.
///
/// The app's default OCR is Apple's on-device Vision framework (free, offline,
/// no key). This route exists for the cases Vision handles poorly — screenshots
/// where bubble grouping is ambiguous — and can read a whole dialog in one shot.
///
/// Wire-format notes that cost real debugging time on the Android build and
/// apply here too:
/// - JPEG, not PNG: a screenshot as PNG base64 is several times larger.
/// - The image part goes BEFORE the text part — DashScope's compatible-mode
///   rejects the other order.
struct VisionClient {

    let config: VisionConfig

    /// Send a screenshot and get the transcribed dialog back as plain text.
    func extractDialog(imageBase64Jpeg: String) async throws -> String {
        try await ask(imageBase64Jpeg: imageBase64Jpeg, prompt:
            "你是聊天截图转写助手。把图中聊天气泡按从上到下的顺序转写成文本，" +
            "每行一条，格式 `我：正文` 或 `对方：正文`。只输出转写结果，不要解释。")
    }

    /// Generic single-question call against the image (used by the settings test).
    func ask(imageBase64Jpeg: String, prompt: String) async throws -> String {
        let url = config.endpoint
        let content: [[String: Any]] = [
            ["type": "image_url",
             "image_url": ["url": "data:image/jpeg;base64,\(imageBase64Jpeg)"]],
            ["type": "text", "text": prompt],
        ]
        let body: [String: Any] = [
            "model": config.model,
            "messages": [["role": "user", "content": content]],
            "temperature": 0.0,
        ]
        let resp = try await HttpJson.post(url: url, key: config.key, body: body,
                                           route: .vision, extraHeaders: HttpJson.headersFor(url))
        let choices = resp["choices"] as? [[String: Any]]
        return (choices?.first?["message"] as? [String: Any])?["content"] as? String ?? ""
    }

    /// DeepSeek's official API has no vision model; `image_url` is rejected.
    static func supportsVision(_ baseUrl: String) -> Bool {
        !baseUrl.lowercased().contains("api.deepseek.com")
    }
}
