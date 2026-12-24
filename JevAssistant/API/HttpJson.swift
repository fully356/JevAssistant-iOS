import Foundation

/// Which of the three API routes a failure came from. Used to build error text
/// the user can act on ("判断接口 HTTP 401：…" vs "回复接口 …").
enum Route: String {
    case judge = "判断接口"
    case reply = "回复接口"
    case vision = "视觉接口"
}

/// Carries the route, the HTTP status (nil = transport failure) and the first
/// 120 chars of the response body so the settings page can show the real reason.
struct ApiException: LocalizedError {
    let route: Route
    let status: Int?
    let snippet: String

    var errorDescription: String? {
        if let status {
            return "\(route.rawValue) HTTP \(status)：\(String(snippet.prefix(120)))"
        }
        return "\(route.rawValue) 请求失败：\(String(snippet.prefix(120)))"
    }
}

/// Shared POST-JSON helper: UTF-8 body, exponential backoff on 429/529, no retry
/// on other 4xx, and every failure normalized to `ApiException`.
///
/// Keys are passed in per call and never logged — not even their length.
enum HttpJson {

    private static let maxAttempts = 3

    /// Hard ceiling for one request including all backoff retries. Three 30s
    /// attempts plus 1s + 2s sleep could otherwise stall the UI for 93s.
    static let defaultBudget: TimeInterval = 38
    static let perAttemptTimeout: TimeInterval = 30

    static func post(
        url: String,
        key: String,
        body: [String: Any],
        route: Route,
        extraHeaders: [String: String] = [:],
        totalBudget: TimeInterval = defaultBudget
    ) async throws -> [String: Any] {
        guard let endpoint = URL(string: url), !url.isEmpty else {
            throw ApiException(route: route, status: nil, snippet: "地址为空或不是合法 URL")
        }

        let payload: Data
        do {
            payload = try JSONSerialization.data(withJSONObject: body)
        } catch {
            throw ApiException(route: route, status: nil, snippet: "请求体无法序列化：\(error.localizedDescription)")
        }

        let started = Date()
        var last: ApiException?
        for attempt in 0..<maxAttempts {
            let elapsed = Date().timeIntervalSince(started)
            guard elapsed < totalBudget else { break }
            let remaining = totalBudget - elapsed

            do {
                var req = URLRequest(url: endpoint)
                req.httpMethod = "POST"
                req.timeoutInterval = min(perAttemptTimeout, remaining)
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
                req.httpBody = payload

                let (data, response) = try await URLSession.shared.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let text = String(data: data, encoding: .utf8) ?? ""

                // Branch on the status code FIRST: a body that fails to parse
                // must never be able to disguise which status produced it.
                if code == 429 || code == 529 {
                    last = ApiException(route: route, status: code, snippet: "服务繁忙，已重试")
                    if retryAllowed(attempt: attempt, elapsed: Date().timeIntervalSince(started),
                                    budget: totalBudget) {
                        try? await sleepBeforeRetry(attempt: attempt)
                        continue
                    }
                    break
                }

                if !(200...299).contains(code) {
                    let e = ApiException(route: route, status: code,
                                         snippet: text.isEmpty ? "（响应体为空）" : text)
                    if (400...499).contains(code) { throw e }   // client error: no retry
                    last = e
                    if retryAllowed(attempt: attempt, elapsed: Date().timeIntervalSince(started),
                                    budget: totalBudget) {
                        try? await sleepBeforeRetry(attempt: attempt)
                        continue
                    }
                    break
                }

                guard !text.isEmpty else {
                    throw ApiException(route: route, status: code, snippet: "响应体为空")
                }
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw ApiException(route: route, status: code,
                                       snippet: "响应不是 JSON 对象：\(String(text.prefix(120)))")
                }
                return obj

            } catch let e as ApiException {
                throw e
            } catch {
                last = ApiException(route: route, status: nil, snippet: describe(error))
                if retryAllowed(attempt: attempt, elapsed: Date().timeIntervalSince(started),
                                budget: totalBudget) {
                    try? await sleepBeforeRetry(attempt: attempt)
                    continue
                }
                break
            }
        }
        throw last ?? ApiException(route: route, status: nil, snippet: "请求超时或超出总时间预算")
    }

    /// Backoff delay for attempt 0 / 1 is 1s / 2s.
    static func backoffSeconds(attempt: Int) -> TimeInterval {
        pow(2.0, Double(attempt + 1)) * 0.5
    }

    /// Pure budget check so the retry ceiling is unit-testable without network.
    static func retryAllowed(attempt: Int, elapsed: TimeInterval, budget: TimeInterval) -> Bool {
        guard attempt < maxAttempts - 1 else { return false }
        return elapsed + backoffSeconds(attempt: attempt) < budget
    }

    private static func sleepBeforeRetry(attempt: Int) async throws {
        try await Task.sleep(nanoseconds: UInt64(backoffSeconds(attempt: attempt) * 1_000_000_000))
    }

    /// OpenRouter wants attribution headers; other hosts ignore unknown ones.
    static func headersFor(_ url: String) -> [String: String] {
        url.lowercased().contains("openrouter.ai")
            ? ["HTTP-Referer": "https://jev-assistant.local", "X-Title": "Jev Assistant"]
            : [:]
    }

    /// Human-readable transport failures. No key material ever appears here.
    private static func describe(_ e: Error) -> String {
        let ns = e as NSError
        switch ns.code {
        case NSURLErrorTimedOut: return "网络超时，请检查连接"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "域名解析失败，地址填错或无网络"
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            return "无法连接该地址"
        case NSURLErrorNotConnectedToInternet: return "当前无网络连接"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted:
            return "HTTPS 证书校验失败"
        default: return ns.localizedDescription
        }
    }
}
