import XCTest
@testable import PlateCore

final class FoodCheckTests: XCTestCase {
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])

    private func answer(assessment: String?) -> String {
        """
        {"is_food": true, "dish_name": "Glazed doughnut", "summary": "One glazed ring doughnut.", "confidence": "high",
         "portion_notes": "A standard ring doughnut.",
         "items": [{"name": "glazed doughnut", "grams": 60, "drink_kind": "none", "visibility": "visible", "confidence": "high", "note": "",
                    "per_100g": {"kcal": 420, "protein_g": 5, "carbs_g": 50, "fat_g": 22, "fiber_g": 1, "sugar_g": 22, "sodium_mg": 330, "alcohol_g": 0}}]
         \(assessment.map { ", \"assessment\": \($0)" } ?? "")}
        """
    }

    // MARK: Parsing

    func testCheckAnswerCarriesTheVerdict() throws {
        let text = answer(assessment: """
        {"rating": "less_healthy", "headline": "  Mostly sugar and fat with little else.  ",
         "positives": [],
         "concerns": ["About 13 g of sugar", "  ", "13 g of fat, part of it saturated"],
         "suggestions": ["Have half and save the rest", "Pair it with fruit instead of a sweet drink", "A plain bagel would be more filling", "four", "five"]}
        """)
        let result = try AnalysisPayload.decode(modelText: text)
        let verdict = try XCTUnwrap(result.assessment)

        XCTAssertEqual(verdict.rating, .lessHealthy)
        XCTAssertEqual(verdict.headline, "Mostly sugar and fat with little else.")
        XCTAssertTrue(verdict.positives.isEmpty)
        XCTAssertEqual(verdict.concerns, ["About 13 g of sugar", "13 g of fat, part of it saturated"], "blank points are dropped")
        XCTAssertEqual(verdict.suggestions.count, HealthAssessment.maxPoints, "long lists are cut to the first few")
        XCTAssertEqual(result.totals.kcal, 252, accuracy: 1e-9, "the nutrition facts are the same breakdown as when logging")
    }

    func testLoggingAnswerHasNoVerdict() throws {
        XCTAssertNil(try AnalysisPayload.decode(modelText: answer(assessment: nil)).assessment)
    }

    func testUnknownRatingReadsAsTheMiddleOne() throws {
        let text = answer(assessment: """
        {"rating": "superfood", "headline": "", "positives": [], "concerns": [], "suggestions": []}
        """)
        XCTAssertEqual(try AnalysisPayload.decode(modelText: text).assessment?.rating, .moderate)
        for rating in HealthRating.allCases {
            XCTAssertEqual(HealthRating(payloadName: rating.payloadName), rating)
        }
    }

    func testSomethingThatIsNotFoodGetsNoVerdict() throws {
        let text = """
        {"is_food": false, "dish_name": "", "summary": "A set of keys.", "confidence": "high", "portion_notes": "", "items": [],
         "assessment": {"rating": "healthy", "headline": "n/a", "positives": [], "concerns": [], "suggestions": []}}
        """
        XCTAssertNil(try AnalysisPayload.decode(modelText: text).assessment)
    }

    // MARK: Request

    /// Every object closed with every key required, and none of the keywords structured outputs reject.
    private func checkSchema(_ node: [String: Any], path: String) {
        if node["type"] as? String == "object" {
            XCTAssertEqual(node["additionalProperties"] as? Bool, false, path)
            let properties = node["properties"] as? [String: Any] ?? [:]
            XCTAssertEqual(Set(node["required"] as? [String] ?? []), Set(properties.keys), path)
            for (key, value) in properties {
                if let child = value as? [String: Any] { checkSchema(child, path: path + "." + key) }
            }
        }
        if let items = node["items"] as? [String: Any] { checkSchema(items, path: path + "[]") }
        for banned in ["minimum", "maximum", "multipleOf", "minLength", "maxLength", "minItems", "maxItems"] {
            XCTAssertNil(node[banned], "\(path) uses \(banned)")
        }
    }

    func testCheckSchemaAddsOnlyTheAssessment() throws {
        let log = AnalysisPayload.jsonSchema(for: .log)
        let check = AnalysisPayload.jsonSchema(for: .check)
        checkSchema(log, path: "log")
        checkSchema(check, path: "check")

        let logKeys = Set((log["properties"] as? [String: Any] ?? [:]).keys)
        let checkProperties = try XCTUnwrap(check["properties"] as? [String: Any])
        XCTAssertEqual(Set(checkProperties.keys), logKeys.union(["assessment"]))
        XCTAssertFalse(logKeys.contains("assessment"))

        let assessment = try XCTUnwrap(checkProperties["assessment"] as? [String: Any])
        let ratings = try XCTUnwrap(((assessment["properties"] as? [String: Any])?["rating"] as? [String: Any])?["enum"] as? [String])
        XCTAssertEqual(Set(ratings), ["healthy", "moderate", "less_healthy"])
    }

    func testLoggingRequestIsUnchangedByCheckMode() throws {
        let implicit = ClaudeAPI.requestBody(model: .default, imageJPEG: jpeg, geometry: nil, note: "with butter", useFallbacks: true)
        let explicit = ClaudeAPI.requestBody(model: .default, imageJPEG: jpeg, geometry: nil, note: "with butter", useFallbacks: true, purpose: .log)
        XCTAssertEqual(try JSONSerialization.data(withJSONObject: implicit, options: .sortedKeys),
                       try JSONSerialization.data(withJSONObject: explicit, options: .sortedKeys))
        XCTAssertEqual(implicit["system"] as? String, Prompts.system)
        XCTAssertFalse(Prompts.system.contains("assessment"))
        XCTAssertEqual(AnalysisPayload.jsonSchema as NSDictionary, AnalysisPayload.jsonSchema(for: .log) as NSDictionary)
        XCTAssertFalse(Prompts.userText(geometry: nil, note: nil).contains("deciding"))
    }

    func testCheckRequestAsksForTheVerdict() throws {
        let body = ClaudeAPI.requestBody(model: .default, imageJPEG: jpeg, geometry: nil, note: "it's the large size", useFallbacks: false, purpose: .check)
        let system = try XCTUnwrap(body["system"] as? String)
        XCTAssertTrue(system.hasPrefix(Prompts.system), "the check prompt is the logging prompt plus one paragraph")
        XCTAssertTrue(system.contains("fill in assessment"))
        XCTAssertTrue(system.contains("don't give medical advice"))

        let format = try XCTUnwrap((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertTrue((schema["required"] as? [String] ?? []).contains("assessment"))

        let content = try XCTUnwrap((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.last?["text"] as? String)
        XCTAssertTrue(text.contains("deciding whether to have this"))
        XCTAssertTrue(text.contains("it's the large size"))
    }

    func testNothingAboutTheDayIsInTheCheckRequest() throws {
        // The budget and what was eaten today stay on the phone: the request takes no such input.
        let body = ClaudeAPI.requestBody(model: .default, imageJPEG: jpeg, geometry: nil, note: nil, useFallbacks: false, purpose: .check)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: body["messages"] as Any), as: UTF8.self)
        for word in ["goal", "budget", "kcal left", "today"] {
            XCTAssertFalse(text.lowercased().contains(word), word)
        }
    }

    // MARK: Against the day

    func testDayFit() {
        let fits = DayFit(kcal: 600, budgetKcal: 2000, loggedKcal: 900)
        XCTAssertEqual(fits.leftBeforeKcal, 1100)
        XCTAssertEqual(fits.leftAfterKcal, 500)
        XCTAssertTrue(fits.fits)
        XCTAssertEqual(fits.shareOfBudget, 0.3, accuracy: 1e-9)

        let over = DayFit(kcal: 600, budgetKcal: 2000, loggedKcal: 1700)
        XCTAssertFalse(over.fits)
        XCTAssertEqual(over.leftAfterKcal, -300)

        XCTAssertEqual(DayFit(kcal: 600, budgetKcal: 0, loggedKcal: 0).shareOfBudget, 0)
        XCTAssertTrue(DayFit(kcal: 500, budgetKcal: 2000, loggedKcal: 1500).fits, "exactly on the goal still fits")
    }

    func testVerdictSurvivesStorageAndOldAnalysesHaveNone() throws {
        var analysis = MealAnalysis(dishName: "Toast", summary: "", confidence: .high, portionNotes: "", items: [])
        let plain = try JSONEncoder().encode(analysis)
        XCTAssertNil(try JSONDecoder().decode(MealAnalysis.self, from: plain).assessment)

        analysis.assessment = HealthAssessment(rating: .healthy, headline: "Good.", positives: ["Fibre"], concerns: [], suggestions: ["Add an egg"])
        XCTAssertEqual(try JSONDecoder().decode(MealAnalysis.self, from: try JSONEncoder().encode(analysis)), analysis)
    }
}
