import Foundation

/// What sort of drink something is. The kind decides how much of its volume
/// counts toward the daily water goal.
enum DrinkKind: String, Codable, CaseIterable, Identifiable {
    case water, sparklingWater, tea, coffee, milk, juice, smoothie, soda
    case sportsDrink, energyDrink, beer, wine, cocktail, spirits, other

    var id: String { rawValue }

    /// A kind written by a newer version must not make a whole meal unreadable.
    init(from decoder: Decoder) throws {
        self = DrinkKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }

    /// The share of a drink's volume that counts toward the water goal.
    ///
    /// The one place these defaults live. They are rough conventions, not
    /// medical figures: plain water counts in full, drinks with caffeine or
    /// sugar a little less, and alcohol much less because it makes the body
    /// lose water.
    var hydrationFactor: Double {
        switch self {
        case .water, .sparklingWater, .sportsDrink: return 1.0
        case .tea, .milk: return 0.9
        case .juice, .soda: return 0.85
        case .coffee, .smoothie, .other: return 0.8
        case .energyDrink: return 0.7
        case .beer: return 0.5
        case .wine, .cocktail: return 0.2
        case .spirits: return 0
        }
    }

    var label: String {
        switch self {
        case .water: return "Water"
        case .sparklingWater: return "Sparkling water"
        case .tea: return "Tea"
        case .coffee: return "Coffee"
        case .milk: return "Milk"
        case .juice: return "Juice"
        case .smoothie: return "Smoothie"
        case .soda: return "Soda"
        case .sportsDrink: return "Sports drink"
        case .energyDrink: return "Energy drink"
        case .beer: return "Beer"
        case .wine: return "Wine"
        case .cocktail: return "Cocktail"
        case .spirits: return "Spirits"
        case .other: return "Other drink"
        }
    }

    /// The value the model uses for this kind in its answer.
    var payloadName: String {
        switch self {
        case .sparklingWater: return "sparkling_water"
        case .sportsDrink: return "sports_drink"
        case .energyDrink: return "energy_drink"
        default: return rawValue
        }
    }

    /// "none", or anything unrecognised, is not a drink.
    init?(payloadName: String) {
        guard let kind = DrinkKind.allCases.first(where: { $0.payloadName == payloadName }) else { return nil }
        self = kind
    }
}

enum Alcohol {
    /// Grams of pure alcohol in one millilitre of it.
    static let gramsPerMl = 0.789

    /// Grams of alcohol in 100 mL of a drink of the given strength (% ABV).
    static func gramsPer100Ml(abvPercent: Double) -> Double {
        max(0, min(abvPercent, 100)) * gramsPerMl
    }

    static func abvPercent(gramsPer100Ml: Double) -> Double {
        max(0, gramsPer100Ml) / gramsPerMl
    }

    /// Grams of pure alcohol in one standard drink, which each country defines
    /// for itself: United States 14 g (NIAAA), Canada 13.45 g (Health Canada),
    /// United Kingdom 8 g per unit (NHS). Elsewhere 10 g is used, a common
    /// value that was not checked against a source.
    static func gramsPerStandardDrink(regionCode: String?) -> Double {
        switch regionCode?.uppercased() {
        case "US": return 14
        case "CA": return 13.45
        case "GB": return 8
        default: return 10
        }
    }

    static func standardDrinks(grams: Double, regionCode: String?) -> Double {
        max(0, grams) / gramsPerStandardDrink(regionCode: regionCode)
    }
}

/// How volumes are shown and entered. Everything is stored in millilitres.
enum VolumeUnit: String, CaseIterable, Identifiable {
    case milliliters = "ml"
    case fluidOunces = "floz"

    var id: String { rawValue }

    /// One US fluid ounce.
    static let mlPerFluidOunce = 29.5735295625

    /// The unit for a stored setting: "ml", "floz", or anything else to follow the region.
    static func resolve(setting: String, usesUSMeasures: Bool) -> VolumeUnit {
        VolumeUnit(rawValue: setting) ?? (usesUSMeasures ? .fluidOunces : .milliliters)
    }

