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

    // The finer breakdown. These come from typical food-composition values and
    // are rougher than the figures above.
    var saturatedFatG: Double = 0
    var monoFatG: Double = 0
    var polyFatG: Double = 0
    var cholesterolMg: Double = 0
    var potassiumMg: Double = 0
    var calciumMg: Double = 0
    var ironMg: Double = 0
    var magnesiumMg: Double = 0
    var zincMg: Double = 0
    var vitaminAMcg: Double = 0
    var vitaminCMg: Double = 0
    var vitaminDMcg: Double = 0
    var vitaminB12Mcg: Double = 0
    var folateMcg: Double = 0
    var caffeineMg: Double = 0
    /// Fluid from drinks and soups, not the moisture inside solid food.
    var waterMl: Double = 0
    /// Pure alcohol.
    var alcoholG: Double = 0
    /// What counts toward the daily water goal: a drink's volume scaled by its
    /// kind's hydration factor, or the fluid in a soup.
    var hydrationMl: Double = 0

    /// False for meals analysed before the finer breakdown existed, so their
    /// missing figures are hidden instead of shown as zero.
    var hasDetail: Bool = false

    static let zero = Nutrients()

    /// Every amount, so scaling and adding can never skip one.
    static let amounts: [WritableKeyPath<Nutrients, Double>] = [
        \.kcal, \.proteinG, \.carbsG, \.fatG, \.fiberG, \.sugarG, \.sodiumMg,
        \.saturatedFatG, \.monoFatG, \.polyFatG, \.cholesterolMg,
        \.potassiumMg, \.calciumMg, \.ironMg, \.magnesiumMg, \.zincMg,
        \.vitaminAMcg, \.vitaminCMg, \.vitaminDMcg, \.vitaminB12Mcg, \.folateMcg,
        \.caffeineMg, \.waterMl, \.alcoholG, \.hydrationMl,
    ]

    func scaled(by factor: Double) -> Nutrients {
        var result = self
        for amount in Self.amounts { result[keyPath: amount] *= factor }
        return result
    }

    static func + (a: Nutrients, b: Nutrients) -> Nutrients {
        var result = a
        for amount in amounts { result[keyPath: amount] += b[keyPath: amount] }
        result.hasDetail = a.hasDetail || b.hasDetail
        return result
    }
}

extension Nutrients {
    /// Meals saved by earlier versions hold only some of these keys, so every
    /// key is optional when reading.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func amount(_ key: CodingKeys) throws -> Double { try values.decodeIfPresent(Double.self, forKey: key) ?? 0 }
        self.init()
        kcal = try amount(.kcal)
        proteinG = try amount(.proteinG)
        carbsG = try amount(.carbsG)
        fatG = try amount(.fatG)
        fiberG = try amount(.fiberG)
        sugarG = try amount(.sugarG)
        sodiumMg = try amount(.sodiumMg)
        saturatedFatG = try amount(.saturatedFatG)
        monoFatG = try amount(.monoFatG)
        polyFatG = try amount(.polyFatG)
        cholesterolMg = try amount(.cholesterolMg)
        potassiumMg = try amount(.potassiumMg)
        calciumMg = try amount(.calciumMg)
        ironMg = try amount(.ironMg)
        magnesiumMg = try amount(.magnesiumMg)
        zincMg = try amount(.zincMg)
        vitaminAMcg = try amount(.vitaminAMcg)
        vitaminCMg = try amount(.vitaminCMg)
        vitaminDMcg = try amount(.vitaminDMcg)
        vitaminB12Mcg = try amount(.vitaminB12Mcg)
        folateMcg = try amount(.folateMcg)
        caffeineMg = try amount(.caffeineMg)
        waterMl = try amount(.waterMl)
        alcoholG = try amount(.alcoholG)
        // Entries saved before hydration was tracked: their fluid counts in full.
        hydrationMl = try values.decodeIfPresent(Double.self, forKey: .hydrationMl) ?? waterMl
        hasDetail = try values.decodeIfPresent(Bool.self, forKey: .hasDetail) ?? false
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

/// One ingredient of a meal, or one drink. Nutrition is stored per 100 g (per
/// 100 mL for a drink) so that changing the amount recalculates everything.
struct Ingredient: Codable, Equatable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var grams: Double
    var per100g: Nutrients
    var visibility: Visibility = .visible
    var confidence: Confidence = .medium
    var note: String = ""
    /// Set for a drink. `grams` then holds millilitres and `per100g` is per 100 mL.
    var drink: DrinkKind?

    var nutrients: Nutrients { per100g.scaled(by: grams / 100) }
}

struct MealAnalysis: Codable, Equatable {
    var isFood: Bool = true
    var dishName: String
    var summary: String
    var confidence: Confidence
    var portionNotes: String
    var items: [Ingredient]
    /// Only present when the photo was analysed to check a food, not to log it.
    var assessment: HealthAssessment?
    /// What analysed the photo. Nil for canned answers and for anything saved before engines were recorded.
    var engine: AnalysisEngine?

    /// Totals are always summed from the ingredients, never taken from the model.
    var totals: Nutrients { items.reduce(.zero) { $0 + $1.nutrients } }
    var totalGrams: Double { items.reduce(0) { $0 + $1.grams } }
    /// True when everything in it is a drink, so it is logged as a drink and not a meal.
    var isDrinkOnly: Bool { !items.isEmpty && items.allSatisfy { $0.drink != nil } }
}
