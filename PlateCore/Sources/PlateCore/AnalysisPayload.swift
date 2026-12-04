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
        let alcoholG: Double?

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
            case alcoholG = "alcohol_g"
        }
    }

    struct Item: Decodable {
        let name: String
        let grams: Double
        let visibility: String
        let confidence: String
        let note: String
        let per100g: Per100g
        // Optional so an answer in the older shape still decodes.
        let drinkKind: String?

        enum CodingKeys: String, CodingKey {
            case name, grams, visibility, confidence, note
            case per100g = "per_100g"
            case drinkKind = "drink_kind"
        }
    }

    struct Assessment: Decodable {
        let rating: String
        let headline: String
        let positives: [String]
        let concerns: [String]
        let suggestions: [String]
    }

    /// Only asked for, and only present, when checking a food.
    let assessment: Assessment?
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
        case items, assessment
    }

    /// JSON Schema sent as `output_config.format.schema`. Structured outputs need
    /// every object closed (`additionalProperties: false`) with all keys required,
    /// and do not accept numeric range constraints, so ranges are enforced in
    /// `toAnalysis()` instead.
    static var jsonSchema: [String: Any] { jsonSchema(for: .log) }

    /// The schema for one purpose. Checking a food adds the `assessment` object;
    /// logging asks for exactly what it always has.
    static func jsonSchema(for purpose: AnalysisPurpose) -> [String: Any] {
        let level: [String: Any] = ["type": "string", "enum": ["low", "medium", "high"]]
        func number(_ description: String) -> [String: Any] {
            ["type": "number", "description": description]
        }
        let per100g: [String: Any] = [
            "type": "object",
            "description": "Nutrition per 100 g of this ingredient in its as-served state. For a drink (drink_kind other than \"none\") every value is per 100 mL instead.",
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
                "alcohol_g": number("Pure alcohol in grams per 100 mL of a drink: percent ABV times 0.789. Use 0 when there is none."),
            ],
            "required": [
                "kcal", "protein_g", "carbs_g", "fat_g", "fiber_g", "sugar_g", "sodium_mg",
                "saturated_fat_g", "monounsaturated_fat_g", "polyunsaturated_fat_g", "cholesterol_mg", "potassium_mg", "calcium_mg", "iron_mg", "magnesium_mg",
                "zinc_mg", "vitamin_a_mcg", "vitamin_c_mg", "vitamin_d_mcg", "vitamin_b12_mcg", "folate_mcg", "caffeine_mg", "water_ml", "alcohol_g",
            ],
            "additionalProperties": false,
        ]
        let item: [String: Any] = [
            "type": "object",
            "properties": [
                "name": ["type": "string", "description": "Ingredient name with preparation, e.g. \"grilled salmon fillet\" or \"olive oil (cooking)\"."],
                "grams": number("Estimated weight in grams as served. For a drink (drink_kind other than \"none\"), its volume in millilitres instead."),
                "drink_kind": [
                    "type": "string",
                    "enum": ["none"] + DrinkKind.allCases.map(\.payloadName),
                    "description": "\"none\" for food, including soups. Otherwise the kind of drink; \"other\" for a drink that fits no listed kind.",
                ],
                "visibility": [
                    "type": "string",
                    "enum": ["visible", "inferred"],
                    "description": "\"visible\" if it can be seen in the photo, \"inferred\" if it is assumed from the dish.",
                ],
                "confidence": level,
                "note": ["type": "string", "description": "Short reason for the amount or the inference. Empty string if there is nothing to add."],
                "per_100g": per100g,
            ],
            "required": ["name", "grams", "drink_kind", "visibility", "confidence", "note", "per_100g"],
            "additionalProperties": false,
        ]
        func points(_ description: String) -> [String: Any] {
            ["type": "array", "items": ["type": "string"], "description": description]
        }
        let assessment: [String: Any] = [
            "type": "object",
            "description": "A verdict on this food as an everyday choice, to help the person decide whether to eat it.",
            "properties": [
                "rating": [
                    "type": "string",
                    "enum": HealthRating.allCases.map(\.payloadName),
                    "description": "\"healthy\": a good everyday choice. \"moderate\": fine in a sensible portion or now and then. \"less_healthy\": best kept occasional.",
                ],
                "headline": ["type": "string", "description": "One plain sentence giving the verdict and its main reason."],
                "positives": points("Up to three short points on what is good about it nutritionally. Empty if nothing stands out."),
                "concerns": points("Up to three short points on what to watch, each naming the nutrient or ingredient and roughly how much. Empty if nothing stands out."),
                "suggestions": points("Two or three practical suggestions for this situation: a smaller portion, something to leave or swap, something to add, or a better choice of the same kind."),
            ],
            "required": ["rating", "headline", "positives", "concerns", "suggestions"],
            "additionalProperties": false,
        ]
        var properties: [String: Any] = [
            "is_food": ["type": "boolean", "description": "False when the photo does not show food or drink."],
            "dish_name": ["type": "string", "description": "Short name for the meal or drink, e.g. \"Salmon rice bowl\" or \"Iced latte\"."],
            "summary": ["type": "string", "description": "One sentence describing what is on the plate or in the glass."],
            "confidence": level,
            "portion_notes": ["type": "string", "description": "How the portions were sized and what would most change the estimate."],
            "items": ["type": "array", "items": item],
        ]
        var required = ["is_food", "dish_name", "summary", "confidence", "portion_notes", "items"]
        if purpose == .check {
            properties["assessment"] = assessment
            required.append("assessment")
        }
        return ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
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
            let drink = item.drinkKind.flatMap(DrinkKind.init(payloadName:))
            let water = clamp(n.waterMl ?? 0, 100)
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
                    waterMl: water,
                    alcoholG: clamp(n.alcoholG ?? 0, 100 * Alcohol.gramsPerMl),
                    // A drink counts by its kind; a soup's fluid counts in full.
                    hydrationMl: drink.map { 100 * $0.hydrationFactor } ?? water,
                    hasDetail: n.saturatedFatG != nil
                ),
                visibility: Visibility(rawValue: item.visibility) ?? .visible,
                confidence: Confidence(rawValue: item.confidence) ?? .medium,
                note: item.note.trimmingCharacters(in: .whitespacesAndNewlines),
                drink: drink
            )
        }
        return MealAnalysis(
            isFood: isFood,
            dishName: dishName.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            confidence: Confidence(rawValue: confidence) ?? .medium,
            portionNotes: portionNotes.trimmingCharacters(in: .whitespacesAndNewlines),
            items: isFood ? ingredients : [],
            assessment: isFood ? assessment.map {
                HealthAssessment(rating: HealthRating(payloadName: $0.rating), headline: $0.headline, positives: $0.positives, concerns: $0.concerns, suggestions: $0.suggestions)
            } : nil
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
