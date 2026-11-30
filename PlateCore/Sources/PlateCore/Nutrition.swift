import Foundation

/// Energy and nutrients for some amount of food.
struct Nutrients: Codable, Equatable, Hashable {
    var kcal: Double = 0
    var proteinG: Double = 0
    var carbsG: Double = 0
    var fatG: Double = 0
    var fiberG: Double = 0
    var sugarG: Double = 0
    var sodiumMg: Double = 0

    static let zero = Nutrients()

    func scaled(by factor: Double) -> Nutrients {
        Nutrients(
            kcal: kcal * factor,
            proteinG: proteinG * factor,
            carbsG: carbsG * factor,
            fatG: fatG * factor,
            fiberG: fiberG * factor,
            sugarG: sugarG * factor,
            sodiumMg: sodiumMg * factor
        )
    }

    static func + (a: Nutrients, b: Nutrients) -> Nutrients {
        Nutrients(
            kcal: a.kcal + b.kcal,
            proteinG: a.proteinG + b.proteinG,
            carbsG: a.carbsG + b.carbsG,
            fatG: a.fatG + b.fatG,
            fiberG: a.fiberG + b.fiberG,
            sugarG: a.sugarG + b.sugarG,
            sodiumMg: a.sodiumMg + b.sodiumMg
        )
    }
}

enum Confidence: String, Codable, CaseIterable {
    case low, medium, high
}

/// Whether an ingredient can be seen in the photo or was inferred from the dish
/// (cooking oil, dressing, sugar in a drink).
enum Visibility: String, Codable {
    case visible, inferred
}

/// One ingredient of a meal. Nutrition is stored per 100 g so that changing the
/// weight recalculates everything.
struct Ingredient: Codable, Equatable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var grams: Double
    var per100g: Nutrients
    var visibility: Visibility = .visible
    var confidence: Confidence = .medium
    var note: String = ""

    var nutrients: Nutrients { per100g.scaled(by: grams / 100) }
}

struct MealAnalysis: Codable, Equatable {
    var isFood: Bool = true
    var dishName: String
    var summary: String
    var confidence: Confidence
    var portionNotes: String
    var items: [Ingredient]

    /// Totals are always summed from the ingredients, never taken from the model.
    var totals: Nutrients { items.reduce(.zero) { $0 + $1.nutrients } }
    var totalGrams: Double { items.reduce(0) { $0 + $1.grams } }
}
