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
        XCTAssertFalse(meal.totals.hasDetail, "an answer in the shorter shape has no finer breakdown")
    }

    func testMealsSavedBeforeTheFinerBreakdownStillDecode() throws {
        // Exactly what earlier versions stored for an ingredient.
        let stored = """
        [{"id": "5C7A7C00-0000-4000-8000-000000000001", "name": "rice", "grams": 150, "visibility": "visible",
          "confidence": "high", "note": "",
          "per100g": {"kcal": 130, "proteinG": 2.7, "carbsG": 28, "fatG": 0.3, "fiberG": 0.4, "sugarG": 0.1, "sodiumMg": 1}}]
        """
        let items = try JSONDecoder().decode([Ingredient].self, from: Data(stored.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].nutrients.kcal, 195, accuracy: 0.001)
        XCTAssertEqual(items[0].per100g.potassiumMg, 0)
        XCTAssertFalse(items[0].per100g.hasDetail, "old meals must not claim figures they never had")
    }

    func testScalingAndAddingCoverEveryAmount() throws {
        var one = Nutrients()
        for amount in Nutrients.amounts { one[keyPath: amount] = 1 }
        one.hasDetail = true
        // Every Double the type stores must be in the list, or it would be dropped silently.
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(one)) as? [String: Any]
        let numbers = (encoded ?? [:]).filter { $0.key != "hasDetail" }
        XCTAssertEqual(numbers.count, Nutrients.amounts.count)
        XCTAssertTrue(numbers.values.allSatisfy { ($0 as? Double) == 1 }, "\(numbers)")

        let tripled = one.scaled(by: 3)
        let sum = tripled + one
        for amount in Nutrients.amounts {
            XCTAssertEqual(tripled[keyPath: amount], 3)
            XCTAssertEqual(sum[keyPath: amount], 4)
        }
        XCTAssertTrue((Nutrients.zero + one).hasDetail)
        XCTAssertFalse((Nutrients.zero + Nutrients(kcal: 5)).hasDetail)
        XCTAssertEqual(try JSONDecoder().decode(Nutrients.self, from: JSONEncoder().encode(sum)), sum)
    }

    func testPayloadCarriesTheFinerBreakdown() throws {
        let text = """
        {"is_food": true, "dish_name": "Latte", "summary": "A latte.", "confidence": "high", "portion_notes": "",
         "items": [{"name": "latte", "grams": 300, "visibility": "visible", "confidence": "high", "note": "",
           "per_100g": {"kcal": 45, "protein_g": 2.5, "carbs_g": 3.8, "fat_g": 2.3, "fiber_g": 0, "sugar_g": 3.8, "sodium_mg": 35,
             "saturated_fat_g": 1.4, "monounsaturated_fat_g": 0.6, "polyunsaturated_fat_g": 0.1, "cholesterol_mg": 8,
             "potassium_mg": 130, "calcium_mg": 95, "iron_mg": 0, "magnesium_mg": 10, "zinc_mg": 0.3,
             "vitamin_a_mcg": 25, "vitamin_c_mg": 0, "vitamin_d_mcg": 0.3, "vitamin_b12_mcg": 0.3, "folate_mcg": 4,
             "caffeine_mg": 25, "water_ml": 400}}]}
        """
        let totals = try AnalysisPayload.decode(modelText: text).totals
        XCTAssertTrue(totals.hasDetail)
        XCTAssertEqual(totals.caffeineMg, 75, accuracy: 0.001)
        XCTAssertEqual(totals.calciumMg, 285, accuracy: 0.001)
        XCTAssertEqual(totals.saturatedFatG, 4.2, accuracy: 0.001)
        XCTAssertEqual(totals.waterMl, 300, accuracy: 0.001, "more than 100 mL per 100 g is clamped")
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
