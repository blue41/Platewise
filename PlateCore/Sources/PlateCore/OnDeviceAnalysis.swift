import Foundation

/// What the on-device model is asked for, and how its answer becomes a
/// `MealAnalysis`. The model is small, so it is asked for less than Claude is:
/// the core figures per ingredient, with no vitamin and mineral breakdown.
struct OnDeviceAnswer: Equatable {
    struct Item: Equatable {
        var name: String
        /// Grams for food, millilitres for a drink.
        var amount: Double
        /// "none" for food, otherwise a drink kind in the same words Claude's answer uses.
        var drinkKind: String = "none"
        /// Per 100 g, or per 100 mL for a drink.
        var kcal: Double = 0
        var proteinG: Double = 0
        var carbsG: Double = 0
        var fatG: Double = 0
        var fiberG: Double = 0
        var sugarG: Double = 0
        var sodiumMg: Double = 0
        var caffeineMg: Double = 0
    }

    struct Verdict: Equatable {
        var rating: String
        var headline: String
        var positives: [String] = []
        var concerns: [String] = []
        var suggestions: [String] = []
    }

    var isFood: Bool
    var dishName: String
    var summary: String
    /// "low", "medium" or "high".
    var confidence: String
    var portionNotes: String = ""
    var items: [Item]
    /// Only asked for when checking a food.
    var verdict: Verdict?

    /// Converts to the app model, dropping unusable rows and clamping values
    /// to physically possible ranges, as the Claude answer is.
    func toAnalysis() -> MealAnalysis {
        func clamp(_ value: Double, _ upper: Double) -> Double {
            guard value.isFinite else { return 0 }
            return min(max(value, 0), upper)
        }
        let ingredients: [Ingredient] = items.compactMap { item in
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let amount = clamp(item.amount, 5000)
            guard !name.isEmpty, amount > 0 else { return nil }
            var per100 = Nutrients(
                kcal: clamp(item.kcal, 900),
                proteinG: clamp(item.proteinG, 100),
                carbsG: clamp(item.carbsG, 100),
                fatG: clamp(item.fatG, 100),
                fiberG: clamp(item.fiberG, 100),
                sugarG: clamp(item.sugarG, 100),
                sodiumMg: clamp(item.sodiumMg, 40000),
                caffeineMg: clamp(item.caffeineMg, 20000)
            )
            guard let kind = DrinkKind(payloadName: item.drinkKind) else {
                return Ingredient(name: name, grams: amount, per100g: per100, confidence: .medium)
            }
            // Fluid and alcohol strength follow from the kind of drink; plain
            // water is water whatever figures came back for it.
            let typical = DrinkPreset.typical(for: kind).per100Ml
            if kind == .water || kind == .sparklingWater { per100 = typical }
            per100.waterMl = typical.waterMl
            per100.alcoholG = typical.alcoholG
            var drink = Ingredient.drink(name: name, kind: kind, volumeMl: amount, per100Ml: per100)
            drink.confidence = .medium
            return drink
        }
        let level = Confidence(rawValue: confidence) ?? .medium
        let found = isFood && !ingredients.isEmpty
        return MealAnalysis(
            isFood: found,
            dishName: dishName.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            confidence: level,
            portionNotes: portionNotes.trimmingCharacters(in: .whitespacesAndNewlines),
            items: found ? ingredients.map { item in
                var item = item
                item.confidence = level
                return item
            } : [],
            assessment: found ? verdict.map {
                HealthAssessment(rating: HealthRating(payloadName: $0.rating), headline: $0.headline, positives: $0.positives, concerns: $0.concerns, suggestions: $0.suggestions)
            } : nil,
            engine: .onDevice
        )
    }
}

enum OnDeviceAnalysis {
    static let drinkKinds = ["none"] + DrinkKind.allCases.map(\.payloadName)

    static let instructions = """
    You estimate nutrition from one photo for a food and drink tracking app. Work only from what the photo shows.

    List each ingredient of the meal as its own item, including likely hidden ones such as cooking oil, butter, dressing or sauce. For each item give its weight in grams as served and its nutrition per 100 grams.

    A drink is an item too. For a drink set drinkKind to the kind of drink, give its volume in millilitres as the amount, and give its nutrition per 100 millilitres. Judge the volume from the container (a tumbler is about 250 mL, a mug 300, a can 330, a small bottle 500) and how full it is. Plain water has no calories, sugar or caffeine. Food has drinkKind "none".

    Use typical food-composition values. Size portions from plates, cutlery, hands and packaging in the photo, and from the measurements when some are given.

    Say "high" confidence only when both what it is and how much there is are clear, and "low" when you are guessing. If the photo shows no food or drink, set isFood to false, say what it shows in summary, and return no items.
    """

