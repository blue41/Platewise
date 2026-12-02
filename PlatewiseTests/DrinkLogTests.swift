import HealthKit
import SwiftData
import XCTest
@testable import Platewise

/// Logs water and drinks through the same functions the Today screen calls,
/// against a store that lives in memory.
@MainActor
final class DrinkLogTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let today = Calendar.current.startOfDay(for: .now)

    override func setUp() async throws {
        container = try ModelContainer(for: Meal.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    override func tearDown() async throws {
        container = nil
    }

    private func storedMeals() throws -> [Meal] {
        try context.fetch(FetchDescriptor<Meal>(sortBy: [SortDescriptor(\.date)]))
    }

    func testQuickAddWaterIsLoggedAndMovesTheDayTowardItsGoal() throws {
        XCTAssertNotNil(DrinkLog.logWater(ml: 250, on: today, in: context))
        XCTAssertNotNil(DrinkLog.logWater(ml: 500, on: today, in: context))

        let meals = try storedMeals()
        XCTAssertEqual(meals.count, 2)
        XCTAssertTrue(meals.allSatisfy(\.isDrink))
        XCTAssertTrue(meals.allSatisfy { Calendar.current.isDateInToday($0.date) })
        XCTAssertEqual(meals.first?.dishName, "Water")
        XCTAssertEqual(meals.first?.items.first?.drink, .water)

        let totals = meals.counted.reduce(Nutrients.zero) { $0 + $1.totals }
        XCTAssertEqual(totals.hydrationMl, 750, accuracy: 1e-9)
        XCTAssertEqual(totals.kcal, 0)
        XCTAssertEqual(WaterGoal.progress(hydrationMl: totals.hydrationMl, goalMl: WaterGoal.defaultMl), 0.375, accuracy: 1e-9)
    }

    func testPresetDrinkFeedsCaffeineSugarAndCalories() throws {
        let latte = try XCTUnwrap(DrinkPreset.all.first { $0.id == "latte" })
        let logged = try XCTUnwrap(DrinkLog.log(latte.ingredient(), on: today, in: context))

        XCTAssertTrue(logged.isDrink)
        XCTAssertFalse(logged.isSample)
        XCTAssertEqual(logged.totals.kcal, 175, accuracy: 1e-9)
        XCTAssertEqual(logged.totals.caffeineMg, 77, accuracy: 1e-9)
        XCTAssertEqual(logged.totals.sugarG, 14.7, accuracy: 1e-9)
        XCTAssertEqual(logged.totals.hydrationMl, 280, accuracy: 1e-9)
        XCTAssertEqual(try storedMeals().count, 1)
    }

    func testDrinkIsLoggedToTheDayOnScreen() throws {
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: today))
        let logged = try XCTUnwrap(DrinkLog.logWater(ml: 250, on: yesterday, in: context))
        XCTAssertTrue(Calendar.current.isDate(logged.date, inSameDayAs: yesterday))
    }

    func testNothingIsLoggedForAnEmptyAmount() throws {
        XCTAssertNil(DrinkLog.logWater(ml: 0, on: today, in: context))
        XCTAssertTrue(try storedMeals().isEmpty)
    }

    func testEditingADrinksVolumeChangesItsTotals() throws {
        let logged = try XCTUnwrap(DrinkLog.logWater(ml: 250, on: today, in: context))
        var items = logged.items
        items[0].grams = 600
        logged.items = items
        try context.save()
        XCTAssertEqual(try storedMeals().first?.totals.hydrationMl ?? 0, 600, accuracy: 1e-9)
    }

    func testSampleDrinkIsLeftOutOfTheTotals() {
        let demo = Meal(analysis: DemoDrink.analysis, photo: nil, geometry: nil, isSample: true, isDrink: DemoDrink.analysis.isDrinkOnly)
        XCTAssertTrue(demo.isDrink)
        XCTAssertTrue([demo].counted.isEmpty)
        XCTAssertEqual(demo.totals.hydrationMl, 350 * DrinkKind.coffee.hydrationFactor, accuracy: 1e-9)
    }

    // MARK: Apple Health

    private func liters(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit, in samples: [HKQuantitySample]) -> Double? {
        samples.first { $0.quantityType == HKQuantityType(identifier) }?.quantity.doubleValue(for: unit)
    }

    func testWaterEntryIsWrittenToHealthAsDietaryWater() throws {
        let water = try XCTUnwrap(DrinkLog.logWater(ml: 250, on: today, in: context))
        let samples = HealthExport.samples(for: water.healthRecord)

        XCTAssertEqual(samples.map(\.quantityType), [HKQuantityType(.dietaryWater)], "plain water has nothing else to write")
        XCTAssertEqual(try XCTUnwrap(liters(.dietaryWater, unit: .liter(), in: samples)), 0.25, accuracy: 1e-9)
        XCTAssertEqual(HealthExport.correlation(for: water.healthRecord)?.metadata?[HKMetadataKeyFoodType] as? String, "Water")
    }

    func testDrinkEntryWritesCaffeineSugarEnergyAndItsFluid() throws {
        let cola = try XCTUnwrap(DrinkPreset.all.first { $0.id == "cola" })
        let logged = try XCTUnwrap(DrinkLog.log(cola.ingredient(), on: today, in: context))
        let samples = HealthExport.samples(for: logged.healthRecord)

        XCTAssertEqual(try XCTUnwrap(liters(.dietaryEnergyConsumed, unit: .kilocalorie(), in: samples)), 149.1, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(liters(.dietarySugar, unit: .gram(), in: samples)), 37.63, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(liters(.dietaryCaffeine, unit: .gramUnit(with: .milli), in: samples)), 34.08, accuracy: 1e-6)
        // Health gets the fluid in the drink, not the share that counts toward the goal.
        XCTAssertEqual(try XCTUnwrap(liters(.dietaryWater, unit: .literUnit(with: .milli), in: samples)), 355 * 0.89, accuracy: 1e-6)
    }

    func testAlcoholIsNotWrittenToHealth() throws {
        let beer = try XCTUnwrap(DrinkPreset.all.first { $0.id == "beer" })
        let logged = try XCTUnwrap(DrinkLog.log(beer.ingredient(), on: today, in: context))
        XCTAssertGreaterThan(logged.totals.alcoholG, 0)
        let samples = HealthExport.samples(for: logged.healthRecord)
        XCTAssertTrue(samples.allSatisfy { $0.quantityType.identifier.hasPrefix("HKQuantityTypeIdentifierDietary") })
        XCTAssertEqual(samples.count, 4, "energy, protein, carbs and water")
    }
}
