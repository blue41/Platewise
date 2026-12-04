import Foundation

/// A Claude model the user can pick in Settings.
struct ClaudeModel: Identifiable, Equatable {
    let id: String
    let name: String
    let blurb: String
    /// Whether the API can re-run a declined request on another model for us.
    let supportsServerFallback: Bool

    static let all: [ClaudeModel] = [
        ClaudeModel(id: "claude-opus-5-5", name: "Claude Opus 5.5", blurb: "Best balance of accuracy and cost", supportsServerFallback: true),
        ClaudeModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", blurb: "Faster and about half the price", supportsServerFallback: true),
        ClaudeModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", blurb: "Fastest and cheapest", supportsServerFallback: false),
        ClaudeModel(id: "claude-fable-5-2", name: "Claude Fable 5.2", blurb: "Most capable, slowest and priciest", supportsServerFallback: true),
    ]
    static let `default` = all[0]

    static func named(_ id: String) -> ClaudeModel {
        all.first { $0.id == id } ?? .default
    }
}

enum ClaudeError: Error, Equatable {
    case missingAPIKey
    case api(status: Int, type: String, message: String, requestID: String?)
    case refused(String?)
    case truncated
    case malformedResponse(String)
    case network(String)
}

extension ClaudeError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Add your Claude API key in Settings to analyse photos."
        case let .api(status, type, message, _):
            switch status {
            case 401: return "Claude rejected the API key. Check it in Settings."
            case 402: return "There is a billing problem on the Claude account for this key."
            case 403: return "This API key is not allowed to do that. \(message)"
            case 404: return "The selected model is not available to this API key. Pick another one in Settings."
            case 413: return "The photo was too large to send."
            case 429: return "Claude is rate limiting this key. Wait a moment and try again."
            case 500...: return "Claude is having trouble right now (\(type)). Try again in a moment."
            default: return message
            }
        case .refused:
            return "Claude declined to analyse this photo."
        case .truncated:
            return "The analysis was cut off before it finished. Try again."
        case let .malformedResponse(detail):
            return "Could not read Claude's answer. \(detail)"
        case let .network(detail):
            return "Could not reach Claude. \(detail)"
        }
    }
}

/// Builds requests for, and reads responses from, the Messages API.
/// There is no official Swift SDK, so this talks to the REST endpoint directly.
enum ClaudeAPI {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let maxTokens = 16_000
    /// Photos are downscaled to this before upload. Food does not need the
    /// 2576 px the newest models accept, and a smaller image costs fewer tokens.
    static let maxImageLongEdge = 1568

