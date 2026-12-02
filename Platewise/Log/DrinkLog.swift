import SwiftData
import SwiftUI

extension VolumeUnit {
    /// The unit chosen in Settings; "Automatic" follows the phone's region.
    static func current(setting: String) -> VolumeUnit {
        resolve(setting: setting, usesUSMeasures: Locale.current.measurementSystem == .us)
    }

    static let settingKey = "volumeUnit"
}

extension DrinkKind {
    var symbolName: String {
        switch self {
        case .water, .sparklingWater: return "drop.fill"
        case .coffee, .tea: return "mug.fill"
        case .beer, .wine, .cocktail, .spirits: return "wineglass.fill"
        default: return "cup.and.saucer.fill"
        }
    }
}

enum WaterSettings {
    static let goalKey = "waterGoalMl"
}

extension Nutrients {
    /// "1.3 drinks", using the standard drink of the phone's region.
    var standardDrinksText: String {
        let drinks = Alcohol.standardDrinks(grams: alcoholG, regionCode: Locale.current.region?.identifier).shortText
        return "\(drinks) \(drinks == "1" ? "drink" : "drinks")"
    }

    /// "1.3 drinks · 18 g".
    var alcoholText: String { "\(standardDrinksText) · \(alcoholG.shortText) g" }
}

/// Logging water and other drinks. A drink is stored as a `Meal` marked as a
/// drink, so editing, deleting and Apple Health work exactly as for meals.
@MainActor
enum DrinkLog {
    /// Saves one drink to the day on screen. Returns nil, after reporting it, when the save fails.
    @discardableResult
    static func log(
        _ item: Ingredient,
        on day: Date,
        in context: ModelContext,
        failures: SaveFailures? = nil,
        now: Date = .now
    ) -> Meal? {
        guard item.grams > 0 else { return nil }
        let failures = failures ?? .shared
        let meal = Meal.drink(item, date: LogDate.forMeal(loggedOn: day, now: now))
        context.insert(meal)
        guard failures.attempt("Logging this drink", context.save) == nil else {
            context.delete(meal)
            return nil
        }
        HealthSync.shared.upsert(meal)
        return meal
    }

    /// The quick-add buttons: plain water.
    @discardableResult
    static func logWater(ml: Double, on day: Date, in context: ModelContext, failures: SaveFailures? = nil, now: Date = .now) -> Meal? {
        log(DrinkPreset.water.ingredient(volumeMl: ml), on: day, in: context, failures: failures, now: now)
    }
}
