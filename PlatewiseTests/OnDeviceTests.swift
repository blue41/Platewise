import SwiftData
import XCTest
@testable import Platewise

/// The on-device analysis option, with the model stubbed: no real photos, no
/// live model calls, and Claude replaced by something that fails the test if
/// it is ever reached without being asked for.
@MainActor
final class OnDeviceOptionTests: XCTestCase {
    // MARK: Stubs

    /// Stands in for Apple's model.
    private final class StubModel: OnDeviceModel {
        var availability = OnDeviceAvailability.available
        var result: Result<OnDeviceAnswer, Error>
        private(set) var calls: [(prompt: String, instructions: String, wantsVerdict: Bool)] = []

        init(_ result: Result<OnDeviceAnswer, Error>) { self.result = result }

        func answer(image: CGImage, instructions: String, prompt: String, wantsVerdict: Bool) async throws -> OnDeviceAnswer {
            calls.append((prompt, instructions, wantsVerdict))
            return try result.get()
        }
    }

    /// Claude, where no request to Claude is allowed.
    private struct ForbiddenClaude: MealAnalyzer, DrinkPhotoAnalyzer {
        func analyze(image: UIImage, geometry: PortionGeometry?, note: String?, purpose: AnalysisPurpose) async throws -> MealAnalysis {
            XCTFail("the photo was sent to Claude without being asked")
            throw ClaudeError.network("not allowed in this test")
        }

        func read(image: UIImage, geometry: PortionGeometry?) async throws -> DrinkReading {
            XCTFail("the drink photo was sent to Claude without being asked")
            throw ClaudeError.network("not allowed in this test")
        }
    }

    /// Claude, where it may be asked: counts the requests.
    private final class CountingClaude: MealAnalyzer, DrinkPhotoAnalyzer {
        private(set) var calls = 0
        var failure: Error?

        func analyze(image: UIImage, geometry: PortionGeometry?, note: String?, purpose: AnalysisPurpose) async throws -> MealAnalysis {
            calls += 1
            if let failure { throw failure }
            var analysis = DemoMeal.analysis
            analysis.engine = .claude
            return analysis
        }

        func read(image: UIImage, geometry: PortionGeometry?) async throws -> DrinkReading {
            calls += 1
            if let failure { throw failure }
            return DrinkReading(isDrink: true, name: "Latte", preset: DrinkPreset.all.first { $0.id == "latte" }!, container: .mug, volumeMl: 320, confidence: .high, engine: .claude)
        }
    }

