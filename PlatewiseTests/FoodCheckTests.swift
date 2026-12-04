import SwiftData
import XCTest
@testable import Platewise

/// Photo check mode: a verdict when asked for, and nothing logged by looking.
@MainActor
final class FoodCheckModeTests: XCTestCase {
    func testDemoCheckComesBackWithAVerdictAndTheSameFacts() async throws {
        let draft = DemoMeal.checkDraft
        XCTAssertEqual(draft.purpose, .check)

        let result = try await AnalyzerFactory.make(for: draft)
            .analyze(image: draft.image, geometry: draft.geometry, note: nil, purpose: draft.purpose)
        let verdict = try XCTUnwrap(result.assessment)
        XCTAssertEqual(verdict.rating, .healthy)
        XCTAssertFalse(verdict.headline.isEmpty)
        XCTAssertFalse(verdict.suggestions.isEmpty)
        XCTAssertEqual(result.totals.kcal, DemoMeal.analysis.totals.kcal, accuracy: 0.001)
        XCTAssertEqual(result.items, DemoMeal.analysis.items)
    }

    func testLoggingAnalysisHasNoVerdict() async throws {
        let draft = DemoMeal.draft
        XCTAssertEqual(draft.purpose, .log)
        let result = try await AnalyzerFactory.make(for: draft)
            .analyze(image: draft.image, geometry: draft.geometry, note: nil, purpose: draft.purpose)
        XCTAssertNil(result.assessment)
    }

    func testCheckingLogsNothingAndLoggingFromACheckKeepsTheFacts() async throws {
        let container = try ModelContainer(for: Meal.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let draft = DemoMeal.checkDraft
        let result = try await AnalyzerFactory.make(for: draft)
            .analyze(image: draft.image, geometry: draft.geometry, note: nil, purpose: draft.purpose)
        XCTAssertTrue(try context.fetch(FetchDescriptor<Meal>()).isEmpty, "running a check writes nothing to the log")

        // What "Log It" stores: the same breakdown, marked as sample for the demo.
        let meal = Meal(analysis: result, photo: nil, geometry: draft.geometry, isSample: draft.source.isDemo)
        context.insert(meal)
        try context.save()
        let stored = try XCTUnwrap(try context.fetch(FetchDescriptor<Meal>()).first)
        XCTAssertEqual(stored.totals.kcal, result.totals.kcal, accuracy: 0.001)
        XCTAssertTrue(stored.isSample)
        XCTAssertFalse(stored.isDrink)
    }

    func testRatingsHaveDistinctLabels() {
        XCTAssertEqual(Set(HealthRating.allCases.map(\.label)).count, 3)
        XCTAssertEqual(Set(HealthRating.allCases.map(\.symbolName)).count, 3)
    }
}
