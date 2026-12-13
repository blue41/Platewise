import UIKit

/// Which engine analyses photos, as chosen in Settings.
enum EngineSettings {
    /// Launch arguments, for showing each state in the simulator without the
    /// real model: `-onDeviceAvailability available` (or `deviceNotEligible`,
    /// `appleIntelligenceNotEnabled`, `modelNotReady`, `unsupportedOS`).
    static let availabilityArgument = "onDeviceAvailability"

    /// Whether the phone can run on-device analysis right now.
    static var availability: OnDeviceAvailability {
        if let forced = UserDefaults.standard.string(forKey: availabilityArgument).flatMap(OnDeviceAvailability.init(rawValue:)) {
            return forced
        }
        return OnDeviceModelBridge.availability
    }

    /// Off until the person turns it on. Kept in UserDefaults, so it survives relaunches and app updates.
    static func wantsOnDevice(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: EngineChoice.settingKey)
    }

    static func engine(in defaults: UserDefaults = .standard, availability: OnDeviceAvailability = EngineSettings.availability) -> AnalysisEngine {
        EngineChoice.engine(wantsOnDevice: wantsOnDevice(in: defaults), availability: availability)
    }
}

/// The model behind on-device analysis. The real one is Apple's system model;
/// tests and the simulator samples use canned ones.
protocol OnDeviceModel {
    var availability: OnDeviceAvailability { get }
    func answer(image: CGImage, instructions: String, prompt: String, wantsVerdict: Bool) async throws -> OnDeviceAnswer
}

/// Apple's on-device model, on iOS 27 and later. Nothing leaves the phone.
struct SystemOnDeviceModel: OnDeviceModel {
    var availability: OnDeviceAvailability { EngineSettings.availability }

    func answer(image: CGImage, instructions: String, prompt: String, wantsVerdict: Bool) async throws -> OnDeviceAnswer {
        try await OnDeviceModelBridge.answer(image: image, instructions: instructions, prompt: prompt, wantsVerdict: wantsVerdict)
    }
}

/// Analyses a photo on the phone and returns the same `MealAnalysis` Claude
/// does, marked as on-device. It never falls back to Claude by itself.
struct OnDeviceMealAnalyzer: MealAnalyzer {
    var model: OnDeviceModel = SystemOnDeviceModel()

    func analyze(image: UIImage, geometry: PortionGeometry?, note: String?, purpose: AnalysisPurpose) async throws -> MealAnalysis {
        let availability = model.availability
        guard availability.canRun else { throw OnDeviceError.unavailable(availability) }
        guard let cgImage = image.uprightCGImage(maxLongEdge: CGFloat(ClaudeAPI.maxImageLongEdge)) else {
            throw OnDeviceError.failed("The photo could not be prepared.")
        }
        let answer = try await model.answer(
            image: cgImage,
            instructions: OnDeviceAnalysis.instructions(for: purpose),
            prompt: OnDeviceAnalysis.prompt(geometry: geometry, note: note, purpose: purpose),
            wantsVerdict: purpose == .check
        )
        return answer.toAnalysis()
    }
}

/// Reads a drink photo through the on-device meal analysis: the drink kind and
/// volume come from the `MealAnalysis`, the figures from that kind's preset.
struct OnDeviceDrinkPhotoAnalyzer: DrinkPhotoAnalyzer {
    var analyzer: MealAnalyzer = OnDeviceMealAnalyzer()

    func read(image: UIImage, geometry: PortionGeometry?) async throws -> DrinkReading {
        let analysis = try await analyzer.analyze(image: image, geometry: geometry, note: "This is a photo of one drink.", purpose: .log)
        return DrinkReading(from: analysis)
    }
}

/// Picks the analyser for a photo. Demo paths come first and are unchanged;
/// otherwise it is the engine chosen in Settings, unless one is asked for by
/// name, which is how "Try with Claude" works.
struct AnalysisRouter {
    var engine: () -> AnalysisEngine = { EngineSettings.engine() }
    var claude: MealAnalyzer = ClaudeMealAnalyzer()
    var onDevice: MealAnalyzer = OnDeviceMealAnalyzer()
    var claudeDrink: DrinkPhotoAnalyzer = ClaudeDrinkPhotoAnalyzer()
    var forceDemo: () -> Bool = { AnalyzerFactory.forceDemo }

