import XCTest
@testable import PlateCore

final class OnDeviceTests: XCTestCase {
    // MARK: Availability and choice

    func testEachUnavailableReasonHasItsMessage() {
        XCTAssertEqual(OnDeviceAvailability.deviceNotEligible.reason, "This iPhone doesn't support Apple Intelligence.")
        XCTAssertEqual(OnDeviceAvailability.appleIntelligenceNotEnabled.reason, "Turn on Apple Intelligence in Settings to use on-device analysis.")
        XCTAssertEqual(OnDeviceAvailability.modelNotReady.reason, "The on-device model is still downloading.")
        XCTAssertEqual(OnDeviceAvailability.otherReason.reason, "On-device analysis isn't available on this iPhone right now.")
        XCTAssertNotEqual(OnDeviceAvailability.otherReason.reason, OnDeviceAvailability.modelNotReady.reason, "an unknown reason is not reported as downloading")
        XCTAssertTrue(OnDeviceAvailability.otherReason.showsToggle)
        XCTAssertFalse(OnDeviceAvailability.otherReason.canRun)
        XCTAssertEqual(OnDeviceError.unavailable(.otherReason).errorDescription, "On-device analysis isn't available on this iPhone right now.")
        XCTAssertNil(OnDeviceAvailability.available.reason)
        XCTAssertNil(OnDeviceAvailability.unsupportedOS.reason)
    }

    func testToggleIsHiddenOnlyBelowIOS27AndUsableOnlyWhenAvailable() {
        for availability in OnDeviceAvailability.allCases {
            XCTAssertEqual(availability.showsToggle, availability != .unsupportedOS, "\(availability)")
            XCTAssertEqual(availability.canRun, availability == .available, "\(availability)")
        }
    }

    func testClaudeIsTheEngineUntilOnDeviceIsTurnedOn() {
        for availability in OnDeviceAvailability.allCases {
            XCTAssertEqual(EngineChoice.engine(wantsOnDevice: false, availability: availability), .claude, "\(availability)")
        }
        XCTAssertEqual(EngineChoice.engine(wantsOnDevice: true, availability: .available), .onDevice)
        XCTAssertEqual(EngineChoice.engine(wantsOnDevice: true, availability: .unsupportedOS), .claude, "below iOS 27 nothing changes")
        // Turned on but not usable right now: still on-device, so the photo is not sent to Claude unasked.
        XCTAssertEqual(EngineChoice.engine(wantsOnDevice: true, availability: .modelNotReady), .onDevice)
        XCTAssertEqual(EngineChoice.engine(wantsOnDevice: true, availability: .appleIntelligenceNotEnabled), .onDevice)
    }

    func testBadgesAndStoredNames() {
        XCTAssertEqual(AnalysisEngine.claude.badge, "Claude")
        XCTAssertEqual(AnalysisEngine.onDevice.badge, "On-device")
        XCTAssertEqual(AnalysisEngine(rawValue: "on_device"), .onDevice)
        XCTAssertEqual(AnalysisEngine(rawValue: "claude"), .claude)
        XCTAssertFalse(AnalysisEngine.onDevice.spokenLabel.isEmpty)
    }

    // MARK: Fallback offer

    func testTryWithClaudeIsOfferedOnFailureNothingFoundAndLowConfidence() {
        XCTAssertEqual(ClaudeFallback.offer(engine: .onDevice, failure: "It broke."), .failed("It broke."))
        XCTAssertEqual(ClaudeFallback.offer(engine: .onDevice, found: false, confidence: .medium), .nothingFound)
        XCTAssertEqual(ClaudeFallback.offer(engine: .onDevice, found: true, confidence: .low), .lowConfidence)
        XCTAssertEqual(ClaudeFallback.lowConfidence.message, "Not sure about this one.")
        XCTAssertNil(ClaudeFallback.offer(engine: .onDevice, found: true, confidence: .medium))
        XCTAssertNil(ClaudeFallback.offer(engine: .onDevice, found: true, confidence: .high))
    }

    func testNoFallbackIsOfferedForClaudesOwnResultsOrCannedOnes() {
        XCTAssertNil(ClaudeFallback.offer(engine: .claude, failure: "It broke."))
        XCTAssertNil(ClaudeFallback.offer(engine: .claude, found: true, confidence: .low))
        XCTAssertNil(ClaudeFallback.offer(engine: nil, found: false, confidence: .low))
    }