    var symbol: String { self == .milliliters ? "mL" : "fl oz" }

    func value(fromMl ml: Double) -> Double {
        self == .milliliters ? ml : ml / Self.mlPerFluidOunce
    }

    func ml(from value: Double) -> Double {
        self == .milliliters ? value : value * Self.mlPerFluidOunce
    }

    /// The quick-add sizes, in this unit.
    var quickAdds: [Double] { self == .milliliters ? [250, 500] : [8, 16] }

    /// The goal moves in steps of this many units.
    var goalStep: Double { self == .milliliters ? 250 : 8 }

    /// The goal one step up or down, on a whole step of this unit and inside the allowed range.
    func steppedGoal(fromMl ml: Double, up: Bool) -> Double {
        let steps = (value(fromMl: ml) / goalStep).rounded() + (up ? 1 : -1)
        return min(max(self.ml(from: steps * goalStep), WaterGoal.rangeMl.lowerBound), WaterGoal.rangeMl.upperBound)
    }

    /// "250 mL", "8 fl oz", "8.5 fl oz".
    func text(ml: Double) -> String {
        let amount = value(fromMl: ml)
        let digits = self == .fluidOunces && abs(amount - amount.rounded()) >= 0.05 ? 1 : 0
        return "\(amount.formatted(.number.precision(.fractionLength(digits)))) \(symbol)"
    }
}

enum WaterGoal {
    /// Two litres a day until the user picks something else.
    static let defaultMl = 2000.0
    static let rangeMl = 500.0...6000.0

    /// How full the progress ring is, from 0 to 1.
    static func progress(hydrationMl: Double, goalMl: Double) -> Double {
        guard goalMl > 0, hydrationMl.isFinite, hydrationMl > 0 else { return 0 }
        return min(1, hydrationMl / goalMl)
    }

    /// What is still to drink today; never negative.
    static func remainingMl(hydrationMl: Double, goalMl: Double) -> Double {
        max(0, goalMl - max(0, hydrationMl))
    }
}

/// A ready-made drink. Figures are typical values per 100 mL.
struct DrinkPreset: Identifiable, Equatable {
    let id: String
    let name: String
    let kind: DrinkKind
    let servingMl: Double
    /// Per 100 mL. `hydrationMl` is filled in from the kind when the drink is made.
    let per100Ml: Nutrients

    static let water = DrinkPreset(id: "water", name: "Water", kind: .water, servingMl: 250, per100Ml: Nutrients(waterMl: 100))