    func analyzer(for draft: MealDraft, forcing forced: AnalysisEngine? = nil) -> MealAnalyzer {
        switch draft.source {
        case .demoDrink: return DemoMealAnalyzer(answer: DemoDrink.analysis)
        case .demo: return DemoMealAnalyzer()
        case let .onDeviceSample(scenario):
            // The sample's "Try with Claude" is canned too: no network from a sample.
            return forced == .claude ? DemoMealAnalyzer(engine: .claude) : OnDeviceMealAnalyzer(model: SampleOnDeviceModel(scenario: scenario))
        case .camera, .library:
            if forceDemo() { return DemoMealAnalyzer() }
            return (forced ?? engine()) == .onDevice ? onDevice : claude
        }
    }

    func drinkAnalyzer(for draft: DrinkPhotoDraft, forcing forced: AnalysisEngine? = nil) -> DrinkPhotoAnalyzer {
        if draft.source == .sample { return SampleDrinkPhotoAnalyzer(scenario: draft.scenario) }
        if forceDemo() { return SampleDrinkPhotoAnalyzer() }
        return (forced ?? engine()) == .onDevice ? OnDeviceDrinkPhotoAnalyzer(analyzer: onDevice) : claudeDrink
    }

    /// The engine chosen in Settings, unless one is asked for by name.
    func engineInUse(forcing forced: AnalysisEngine? = nil) -> AnalysisEngine {
        forced ?? engine()
    }

    /// The engine a photo is analysed with, so a failure can say whose it was.
    /// Nil for the demos, which are canned and belong to neither.
    func engine(for draft: MealDraft, forcing forced: AnalysisEngine? = nil) -> AnalysisEngine? {
        switch draft.source {
        case .demo, .demoDrink: return nil
        case .onDeviceSample: return forced ?? .onDevice
        case .camera, .library: return forceDemo() ? nil : forced ?? engine()
        }
    }
}

/// Canned on-device answers, so a result with its badge, and each way it can
/// fall short, can be shown in the simulator with no camera, key or model.
///
/// Launch with `-sampleOnDeviceResult ok` (or `low`, `none`, `error`).
struct SampleOnDeviceModel: OnDeviceModel {
    enum Scenario: String, CaseIterable {
        case ok, low, none, error
    }

    static let launchArgument = "sampleOnDeviceResult"

    static var launchScenario: Scenario? {
        guard let value = UserDefaults.standard.string(forKey: launchArgument) else { return nil }
        return Scenario(rawValue: value) ?? .ok
    }

    var scenario = Scenario.ok
    var delay: UInt64 = 600_000_000

    var availability: OnDeviceAvailability { .available }

    func answer(image: CGImage, instructions: String, prompt: String, wantsVerdict: Bool) async throws -> OnDeviceAnswer {
        try await Task.sleep(nanoseconds: delay)
        switch scenario {
        case .error: throw OnDeviceError.failed("")
        case .none:
            return OnDeviceAnswer(isFood: false, dishName: "", summary: "The photo shows a plate on a table, but no food that can be made out.", confidence: "medium", items: [])
        case .ok, .low:
            return OnDeviceAnswer(
                isFood: true,
                dishName: "Salmon, rice and broccoli",
                summary: "Grilled salmon with white rice and broccoli.",
                confidence: scenario == .low ? "low" : "medium",
                portionNotes: "Sized from the plate, taken as about 27 cm across.",
                items: [
                    .init(name: "grilled salmon fillet", amount: 150, kcal: 206, proteinG: 22, carbsG: 0, fatG: 12.4, sodiumMg: 61),
                    .init(name: "steamed white rice", amount: 180, kcal: 130, proteinG: 2.7, carbsG: 28.2, fatG: 0.3, fiberG: 0.4, sodiumMg: 1),
                    .init(name: "steamed broccoli", amount: 90, kcal: 35, proteinG: 2.4, carbsG: 7.2, fatG: 0.4, fiberG: 3.3, sugarG: 1.4, sodiumMg: 41),
                ],
                verdict: wantsVerdict ? .init(rating: "healthy", headline: "A balanced plate with plenty of protein.", positives: ["About 40 g of protein"], concerns: ["White rice has little fibre"], suggestions: ["Swap half the rice for more broccoli"]) : nil
            )
        }
    }
}