    func testFallbackButtonSaysWhatIsNeeded() {
        XCTAssertEqual(ClaudeFallback.buttonTitle(hasKey: true), "Try with Claude")
        XCTAssertEqual(ClaudeFallback.buttonTitle(hasKey: false), "Add a Claude key to try Claude")
    }

    func testUnavailableErrorUsesTheReason() {
        XCTAssertEqual(OnDeviceError.unavailable(.modelNotReady).errorDescription, "The on-device model is still downloading.")
        XCTAssertEqual(OnDeviceError.failed("").errorDescription, "On-device analysis couldn't read this photo.")
    }

    // MARK: Answer to analysis

    private func rice() -> OnDeviceAnswer.Item {
        OnDeviceAnswer.Item(name: "steamed white rice", amount: 180, kcal: 130, proteinG: 2.7, carbsG: 28, fatG: 0.3, fiberG: 0.4, sugarG: 0.1, sodiumMg: 1)
    }

    func testMealAnswerBecomesAnOnDeviceAnalysis() {
        let answer = OnDeviceAnswer(isFood: true, dishName: " Rice bowl ", summary: "A bowl of rice.", confidence: "medium", portionNotes: "Sized from the bowl.", items: [rice()])
        let analysis = answer.toAnalysis()
        XCTAssertEqual(analysis.engine, .onDevice)
        XCTAssertTrue(analysis.isFood)
        XCTAssertEqual(analysis.dishName, "Rice bowl")
        XCTAssertEqual(analysis.confidence, .medium)
        XCTAssertEqual(analysis.items.count, 1)
        XCTAssertEqual(analysis.totals.kcal, 234, accuracy: 1e-9)
        XCTAssertNil(analysis.items[0].drink)
        XCTAssertFalse(analysis.items[0].per100g.hasDetail, "no vitamin and mineral breakdown is asked for on-device")
        XCTAssertNil(analysis.assessment)
        XCTAssertFalse(analysis.isDrinkOnly)
    }

    func testDrinkAnswerKeepsKindVolumeCaffeineAndSugarInTheSameShape() {
        let latte = OnDeviceAnswer.Item(name: "Iced latte", amount: 350, drinkKind: "coffee", kcal: 50, proteinG: 2.7, carbsG: 4.2, fatG: 2.5, sugarG: 4.2, caffeineMg: 22)
        let analysis = OnDeviceAnswer(isFood: true, dishName: "Iced latte", summary: "A tall glass of iced latte.", confidence: "high", items: [latte]).toAnalysis()
        XCTAssertTrue(analysis.isDrinkOnly)
        let item = analysis.items[0]
        XCTAssertEqual(item.drink, .coffee)
        XCTAssertEqual(item.grams, 350)
        XCTAssertEqual(item.nutrients.caffeineMg, 77, accuracy: 1e-9)
        XCTAssertEqual(item.nutrients.sugarG, 14.7, accuracy: 1e-9)
        XCTAssertEqual(item.nutrients.hydrationMl, 350 * DrinkKind.coffee.hydrationFactor, accuracy: 1e-9)
        XCTAssertGreaterThan(item.nutrients.waterMl, 0)
    }

    func testWaterIsWaterAndAlcoholStrengthComesFromTheKind() {
        let water = OnDeviceAnswer.Item(name: "Water", amount: 250, drinkKind: "water", kcal: 3, sugarG: 1, caffeineMg: 2)
        let beer = OnDeviceAnswer.Item(name: "Lager", amount: 330, drinkKind: "beer", kcal: 43, carbsG: 3.6)
        let analysis = OnDeviceAnswer(isFood: true, dishName: "Drinks", summary: "", confidence: "medium", items: [water, beer]).toAnalysis()
        XCTAssertEqual(analysis.items[0].nutrients.kcal, 0)
        XCTAssertEqual(analysis.items[0].nutrients.sugarG, 0)
        XCTAssertEqual(analysis.items[0].nutrients.caffeineMg, 0)
        XCTAssertEqual(analysis.items[0].nutrients.waterMl, 250, accuracy: 1e-9)
        XCTAssertEqual(analysis.items[1].nutrients.alcoholG, 330 * 0.05 * Alcohol.gramsPerMl, accuracy: 1e-9)
    }

