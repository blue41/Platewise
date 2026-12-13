import HealthKit
import SwiftData
import XCTest
@testable import Platewise

/// Drink by photo, end to end, with the photo analysis stubbed: no camera,
/// no network and no real photos.
@MainActor
final class DrinkPhotoFlowTests: XCTestCase {
    /// Answers with a fixed reading or error, and remembers what it was given.
    private final class StubAnalyzer: DrinkPhotoAnalyzer {
        var result: Result<DrinkReading, Error>
        private(set) var geometries: [PortionGeometry?] = []

        init(_ result: Result<DrinkReading, Error>) { self.result = result }

        func read(image: UIImage, geometry: PortionGeometry?) async throws -> DrinkReading {
            geometries.append(geometry)
            return try result.get()
        }
    }

    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let today = Calendar.current.startOfDay(for: .now)
    private let photo = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).image { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
    }

    override func setUp() async throws {
        container = try ModelContainer(for: Meal.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    override func tearDown() async throws {
        container = nil
    }

    private func storedMeals() throws -> [Meal] {
        try context.fetch(FetchDescriptor<Meal>(sortBy: [SortDescriptor(\.date)]))
    }

    private func water(_ ml: Double = 250) -> DrinkReading {
        DrinkReading(isDrink: true, name: "Water", preset: .water, container: .glass, volumeMl: ml)
    }

    private func latte() -> DrinkReading {
        DrinkReading(isDrink: true, name: "Iced latte", preset: DrinkPreset.all.first { $0.id == "latte" }!, container: .cup, volumeMl: 350)
    }

    private func model(_ result: Result<DrinkReading, Error>, geometry: PortionGeometry? = nil, isSample: Bool = false) -> (DrinkPhotoModel, StubAnalyzer) {
        let stub = StubAnalyzer(result)
        let draft = DrinkPhotoDraft(image: photo, geometry: geometry, source: .camera)
        return (DrinkPhotoModel(draft: draft, analyzer: stub, isSample: isSample), stub)
    }

    // MARK: Photo to log

    func testGlassOfWaterIsLoggedAsWaterWithNothingTyped() async throws {
        let (model, _) = model(.success(water()))
        XCTAssertEqual(model.phase, .reading)
        await model.read()
        XCTAssertEqual(model.phase, .ready)
        let drink = try XCTUnwrap(model.drink)
        XCTAssertEqual(drink.headline, "Looks like water")
        XCTAssertEqual(drink.sizeText(unit: .milliliters), "About a glass · 250 mL")
        XCTAssertTrue(try storedMeals().isEmpty, "reading a photo logs nothing")

        let logged = try XCTUnwrap(model.log(on: today, in: context))
        XCTAssertTrue(logged.isDrink)
        XCTAssertFalse(logged.isSample)
        XCTAssertEqual(logged.dishName, "Water")
        XCTAssertEqual(logged.items.first?.drink, .water)
        XCTAssertEqual(logged.items.first?.grams, 250)
        XCTAssertEqual(logged.totals.caffeineMg, 0)
        XCTAssertEqual(logged.totals.sugarG, 0)
        XCTAssertEqual(logged.totals.hydrationMl, 250, accuracy: 1e-9)
        XCTAssertNotNil(logged.photo, "the photo is kept with the entry")
        XCTAssertTrue(Calendar.current.isDateInToday(logged.date))
        XCTAssertEqual(try storedMeals().count, 1)
    }

    func testWaterPhotoWritesDietaryWaterEqualToTheLoggedVolume() async throws {
        let (model, _) = model(.success(water(330)))
        await model.read()
        let logged = try XCTUnwrap(model.log(on: today, in: context))
        let samples = HealthExport.samples(for: logged.healthRecord)
        XCTAssertEqual(samples.map(\.quantityType), [HKQuantityType(.dietaryWater)])
        XCTAssertEqual(try XCTUnwrap(samples.first).quantity.doubleValue(for: .literUnit(with: .milli)), 330, accuracy: 1e-9)

        // Editing the drink changes what Health is given; this is the existing path, unchanged.
        var items = logged.items
        items[0].grams = 500
        logged.items = items
        try context.save()
        let edited = HealthExport.samples(for: logged.healthRecord)
        XCTAssertEqual(try XCTUnwrap(edited.first).quantity.doubleValue(for: .literUnit(with: .milli)), 500, accuracy: 1e-9)
    }

    func testSizeAndTypeChangedByTapAreWhatGetsLogged() async throws {
        let (model, _) = model(.success(water()))
        await model.read()
        var drink = try XCTUnwrap(model.drink)
        drink.step(up: true, unit: .milliliters)
        drink.setKind(.coffee)
        model.drink = drink

        let logged = try XCTUnwrap(model.log(on: today, in: context))
        XCTAssertEqual(logged.items.first?.drink, .coffee)
        XCTAssertEqual(logged.items.first?.grams, 310)
        XCTAssertEqual(logged.totals.caffeineMg, 124, accuracy: 1e-9)
        XCTAssertEqual(logged.totals.hydrationMl, 310 * DrinkKind.coffee.hydrationFactor, accuracy: 1e-9)
    }

    func testDrinkIsLoggedToTheDayOnScreen() async throws {
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: today))
        let (model, _) = model(.success(latte()))
        await model.read()
        let logged = try XCTUnwrap(model.log(on: yesterday, in: context))
        XCTAssertTrue(Calendar.current.isDate(logged.date, inSameDayAs: yesterday))
        XCTAssertEqual(logged.totals.caffeineMg, 77, accuracy: 1e-9)
    }

    // MARK: Depth

    func testDepthReachesTheAnalysisWhenThePhoneHasItAndIsNotNeeded() async throws {
        let geometry = PortionGeometry(
            cameraDistanceCm: 40, tiltDegrees: 25, sceneWidthCm: 45, sceneHeightCm: 34,
            raisedAreaCm2: 50, maxHeightCm: 14, raisedVolumeMl: 480, heightGridCm: [[0, 14], [0, 0]], depthCoverage: 0.9
        )
        let (withDepth, measured) = model(.success(water()), geometry: geometry)
        await withDepth.read()
        XCTAssertEqual(measured.geometries, [geometry])
        XCTAssertEqual(withDepth.phase, .ready)

        let (without, visual) = model(.success(water()))
        await without.read()
        XCTAssertEqual(visual.geometries, [nil])
        XCTAssertEqual(without.phase, .ready, "a phone without LiDAR still gets an estimate")
    }

    // MARK: Nothing to log

    func testPhotoWithNoDrinkSaysSoAndSavesNothing() async throws {
        let nothing = DrinkReading(isDrink: false, name: "", preset: .other, container: .other, volumeMl: 0, note: "A keyboard on a desk.")
        let (model, _) = model(.success(nothing))
        await model.read()
        XCTAssertEqual(model.phase, .noDrink("A keyboard on a desk."))
        XCTAssertNil(model.drink)
        XCTAssertNil(model.log(on: today, in: context))
        XCTAssertTrue(try storedMeals().isEmpty)
    }

    func testFailureShowsTheExistingErrorAndWaterCanStillBeQuickAdded() async throws {
        let (model, stub) = model(.failure(ClaudeError.missingAPIKey))
        await model.read()
        XCTAssertEqual(model.phase, .failed("Add your Claude API key in Settings to analyse photos."))
        XCTAssertNil(model.log(on: today, in: context))
        XCTAssertTrue(try storedMeals().isEmpty)

        XCTAssertNotNil(DrinkLog.logWater(ml: 250, on: today, in: context), "the fallback the failure screen offers")
        XCTAssertEqual(try storedMeals().count, 1)

        // Try Again reads the photo afresh.
        stub.result = .success(water())
        await model.read()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(stub.geometries.count, 2)
    }

    func testNetworkErrorTextIsPassedOnAsIs() async {
        let (model, _) = model(.failure(ClaudeError.api(status: 429, type: "rate_limit_error", message: "slow down", requestID: nil)))
        await model.read()
        XCTAssertEqual(model.phase, .failed("Claude is rate limiting this key. Wait a moment and try again."))
    }

    func testOfflineShowsTheExistingErrorAndWaterAndRecentDrinksStillLog() async throws {
        // A drink logged earlier, so there is a recent chip to fall back on.
        let cola = try XCTUnwrap(DrinkPreset.all.first { $0.id == "cola" })
        XCTAssertNotNil(DrinkLog.log(cola.ingredient(), on: today, in: context))

        let offline = ClaudeError.network("The Internet connection appears to be offline.")
        let (model, _) = model(.failure(offline))
        await model.read()
        XCTAssertEqual(model.phase, .failed("Could not reach Claude. The Internet connection appears to be offline."))
        XCTAssertNil(model.log(on: today, in: context), "nothing is saved from a failed photo")
        XCTAssertEqual(try storedMeals().count, 1)

        // What the failure screen and the water card still offer, with no network involved.
        XCTAssertNotNil(DrinkLog.logWater(ml: 250, on: today, in: context))
        let recents = DrinkLog.recents(in: try storedMeals(), unit: .milliliters)
        XCTAssertEqual(recents.map(\.name), ["Cola"])
        XCTAssertNotNil(DrinkLog.log(RecentDrinks.again(recents[0]), on: today, in: context))
        XCTAssertEqual(try storedMeals().count, 3)
    }

    func testNoKeyNeverReachesTheNetworkAndSaysSo() async throws {
        // The real analyzer, with no key saved: it must stop before any request.
        try XCTSkipIf(APIKeyStore.hasKey, "a key is saved in this simulator")
        let draft = DrinkPhotoDraft(image: photo, geometry: nil, source: .camera)
        let model = DrinkPhotoModel(draft: draft, analyzer: ClaudeDrinkPhotoAnalyzer(), isSample: false)
        await model.read()
        XCTAssertEqual(model.phase, .failed("Add your Claude API key in Settings to analyse photos."))
    }

    // MARK: Samples

    func testCannedAnswersAreSavedAsSampleDataAndStayOutOfTheTotals() async throws {
        let (model, _) = model(.success(water()), isSample: true)
        await model.read()
        let logged = try XCTUnwrap(model.log(on: today, in: context))
        XCTAssertTrue(logged.isSample)
        XCTAssertTrue(try storedMeals().counted.isEmpty)
        XCTAssertTrue(DrinkLog.recents(in: try storedMeals(), unit: .milliliters).isEmpty)
    }

    func testLaunchArgumentPicksTheSampleForTheConfirmScreen() async throws {
        XCTAssertNil(SampleDrink.scenario(in: ["Platewise"]))
        XCTAssertEqual(SampleDrink.scenario(in: ["Platewise", "-sampleDrinkConfirm"]), .water)
        XCTAssertEqual(SampleDrink.scenario(in: ["Platewise", "-sampleDrinkConfirm", "latte"]), .latte)
        XCTAssertEqual(SampleDrink.scenario(in: ["Platewise", "-sampleDrinkConfirm", "-demoAnalyzer"]), .water)
        XCTAssertEqual(SampleDrink.scenario(in: ["Platewise", "-sampleDrinkConfirm", "none"]), SampleDrink.Scenario.none)

        for scenario in SampleDrink.Scenario.allCases {
            let draft = SampleDrink.draft(scenario)
            XCTAssertEqual(draft.source, .sample)
            XCTAssertGreaterThan(draft.image.size.width, 0)
            XCTAssertTrue(DrinkPhotoAnalyzerFactory.isSample(draft))
        }

        let water = DrinkPhotoModel(draft: SampleDrink.draft(.water), analyzer: SampleDrinkPhotoAnalyzer(scenario: .water, delay: 0))
        await water.read()
        XCTAssertEqual(water.drink?.headline, "Looks like water")
        XCTAssertEqual(water.drink?.sizeText(unit: .milliliters), "About a glass · 250 mL")
        XCTAssertTrue(water.isSample)

        let none = DrinkPhotoModel(draft: SampleDrink.draft(.none), analyzer: SampleDrinkPhotoAnalyzer(scenario: .none, delay: 0))
        await none.read()
        guard case .noDrink = none.phase else { return XCTFail("\(none.phase)") }

        let failed = DrinkPhotoModel(draft: SampleDrink.draft(.error), analyzer: SampleDrinkPhotoAnalyzer(scenario: .error, delay: 0))
        await failed.read()
        guard case .failed = failed.phase else { return XCTFail("\(failed.phase)") }
    }

    // MARK: Recent drinks and Undo

    func testRecentDrinkIsLoggedAgainWithTheSameTypeAndVolumeAndUndoRemovesIt() async throws {
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: today))
        let (model, _) = model(.success(latte()))
        await model.read()
        XCTAssertNotNil(model.log(on: yesterday, in: context))

        let recents = DrinkLog.recents(in: try storedMeals(), unit: .milliliters)
        XCTAssertEqual(recents.map(\.name), ["Iced latte"])

        let again = try XCTUnwrap(DrinkLog.log(RecentDrinks.again(recents[0]), on: today, in: context))
        XCTAssertTrue(Calendar.current.isDateInToday(again.date))
        XCTAssertEqual(again.items.first?.drink, .coffee)
        XCTAssertEqual(again.items.first?.grams, 350)
        XCTAssertEqual(again.totals.caffeineMg, 77, accuracy: 1e-9)
        XCTAssertEqual(try storedMeals().count, 2)
        XCTAssertEqual(DrinkWords.logged(try XCTUnwrap(again.items.first), unit: .milliliters), "Logged 350 mL of iced latte")
        XCTAssertEqual(DrinkLog.recents(in: try storedMeals(), unit: .milliliters).count, 1, "the same drink is one chip")

        XCTAssertTrue(DrinkLog.undo(again, in: context))
        let left = try storedMeals()
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(Calendar.current.isDate(try XCTUnwrap(left.first).date, inSameDayAs: yesterday))
    }

    func testQuickAddWaterIsNotRepeatedAsARecentDrinkButOtherWaterIs() throws {
        XCTAssertNotNil(DrinkLog.logWater(ml: 250, on: today, in: context))
        XCTAssertNotNil(DrinkLog.logWater(ml: 500, on: today, in: context))
        XCTAssertTrue(DrinkLog.recents(in: try storedMeals(), unit: .milliliters).isEmpty, "the +250 and +500 buttons already do this")

        XCTAssertNotNil(DrinkLog.logWater(ml: 750, on: today, in: context))
        let recents = DrinkLog.recents(in: try storedMeals(), unit: .milliliters)
        XCTAssertEqual(recents.map(\.grams), [750])
        XCTAssertEqual(DrinkWords.logged(recents[0], unit: .milliliters), "Logged 750 mL of water")
        XCTAssertEqual(DrinkWords.logged(recents[0], unit: .fluidOunces), "Logged 25.4 fl oz of water")
    }

    func testRecentDrinksAreCappedAtFiveAndFourteenDays() throws {
        let presets = ["latte", "cola", "blackTea", "orangeJuice", "milk", "beer"].compactMap { id in DrinkPreset.all.first { $0.id == id } }
        for (offset, preset) in presets.enumerated() {
            let day = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -offset, to: today))
            XCTAssertNotNil(DrinkLog.log(preset.ingredient(), on: day, in: context))
        }
        let old = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -20, to: today))
        XCTAssertNotNil(DrinkLog.log(DrinkPreset.typical(for: .wine).ingredient(), on: old, in: context))

        let recents = DrinkLog.recents(in: try storedMeals(), unit: .milliliters)
        XCTAssertEqual(recents.map(\.name), ["Latte", "Cola", "Black tea", "Orange juice", "Whole milk"])
    }

    // MARK: Units

    func testSizeChipsFollowTheVolumeSetting() async throws {
        let (model, _) = model(.success(water(VolumeUnit.fluidOunces.ml(from: 8))))
        await model.read()
        let drink = try XCTUnwrap(model.drink)
        XCTAssertEqual(drink.sizes(unit: .fluidOunces).map { VolumeUnit.fluidOunces.text(ml: $0) }, ["6 fl oz", "8 fl oz", "12 fl oz"])
        XCTAssertEqual(drink.sizes(unit: .milliliters).map { VolumeUnit.milliliters.text(ml: $0) }, ["200 mL", "250 mL", "350 mL"])
        XCTAssertEqual(drink.sizeText(unit: .fluidOunces), "About a glass · 8 fl oz")
        XCTAssertTrue(drink.isSelected(sizeMl: drink.sizes(unit: .fluidOunces)[1]))
    }
}