    /// The note that goes with a photo taken to log one drink.
    static let drinkNote = "This is a photo of one drink."

    static let checkAddition = """
    The person has not eaten this yet and wants help deciding. Also give a verdict on it as an everyday choice for a healthy adult: a rating, one plain sentence, up to three short good points, up to three short points to watch, and two or three practical suggestions. Don't give medical advice.
    """

    static func instructions(for purpose: AnalysisPurpose) -> String {
        purpose == .check ? instructions + "\n\n" + checkAddition : instructions
    }

    /// The text that goes with the photo. The depth grid Claude gets is left
    /// out: it is long, and the model's context is small.
    static func prompt(geometry: PortionGeometry?, note: String?, purpose: AnalysisPurpose) -> String {
        var parts = [purpose == .check
            ? "I'm deciding whether to have this. Estimate what is in the photo and assess it."
            : "Estimate what is in this photo of a meal or a drink."]
        if let g = geometry {
            var line = "Measured by the phone: the camera was \(Int(g.cameraDistanceCm.rounded())) cm from the table"
            if g.sceneWidthCm > 0, g.sceneHeightCm > 0 {
                line += ", the photo covers about \(Int(g.sceneWidthCm.rounded())) by \(Int(g.sceneHeightCm.rounded())) cm of it"
            }
            if g.maxHeightCm > 0 {
                line += ", and the tallest thing on it stands \(Int(g.maxHeightCm.rounded())) cm high"
            }
            parts.append(line + ".")
        }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            parts.append("Note from the person: \(String(trimmed.prefix(300)))")
        }
        return parts.joined(separator: "\n")
    }
}

extension DrinkContainer {
    /// The container a description mentions, for a result that has no
    /// container field of its own. "other" when it names none.
    static func mentioned(in text: String) -> DrinkContainer {
        let lowered = text.lowercased()
        let words: [(String, DrinkContainer)] = [
            ("bottle", .bottle), ("can ", .can), ("can.", .can), ("can,", .can), ("mug", .mug),
            ("glass", .glass), ("tumbler", .glass), ("pint", .glass), ("cup", .cup),
        ]
        let padded = lowered + " "
        return words.first { padded.contains($0.0) }?.1 ?? .other
    }
}

extension DrinkPreset {
    /// The preset a named drink of a known kind is closest to: a latte is not
    /// black coffee. Falls back to the kind's typical preset.
    static func closest(to name: String, kind: DrinkKind) -> DrinkPreset {
        let lowered = name.lowercased()
        let words: [(String, String)] = [
            ("latte", "latte"), ("cappuccino", "latte"), ("flat white", "latte"), ("mocha", "latte"), ("macchiato", "latte"),
            ("espresso", "espresso"), ("green tea", "greenTea"), ("matcha", "greenTea"),
        ]
        for (word, id) in words where lowered.contains(word) {
            if let preset = all.first(where: { $0.id == id && $0.kind == kind }) { return preset }
        }
        return typical(for: kind)
    }
}

extension DrinkReading {
    /// A drink photo read through the meal analysis, as the on-device engine
    /// does: the first drink it found, with typical figures for its kind.
    /// Not a drink when the analysis found none.
    init(from analysis: MealAnalysis) {
        guard analysis.isFood, let item = analysis.items.first(where: { $0.drink != nil }), let kind = item.drink else {
            self.init(isDrink: false, name: "", preset: .other, container: .other, volumeMl: 0, confidence: analysis.confidence, note: analysis.summary, engine: analysis.engine)
            return
        }
        let described = [item.name, analysis.dishName, analysis.summary, analysis.portionNotes].joined(separator: " ")
        self.init(
            isDrink: true,
            name: item.name,
            preset: .closest(to: item.name, kind: kind),
            container: .mentioned(in: described),
            volumeMl: DrinkSizes.clamped(item.grams),
            confidence: analysis.confidence,
            note: analysis.portionNotes.isEmpty ? analysis.summary : analysis.portionNotes,
            engine: analysis.engine
        )
    }
}