    func testOddValuesAreMadeSafeAndNothingFoundMeansNoItems() {
        let wild = OnDeviceAnswer.Item(name: "butter", amount: 99_999, drinkKind: "gravy", kcal: 5000, proteinG: -4, fatG: .nan)
        let blank = OnDeviceAnswer.Item(name: "  ", amount: 50)
        let analysis = OnDeviceAnswer(isFood: true, dishName: "", summary: "", confidence: "certain", items: [wild, blank]).toAnalysis()
        XCTAssertEqual(analysis.items.count, 1)
        XCTAssertEqual(analysis.items[0].grams, 5000)
        XCTAssertEqual(analysis.items[0].per100g.kcal, 900)
        XCTAssertEqual(analysis.items[0].per100g.proteinG, 0)
        XCTAssertEqual(analysis.items[0].per100g.fatG, 0)
        XCTAssertNil(analysis.items[0].drink, "an unknown drink kind is food")
        XCTAssertEqual(analysis.confidence, .medium)

        let nothing = OnDeviceAnswer(isFood: false, dishName: "", summary: "A keyboard.", confidence: "high", items: [rice()]).toAnalysis()
        XCTAssertFalse(nothing.isFood)
        XCTAssertTrue(nothing.items.isEmpty)
        let empty = OnDeviceAnswer(isFood: true, dishName: "Meal", summary: "", confidence: "high", items: []).toAnalysis()
        XCTAssertFalse(empty.isFood, "food with no usable items is nothing found")
    }

    func testCheckAnswerCarriesAVerdict() {
        var answer = OnDeviceAnswer(isFood: true, dishName: "Rice", summary: "", confidence: "low", items: [rice()])
        answer.verdict = OnDeviceAnswer.Verdict(rating: "moderate", headline: "Fine in a sensible portion.", positives: ["Low in fat"], concerns: ["Little fibre"], suggestions: ["Add vegetables"])
        let analysis = answer.toAnalysis()
        XCTAssertEqual(analysis.assessment?.rating, .moderate)
        XCTAssertEqual(analysis.assessment?.suggestions, ["Add vegetables"])
        XCTAssertEqual(analysis.confidence, .low)
        XCTAssertEqual(ClaudeFallback.offer(engine: analysis.engine, found: analysis.isFood, confidence: analysis.confidence), .lowConfidence)
    }

    func testInstructionsAndPromptStaySmallAndFollowThePurpose() {
        XCTAssertFalse(OnDeviceAnalysis.instructions(for: .log).contains("verdict"))
        XCTAssertTrue(OnDeviceAnalysis.instructions(for: .check).contains("verdict"))
        XCTAssertLessThan(OnDeviceAnalysis.instructions(for: .check).count, 2500, "the on-device context is small")
        XCTAssertEqual(OnDeviceAnalysis.drinkKinds.first, "none")
        XCTAssertEqual(OnDeviceAnalysis.drinkKinds.count, DrinkKind.allCases.count + 1)

        let geometry = PortionGeometry(
            cameraDistanceCm: 38, tiltDegrees: 20, sceneWidthCm: 40, sceneHeightCm: 30,
            raisedAreaCm2: 45, maxHeightCm: 14.4, raisedVolumeMl: 520, heightGridCm: [[0, 14.4], [0, 0]], depthCoverage: 0.9
        )
        let prompt = OnDeviceAnalysis.prompt(geometry: geometry, note: "  it's oat milk ", purpose: .log)
        XCTAssertTrue(prompt.contains("38 cm from the table"))
        XCTAssertTrue(prompt.contains("14 cm high"))
        XCTAssertTrue(prompt.contains("it's oat milk"))
        XCTAssertLessThan(prompt.count, 400, "the height grid is left out")
        XCTAssertFalse(OnDeviceAnalysis.prompt(geometry: nil, note: nil, purpose: .check).contains("Measured"))
    }

    // MARK: Drink photo through the meal analysis

