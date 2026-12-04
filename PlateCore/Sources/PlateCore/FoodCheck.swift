import Foundation

/// Why a photo is being analysed.
enum AnalysisPurpose: String {
    /// To log what was eaten. The request and answer are the nutrition breakdown only.
    case log
    /// To help decide whether to eat it: the breakdown plus a verdict and
    /// suggestions. Nothing is logged unless the user asks.
    case check
}

/// How a food rates as an everyday choice.
enum HealthRating: String, Codable, CaseIterable {
    case healthy, moderate, lessHealthy

    /// Anything unrecognised reads as the middle rating, never as a failure.
    init(payloadName: String) {
        switch payloadName {
        case "healthy": self = .healthy
        case "less_healthy": self = .lessHealthy
        default: self = .moderate
        }
    }

    var payloadName: String {
        switch self {
        case .healthy: return "healthy"
        case .moderate: return "moderate"
        case .lessHealthy: return "less_healthy"
        }
    }

    var label: String {
        switch self {
        case .healthy: return "Healthy choice"
        case .moderate: return "Fine in moderation"
        case .lessHealthy: return "Best kept occasional"
        }
    }
}

/// The verdict shown in photo check mode.
struct HealthAssessment: Codable, Equatable {
    var rating: HealthRating
    /// One sentence giving the verdict and its main reason.
    var headline: String
    var positives: [String]
    var concerns: [String]
    var suggestions: [String]

    /// At most this many points are kept in each list.
    static let maxPoints = 4

    /// Trims every line, drops empty ones and keeps the first few.
    init(rating: HealthRating, headline: String, positives: [String], concerns: [String], suggestions: [String]) {
        func clean(_ lines: [String]) -> [String] {
            Array(lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(Self.maxPoints))
        }
        self.rating = rating
        self.headline = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        self.positives = clean(positives)
        self.concerns = clean(concerns)
        self.suggestions = clean(suggestions)
    }
}

/// How a food would sit in the day. Worked out on the phone: none of these
/// figures are sent with the photo.
struct DayFit: Equatable {
    /// Calories in the food being checked.
    let kcal: Double
    /// The day's budget (goal plus any active calories) and what is already logged.
    let budgetKcal: Double
    let loggedKcal: Double

    var leftBeforeKcal: Double { budgetKcal - loggedKcal }
    var leftAfterKcal: Double { leftBeforeKcal - kcal }
    var fits: Bool { leftAfterKcal >= 0 }
    /// Share of the whole day's budget this food uses, from 0 up.
    var shareOfBudget: Double { budgetKcal > 0 ? max(0, kcal) / budgetKcal : 0 }
}
