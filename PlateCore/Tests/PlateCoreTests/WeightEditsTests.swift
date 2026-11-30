import XCTest
@testable import PlateCore

final class WeightEditsTests: XCTestCase {
    private func item(_ name: String, _ grams: Double) -> Ingredient {
        Ingredient(name: name, grams: grams, per100g: Nutrients(kcal: 100))
    }

    func testEditedWeightSurvivesReanalysisByName() {
        let original = [item("Steamed white rice", 180), item("Lemon wedge", 15)]
        var shown = original
        shown[1].grams = 60

        // A real re-analysis returns new ids, and may change case or spacing.
        let fresh = [item("Brown rice", 170), item("lemon  wedge", 14)]
        XCTAssertTrue(Set(fresh.map(\.id)).isDisjoint(with: original.map(\.id)))

        let carried = WeightCarryOver(fresh: fresh, shown: shown, original: original)
        XCTAssertEqual(carried.items.map(\.grams), [170, 60])
        XCTAssertEqual(carried.items.map(\.id), fresh.map(\.id))
        XCTAssertEqual(carried.kept, 1)
        XCTAssertTrue(carried.dropped.isEmpty)
    }

    func testUneditedWeightsFollowTheNewAnalysis() {
        let original = [item("Rice", 180), item("Salmon", 140)]
        let fresh = [item("Rice", 220), item("Salmon", 120)]
        let carried = WeightCarryOver(fresh: fresh, shown: original, original: original)
        XCTAssertEqual(carried.items, fresh)
        XCTAssertEqual(carried.kept, 0)
    }

    func testEditForAnIngredientNoLongerListedIsReported() {
        let original = [item("White rice", 180)]
        var shown = original
        shown[0].grams = 250
        let fresh = [item("Brown rice", 170)]

        let carried = WeightCarryOver(fresh: fresh, shown: shown, original: original)
        XCTAssertEqual(carried.items, fresh)
        XCTAssertEqual(carried.kept, 0)
        XCTAssertEqual(carried.dropped.map(\.name), ["White rice"])
        XCTAssertEqual(carried.dropped.map(\.grams), [250])
    }

    func testEditIsKeptAcrossASecondReanalysis() {
        let first = [item("Lemon wedge", 15)]
        var shown = first
        shown[0].grams = 60

        let second = [item("Lemon wedge", 15)]
        let afterSecond = WeightCarryOver(fresh: second, shown: shown, original: first)
        // The screen now holds the carried list; the baseline is the raw second result.
        let third = [item("Lemon wedge", 12)]
        let afterThird = WeightCarryOver(fresh: third, shown: afterSecond.items, original: second)
        XCTAssertEqual(afterThird.items.map(\.grams), [60])
    }

    func testTwoIngredientsWithTheSameNameEachKeepTheirOwnEdit() {
        let original = [item("Egg", 50), item("Egg", 50)]
        var shown = original
        shown[0].grams = 60
        shown[1].grams = 70
        let fresh = [item("Egg", 55), item("Egg", 55)]

        let carried = WeightCarryOver(fresh: fresh, shown: shown, original: original)
        XCTAssertEqual(carried.items.map(\.grams), [60, 70])
        XCTAssertEqual(carried.kept, 2)
    }

    func testFirstAnalysisHasNothingToCarry() {
        let fresh = [item("Rice", 180)]
        XCTAssertEqual(WeightCarryOver(fresh: fresh, shown: [], original: []).items, fresh)
    }
}
