import XCTest
@testable import PlateCore

final class NutritionTests: XCTestCase {
    func testIngredientScalesPer100gByWeight() {
        let rice = Ingredient(name: "rice", grams: 150, per100g: Nutrients(kcal: 130, proteinG: 2.7, carbsG: 28, fatG: 0.3))
        XCTAssertEqual(rice.nutrients.kcal, 195, accuracy: 0.001)
        XCTAssertEqual(rice.nutrients.carbsG, 42, accuracy: 0.001)
    }

    func testTotalsAreSummedFromIngredients() {
        var meal = MealAnalysis(
            dishName: "Bowl", summary: "", confidence: .medium, portionNotes: "",
            items: [
                Ingredient(name: "rice", grams: 200, per100g: Nutrients(kcal: 130, proteinG: 2.7)),
                Ingredient(name: "oil", grams: 10, per100g: Nutrients(kcal: 884, fatG: 100), visibility: .inferred),
            ]
        )
        XCTAssertEqual(meal.totals.kcal, 260 + 88.4, accuracy: 0.001)
        XCTAssertEqual(meal.totals.fatG, 10, accuracy: 0.001)
        XCTAssertEqual(meal.totalGrams, 210)

        // Editing a portion changes the totals.
        meal.items[0].grams = 100
        XCTAssertEqual(meal.totals.kcal, 130 + 88.4, accuracy: 0.001)
    }

    func testPayloadDecodesAndSanitises() throws {
        let text = """
        Here you go:
        ```json
        {"is_food": true, "dish_name": " Salmon bowl ", "summary": "Salmon on rice.", "confidence": "high",
         "portion_notes": "Plate is about 26 cm.",
         "items": [
           {"name": "grilled salmon", "grams": 140, "visibility": "visible", "confidence": "medium", "note": "",
            "per_100g": {"kcal": 206, "protein_g": 22, "carbs_g": 0, "fat_g": 13, "fiber_g": 0, "sugar_g": 0, "sodium_mg": 60}},
           {"name": "olive oil", "grams": 8, "visibility": "inferred", "confidence": "low", "note": "for grilling",
            "per_100g": {"kcal": 4000, "protein_g": -3, "carbs_g": 0, "fat_g": 100, "fiber_g": 0, "sugar_g": 0, "sodium_mg": 0}},
           {"name": "  ", "grams": 50, "visibility": "visible", "confidence": "high", "note": "",
            "per_100g": {"kcal": 1, "protein_g": 0, "carbs_g": 0, "fat_g": 0, "fiber_g": 0, "sugar_g": 0, "sodium_mg": 0}},
           {"name": "garnish", "grams": 0, "visibility": "sideways", "confidence": "certain", "note": "",
            "per_100g": {"kcal": 1, "protein_g": 0, "carbs_g": 0, "fat_g": 0, "fiber_g": 0, "sugar_g": 0, "sodium_mg": 0}}
         ]}
        ```
        """
        let meal = try AnalysisPayload.decode(modelText: text)
        XCTAssertEqual(meal.dishName, "Salmon bowl")
        XCTAssertEqual(meal.confidence, .high)
        XCTAssertEqual(meal.items.map(\.name), ["grilled salmon", "olive oil"], "blank names and zero weights are dropped")
        XCTAssertEqual(meal.items[1].visibility, .inferred)
        XCTAssertEqual(meal.items[1].per100g.kcal, 900, "impossible energy density is clamped")
        XCTAssertEqual(meal.items[1].per100g.proteinG, 0, "negative values are clamped")
        XCTAssertEqual(meal.items[1].note, "for grilling")
    }

    func testNotFoodReturnsNoItems() throws {
        let text = """
        {"is_food": false, "dish_name": "", "summary": "A laptop on a desk.", "confidence": "high", "portion_notes": "",
         "items": [{"name": "x", "grams": 10, "visibility": "visible", "confidence": "low", "note": "",
                    "per_100g": {"kcal": 1, "protein_g": 0, "carbs_g": 0, "fat_g": 0, "fiber_g": 0, "sugar_g": 0, "sodium_mg": 0}}]}
        """
        let meal = try AnalysisPayload.decode(modelText: text)
        XCTAssertFalse(meal.isFood)
        XCTAssertTrue(meal.items.isEmpty)
    }

    func testGarbageThrowsMalformed() {
        XCTAssertThrowsError(try AnalysisPayload.decode(modelText: "no json here")) { error in
            guard case ClaudeError.malformedResponse = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try AnalysisPayload.decode(modelText: "{\"dish_name\": 3}"))
    }

    func testSchemaClosesEveryObjectAndRequiresEveryKey() {
        func check(_ node: [String: Any], path: String) {
            if node["type"] as? String == "object" {
                XCTAssertEqual(node["additionalProperties"] as? Bool, false, path)
                let properties = node["properties"] as? [String: Any] ?? [:]
                XCTAssertEqual(Set(node["required"] as? [String] ?? []), Set(properties.keys), path)
                for (key, value) in properties {
                    if let child = value as? [String: Any] { check(child, path: path + "." + key) }
                }
            }
            if let items = node["items"] as? [String: Any] { check(items, path: path + "[]") }
            for banned in ["minimum", "maximum", "multipleOf", "minLength", "maxLength"] {
                XCTAssertNil(node[banned], "\(path) uses \(banned), which structured outputs reject")
            }
        }
        check(AnalysisPayload.jsonSchema, path: "$")
    }
}
