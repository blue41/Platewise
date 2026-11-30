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
        // Optional so an answer in the older, shorter shape still decodes.
        let saturatedFatG: Double?
        let monoFatG: Double?
        let polyFatG: Double?
        let cholesterolMg: Double?
        let potassiumMg: Double?
        let calciumMg: Double?
        let ironMg: Double?
        let magnesiumMg: Double?
        let zincMg: Double?
        let vitaminAMcg: Double?
        let vitaminCMg: Double?
        let vitaminDMcg: Double?
        let vitaminB12Mcg: Double?
        let folateMcg: Double?
        let caffeineMg: Double?
        let waterMl: Double?

        enum CodingKeys: String, CodingKey {
            case kcal
            case proteinG = "protein_g"
            case carbsG = "carbs_g"
            case fatG = "fat_g"
            case fiberG = "fiber_g"
            case sugarG = "sugar_g"
            case sodiumMg = "sodium_mg"
            case saturatedFatG = "saturated_fat_g"
            case monoFatG = "monounsaturated_fat_g"
            case polyFatG = "polyunsaturated_fat_g"
            case cholesterolMg = "cholesterol_mg"
            case potassiumMg = "potassium_mg"
            case calciumMg = "calcium_mg"
            case ironMg = "iron_mg"
            case magnesiumMg = "magnesium_mg"
            case zincMg = "zinc_mg"
            case vitaminAMcg = "vitamin_a_mcg"
            case vitaminCMg = "vitamin_c_mg"
            case vitaminDMcg = "vitamin_d_mcg"
            case vitaminB12Mcg = "vitamin_b12_mcg"
            case folateMcg = "folate_mcg"
            case caffeineMg = "caffeine_mg"
            case waterMl = "water_ml"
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
                "saturated_fat_g": number("Saturated fat in grams per 100 g."),
                "monounsaturated_fat_g": number("Monounsaturated fat in grams per 100 g."),
                "polyunsaturated_fat_g": number("Polyunsaturated fat in grams per 100 g."),
                "cholesterol_mg": number("Cholesterol in milligrams per 100 g."),
                "potassium_mg": number("Potassium in milligrams per 100 g."),
                "calcium_mg": number("Calcium in milligrams per 100 g."),
                "iron_mg": number("Iron in milligrams per 100 g."),
                "magnesium_mg": number("Magnesium in milligrams per 100 g."),
                "zinc_mg": number("Zinc in milligrams per 100 g."),
                "vitamin_a_mcg": number("Vitamin A in micrograms RAE per 100 g."),
                "vitamin_c_mg": number("Vitamin C in milligrams per 100 g."),
                "vitamin_d_mcg": number("Vitamin D in micrograms per 100 g."),
                "vitamin_b12_mcg": number("Vitamin B12 in micrograms per 100 g."),
                "folate_mcg": number("Folate in micrograms DFE per 100 g."),
                "caffeine_mg": number("Caffeine in milligrams per 100 g."),
                "water_ml": number("Fluid in millilitres per 100 g, for drinks and for soups or broths only (most drinks are 85 to 100). Use 0 for solid food, whatever its moisture."),
            ],
            "required": [
                "kcal", "protein_g", "carbs_g", "fat_g", "fiber_g", "sugar_g", "sodium_mg",
                "saturated_fat_g", "monounsaturated_fat_g", "polyunsaturated_fat_g", "cholesterol_mg", "potassium_mg", "calcium_mg", "iron_mg", "magnesium_mg",
                "zinc_mg", "vitamin_a_mcg", "vitamin_c_mg", "vitamin_d_mcg", "vitamin_b12_mcg", "folate_mcg", "caffeine_mg", "water_ml",
            ],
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
                    sodiumMg: clamp(n.sodiumMg, 40000),
                    saturatedFatG: clamp(n.saturatedFatG ?? 0, 100),
                    monoFatG: clamp(n.monoFatG ?? 0, 100),
                    polyFatG: clamp(n.polyFatG ?? 0, 100),
                    cholesterolMg: clamp(n.cholesterolMg ?? 0, 5000),
                    potassiumMg: clamp(n.potassiumMg ?? 0, 50000),
                    calciumMg: clamp(n.calciumMg ?? 0, 50000),
                    ironMg: clamp(n.ironMg ?? 0, 1000),
                    magnesiumMg: clamp(n.magnesiumMg ?? 0, 10000),
                    zincMg: clamp(n.zincMg ?? 0, 1000),
                    vitaminAMcg: clamp(n.vitaminAMcg ?? 0, 100000),
                    vitaminCMg: clamp(n.vitaminCMg ?? 0, 100000),
                    vitaminDMcg: clamp(n.vitaminDMcg ?? 0, 10000),
                    vitaminB12Mcg: clamp(n.vitaminB12Mcg ?? 0, 10000),
                    folateMcg: clamp(n.folateMcg ?? 0, 100000),
                    caffeineMg: clamp(n.caffeineMg ?? 0, 20000),
                    waterMl: clamp(n.waterMl ?? 0, 100),
                    hasDetail: n.saturatedFatG != nil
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
