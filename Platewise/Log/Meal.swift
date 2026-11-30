import Foundation
import SwiftData

/// A logged meal. Ingredients are stored as JSON so the model's breakdown can
/// be edited later without a schema migration per field.
@Model
final class Meal {
    var id: UUID
    var date: Date
    var dishName: String
    var summary: String
    var confidenceRaw: String
    var portionNotes: String
    @Attribute(.externalStorage) var photo: Data?
    var itemsData: Data
    var geometryData: Data?
    /// True for the built-in demo meal: canned numbers, never written to Apple Health.
    var isSample: Bool = false

    init(date: Date = .now, analysis: MealAnalysis, photo: Data?, geometry: PortionGeometry?, isSample: Bool = false) {
        self.id = UUID()
        self.date = date
        self.dishName = analysis.dishName
        self.summary = analysis.summary
        self.confidenceRaw = analysis.confidence.rawValue
        self.portionNotes = analysis.portionNotes
        self.photo = photo
        self.itemsData = (try? JSONEncoder().encode(analysis.items)) ?? Data()
        self.geometryData = geometry.flatMap { try? JSONEncoder().encode($0) }
        self.isSample = isSample
    }

    var items: [Ingredient] {
        get { (try? JSONDecoder().decode([Ingredient].self, from: itemsData)) ?? [] }
        set { itemsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var totals: Nutrients { items.reduce(.zero) { $0 + $1.nutrients } }
    var confidence: Confidence { Confidence(rawValue: confidenceRaw) ?? .medium }
    var geometry: PortionGeometry? {
        geometryData.flatMap { try? JSONDecoder().decode(PortionGeometry.self, from: $0) }
    }
}
