import HealthKit
import XCTest
@testable import Platewise

final class HealthExportTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(_ totals: Nutrients, name: String = "Salmon bowl") -> HealthMealRecord {
        HealthMealRecord(id: UUID(), date: date, name: name, totals: totals)
    }

    private func value(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit, in samples: [HKQuantitySample]) -> Double? {
        samples.first { $0.quantityType == HKQuantityType(identifier) }?.quantity.doubleValue(for: unit)
    }

    func testEveryNutrientBecomesASampleInItsOwnUnit() throws {
        let totals = Nutrients(kcal: 618, proteinG: 38.5, carbsG: 58, fatG: 26, fiberG: 4, sugarG: 1.7, sodiumMg: 125)
        let samples = HealthExport.samples(for: record(totals))

        XCTAssertEqual(samples.count, 7)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryEnergyConsumed, unit: .kilocalorie(), in: samples)), 618, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryProtein, unit: .gram(), in: samples)), 38.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryCarbohydrates, unit: .gram(), in: samples)), 58, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryFatTotal, unit: .gram(), in: samples)), 26, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryFiber, unit: .gram(), in: samples)), 4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(value(.dietarySugar, unit: .gram(), in: samples)), 1.7, accuracy: 0.001)
        // Sodium is stored in milligrams; Health must not read it as grams.
        XCTAssertEqual(try XCTUnwrap(value(.dietarySodium, unit: .gram(), in: samples)), 0.125, accuracy: 0.000001)
    }

    func testCorrelationCarriesTheMealIdentityAndTime() throws {
        let meal = record(Nutrients(kcal: 300, proteinG: 10))
        let correlation = try XCTUnwrap(HealthExport.correlation(for: meal))

        XCTAssertEqual(correlation.correlationType, HKCorrelationType(.food))
        XCTAssertEqual(correlation.objects.count, 2)
        XCTAssertEqual(correlation.startDate, date)
        XCTAssertEqual(correlation.endDate, date)
        XCTAssertEqual(correlation.metadata?[HKMetadataKeyExternalUUID] as? String, meal.id.uuidString)
        XCTAssertEqual(correlation.metadata?[HKMetadataKeyFoodType] as? String, "Salmon bowl")
        for sample in correlation.objects {
            XCTAssertEqual(sample.metadata?[HKMetadataKeyExternalUUID] as? String, meal.id.uuidString)
            XCTAssertEqual(sample.startDate, date)
        }
    }

    func testEmptyAndInvalidValuesAreLeftOut() {
        let totals = Nutrients(kcal: 120, proteinG: 0, carbsG: -3, fatG: .nan, fiberG: .infinity, sugarG: 0, sodiumMg: 0)
        let samples = HealthExport.samples(for: record(totals))
        XCTAssertEqual(samples.map(\.quantityType), [HKQuantityType(.dietaryEnergyConsumed)])

        XCTAssertNil(HealthExport.correlation(for: record(.zero)))
    }

    func testOnlyAllowedCategoriesAreWritten() throws {
        let totals = Nutrients(kcal: 500, proteinG: 20, carbsG: 40, fatG: 15, fiberG: 3, sugarG: 5, sodiumMg: 300)
        let energyOnly: (HKQuantityType) -> Bool = { $0 == HKQuantityType(.dietaryEnergyConsumed) }

        let correlation = try XCTUnwrap(HealthExport.correlation(for: record(totals), allowed: energyOnly))
        XCTAssertEqual(correlation.objects.count, 1)
        XCTAssertNil(HealthExport.correlation(for: record(totals), allowed: { _ in false }))
    }

    func testFinerBreakdownUsesTheRightUnits() throws {
        var totals = Nutrients(kcal: 90)
        totals.caffeineMg = 75
        totals.waterMl = 300
        totals.vitaminDMcg = 13
        totals.potassiumMg = 384
        totals.saturatedFatG = 4.2
        let samples = HealthExport.samples(for: record(totals))

        XCTAssertEqual(samples.count, 6)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryCaffeine, unit: .gram(), in: samples)), 0.075, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryWater, unit: .liter(), in: samples)), 0.3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryVitaminD, unit: .gram(), in: samples)), 0.000013, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryPotassium, unit: .gram(), in: samples)), 0.384, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(value(.dietaryFatSaturated, unit: .gram(), in: samples)), 4.2, accuracy: 1e-9)
    }

    func testOnlyActiveEnergyRaisesTheBudget() {
        XCTAssertEqual(HealthReader.budget(goal: 2000, activeKcal: 350, addActive: true), 2350)
        XCTAssertEqual(HealthReader.budget(goal: 2000, activeKcal: 350, addActive: false), 2000)
        XCTAssertEqual(HealthReader.budget(goal: 2000, activeKcal: nil, addActive: true), 2000)
        XCTAssertEqual(HealthReader.budget(goal: 2000, activeKcal: -50, addActive: true), 2000)
        XCTAssertEqual(HealthReader.budget(goal: 2000, activeKcal: .nan, addActive: true), 2000)
    }

    func testOverlappingSleepIsCountedOnce() {
        func interval(_ start: Double, _ end: Double) -> DateInterval {
            DateInterval(start: date.addingTimeInterval(start * 3600), end: date.addingTimeInterval(end * 3600))
        }
        // A phone and a watch both recorded 0-4 h; then a separate 5-7 h block, given out of order.
        let hours = HealthReader.coveredDuration([interval(5, 7), interval(0, 4), interval(1, 3), interval(3.5, 4)]) / 3600
        XCTAssertEqual(hours, 6, accuracy: 1e-9)
        XCTAssertEqual(HealthReader.coveredDuration([]), 0)
    }

    func testSleepWindowIsTheNightBeforeTheDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let afternoon = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00 UTC
        let window = HealthReader.sleepWindow(endingOn: afternoon, calendar: calendar)
        let midnight = calendar.startOfDay(for: afternoon)
        XCTAssertEqual(window.start, midnight.addingTimeInterval(-12 * 3600))
        XCTAssertEqual(window.end, midnight.addingTimeInterval(12 * 3600))
    }

    func testAsksToWriteNutritionOnly() {
        XCTAssertEqual(HealthExport.shareTypes.count, 23)
        // Alcohol and the hydration credit have no dietary type in Health and stay in the app.
        let appOnly: Set<PartialKeyPath<Nutrients>> = [\Nutrients.alcoholG, \Nutrients.hydrationMl]
        let written = Set(HealthExport.nutrientTypes.map { $0.value as PartialKeyPath<Nutrients> })
        XCTAssertEqual(written, Set(Nutrients.amounts.map { $0 as PartialKeyPath<Nutrients> }).subtracting(appOnly), "every other stored amount is written to Health")
        XCTAssertTrue(HealthExport.shareTypes.allSatisfy { $0.identifier.hasPrefix("HKQuantityTypeIdentifierDietary") })
    }

    func testDemoMealIsMarkedAsSample() {
        XCTAssertFalse(Meal(analysis: DemoMeal.analysis, photo: nil, geometry: nil).isSample)

        let sample = Meal(analysis: DemoMeal.analysis, photo: nil, geometry: nil, isSample: true)
        XCTAssertTrue(sample.isSample)
        XCTAssertEqual(sample.healthRecord.totals.kcal, DemoMeal.analysis.totals.kcal, accuracy: 0.001)
        XCTAssertEqual(sample.healthRecord.name, DemoMeal.analysis.dishName)
    }
}
