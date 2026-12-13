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
        photo: Data? = nil,
        isSample: Bool = false,
        engine: AnalysisEngine? = nil,
        failures: SaveFailures? = nil,
        now: Date = .now
    ) -> Meal? {
        guard item.grams > 0 else { return nil }
        let failures = failures ?? .shared
        let meal = Meal.drink(item, date: LogDate.forMeal(loggedOn: day, now: now), isSample: isSample, photo: photo, engine: engine)
        context.insert(meal)
        guard failures.attempt("Logging this drink", context.save) == nil else {
            context.delete(meal)
            return nil
        }
        HealthSync.shared.upsert(meal)
        return meal
    }

    /// Takes a drink back out of the log and out of Apple Health. Returns false,
    /// after reporting it, when the delete fails; the drink then stays logged.
    @discardableResult
    static func undo(_ meal: Meal, in context: ModelContext, failures: SaveFailures? = nil) -> Bool {
        let failures = failures ?? .shared
        let id = meal.id
        context.delete(meal)
        guard failures.attempt("Undoing this drink", context.save) == nil else {
            context.rollback()
            return false
        }
        HealthSync.shared.remove(mealID: id)
        return true
    }

    /// The drinks offered for one-tap logging again: real entries only, and not
    /// plain water in a size the quick-add buttons already cover.
    static func recents(in meals: [Meal], unit: VolumeUnit, now: Date = .now) -> [Ingredient] {
        let cutoff = now.addingTimeInterval(-Double(RecentDrinks.days + 1) * 86_400)
        let logged = meals.filter { $0.isDrink && !$0.isSample && $0.date > cutoff }.compactMap { meal in
            meal.items.first.map { LoggedDrink(item: $0, date: meal.date) }
        }
        let quickAdds = unit.quickAdds.map(unit.ml(from:))
        return RecentDrinks.recent(from: logged, now: now) { item in
            item.drink == .water && item.name == DrinkPreset.water.name && quickAdds.contains { abs($0 - item.grams) < 0.5 }
        }
    }

    /// The quick-add buttons: plain water.
    @discardableResult
    static func logWater(ml: Double, on day: Date, in context: ModelContext, failures: SaveFailures? = nil, now: Date = .now) -> Meal? {
        log(DrinkPreset.water.ingredient(volumeMl: ml), on: day, in: context, failures: failures, now: now)
    }
}