    func testDrinkPhotoReadingComesFromTheFirstDrinkWithTypicalFigures() {
        let tea = OnDeviceAnswer.Item(name: "Black tea", amount: 300, drinkKind: "tea", kcal: 1, caffeineMg: 99)
        let analysis = OnDeviceAnswer(isFood: true, dishName: "Tea", summary: "A mug of black tea on a desk.", confidence: "low", portionNotes: "A standard mug, nearly full.", items: [rice(), tea]).toAnalysis()
        let reading = DrinkReading(from: analysis)
        XCTAssertTrue(reading.isDrink)
        XCTAssertEqual(reading.kind, .tea)
        XCTAssertEqual(reading.volumeMl, 300)
        XCTAssertEqual(reading.container, .mug)
        XCTAssertEqual(reading.engine, .onDevice)
        XCTAssertEqual(reading.confidence, .low)
        XCTAssertEqual(reading.preset, DrinkPreset.typical(for: .tea), "caffeine and sugar come from the preset, as with Claude")
        XCTAssertEqual(DrinkDraft(reading: reading).totals.caffeineMg, 60, accuracy: 1e-9)
    }

    func testANamedDrinkGetsTheClosestPresetOfItsKind() {
        let latte = OnDeviceAnswer.Item(name: "Iced latte", amount: 350, drinkKind: "coffee", kcal: 50, sugarG: 4.2, caffeineMg: 22)
        let analysis = OnDeviceAnswer(isFood: true, dishName: "Iced latte", summary: "A tall glass of iced latte.", confidence: "medium", items: [latte]).toAnalysis()
        let draft = DrinkDraft(reading: DrinkReading(from: analysis))
        XCTAssertEqual(draft.preset.id, "latte", "a latte is not logged as black coffee")
        XCTAssertEqual(draft.totals.sugarG, 14.7, accuracy: 1e-9)
        XCTAssertEqual(draft.totals.kcal, 175, accuracy: 1e-9)

        XCTAssertEqual(DrinkPreset.closest(to: "Espresso shot", kind: .coffee).id, "espresso")
        XCTAssertEqual(DrinkPreset.closest(to: "Matcha", kind: .tea).id, "greenTea")
        XCTAssertEqual(DrinkPreset.closest(to: "Black coffee", kind: .coffee).id, "coffee")
        XCTAssertEqual(DrinkPreset.closest(to: "Latte-flavoured milk", kind: .milk).id, "milk", "only within the kind that was read")
        XCTAssertEqual(DrinkPreset.closest(to: "Mystery", kind: .other), .other)
    }

    func testAnalysisWithNoDrinkIsNotADrink() {
        let meal = OnDeviceAnswer(isFood: true, dishName: "Rice", summary: "A bowl of rice.", confidence: "high", items: [rice()]).toAnalysis()
        let reading = DrinkReading(from: meal)
        XCTAssertFalse(reading.isDrink)
        XCTAssertEqual(reading.note, "A bowl of rice.")
        XCTAssertEqual(reading.engine, .onDevice)
        XCTAssertFalse(DrinkReading(from: MealAnalysis(isFood: false, dishName: "", summary: "A desk.", confidence: .medium, portionNotes: "", items: [])).isDrink)
    }

    func testContainerIsReadFromTheDescription() {
        XCTAssertEqual(DrinkContainer.mentioned(in: "A small water bottle"), .bottle)
        XCTAssertEqual(DrinkContainer.mentioned(in: "Cola in a can"), .can)
        XCTAssertEqual(DrinkContainer.mentioned(in: "A tall glass of juice"), .glass)
        XCTAssertEqual(DrinkContainer.mentioned(in: "A takeaway cup"), .cup)
        XCTAssertEqual(DrinkContainer.mentioned(in: "Something canned-looking"), .other)
        XCTAssertEqual(DrinkContainer.mentioned(in: ""), .other)
    }

    func testClaudeDrinkReadingIsMarkedClaude() throws {
        let read = try DrinkPhotoReading.decode(modelText: """
        {"is_drink": true, "name": "Water", "drink": "water", "sugar_free": false, "container": "glass", "volume_ml": 250, "confidence": "high", "note": ""}
        """)
        XCTAssertEqual(read.engine, .claude)
    }

    func testAnalysisSavedBeforeEnginesStillDecodes() throws {
        let old = #"{"isFood":true,"dishName":"Toast","summary":"","confidence":"high","portionNotes":"","items":[]}"#
        let analysis = try JSONDecoder().decode(MealAnalysis.self, from: Data(old.utf8))
        XCTAssertNil(analysis.engine)
        XCTAssertEqual(analysis.dishName, "Toast")
    }
}

final class ComparisonTests: XCTestCase {
    private func drink(_ file: String, kind: DrinkKind = .water, kcal: Double = 0, ml: Double = 250) -> ComparisonPhoto {
        ComparisonPhoto(file: file, isDrink: true, referenceKind: kind, referenceKcal: kcal, referenceVolumeMl: ml)
    }

