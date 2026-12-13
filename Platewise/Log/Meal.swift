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
    /// "meal" or "drink". Water and other drinks are logged as entries of their own.
    var kindRaw: String = "meal"
    /// What analysed the photo: "claude" or "on_device". Nil for entries saved
    /// before engines were recorded and for anything not analysed from a photo.
    var engineRaw: String?

    init(date: Date = .now, analysis: MealAnalysis, photo: Data?, geometry: PortionGeometry?, isSample: Bool = false, isDrink: Bool = false) {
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
        self.kindRaw = isDrink ? "drink" : "meal"
        self.engineRaw = analysis.engine?.rawValue
    }

    /// The engine badge to show, if this entry has one.
    var engine: AnalysisEngine? { engineRaw.flatMap(AnalysisEngine.init(rawValue:)) }

    var isDrink: Bool { kindRaw == "drink" }

    /// A single drink as a log entry.
    static func drink(_ item: Ingredient, date: Date = .now, isSample: Bool = false, photo: Data? = nil, engine: AnalysisEngine? = nil) -> Meal {
        let analysis = MealAnalysis(dishName: item.name, summary: "", confidence: .high, portionNotes: "", items: [item], engine: engine)
        return Meal(date: date, analysis: analysis, photo: photo, geometry: nil, isSample: isSample, isDrink: true)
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

extension Sequence where Element == Meal {
    /// The meals that count toward daily totals and Trends: all but demo meals.
    var counted: [Meal] { filter { !$0.isSample } }
}

enum LogDate {
    /// The day the Today screen should show when the app comes back or the date
    /// changes: the new today if it was showing today, otherwise the day the
    /// user chose.
    static func shownDay(_ day: Date, followsToday: Bool, now: Date = .now, calendar: Calendar = .current) -> Date {
        followsToday ? calendar.startOfDay(for: now) : day
    }

    /// The date for a meal logged while `day` is on screen: now when that is
    /// today, otherwise that day at the current time of day.
    static func forMeal(loggedOn day: Date, now: Date = .now, calendar: Calendar = .current) -> Date {
        if calendar.isDate(day, inSameDayAs: now) { return now }
        let start = calendar.startOfDay(for: day)
        let time = calendar.dateComponents([.hour, .minute, .second], from: now)
        if let date = calendar.date(bySettingHour: time.hour ?? 12, minute: time.minute ?? 0, second: time.second ?? 0, of: start),
           calendar.isDate(date, inSameDayAs: start) {
            return date
        }
        return start.addingTimeInterval(12 * 3600)
    }
}
