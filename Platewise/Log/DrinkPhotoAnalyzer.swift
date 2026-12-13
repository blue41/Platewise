import UIKit

/// A photo of a drink waiting to be read, with whatever depth measurements came with it.
struct DrinkPhotoDraft: Identifiable {
    enum Source { case camera, library, sample }

    let id = UUID()
    let image: UIImage
    /// Nil on phones without LiDAR, for library photos, and when no flat surface was found.
    let geometry: PortionGeometry?
    let source: Source
    /// For a sample only: what it is read as.
    var scenario = SampleDrink.Scenario.water
}

protocol DrinkPhotoAnalyzer {
    func read(image: UIImage, geometry: PortionGeometry?) async throws -> DrinkReading
}

/// Sends the photo to Claude with the key and model chosen in Settings.
struct ClaudeDrinkPhotoAnalyzer: DrinkPhotoAnalyzer {
    func read(image: UIImage, geometry: PortionGeometry?) async throws -> DrinkReading {
        guard let key = APIKeyStore.load() else { throw ClaudeError.missingAPIKey }
        guard let jpeg = image.jpegData(maxLongEdge: CGFloat(ClaudeAPI.maxImageLongEdge), quality: 0.8) else {
            throw ClaudeError.malformedResponse("The photo could not be prepared for upload.")
        }
        let modelID = UserDefaults.standard.string(forKey: "modelID") ?? ClaudeModel.default.id
        let client = ClaudeNutritionClient(apiKey: key, model: .named(modelID))
        return try await client.readDrink(imageJPEG: jpeg, geometry: geometry)
    }
}

/// A canned answer: no camera, no API key and no network. Nothing is sent anywhere.
struct SampleDrinkPhotoAnalyzer: DrinkPhotoAnalyzer {
    var scenario = SampleDrink.Scenario.water
    var delay: UInt64 = 700_000_000

    func read(image: UIImage, geometry: PortionGeometry?) async throws -> DrinkReading {
        try await Task.sleep(nanoseconds: delay)
        if scenario == .error { throw ClaudeError.missingAPIKey }
        return SampleDrink.reading(scenario)
    }
}

enum DrinkPhotoAnalyzerFactory {
    /// A sample, and any photo while the app runs with `-demoAnalyzer`, gets a canned answer.
    static func make(for draft: DrinkPhotoDraft) -> DrinkPhotoAnalyzer {
        if draft.source == .sample { return SampleDrinkPhotoAnalyzer(scenario: draft.scenario) }
        return AnalyzerFactory.forceDemo ? SampleDrinkPhotoAnalyzer() : ClaudeDrinkPhotoAnalyzer()
    }

    /// What is saved from a canned answer is marked as sample data.
    static func isSample(_ draft: DrinkPhotoDraft) -> Bool {
        draft.source == .sample || AnalyzerFactory.forceDemo
    }
}

/// Drawn drinks with canned readings, so the confirm screen can be opened in
/// the simulator without a camera.
///
/// Launch with `-sampleDrinkConfirm` to open it on a glass of water. A word
/// after it picks another case: `latte`, `beer`, `none` (no drink in the
/// photo) or `error` (the analysis failed).
enum SampleDrink {
    enum Scenario: String, CaseIterable {
        case water, latte, beer, none, error
    }

    static let launchArgument = "-sampleDrinkConfirm"

    /// The scenario asked for on the command line, if any.
    static func scenario(in arguments: [String]) -> Scenario? {
        guard let index = arguments.firstIndex(of: launchArgument) else { return nil }
        let next = index + 1 < arguments.count ? arguments[index + 1] : ""
        return Scenario(rawValue: next) ?? .water
    }

    static var launchScenario: Scenario? { scenario(in: ProcessInfo.processInfo.arguments) }

    static func draft(_ scenario: Scenario) -> DrinkPhotoDraft {
        DrinkPhotoDraft(image: image(scenario), geometry: nil, source: .sample, scenario: scenario)
    }

    static func reading(_ scenario: Scenario) -> DrinkReading {
        switch scenario {
        case .water, .error:
            return DrinkReading(isDrink: true, name: "Water", preset: .water, container: .glass, volumeMl: 250, confidence: .high, note: "An ordinary tumbler, filled to just below the rim.")
        case .latte:
            return DrinkReading(isDrink: true, name: "Iced latte", preset: DrinkPreset.all.first { $0.id == "latte" } ?? .other, container: .glass, volumeMl: 350, note: "A tall glass, about three-quarters liquid and the rest ice.")
        case .beer:
            return DrinkReading(isDrink: true, name: "Lager", preset: .typical(for: .beer), container: .glass, volumeMl: 500, note: "A large beer glass, filled to the line below the foam.")
        case .none:
            return DrinkReading(isDrink: false, name: "", preset: .other, container: .other, volumeMl: 0, note: "The photo shows an empty table.")
        }
    }

    static func image(_ scenario: Scenario) -> UIImage {
        switch scenario {
        case .water, .error: return glass(liquid: UIColor(red: 0.74, green: 0.87, blue: 0.96, alpha: 1), fillFrom: 380)
        case .latte: return DemoDrink.image
        case .beer: return glass(liquid: UIColor(red: 0.93, green: 0.68, blue: 0.20, alpha: 1), fillFrom: 420, foam: true)
        case .none: return glass(liquid: nil, fillFrom: 0)
        }
    }

    /// A tumbler on a table, drawn so no photo has to ship with the app.
    private static func glass(liquid: UIColor?, fillFrom top: CGFloat, foam: Bool = false) -> UIImage {
        let size = CGSize(width: 1200, height: 1600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor(red: 0.90, green: 0.88, blue: 0.84, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.80, green: 0.76, blue: 0.70, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: 1250, width: size.width, height: 350))
            guard let liquid else { return }

            let outline = UIBezierPath()
            outline.move(to: CGPoint(x: 380, y: 320))
            outline.addLine(to: CGPoint(x: 820, y: 320))
            outline.addLine(to: CGPoint(x: 770, y: 1300))
            outline.addLine(to: CGPoint(x: 430, y: 1300))
            outline.close()
            cg.setShadow(offset: CGSize(width: 0, height: 24), blur: 50, color: UIColor.black.withAlphaComponent(0.3).cgColor)
            UIColor(white: 0.98, alpha: 1).setFill()
            outline.fill()
            cg.setShadow(offset: .zero, blur: 0, color: nil)

            cg.saveGState()
            outline.addClip()
            liquid.setFill()
            cg.fill(CGRect(x: 300, y: top, width: 600, height: 1000))
            if foam {
                UIColor(white: 1, alpha: 0.95).setFill()
                cg.fill(CGRect(x: 300, y: top - 70, width: 600, height: 80))
            }
            UIColor(white: 1, alpha: 0.35).setFill()
            cg.fill(CGRect(x: 440, y: top + 40, width: 36, height: 760))
            cg.restoreGState()

            UIColor(white: 0.78, alpha: 1).setStroke()
            outline.lineWidth = 10
            outline.stroke()
        }
    }
}