    private func meal(_ file: String, kcal: Double = 500) -> ComparisonPhoto {
        ComparisonPhoto(file: file, isDrink: false, referenceKcal: kcal)
    }

    /// 8 drinks and 12 meals, with both engines exactly right.
    private func perfectRows() -> [ComparisonRow] {
        let drinks = (1...8).map { drink("drink\($0).jpg", kind: .coffee, kcal: 100, ml: 300) }
        let meals = (1...12).map { meal("meal\($0).jpg") }
        return (drinks + meals).map { photo in
            let right = EngineOutcome(kcal: photo.referenceKcal, drinkKind: photo.referenceKind, volumeMl: photo.referenceVolumeMl)
            return ComparisonRow(photo: photo, onDevice: right, claude: right)
        }
    }

    func testAPerfectFullSetPassesEveryCheck() {
        let report = ComparisonReport(rows: perfectRows())
        XCTAssertNil(report.setProblem)
        XCTAssertEqual(report.checks.map(\.verdict), [.pass, .pass, .pass, .pass])
        XCTAssertEqual(report.overall, .pass)
        XCTAssertTrue(report.caveats.isEmpty)
        XCTAssertEqual(report.drinkTypeMatch, ComparisonReport.Rate(hits: 8, of: 8))
        XCTAssertEqual(report.kcalWithin(\.onDevice).text, "20/20 (100%)")
    }

    func testTolerancesAreTwentyAndTwentyFivePercent() {
        XCTAssertTrue(ComparisonReport.within(600, of: 500, tolerance: 0.20))
        XCTAssertTrue(ComparisonReport.within(400, of: 500, tolerance: 0.20))
        XCTAssertFalse(ComparisonReport.within(601, of: 500, tolerance: 0.20))
        XCTAssertFalse(ComparisonReport.within(399, of: 500, tolerance: 0.20))
        XCTAssertTrue(ComparisonReport.within(312.5, of: 250, tolerance: 0.25))
        XCTAssertFalse(ComparisonReport.within(320, of: 250, tolerance: 0.25))
        XCTAssertTrue(ComparisonReport.within(3, of: 0, tolerance: 0.20), "water has no calories; a few are close enough")
        XCTAssertFalse(ComparisonReport.within(40, of: 0, tolerance: 0.20))
        XCTAssertFalse(ComparisonReport.within(nil, of: 500, tolerance: 0.20))
        XCTAssertFalse(ComparisonReport.within(500, of: nil, tolerance: 0.20))
    }

    func testDrinkTypeNeedsEightyFivePercentAgreementWithClaude() {
        var rows = perfectRows()
        rows[0].onDevice?.drinkKind = .tea
        XCTAssertEqual(ComparisonReport(rows: rows).drinkTypeMatch.text, "7/8 (88%)")
        XCTAssertEqual(ComparisonReport(rows: rows).checks[0].verdict, .pass)
        rows[1].onDevice?.drinkKind = .tea
        XCTAssertEqual(ComparisonReport(rows: rows).drinkTypeMatch.text, "6/8 (75%)")
        XCTAssertEqual(ComparisonReport(rows: rows).checks[0].verdict, .fail)
        XCTAssertEqual(ComparisonReport(rows: rows).overall, .fail)
        // The match is with Claude, not the label: both wrong in the same way still agree.
        rows[0].claude?.drinkKind = .tea
        rows[1].claude?.drinkKind = .tea
        XCTAssertEqual(ComparisonReport(rows: rows).checks[0].verdict, .pass)
        XCTAssertEqual(ComparisonReport(rows: rows).drinkTypeRight(\.onDevice).text, "6/8 (75%)")
    }

    func testCaloriesNeedSeventyPercentAndNoMoreThanTenPointsBehindClaude() {
        var rows = perfectRows()
        for index in 8..<14 { rows[index].onDevice?.kcal = 900 }          // 6 misses: 14/20 = 70%
        var report = ComparisonReport(rows: rows)
        XCTAssertEqual(report.kcalWithin(\.onDevice).text, "14/20 (70%)")
        XCTAssertEqual(report.checks[1].verdict, .pass)
        XCTAssertEqual(report.checks[2].verdict, .fail, "30 points behind Claude's 100%")

        for index in 8..<12 { rows[index].claude?.kcal = 900 }            // Claude 16/20 = 80%
        report = ComparisonReport(rows: rows)
        XCTAssertEqual(report.checks[2].verdict, .pass, "exactly 10 points behind is allowed")

        rows[14].onDevice?.kcal = 900                                      // 13/20 = 65%
        report = ComparisonReport(rows: rows)
        XCTAssertEqual(report.checks[1].verdict, .fail)
        XCTAssertEqual(report.checks[2].verdict, .fail)
    }