    static let all: [DrinkPreset] = [
        water,
        DrinkPreset(id: "sparkling", name: "Sparkling water", kind: .sparklingWater, servingMl: 330, per100Ml: Nutrients(waterMl: 100)),
        DrinkPreset(id: "coffee", name: "Black coffee", kind: .coffee, servingMl: 240, per100Ml: Nutrients(kcal: 1, caffeineMg: 40, waterMl: 99)),
        DrinkPreset(id: "espresso", name: "Espresso", kind: .coffee, servingMl: 30, per100Ml: Nutrients(kcal: 9, proteinG: 0.1, carbsG: 1.7, fatG: 0.2, caffeineMg: 212, waterMl: 98)),
        DrinkPreset(id: "latte", name: "Latte", kind: .coffee, servingMl: 350, per100Ml: Nutrients(kcal: 50, proteinG: 2.7, carbsG: 4.2, fatG: 2.5, sugarG: 4.2, saturatedFatG: 1.5, caffeineMg: 22, waterMl: 90)),
        DrinkPreset(id: "blackTea", name: "Black tea", kind: .tea, servingMl: 240, per100Ml: Nutrients(kcal: 1, caffeineMg: 20, waterMl: 99)),
        DrinkPreset(id: "greenTea", name: "Green tea", kind: .tea, servingMl: 240, per100Ml: Nutrients(kcal: 1, caffeineMg: 12, waterMl: 99)),
        DrinkPreset(id: "orangeJuice", name: "Orange juice", kind: .juice, servingMl: 250, per100Ml: Nutrients(kcal: 45, proteinG: 0.7, carbsG: 10.4, fatG: 0.2, fiberG: 0.2, sugarG: 8.4, waterMl: 88)),
        DrinkPreset(id: "milk", name: "Whole milk", kind: .milk, servingMl: 250, per100Ml: Nutrients(kcal: 61, proteinG: 3.2, carbsG: 4.8, fatG: 3.3, sugarG: 4.8, sodiumMg: 43, saturatedFatG: 1.9, waterMl: 88)),
        DrinkPreset(id: "cola", name: "Cola", kind: .soda, servingMl: 355, per100Ml: Nutrients(kcal: 42, carbsG: 10.6, sugarG: 10.6, caffeineMg: 9.6, waterMl: 89)),
        DrinkPreset(id: "energy", name: "Energy drink", kind: .energyDrink, servingMl: 250, per100Ml: Nutrients(kcal: 45, carbsG: 11, sugarG: 11, sodiumMg: 40, caffeineMg: 32, waterMl: 88)),
        DrinkPreset(id: "sports", name: "Sports drink", kind: .sportsDrink, servingMl: 500, per100Ml: Nutrients(kcal: 24, carbsG: 6, sugarG: 5.5, sodiumMg: 41, waterMl: 94)),
        DrinkPreset(id: "smoothie", name: "Fruit smoothie", kind: .smoothie, servingMl: 350, per100Ml: Nutrients(kcal: 55, proteinG: 1, carbsG: 12.5, fatG: 0.3, fiberG: 1, sugarG: 10, waterMl: 85)),
        DrinkPreset(id: "beer", name: "Beer (5%)", kind: .beer, servingMl: 355, per100Ml: Nutrients(kcal: 43, proteinG: 0.5, carbsG: 3.6, waterMl: 92, alcoholG: Alcohol.gramsPer100Ml(abvPercent: 5))),
        DrinkPreset(id: "wine", name: "Wine (12.5%)", kind: .wine, servingMl: 150, per100Ml: Nutrients(kcal: 85, proteinG: 0.1, carbsG: 2.6, sugarG: 0.6, waterMl: 86, alcoholG: Alcohol.gramsPer100Ml(abvPercent: 12.5))),
        DrinkPreset(id: "cocktail", name: "Cocktail (15%)", kind: .cocktail, servingMl: 120, per100Ml: Nutrients(kcal: 140, carbsG: 9, sugarG: 8, waterMl: 76, alcoholG: Alcohol.gramsPer100Ml(abvPercent: 15))),
        DrinkPreset(id: "spirits", name: "Spirits (40%)", kind: .spirits, servingMl: 44, per100Ml: Nutrients(kcal: 222, waterMl: 60, alcoholG: Alcohol.gramsPer100Ml(abvPercent: 40))),
    ]

    /// The drink as a log entry's single item. For a drink, `grams` holds millilitres.
    func ingredient(volumeMl: Double? = nil) -> Ingredient {
        Ingredient.drink(name: name, kind: kind, volumeMl: volumeMl ?? servingMl, per100Ml: per100Ml)
    }
}

extension Ingredient {
    /// A drink item. `hydrationFactor` defaults to the kind's.
    static func drink(name: String, kind: DrinkKind, volumeMl: Double, per100Ml: Nutrients, hydrationFactor: Double? = nil) -> Ingredient {
        var values = per100Ml
        values.hydrationMl = 100 * min(max(hydrationFactor ?? kind.hydrationFactor, 0), 1)
        return Ingredient(name: name, grams: max(0, volumeMl), per100g: values, confidence: .high, drink: kind)
    }

    /// "mL" for a drink, "g" for food.
    var amountUnit: String { drink == nil ? "g" : "mL" }
}
