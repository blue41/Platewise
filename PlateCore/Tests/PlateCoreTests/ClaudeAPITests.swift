import XCTest
@testable import PlateCore

final class ClaudeAPITests: XCTestCase {
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])

    private static let goodAnswer = """
    {"is_food": true, "dish_name": "Toast", "summary": "Buttered toast.", "confidence": "medium", "portion_notes": "One slice.",
     "items": [{"name": "bread", "grams": 40, "visibility": "visible", "confidence": "high", "note": "",
                "per_100g": {"kcal": 265, "protein_g": 9, "carbs_g": 49, "fat_g": 3.2, "fiber_g": 2.7, "sugar_g": 5, "sodium_mg": 490}}]}
    """

    private func messageJSON(stopReason: String = "end_turn", blocks: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "id": "msg_1", "type": "message", "role": "assistant", "model": "claude-opus-5-5",
            "content": blocks, "stop_reason": stopReason,
            "usage": ["input_tokens": 10, "output_tokens": 10],
        ])
    }

    // MARK: Request

    func testRequestBodyShape() throws {
        let body = ClaudeAPI.requestBody(model: .default, imageJPEG: jpeg, geometry: nil, note: "fried in butter", useFallbacks: true)
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["max_tokens"] as? Int, 16_000)
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        for removed in ["temperature", "top_p", "top_k", "thinking", "tool_choice", "output_format"] {
            XCTAssertNil(body[removed], "\(removed) must not be sent")
        }

        let config = try XCTUnwrap(body["output_config"] as? [String: Any])
        XCTAssertEqual(config["effort"] as? String, "medium")
        let format = try XCTUnwrap(config["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertNotNil(format["schema"] as? [String: Any])

        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"] as? String, "user")
        let content = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
        XCTAssertEqual(content.map { $0["type"] as? String }, ["image", "text"], "image comes before the text")
        let source = try XCTUnwrap(content[0]["source"] as? [String: Any])
        XCTAssertEqual(source["type"] as? String, "base64")
        XCTAssertEqual(source["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(source["data"] as? String, jpeg.base64EncodedString())
        let text = try XCTUnwrap(content[1]["text"] as? String)
        XCTAssertTrue(text.contains("fried in butter"))
        XCTAssertTrue(text.contains("No depth measurements"))
    }

    func testFallbacksOnlyForModelsThatSupportThem() {
        let haiku = ClaudeModel.named("claude-haiku-5-5")
        XCTAssertNil(ClaudeAPI.requestBody(model: haiku, imageJPEG: jpeg, geometry: nil, note: nil, useFallbacks: true)["fallbacks"])
        XCTAssertNil(ClaudeAPI.requestBody(model: .default, imageJPEG: jpeg, geometry: nil, note: nil, useFallbacks: false)["fallbacks"])
    }

    func testHeaders() throws {
        let withFallback = try ClaudeAPI.urlRequest(apiKey: "test-key", body: ["fallbacks": "default"])
        XCTAssertEqual(withFallback.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(withFallback.httpMethod, "POST")
        XCTAssertEqual(withFallback.value(forHTTPHeaderField: "x-api-key"), "test-key")
        XCTAssertEqual(withFallback.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertEqual(withFallback.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(withFallback.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")

        let plain = try ClaudeAPI.urlRequest(apiKey: "test-key", body: ["model": "x"])
        XCTAssertNil(plain.value(forHTTPHeaderField: "anthropic-beta"))
    }

    func testDepthMeasurementsReachThePrompt() {
        let geometry = PortionGeometry(
            cameraDistanceCm: 41.5, tiltDegrees: 12, sceneWidthCm: 46, sceneHeightCm: 34.5,
            raisedAreaCm2: 410, maxHeightCm: 5.2, raisedVolumeMl: 640,
            heightGridCm: [[0, 0.5, -1], [2, 5.2, 0]], depthCoverage: 0.97
        )
        let text = Prompts.userText(geometry: geometry, note: nil)
        XCTAssertTrue(text.contains("41.5 cm from the table"))
        XCTAssertTrue(text.contains("46 cm across and 34.5 cm top to bottom"))
        XCTAssertTrue(text.contains("640 mL"))
        XCTAssertTrue(text.contains("2-row by 3-column grid"))
        XCTAssertTrue(text.contains("  0 0.5 ?\n  2 5.2 0"))
        XCTAssertFalse(text.contains("No depth measurements"))
    }

    // MARK: Response

    func testParsesAnswerAfterThinkingAndFallbackBlocks() throws {
        let data = messageJSON(blocks: [
            ["type": "thinking", "thinking": "", "signature": "abc"],
            ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-4-8"]],
            ["type": "text", "text": Self.goodAnswer],
        ])
        let meal = try ClaudeAPI.parseResponse(status: 200, data: data)
        XCTAssertEqual(meal.dishName, "Toast")
        XCTAssertEqual(meal.totals.kcal, 106, accuracy: 0.001)
    }

    func testRefusalAndTruncationAreReportedBeforeReadingContent() {
        let refusal = try! JSONSerialization.data(withJSONObject: [
            "content": [], "stop_reason": "refusal", "stop_details": ["type": "refusal", "category": "bio"],
        ] as [String: Any])
        XCTAssertThrowsError(try ClaudeAPI.parseResponse(status: 200, data: refusal)) {
            XCTAssertEqual($0 as? ClaudeError, .refused("bio"))
        }
        let cut = messageJSON(stopReason: "max_tokens", blocks: [["type": "text", "text": "{\"is_food\": tr"]])
        XCTAssertThrowsError(try ClaudeAPI.parseResponse(status: 200, data: cut)) {
            XCTAssertEqual($0 as? ClaudeError, .truncated)
        }
    }

    func testErrorEnvelope() {
        let data = Data("""
        {"type": "error", "error": {"type": "authentication_error", "message": "invalid x-api-key"}, "request_id": "req_123"}
        """.utf8)
        XCTAssertThrowsError(try ClaudeAPI.parseResponse(status: 401, data: data)) {
            XCTAssertEqual($0 as? ClaudeError, .api(status: 401, type: "authentication_error", message: "invalid x-api-key", requestID: "req_123"))
            XCTAssertEqual(($0 as? ClaudeError)?.errorDescription, "Claude rejected the API key. Check it in Settings.")
        }
        XCTAssertThrowsError(try ClaudeAPI.parseResponse(status: 502, data: Data("<html>".utf8))) {
            guard case ClaudeError.api(502, "http_error", _, _) = $0 else { return XCTFail("\($0)") }
        }
    }

    // MARK: Client

    private final class ScriptedTransport: HTTPTransport {
        var replies: [(Int, Data, [String: String])]
        var requests: [URLRequest] = []
        init(_ replies: [(Int, Data, [String: String])]) { self.replies = replies }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let (status, data, headers) = replies.removeFirst()
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
    }

    private func error(_ type: String, _ message: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["type": "error", "error": ["type": type, "message": message]])
    }

    private func bodyOf(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
    }

    func testMissingKeyNeverHitsTheNetwork() async {
        let transport = ScriptedTransport([])
        let client = ClaudeNutritionClient(apiKey: "  ", model: .default, transport: transport)
        do {
            _ = try await client.analyze(imageJPEG: jpeg, geometry: nil, note: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ClaudeError, .missingAPIKey)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testRetriesOverloadThenSucceeds() async throws {
        let transport = ScriptedTransport([
            (529, error("overloaded_error", "Overloaded"), [:]),
            (200, messageJSON(blocks: [["type": "text", "text": Self.goodAnswer]]), [:]),
        ])
        var slept: [TimeInterval] = []
        var client = ClaudeNutritionClient(apiKey: "test-key", model: .default, transport: transport)
        client.sleep = { slept.append($0) }
        let meal = try await client.analyze(imageJPEG: jpeg, geometry: nil, note: nil)
        XCTAssertEqual(meal.dishName, "Toast")
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(slept.count, 1)
    }

    func testDropsFallbackBetaWhenOrganisationDoesNotHaveIt() async throws {
        let transport = ScriptedTransport([
            (400, error("invalid_request_error", "Unexpected value(s) `server-side-fallback-2026-07-01` for the `anthropic-beta` header."), [:]),
            (200, messageJSON(blocks: [["type": "text", "text": Self.goodAnswer]]), [:]),
        ])
        let client = ClaudeNutritionClient(apiKey: "test-key", model: .default, transport: transport)
        _ = try await client.analyze(imageJPEG: jpeg, geometry: nil, note: nil)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertNotNil(bodyOf(transport.requests[0])["fallbacks"])
        XCTAssertNil(bodyOf(transport.requests[1])["fallbacks"])
        XCTAssertNil(transport.requests[1].value(forHTTPHeaderField: "anthropic-beta"))
    }

    func testDoesNotRetryBadKeyOrOtherBadRequests() async {
        for (status, body) in [(401, error("authentication_error", "invalid x-api-key")), (400, error("invalid_request_error", "messages: bad image"))] {
            let transport = ScriptedTransport([(status, body, [:])])
            let client = ClaudeNutritionClient(apiKey: "test-key", model: .default, transport: transport)
            do {
                _ = try await client.analyze(imageJPEG: jpeg, geometry: nil, note: nil)
                XCTFail("expected an error")
            } catch {
                guard case ClaudeError.api(status, _, _, _) = error else { return XCTFail("\(error)") }
            }
            XCTAssertEqual(transport.requests.count, 1)
        }
    }

    func testGivesUpAfterThreeAttempts() async {
        let overloaded = error("overloaded_error", "Overloaded")
        let transport = ScriptedTransport([(529, overloaded, [:]), (529, overloaded, [:]), (529, overloaded, [:])])
        var client = ClaudeNutritionClient(apiKey: "test-key", model: .default, transport: transport)
        client.sleep = { _ in }
        do {
            _ = try await client.analyze(imageJPEG: jpeg, geometry: nil, note: nil)
            XCTFail("expected an error")
        } catch {
            guard case ClaudeError.api(529, _, _, _) = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(transport.requests.count, 3)
    }
}
