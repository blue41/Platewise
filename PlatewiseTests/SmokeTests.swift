import XCTest
@testable import Platewise

final class SmokeTests: XCTestCase {
    func testMealStoresAndRestoresIngredients() {
        let meal = Meal(analysis: DemoMeal.analysis, photo: nil, geometry: DemoMeal.geometry)
        XCTAssertEqual(meal.items.count, DemoMeal.analysis.items.count)
        XCTAssertEqual(meal.totals.kcal, DemoMeal.analysis.totals.kcal, accuracy: 0.001)
        XCTAssertEqual(meal.geometry, DemoMeal.geometry)

        var items = meal.items
        items[0].grams = 0
        meal.items = items
        XCTAssertLessThan(meal.totals.kcal, DemoMeal.analysis.totals.kcal)
    }

    func testUploadImageIsDownscaledAndUpright() throws {
        let data = try XCTUnwrap(DemoMeal.image.jpegData(maxLongEdge: 800, quality: 0.8))
        let image = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(max(image.size.width, image.size.height) * image.scale, 800, accuracy: 1)
        XCTAssertEqual(image.imageOrientation, .up)
    }

    func testDemoGeometryGridMatchesPortraitPhoto() {
        XCTAssertEqual(DemoMeal.geometry.heightGridCm.count, 8)
        XCTAssertTrue(DemoMeal.geometry.heightGridCm.allSatisfy { $0.count == 6 })
    }
}