    static func requestBody(
        model: ClaudeModel,
        imageJPEG: Data,
        geometry: PortionGeometry?,
        note: String?,
        useFallbacks: Bool,
        purpose: AnalysisPurpose = .log
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model.id,
            "max_tokens": maxTokens,
            "system": Prompts.system(for: purpose),
            "output_config": [
                // Effort is the only depth control on current models; set it
                // explicitly because the default differs between them.
                "effort": "medium",
                "format": [
                    "type": "json_schema",
                    "schema": AnalysisPayload.jsonSchema(for: purpose),
                ],
            ],
            "messages": [
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": "image/jpeg",
                                "data": imageJPEG.base64EncodedString(),
                            ],
                        ],
                        [
                            "type": "text",
                            "text": Prompts.userText(geometry: geometry, note: note, purpose: purpose),
                        ],
                    ],
                ],
            ],
        ]
        if useFallbacks, model.supportsServerFallback {
            // If a safety classifier declines the photo, let the API retry it on
            // its recommended fallback model inside the same call.
            body["fallbacks"] = "default"
        }
        return body
    }

    static func urlRequest(apiKey: String, body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        if body["fallbacks"] != nil {
            request.setValue(fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    private struct MessageResponse: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        struct StopDetails: Decodable {
            let category: String?
        }
        let content: [Block]
        let stopReason: String?
        let stopDetails: StopDetails?

        enum CodingKeys: String, CodingKey {
            case content
            case stopReason = "stop_reason"
            case stopDetails = "stop_details"
        }
    }

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable {
            let type: String
            let message: String
        }
        let error: Detail
        let requestID: String?

        enum CodingKeys: String, CodingKey {
            case error
            case requestID = "request_id"
        }
    }

    static func parseResponse(status: Int, data: Data, requestID: String? = nil) throws -> MealAnalysis {
        try AnalysisPayload.decode(modelText: responseText(status: status, data: data, requestID: requestID))
    }

    /// The answer text of a response, after checking for an error, a refusal or a cut-off answer.
    static func responseText(status: Int, data: Data, requestID: String? = nil) throws -> String {
        guard status == 200 else {
            if let envelope = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
                throw ClaudeError.api(
                    status: status,
                    type: envelope.error.type,
                    message: envelope.error.message,
                    requestID: envelope.requestID ?? requestID
                )
            }
            throw ClaudeError.api(status: status, type: "http_error", message: "HTTP \(status)", requestID: requestID)
        }
        guard let message = try? JSONDecoder().decode(MessageResponse.self, from: data) else {
            throw ClaudeError.malformedResponse("The response was not a message.")
        }
        // A refusal or a cut-off answer does not follow the schema, so check the
        // stop reason before touching the content.
        switch message.stopReason {
        case "refusal": throw ClaudeError.refused(message.stopDetails?.category)
        case "max_tokens": throw ClaudeError.truncated
        default: break
        }
        // Thinking and fallback blocks can come first; the answer is the last text block.
        guard let text = message.content.last(where: { $0.type == "text" })?.text else {
            throw ClaudeError.malformedResponse("The response had no text.")
        }
        return text
    }
}

protocol HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

struct ClaudeNutritionClient {
    var apiKey: String
    var model: ClaudeModel
    var transport: HTTPTransport = URLSessionTransport()
    /// Injected so tests do not wait on real backoff.
    var sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

    func analyze(imageJPEG: Data, geometry: PortionGeometry?, note: String?, purpose: AnalysisPurpose = .log) async throws -> MealAnalysis {
        let text = try await send(allowFallbacks: true) { useFallbacks in
            ClaudeAPI.requestBody(model: model, imageJPEG: imageJPEG, geometry: geometry, note: note, useFallbacks: useFallbacks, purpose: purpose)
        }
        return try AnalysisPayload.decode(modelText: text)
    }

    /// Works out which recognised menu lines are dishes. Sends the text only.
    func readMenu(lines: [String]) async throws -> [MenuDish] {
        let text = try await send(allowFallbacks: false) { _ in MenuReading.requestBody(model: model, lines: lines) }
        return try MenuReading.decode(modelText: text, lines: lines)
    }

    /// Sends a request with the shared retry rules and returns the answer text.
    private func send(allowFallbacks: Bool, body makeBody: (Bool) -> [String: Any]) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ClaudeError.missingAPIKey }

        var useFallbacks = allowFallbacks && model.supportsServerFallback
        var retriesLeft = 2
        while true {
            let body = makeBody(useFallbacks)
            let request = try ClaudeAPI.urlRequest(apiKey: key, body: body)
            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await transport.send(request)
            } catch let error as URLError {
                throw ClaudeError.network(error.localizedDescription)
            }
            do {
                return try ClaudeAPI.responseText(
                    status: response.statusCode,
                    data: data,
                    requestID: response.value(forHTTPHeaderField: "request-id")
                )
            } catch let ClaudeError.api(status, _, message, _) where status == 400 && useFallbacks && Self.isAboutFallbacks(message) {
                // The fallback beta is not enabled for every organisation. The
                // analysis works without it, so drop it and send again.
                useFallbacks = false
            } catch let error as ClaudeError {
                guard case let .api(status, _, _, _) = error,
                      status == 429 || status >= 500,
                      response.value(forHTTPHeaderField: "x-should-retry") != "false",
                      retriesLeft > 0 else { throw error }
                retriesLeft -= 1
                let retryAfter = response.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init)
                await sleep(min(retryAfter ?? (retriesLeft == 1 ? 1.5 : 4), 10))
            }
        }
    }

    private static func isAboutFallbacks(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("anthropic-beta") || lowered.contains("fallback")
    }
}
