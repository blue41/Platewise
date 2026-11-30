import Foundation

/// The JSON the model is asked to return, and its conversion into the app's model.
struct AnalysisPayload: Decodable {
    struct Per100g: Decodable {
        let kcal: Double
        let proteinG: Double
        let carbsG: Double
        let fatG: Double
        let fiberG: Double
        let sugarG: Double
        let sodiumMg: Double

        enum CodingKeys: String, CodingKey {
            case kcal
            case proteinG = "protein_g"
            case carbsG = "carbs_g"
            case fatG = "fat_g"
            case fiberG = "fiber_g"
            case sugarG = "sugar_g"
            case sodiumMg = "sodium_mg"
        }
    }

    struct Item: Decodable {
        let name: String
        let grams: Double
        let visibility: String
        let confidence: String
        let note: String
        let per100g: Per100g

        enum CodingKeys: String, CodingKey {
            case name, grams, visibility, confidence, note
            case per100g = "per_100g"
        }
    }

    let isFood: Bool
    let dishName: String
    let summary: String
    let confidence: String
    let portionNotes: String
    let items: [Item]

    enum CodingKeys: String, CodingKey {
        case isFood = "is_food"
        case dishName = "dish_name"
        case summary, confidence
        case portionNotes = "portion_notes"
        case items
    }

    /// JSON Schema sent as `output_config.format.schema`. Structured outputs need
    /// every object closed (`additionalProperties: false`) with all keys required,
    /// and do not accept numeric range constraints, so ranges are enforced in
    /// `toAnalysis()` instead.
    static var jsonSchema: [String: Any] {
        let level: [String: Any] = ["type": "string", "enum": ["low", "medium", "high"]]
        func number(_ description: String) -> [String: Any] {
            ["type": "number", "description": description]
        }
        let per100g: [String: Any] = [
            "type": "object",
            "description": "Nutrition per 100 g of this ingredient in its as-served state.",
            "properties": [
                "kcal": number("Energy in kilocalories per 100 g."),
                "protein_g": number("Protein in grams per 100 g."),
                "carbs_g": number("Total carbohydrate in grams per 100 g."),
                "fat_g": number("Total fat in grams per 100 g."),
                "fiber_g": number("Dietary fibre in grams per 100 g."),
                "sugar_g": number("Total sugars in grams per 100 g."),
                "sodium_mg": number("Sodium in milligrams per 100 g."),
            ],
            "required": ["kcal", "protein_g", "carbs_g", "fat_g", "fiber_g", "sugar_g", "sodium_mg"],
            "additionalProperties": false,
        ]
        let item: [String: Any] = [
            "type": "object",
            "properties": [
                "name": ["type": "string", "description": "Ingredient name with preparation, e.g. \"grilled salmon fillet\" or \"olive oil (cooking)\"."],
                "grams": number("Estimated weight in grams as served."),
                "visibility": [
                    "type": "string",
                    "enum": ["visible", "inferred"],
                    "description": "\"visible\" if it can be seen in the photo, \"inferred\" if it is assumed from the dish.",
                ],
                "confidence": level,
                "note": ["type": "string", "description": "Short reason for the amount or the inference. Empty string if there is nothing to add."],
                "per_100g": per100g,
            ],
            "required": ["name", "grams", "visibility", "confidence", "note", "per_100g"],
            "additionalProperties": false,
        ]
        return [
            "type": "object",
            "properties": [
                "is_food": ["type": "boolean", "description": "False when the photo does not show food or drink."],
                "dish_name": ["type": "string", "description": "Short name for the meal, e.g. \"Salmon rice bowl\"."],
                "summary": ["type": "string", "description": "One sentence describing what is on the plate."],
                "confidence": level,
                "portion_notes": ["type": "string", "description": "How the portions were sized and what would most change the estimate."],
                "items": ["type": "array", "items": item],
            ],
            "required": ["is_food", "dish_name", "summary", "confidence", "portion_notes", "items"],
            "additionalProperties": false,
        ]
    }

    /// Converts to the app model, dropping unusable rows and clamping values to
    /// physically possible ranges.
    func toAnalysis() -> MealAnalysis {
        func clamp(_ value: Double, _ upper: Double) -> Double {
            guard value.isFinite else { return 0 }
            return min(max(value, 0), upper)
        }
        let ingredients: [Ingredient] = items.compactMap { item in
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let grams = clamp(item.grams, 5000)
            guard !name.isEmpty, grams > 0 else { return nil }
            let n = item.per100g
            return Ingredient(
                name: name,
                grams: grams,
                per100g: Nutrients(
                    kcal: clamp(n.kcal, 900),
                    proteinG: clamp(n.proteinG, 100),
                    carbsG: clamp(n.carbsG, 100),
                    fatG: clamp(n.fatG, 100),
                    fiberG: clamp(n.fiberG, 100),
                    sugarG: clamp(n.sugarG, 100),
                    sodiumMg: clamp(n.sodiumMg, 40000)
                ),
                visibility: Visibility(rawValue: item.visibility) ?? .visible,
                confidence: Confidence(rawValue: item.confidence) ?? .medium,
                note: item.note.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return MealAnalysis(
            isFood: isFood,
            dishName: dishName.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            confidence: Confidence(rawValue: confidence) ?? .medium,
            portionNotes: portionNotes.trimmingCharacters(in: .whitespacesAndNewlines),
            items: isFood ? ingredients : []
        )
    }

    /// Decodes the model's text block. Tolerates surrounding prose or code fences
    /// in case the schema was not enforced server-side.
    static func decode(modelText text: String) throws -> MealAnalysis {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            throw ClaudeError.malformedResponse("The reply did not contain a JSON object.")
        }
        let json = Data(text[start...end].utf8)
        do {
            return try JSONDecoder().decode(AnalysisPayload.self, from: json).toAnalysis()
        } catch {
            throw ClaudeError.malformedResponse("The reply did not match the expected format.")
        }
    }
}
