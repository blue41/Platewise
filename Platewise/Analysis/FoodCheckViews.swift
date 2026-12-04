import SwiftUI

extension HealthRating {
    var tint: Color {
        switch self {
        case .healthy: return .green
        case .moderate: return Color(red: 0.72, green: 0.50, blue: 0.02)
        case .lessHealthy: return Color(red: 0.85, green: 0.30, blue: 0.20)
        }
    }

    var symbolName: String {
        switch self {
        case .healthy: return "checkmark.seal.fill"
        case .moderate: return "equal.circle.fill"
        case .lessHealthy: return "exclamationmark.triangle.fill"
        }
    }
}

/// The verdict at the top of a food check: the rating, why, and what stands out.
struct VerdictCard: View {
    let assessment: HealthAssessment

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(assessment.rating.label, systemImage: assessment.rating.symbolName)
                .font(.title3.weight(.bold))
                .foregroundStyle(assessment.rating.tint)
                .accessibilityIdentifier("verdictRating")
            if !assessment.headline.isEmpty {
                Text(assessment.headline).font(.subheadline)
            }
            if !assessment.positives.isEmpty || !assessment.concerns.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(assessment.positives, id: \.self) { point in
                        PointRow(text: point, symbol: "plus.circle.fill", tint: .green)
                    }
                    ForEach(assessment.concerns, id: \.self) { point in
                        PointRow(text: point, symbol: "exclamationmark.circle.fill", tint: .orange)
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// One line with a leading symbol, e.g. a reason or a suggestion.
struct PointRow: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).font(.footnote)
            Text(text).font(.subheadline)
        }
    }
}

/// How the food would sit in today's calories. Worked out on the phone.
struct DayFitRows: View {
    let fit: DayFit

    var body: some View {
        LabeledContent("This food", value: "\(fit.kcal.wholeText) kcal · \((fit.shareOfBudget * 100).wholeText)% of your day")
        LabeledContent("Left today before it", value: "\(max(0, fit.leftBeforeKcal).wholeText) kcal")
        if fit.fits {
            LabeledContent("Left if you have it", value: "\(fit.leftAfterKcal.wholeText) kcal")
        } else {
            LabeledContent("Over your goal by", value: "\((-fit.leftAfterKcal).wholeText) kcal")
                .foregroundStyle(.orange)
        }
    }
}
