import Observation
import UIKit

/// Where the menu comes from.
enum MenuSource: Identifiable {
    case camera
    case photo(UIImage)
    case demo

    var id: String {
        switch self {
        case .camera: return "camera"
        case .photo: return "photo"
        case .demo: return "demo"
        }
    }
}

/// What Menu Lens knows about the menu in view.
@MainActor
@Observable
final class MenuLensModel {
    enum Phase: Equatable {
        /// Text is being recognised; nothing has been sent anywhere yet.
        case looking
        /// The recognised text is with Claude.
        case reading
        case ready
        case failed(String)
    }

    let isDemo: Bool
    let photos = DishPhotoStore()

    private(set) var lines: [MenuLine] = []
    private(set) var imageSize: CGSize = .zero
    private(set) var dishes: [MenuDish] = []
    /// Where each dish is in the picture right now, from 0 to 1.
    private(set) var boxes: [String: CGRect] = [:]
    private(set) var phase = Phase.looking
    private(set) var focusedID: String?

    init(isDemo: Bool) {
        self.isDemo = isDemo
    }

    var focusedDish: MenuDish? { dishes.first { $0.id == focusedID } }

    /// New text from the camera or a still picture.
    func update(lines: [MenuLine], imageSize: CGSize) {
        self.lines = lines
        self.imageSize = imageSize
        boxes = MenuMatcher.locate(dishes, in: lines)
    }

    /// Sends the recognised text to Claude once, to learn which lines are dishes.
    func readMenu() async {
        let texts = lines.map(\.text)
        guard !texts.isEmpty, phase != .reading else { return }
        phase = .reading
        do {
            let found: [MenuDish]
            if isDemo || AnalyzerFactory.forceDemo {
                try await Task.sleep(nanoseconds: 700_000_000)
                found = DemoMenu.dishes(in: texts)
            } else {
                guard let key = APIKeyStore.load() else { throw ClaudeError.missingAPIKey }
                let modelID = UserDefaults.standard.string(forKey: "modelID") ?? ClaudeModel.default.id
                found = try await ClaudeNutritionClient(apiKey: key, model: .named(modelID)).readMenu(lines: texts)
            }
            dishes = found
            boxes = MenuMatcher.locate(found, in: lines)
            phase = found.isEmpty ? .failed("No dishes were found in that text. Get the menu sharp and in view, then try again.") : .ready
            // The first few photos are fetched ahead so the first hover is quick.
            found.prefix(3).forEach(photos.load)
        } catch is CancellationError {
            phase = .looking
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Forgets the dishes so the menu can be read again.
    func reset() {
        dishes = []
        boxes = [:]
        focusedID = nil
        phase = .looking
    }

    /// Dish boxes in the view's own coordinates.
    func viewBoxes(viewSize: CGSize, fill: Bool) -> [String: CGRect] {
        boxes.mapValues { ImageFitting.rect($0, imageSize: imageSize, viewSize: viewSize, fill: fill) }
    }

    /// Picks the dish under `point` and starts fetching its photo.
    func focus(at point: CGPoint, viewSize: CGSize, fill: Bool) {
        focus(at: point, in: viewBoxes(viewSize: viewSize, fill: fill))
    }

    /// The same, for boxes that are already in the view's coordinates (the pinned ones).
    func focus(at point: CGPoint, in boxes: [String: CGRect]) {
        focusedID = MenuMatcher.focused(at: point, boxes: boxes, current: focusedID, reach: 36)
        if let dish = focusedDish { photos.load(for: dish) }
    }
}
