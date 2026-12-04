import UIKit

/// A photo waiting to be analysed, with whatever depth measurements came with it.
struct MealDraft: Identifiable {
    enum Source {
        case camera, library, demo, demoDrink

        /// Canned answers: no network, and what is saved is marked as sample data.
        var isDemo: Bool { self == .demo || self == .demoDrink }
    }

    let id = UUID()
    let image: UIImage
    let geometry: PortionGeometry?
    let source: Source
    /// `.check` opens the result as a food check: a verdict first, and nothing logged unless asked.
    var purpose = AnalysisPurpose.log
}

protocol MealAnalyzer {
    func analyze(image: UIImage, geometry: PortionGeometry?, note: String?, purpose: AnalysisPurpose) async throws -> MealAnalysis
}

/// Sends the photo to Claude with the key and model chosen in Settings.
struct ClaudeMealAnalyzer: MealAnalyzer {
    func analyze(image: UIImage, geometry: PortionGeometry?, note: String?, purpose: AnalysisPurpose) async throws -> MealAnalysis {
        guard let key = APIKeyStore.load() else { throw ClaudeError.missingAPIKey }
        guard let jpeg = image.jpegData(maxLongEdge: CGFloat(ClaudeAPI.maxImageLongEdge), quality: 0.8) else {
            throw ClaudeError.malformedResponse("The photo could not be prepared for upload.")
        }
        let modelID = UserDefaults.standard.string(forKey: "modelID") ?? ClaudeModel.default.id
        let client = ClaudeNutritionClient(apiKey: key, model: .named(modelID))
        return try await client.analyze(imageJPEG: jpeg, geometry: geometry, note: note, purpose: purpose)
    }
}

enum AnalyzerFactory {
    /// Launch with `-demoAnalyzer` to run the whole flow without the network.
    static var forceDemo: Bool { ProcessInfo.processInfo.arguments.contains("-demoAnalyzer") }

    static func make(for draft: MealDraft) -> MealAnalyzer {
        if draft.source == .demoDrink { return DemoMealAnalyzer(answer: DemoDrink.analysis) }
        return draft.source == .demo || forceDemo ? DemoMealAnalyzer() : ClaudeMealAnalyzer()
    }
}

extension UIImage {
    /// Re-encodes as an upright JPEG no larger than `maxLongEdge` pixels on its long side.
    func jpegData(maxLongEdge: CGFloat, quality: CGFloat) -> Data? {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let ratio = min(1, maxLongEdge / max(pixels.width, pixels.height))
        let target = CGSize(width: (pixels.width * ratio).rounded(), height: (pixels.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: quality) { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