    func testAFailedAnalysisCountsAsAMiss() {
        var rows = perfectRows()
        rows[10].onDevice = EngineOutcome(error: "found no food or drink")
        XCTAssertEqual(ComparisonReport(rows: rows).kcalWithin(\.onDevice).hits, 19)
    }

    func testVolumeMayTrailClaudeByOnePhoto() {
        var rows = perfectRows()
        rows[0].onDevice?.volumeMl = 600
        XCTAssertEqual(ComparisonReport(rows: rows).checks[3].verdict, .pass)
        rows[1].onDevice?.volumeMl = 600
        let report = ComparisonReport(rows: rows)
        XCTAssertEqual(report.volumeWithin(\.onDevice).hits, 6)
        XCTAssertEqual(report.volumeWithin(\.claude).hits, 8)
        XCTAssertEqual(report.checks[3].verdict, .fail)
    }

    func testAnUndersizedSetOrAMissingEngineIsNeverAPass() {
        let small = ComparisonReport(rows: Array(perfectRows().prefix(12)))
        XCTAssertNotNil(small.setProblem)
        XCTAssertTrue(small.checks.allSatisfy { $0.verdict == .notEvaluable })
        XCTAssertEqual(small.overall, .notEvaluable)

        let fewDrinks = ComparisonReport(rows: perfectRows().map { row in
            var row = row
            if row.photo.file.hasPrefix("drink1") || row.photo.file.hasPrefix("drink2") { row.photo.isDrink = false }
            return row
        })
        XCTAssertEqual(fewDrinks.setProblem, "needs at least 8 drink photos marked in the manifest, has 6")

        let noClaude = ComparisonReport(rows: perfectRows().map { ComparisonRow(photo: $0.photo, onDevice: $0.onDevice, claude: nil) })
        XCTAssertEqual(noClaude.checks.map(\.verdict), [.notEvaluable, .pass, .notEvaluable, .notEvaluable])
        XCTAssertEqual(noClaude.overall, .notEvaluable)
        XCTAssertTrue(noClaude.caveats.contains { $0.contains("Claude was not run") })

        var noReference = perfectRows()
        noReference[9].photo.referenceKcal = nil
        XCTAssertEqual(ComparisonReport(rows: noReference).checks[1].verdict, .notEvaluable)
        XCTAssertTrue(ComparisonReport(rows: []).checks.allSatisfy { $0.verdict == .notEvaluable })
    }

    func testTablesListEveryPhotoAndTheVerdicts() {
        var rows = perfectRows()
        rows[8].onDevice = EngineOutcome(seconds: 2.5, error: "found no food, or drink")
        let report = ComparisonReport(rows: rows)
        let markdown = report.markdown
        XCTAssertTrue(markdown.contains("| drink1.jpg | drink | coffee | 100 | 300 | coffee | 100 ✓ | 300 ✓ | coffee | 100 ✓ | 300 ✓ |"))
        XCTAssertTrue(markdown.contains("on-device: found no food, or drink"))
        XCTAssertTrue(markdown.contains("| PASS |"))
        XCTAssertTrue(markdown.contains("Overall: **PASS**"))
        let lines = report.csv.split(separator: "\n")
        XCTAssertEqual(lines.count, 21)
        XCTAssertTrue(lines.allSatisfy { $0.split(separator: ",", omittingEmptySubsequences: false).count == 15 }, "commas inside a field are replaced")
        XCTAssertTrue(lines[9].contains("found no food; or drink"))
    }

