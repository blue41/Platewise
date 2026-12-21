import SwiftUI

enum MacroColor {
    static let protein = Color(red: 0.91, green: 0.30, blue: 0.36)
    static let carbs = Color(red: 0.95, green: 0.58, blue: 0.16)
    static let fat = Color(red: 0.35, green: 0.45, blue: 0.90)
    static let water = Color(red: 0.16, green: 0.60, blue: 0.92)
    /// A darker water blue for filled buttons and chips, so white text on it stays readable.
    static let waterStrong = Color(red: 0.05, green: 0.40, blue: 0.72)
}

extension Double {
    /// "1,240"
    var wholeText: String { rounded().formatted(.number.precision(.fractionLength(0))) }
    /// "12.5" or "12"
    var shortText: String { formatted(.number.precision(.fractionLength(0...1))) }
}

extension Confidence {
    var label: String {
        switch self {
        case .low: return "Low confidence"
        case .medium: return "Medium confidence"
        case .high: return "High confidence"
        }
    }

    var tint: Color {
        switch self {
        case .low: return Color(red: 0.85, green: 0.30, blue: 0.20)
        case .medium: return Color(red: 0.72, green: 0.50, blue: 0.02)
        case .high: return .green
        }
    }
}

/// Small rounded label, e.g. "assumed" or "LiDAR".
struct Tag: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16), in: Capsule())
            .foregroundStyle(tint)
    }
}

/// Says which engine analysed a photo: "On-device" or "Claude".
struct EngineBadge: View {
    let engine: AnalysisEngine

    var body: some View {
        Tag(text: engine.badge, tint: engine == .onDevice ? .indigo : .secondary)
            .accessibilityLabel(engine.spokenLabel)
            .accessibilityIdentifier("engineBadge")
    }
}

extension View {
    /// A "Done" bar above the keyboard while `isActive` is true.
    ///
    /// Used instead of a `.keyboard` toolbar: on iOS 18.1 SwiftUI's own bar logs
    /// "Invalid frame dimension (negative or non-finite)" each time a screen
    /// that declares one appears.
    func keyboardDoneBar(isActive: Bool, done: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if isActive {
                HStack {
                    Spacer()
                    Button("Done", action: done).fontWeight(.semibold)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
    }
}