    private let photo = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).image { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
    }

    private func mealAnswer(confidence: String = "medium", isFood: Bool = true) -> OnDeviceAnswer {
        OnDeviceAnswer(isFood: isFood, dishName: "Rice bowl", summary: "A bowl of rice.", confidence: confidence, portionNotes: "Sized from the bowl.", items: isFood ? [
            .init(name: "steamed white rice", amount: 200, kcal: 130, proteinG: 2.7, carbsG: 28, fatG: 0.3),
        ] : [])
    }

    private func latteAnswer(confidence: String = "medium") -> OnDeviceAnswer {
        OnDeviceAnswer(isFood: true, dishName: "Iced latte", summary: "A tall glass of iced latte.", confidence: confidence, portionNotes: "A tall glass, mostly full.", items: [
            .init(name: "Iced latte", amount: 350, drinkKind: "coffee", kcal: 50, proteinG: 2.7, carbsG: 4.2, fatG: 2.5, sugarG: 4.2, caffeineMg: 22),
        ])
    }

    private func router(_ engine: AnalysisEngine, model: StubModel, claude: MealAnalyzer & DrinkPhotoAnalyzer = ForbiddenClaude()) -> AnalysisRouter {
        AnalysisRouter(engine: { engine }, claude: claude, onDevice: OnDeviceMealAnalyzer(model: model), claudeDrink: claude, forceDemo: { false })
    }

    private func camera(_ purpose: AnalysisPurpose = .log) -> MealDraft {
        MealDraft(image: photo, geometry: nil, source: .camera, purpose: purpose)
    }

    private func freshDefaults() -> (UserDefaults, String) {
        let name = "platewise.tests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    // MARK: The toggle

    func testToggleIsOffByDefaultSoClaudeIsUsed() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertFalse(EngineSettings.wantsOnDevice(in: defaults))
        for availability in OnDeviceAvailability.allCases {
            XCTAssertEqual(EngineSettings.engine(in: defaults, availability: availability), .claude, "\(availability)")
        }
    }

    func testToggleChoiceIsKeptAcrossARelaunch() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: EngineChoice.settingKey)
        defaults.synchronize()

        // A new object over the same store, as after the app is closed and opened again.
        let reopened = UserDefaults(suiteName: name)!
        XCTAssertTrue(EngineSettings.wantsOnDevice(in: reopened))
        XCTAssertEqual(EngineSettings.engine(in: reopened, availability: .available), .onDevice)
        XCTAssertEqual(EngineSettings.engine(in: reopened, availability: .unsupportedOS), .claude, "nothing changes below iOS 27")

        reopened.set(false, forKey: EngineChoice.settingKey)
        XCTAssertEqual(EngineSettings.engine(in: UserDefaults(suiteName: name)!, availability: .available), .claude)
    }

    // MARK: Launch flags are Debug-only

    func testSampleFlagsReadAsUnsetWhenFlagsAreOff() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("modelNotReady", forKey: "onDeviceAvailability")
        defaults.set("low", forKey: "sampleOnDeviceResult")
        defaults.set(true, forKey: "sampleHasClaudeKey")
        defaults.set("settings", forKey: "startTab")
        defaults.set("meal", forKey: "realOnDevicePhoto")

        for flag in ["onDeviceAvailability", "sampleOnDeviceResult", "startTab", "realOnDevicePhoto"] {
            XCTAssertNotNil(LaunchFlags.string(flag, in: defaults, enabled: true), flag)
            XCTAssertNil(LaunchFlags.string(flag, in: defaults, enabled: false), "\(flag) must do nothing in a Release build")
        }
        XCTAssertTrue(LaunchFlags.bool("sampleHasClaudeKey", in: defaults, enabled: true))
        XCTAssertFalse(LaunchFlags.bool("sampleHasClaudeKey", in: defaults, enabled: false))
        XCTAssertEqual(Set(LaunchFlags.names), ["onDeviceAvailability", "sampleOnDeviceResult", "sampleHasClaudeKey", "startTab", "useOnDeviceAnalysis", "realOnDevicePhoto"])
    }

    func testThisTestBuildIsDebugSoTheFlagsWorkHere() {
        XCTAssertTrue(LaunchFlags.isEnabled, "tests run the Debug configuration")
    }

    func testUseOnDeviceLaunchArgumentIsIgnoredWhenFlagsAreOff() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        // As a `-useOnDeviceAnalysis YES` argument looks in UserDefaults for a store that is not the app's own.
        defaults.set(true, forKey: EngineChoice.settingKey)
        let arguments = ["Platewise", "-useOnDeviceAnalysis", "YES"]
        XCTAssertTrue(EngineSettings.wantsOnDevice(in: defaults, flagsEnabled: true, arguments: arguments))
        // Without flags, only the saved value counts; for a test store that is the store's own value.
        XCTAssertEqual(EngineSettings.wantsOnDevice(in: defaults, flagsEnabled: false, arguments: arguments), EngineSettings.savedValue(in: defaults))
        XCTAssertTrue(LaunchFlags.passed("useOnDeviceAnalysis", arguments: arguments))
        XCTAssertFalse(LaunchFlags.passed("useOnDeviceAnalysis", arguments: ["Platewise"]))
    }

    func testDebugPhotoUsesTheChosenEngineAndIsSavedAsSample() {
        let model = StubModel(.success(mealAnswer()))
        let debug = MealDraft(image: photo, geometry: nil, source: .debugPhoto)
        XCTAssertTrue(debug.source.isDemo)
        XCTAssertTrue(router(.onDevice, model: model).analyzer(for: debug) is OnDeviceMealAnalyzer)
        XCTAssertTrue(router(.claude, model: model).analyzer(for: debug) is ForbiddenClaude)
        XCTAssertEqual(router(.onDevice, model: model).engine(for: debug), .onDevice)
        let drink = DrinkPhotoDraft(image: photo, geometry: nil, source: .debugPhoto)
        XCTAssertTrue(DrinkPhotoAnalyzerFactory.isSample(drink))
        XCTAssertTrue(router(.onDevice, model: model).drinkAnalyzer(for: drink) is OnDeviceDrinkPhotoAnalyzer)
        XCTAssertEqual(router(.onDevice, model: model).engine(forDrink: drink), .onDevice)
        XCTAssertNil(router(.onDevice, model: model).engine(forDrink: SampleDrink.draft(.water)))
    }

    func testBadgeSaysPlainlyWhereTheResultCameFrom() {
        XCTAssertEqual(AnalysisEngine.onDevice.badge, "On-device")
        XCTAssertEqual(AnalysisEngine.onDevice.spokenLabel, "Analysed on this iPhone")
        XCTAssertEqual(AnalysisEngine.claude.spokenLabel, "Analysed by Claude")
    }

    func testOnIOS27TheSystemIsAskedAndTheOptionIsShown() throws {
        try XCTSkipIf(ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27, "runs on iOS 27 or later")
        let availability = OnDeviceModelBridge.availability
        XCTAssertNotEqual(availability, .unsupportedOS)
        XCTAssertTrue(availability.showsToggle, "the Photo analysis section shows, usable or not")
    }

    func testThisSimulatorBelowIOS27DoesNotOfferTheOption() throws {
        try XCTSkipIf(ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27, "runs on iOS 27 or later")
        XCTAssertEqual(OnDeviceModelBridge.availability, .unsupportedOS)
        XCTAssertFalse(OnDeviceModelBridge.availability.showsToggle)
    }

    // MARK: Which analyser

    func testFactoryFollowsTheChosenEngineAndLeavesDemosAlone() {
        let model = StubModel(.success(mealAnswer()))
        XCTAssertTrue(router(.onDevice, model: model).analyzer(for: camera()) is OnDeviceMealAnalyzer)
        XCTAssertTrue(router(.claude, model: model).analyzer(for: camera()) is ForbiddenClaude)
        XCTAssertTrue(router(.onDevice, model: model).analyzer(for: camera(), forcing: .claude) is ForbiddenClaude, "Try with Claude asks for Claude by name")
        XCTAssertTrue(router(.onDevice, model: model).drinkAnalyzer(for: DrinkPhotoDraft(image: photo, geometry: nil, source: .camera)) is OnDeviceDrinkPhotoAnalyzer)
        XCTAssertTrue(router(.claude, model: model).drinkAnalyzer(for: DrinkPhotoDraft(image: photo, geometry: nil, source: .library)) is ForbiddenClaude)

        // A failure is attributed to the engine that was asked, so the offer of Claude follows it.
        XCTAssertEqual(router(.onDevice, model: model).engine(for: camera()), .onDevice)
        XCTAssertEqual(router(.onDevice, model: model).engine(for: camera(), forcing: .claude), .claude)
        XCTAssertEqual(router(.claude, model: model).engine(for: camera()), .claude)
        XCTAssertNil(router(.onDevice, model: model).engine(for: DemoMeal.draft))
        XCTAssertEqual(router(.claude, model: model).engine(for: MealDraft(image: photo, geometry: nil, source: .onDeviceSample(.error))), .onDevice)

        // Demo paths are the same whichever engine is chosen.
        for engine in AnalysisEngine.allCases {
            XCTAssertTrue(router(engine, model: model).analyzer(for: DemoMeal.draft) is DemoMealAnalyzer)
            XCTAssertTrue(router(engine, model: model).analyzer(for: DemoDrink.draft) is DemoMealAnalyzer)
            XCTAssertTrue(router(engine, model: model).drinkAnalyzer(for: SampleDrink.draft(.water)) is SampleDrinkPhotoAnalyzer)
        }
        var demoOnly = router(.onDevice, model: model)
        demoOnly.forceDemo = { true }
        XCTAssertTrue(demoOnly.analyzer(for: camera()) is DemoMealAnalyzer)
    }

    // MARK: Meals and Check Food on the phone

    func testOnDeviceMealSucceedsWithNoRequestToClaude() async throws {
        let model = StubModel(.success(mealAnswer()))
        let analysis = try await router(.onDevice, model: model).analyzer(for: camera())
            .analyze(image: photo, geometry: nil, note: "brown rice", purpose: .log)
        XCTAssertEqual(analysis.engine, .onDevice)
        XCTAssertEqual(analysis.totals.kcal, 260, accuracy: 1e-9)
        XCTAssertEqual(model.calls.count, 1)
        XCTAssertFalse(model.calls[0].wantsVerdict)
        XCTAssertTrue(model.calls[0].prompt.contains("brown rice"))
        XCTAssertNil(ClaudeFallback.offer(engine: analysis.engine, found: analysis.isFood, confidence: analysis.confidence), "a confident result offers nothing")
    }

    func testCheckFoodUsesTheSelectedEngineAndAsksForAVerdict() async throws {
        var answer = mealAnswer()
        answer.verdict = .init(rating: "moderate", headline: "Fine in a sensible portion.", suggestions: ["Add vegetables"])
        let model = StubModel(.success(answer))
        let analysis = try await router(.onDevice, model: model).analyzer(for: camera(.check))
            .analyze(image: photo, geometry: nil, note: nil, purpose: .check)
        XCTAssertTrue(model.calls[0].wantsVerdict)
        XCTAssertTrue(model.calls[0].instructions.contains("verdict"))
        XCTAssertEqual(analysis.assessment?.rating, .moderate)
        XCTAssertEqual(analysis.engine, .onDevice)
    }

    // MARK: Try with Claude: offered, never taken

    func testFailureOffersClaudeAndSendsNothingUntilAsked() async {
        let model = StubModel(.failure(OnDeviceError.failed("")))
        let claude = CountingClaude()
        let router = router(.onDevice, model: model, claude: claude)
        do {
            _ = try await router.analyzer(for: camera()).analyze(image: photo, geometry: nil, note: nil, purpose: .log)
            XCTFail("expected the on-device analysis to fail")
        } catch {
            XCTAssertEqual(error as? OnDeviceError, .failed(""))
            XCTAssertEqual(ClaudeFallback.offer(engine: .onDevice, failure: error.localizedDescription), .failed("On-device analysis couldn't read this photo."))
        }
        XCTAssertEqual(claude.calls, 0, "a failure does not send the photo to Claude")

        // The one tap: Claude is asked for by name.
        let second = try? await router.analyzer(for: camera(), forcing: .claude).analyze(image: photo, geometry: nil, note: nil, purpose: .log)
        XCTAssertEqual(claude.calls, 1)
        XCTAssertEqual(second?.engine, .claude)
    }

    func testNoFoodAndLowConfidenceOfferClaudeWithoutCallingIt() async throws {
        let nothing = try await router(.onDevice, model: StubModel(.success(mealAnswer(isFood: false)))).analyzer(for: camera())
            .analyze(image: photo, geometry: nil, note: nil, purpose: .log)
        XCTAssertFalse(nothing.isFood)
        XCTAssertEqual(ClaudeFallback.offer(engine: nothing.engine, found: nothing.isFood, confidence: nothing.confidence), .nothingFound)

        let unsure = try await router(.onDevice, model: StubModel(.success(mealAnswer(confidence: "low")))).analyzer(for: camera())
            .analyze(image: photo, geometry: nil, note: nil, purpose: .log)
        let offer = ClaudeFallback.offer(engine: unsure.engine, found: unsure.isFood, confidence: unsure.confidence)
        XCTAssertEqual(offer, .lowConfidence)
        XCTAssertEqual(offer?.message, "Not sure about this one.")
        XCTAssertEqual(unsure.totals.kcal, 260, accuracy: 1e-9, "the unsure result is still there to use")
    }

    func testTurnedOnButNotReadyFailsWithTheReasonAndStillDoesNotUseClaude() async {
        let model = StubModel(.success(mealAnswer()))
        model.availability = .modelNotReady
        do {
            _ = try await router(.onDevice, model: model).analyzer(for: camera()).analyze(image: photo, geometry: nil, note: nil, purpose: .log)
            XCTFail("expected it to be unavailable")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The on-device model is still downloading.")
        }
        XCTAssertTrue(model.calls.isEmpty)
    }

    // MARK: Drinks by photo on the phone

    private func drinkModel(_ model: StubModel, claude: CountingClaude? = nil) -> DrinkPhotoModel {
        let draft = DrinkPhotoDraft(image: photo, geometry: nil, source: .camera)
        let router = router(.onDevice, model: model)
        let fallback: DrinkPhotoAnalyzer = claude ?? ForbiddenClaude()
        return DrinkPhotoModel(draft: draft, analyzer: router.drinkAnalyzer(for: draft), isSample: false, engine: .onDevice, claudeAnalyzer: { fallback })
    }

    func testDrinkPhotoGoesThroughTheOnDeviceEngineAndKeepsItsShape() async throws {
        let container = try ModelContainer(for: Meal.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let stub = StubModel(.success(latteAnswer()))
        let model = drinkModel(stub)
        await model.read()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.resultEngine, .onDevice)
        XCTAssertNil(model.fallback)
        XCTAssertTrue(stub.calls[0].prompt.contains("one drink"))
        let drink = try XCTUnwrap(model.drink)
        XCTAssertEqual(drink.kind, .coffee)
        XCTAssertEqual(drink.volumeMl, 350)
        XCTAssertEqual(drink.reading.container, .glass)

        let logged = try XCTUnwrap(model.log(on: Calendar.current.startOfDay(for: .now), in: container.mainContext))
        XCTAssertEqual(logged.engine, .onDevice)
        XCTAssertTrue(logged.isDrink)
        XCTAssertEqual(logged.items.first?.drink, .coffee)
        XCTAssertEqual(logged.items.first?.grams, 350)
        XCTAssertGreaterThan(logged.totals.caffeineMg, 0)
    }

    func testUnsureDrinkOffersClaudeAndOneTapSwitchesToClaudesReading() async throws {
        let claude = CountingClaude()
        let model = drinkModel(StubModel(.success(latteAnswer(confidence: "low"))), claude: claude)
        await model.read()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.fallback, .lowConfidence)
        XCTAssertEqual(claude.calls, 0)

        await model.tryWithClaude()
        XCTAssertEqual(claude.calls, 1)
        XCTAssertEqual(model.resultEngine, .claude)
        XCTAssertEqual(model.drink?.volumeMl, 320)
        XCTAssertNil(model.fallback, "Claude's own result offers nothing further")
    }

    func testIfClaudeAlsoFailsTheOnDeviceDrinkIsStillThere() async throws {
        let claude = CountingClaude()
        claude.failure = ClaudeError.network("The Internet connection appears to be offline.")
        let model = drinkModel(StubModel(.success(latteAnswer(confidence: "low"))), claude: claude)
        await model.read()
        await model.tryWithClaude()
        XCTAssertEqual(model.phase, .ready, "nothing is lost")
        XCTAssertEqual(model.drink?.volumeMl, 350)
        XCTAssertEqual(model.resultEngine, .onDevice)
        XCTAssertEqual(model.claudeFailure, "Could not reach Claude. The Internet connection appears to be offline.")
        XCTAssertEqual(model.fallback, .lowConfidence, "the offer stays, to try again")
    }

    func testNoDrinkAndFailureOnTheDrinkScreenOfferClaudeToo() async {
        let none = drinkModel(StubModel(.success(mealAnswer())))
        await none.read()
        guard case .noDrink = none.phase else { return XCTFail("\(none.phase)") }
        XCTAssertEqual(none.fallback, .nothingFound)

        let failed = drinkModel(StubModel(.failure(OnDeviceError.failed(""))))
        await failed.read()
        XCTAssertEqual(failed.phase, .failed("On-device analysis couldn't read this photo."))
        XCTAssertEqual(failed.fallback, .failed("On-device analysis couldn't read this photo."))
    }

    func testClaudeDrinkResultsAndSamplesOfferNoFallback() async {
        let draft = DrinkPhotoDraft(image: photo, geometry: nil, source: .camera)
        let claude = DrinkPhotoModel(draft: draft, analyzer: CountingClaude(), isSample: false, engine: .claude)
        await claude.read()
        XCTAssertEqual(claude.resultEngine, .claude)
        XCTAssertNil(claude.fallback)

        let sample = DrinkPhotoModel(draft: SampleDrink.draft(.none), analyzer: SampleDrinkPhotoAnalyzer(scenario: .none, delay: 0))
        await sample.read()
        XCTAssertNil(sample.engine)
        XCTAssertNil(sample.fallback)
    }

    // MARK: The badge is saved with the entry

    func testEngineIsSavedWithAnEntryAndReadBack() throws {
        let container = try ModelContainer(for: Meal.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let onDevice = Meal(analysis: mealAnswer().toAnalysis(), photo: nil, geometry: nil)
        var fromClaude = DemoMeal.analysis
        fromClaude.engine = .claude
        let claude = Meal(analysis: fromClaude, photo: nil, geometry: nil)
        context.insert(onDevice)
        context.insert(claude)
        try context.save()

        let stored = try context.fetch(FetchDescriptor<Meal>())
        XCTAssertEqual(stored.first { $0.id == onDevice.id }?.engine, .onDevice)
        XCTAssertEqual(stored.first { $0.id == claude.id }?.engine, .claude)
        XCTAssertEqual(stored.first { $0.id == onDevice.id }?.engine?.badge, "On-device")
    }

    func testEntriesWithNoEngineStillLoadAndShowNoBadge() throws {
        let container = try ModelContainer(for: Meal.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        // What every entry saved before this change looks like: no engine recorded.
        let old = Meal(analysis: DemoMeal.analysis, photo: nil, geometry: nil)
        XCTAssertNil(old.engineRaw)
        let water = try XCTUnwrap(DrinkLog.logWater(ml: 250, on: Calendar.current.startOfDay(for: .now), in: context))
        context.insert(old)
        try context.save()

        let stored = try context.fetch(FetchDescriptor<Meal>())
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored.allSatisfy { $0.engine == nil })
        XCTAssertEqual(stored.first { $0.id == old.id }?.totals.kcal ?? 0, DemoMeal.analysis.totals.kcal, accuracy: 1e-9)
        XCTAssertNil(water.engine, "quick-add water was not analysed by anything")

        // A value from some later version is not a reason to lose the entry.
        old.engineRaw = "something_newer"
        try context.save()
        XCTAssertNil(try context.fetch(FetchDescriptor<Meal>()).first { $0.id == old.id }?.engine)
    }

    // MARK: Simulator samples

    func testSampleScenariosCoverEachWayTheScreenCanLook() async throws {
        for scenario in SampleOnDeviceModel.Scenario.allCases {
            let draft = MealDraft(image: photo, geometry: nil, source: .onDeviceSample(scenario))
            XCTAssertTrue(draft.source.isDemo, "what a sample saves is marked as sample data")
            let analyzer = OnDeviceMealAnalyzer(model: SampleOnDeviceModel(scenario: scenario, delay: 0))
            do {
                let analysis = try await analyzer.analyze(image: photo, geometry: nil, note: nil, purpose: .log)
                let offer = ClaudeFallback.offer(engine: analysis.engine, found: analysis.isFood, confidence: analysis.confidence)
                switch scenario {
                case .ok: XCTAssertNil(offer)
                case .low: XCTAssertEqual(offer, .lowConfidence)
                case .none: XCTAssertEqual(offer, .nothingFound)
                case .error: XCTFail("expected an error")
                }
                XCTAssertEqual(analysis.engine, .onDevice)
            } catch {
                XCTAssertEqual(scenario, .error)
            }
        }
        // The sample's own "Try with Claude" is canned: a sample never reaches the network.
        let sample = MealDraft(image: photo, geometry: nil, source: .onDeviceSample(.low))
        let second = try await AnalysisRouter(claude: ForbiddenClaude(), claudeDrink: ForbiddenClaude()).analyzer(for: sample, forcing: .claude)
            .analyze(image: photo, geometry: nil, note: nil, purpose: .log)
        XCTAssertEqual(second.engine, .claude)
    }
}