    func testOutcomeFromAMealAnalysisAndFromADrinkReading() {
        let latte = DrinkPreset.all.first { $0.id == "latte" }!
        let analysis = MealAnalysis(dishName: "Lunch", summary: "", confidence: .medium, portionNotes: "", items: [
            Ingredient(name: "rice", grams: 200, per100g: Nutrients(kcal: 130)),
            latte.ingredient(volumeMl: 300),
        ])
        let outcome = EngineOutcome(analysis: analysis, seconds: 1)
        XCTAssertEqual(outcome.kcal ?? 0, 410, accuracy: 1e-9)
        XCTAssertEqual(outcome.drinkKind, .coffee)
        XCTAssertEqual(outcome.volumeMl, 300)
        XCTAssertNotNil(EngineOutcome(analysis: MealAnalysis(isFood: false, dishName: "", summary: "", confidence: .low, portionNotes: "", items: []), seconds: nil).error)

        let reading = DrinkReading(isDrink: true, name: "Latte", preset: latte, container: .mug, volumeMl: 300)
        XCTAssertEqual(EngineOutcome(reading: reading, seconds: nil).kcal ?? 0, 150, accuracy: 1e-9)
        XCTAssertNotNil(EngineOutcome(reading: DrinkReading(isDrink: false, name: "", preset: .other, container: .other, volumeMl: 0), seconds: nil).error)
    }

    // MARK: Manifest and options

    func testManifestInJSONAndCSVReadTheSame() throws {
        let json = Data("""
        [{"file": "a.jpg", "type": "drink", "drink_kind": "sparkling_water", "calories": 0, "volume_ml": 330},
         {"file": "b.jpg", "type": "meal", "calories": 640},
         {"file": "c.jpg"}]
        """.utf8)
        let csv = """
        file, type, drink_kind, calories, volume_ml
        a.jpg, drink, sparkling_water, 0, 330
        b.jpg, meal, , 640,

        c.jpg
        """
        let expected = [
            ComparisonPhoto(file: "a.jpg", isDrink: true, referenceKind: .sparklingWater, referenceKcal: 0, referenceVolumeMl: 330),
            ComparisonPhoto(file: "b.jpg", isDrink: false, referenceKcal: 640),
            ComparisonPhoto(file: "c.jpg"),
        ]
        XCTAssertEqual(try ComparisonManifest.parse(json: json), expected)
        XCTAssertEqual(ComparisonManifest.parse(csv: csv), expected)
        XCTAssertTrue(ComparisonManifest.parse(csv: "name,type\nx.jpg,meal").isEmpty, "no file column")
        XCTAssertThrowsError(try ComparisonManifest.parse(json: Data("{}".utf8)))
    }

    func testPhotosInTheFolderAreMatchedToTheManifestByName() {
        let manifest = [meal("B.JPG", kcal: 300), meal("gone.jpg")]
        let photos = ComparisonManifest.photos(files: ["b.jpg", "a.jpg"], manifest: manifest)
        XCTAssertEqual(photos.map(\.file), ["a.jpg", "B.JPG"])
        XCTAssertNil(photos[0].isDrink)
        XCTAssertEqual(photos[1].referenceKcal, 300)
    }

    func testClaudeIsOnlyCalledWithTheFlagAndAKey() {
        let key = [ComparisonOptions.keyVariable: " test-key "]
        XCTAssertEqual(ComparisonOptions(arguments: []).claudeKey(environment: key), .failure(.notAsked), "a key alone is not consent")
        XCTAssertEqual(ComparisonOptions(arguments: ["--claude"]).claudeKey(environment: [:]), .failure(.noKey))
        XCTAssertEqual(ComparisonOptions(arguments: ["--claude"]).claudeKey(environment: [ComparisonOptions.keyVariable: "  "]), .failure(.noKey))
        XCTAssertEqual(ComparisonOptions(arguments: ["--claude"]).claudeKey(environment: key), .success("test-key"))
        XCTAssertFalse(ComparisonOptions.ClaudeRefusal.noKey.message.contains("test-key"))
    }

    func testOptionsAreReadFromTheCommandLine() {
        let options = ComparisonOptions(arguments: ["--photos", "/x/photos", "--out", "/x/out", "--no-on-device", "--model", "claude-haiku-5-5", "--verbose"])
        XCTAssertEqual(options.photosPath, "/x/photos")
        XCTAssertEqual(options.outputPath, "/x/out")
        XCTAssertFalse(options.useOnDevice)
        XCTAssertFalse(options.useClaude)
        XCTAssertEqual(options.model, "claude-haiku-5-5")
        XCTAssertEqual(options.unknown, ["--verbose"])
        XCTAssertTrue(ComparisonOptions(arguments: ["-h"]).showHelp)
        XCTAssertTrue(ComparisonOptions(arguments: []).useOnDevice)
    }
}
