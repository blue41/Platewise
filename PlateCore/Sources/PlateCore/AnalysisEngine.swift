import Foundation

/// What analyses a photo: Claude in the cloud, or Apple's model on the phone.
enum AnalysisEngine: String, Codable, CaseIterable {
    case claude
    case onDevice = "on_device"

    /// The short badge shown on a result and on a saved entry.
    var badge: String { self == .claude ? "Claude" : "On-device" }

    /// What VoiceOver says for the badge.
    var spokenLabel: String { self == .claude ? "Analysed by Claude" : "Analysed on this iPhone" }
}

/// Whether the phone can run on-device analysis, and if not, why.
enum OnDeviceAvailability: String, Equatable, CaseIterable {
    case available
    /// Below iOS 27: the system model cannot read images there. The option is not offered at all.
    case unsupportedOS
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    /// Unavailable for a reason this version of the app doesn't know, such as one added by a later iOS.
    case otherReason

    /// The option is shown on iOS 27 and later, usable or not.
    var showsToggle: Bool { self != .unsupportedOS }

    var canRun: Bool { self == .available }

    /// Why the option cannot be used, in the words shown under the toggle. Nil when it can, or when it is hidden.
    var reason: String? {
        switch self {
        case .available, .unsupportedOS: return nil
        case .deviceNotEligible: return "This iPhone doesn't support Apple Intelligence."
        case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in Settings to use on-device analysis."
        case .modelNotReady: return "The on-device model is still downloading."
        case .otherReason: return "On-device analysis isn't available on this iPhone right now."
        }
    }
}

enum EngineChoice {
    /// The key the toggle is stored under. Off until the person turns it on.
    static let settingKey = "useOnDeviceAnalysis"

    /// Claude unless on-device was asked for on a system that offers it.
    ///
    /// When the toggle is on but the model cannot run right now (still
    /// downloading, Apple Intelligence switched off), the choice stays
    /// on-device: the analysis then fails with the reason and offers Claude.
    /// Sending the photo to Claude without being asked is never done.
    static func engine(wantsOnDevice: Bool, availability: OnDeviceAvailability) -> AnalysisEngine {
        wantsOnDevice && availability.showsToggle ? .onDevice : .claude
    }
}

/// When to offer "Try with Claude" under an on-device result. It is only ever
/// an offer: nothing here starts a request.
enum ClaudeFallback: Equatable {
    /// The on-device analysis failed. Carries the error's own text.
    case failed(String)
    /// It found no food or drink in the photo.
    case nothingFound
    /// It gave an answer but with low confidence.
    case lowConfidence

    /// - Parameters:
    ///   - engine: what produced the result, or was asked to.
    ///   - failure: the error text when the analysis failed.
    ///   - found: whether it found food or a drink; nil when it failed.
    ///   - confidence: the result's confidence; nil when it failed.
    static func offer(engine: AnalysisEngine?, failure: String? = nil, found: Bool? = nil, confidence: Confidence? = nil) -> ClaudeFallback? {
        guard engine == .onDevice else { return nil }
        if let failure { return .failed(failure) }
        if found == false { return .nothingFound }
        if confidence == .low { return .lowConfidence }
        return nil
    }

    /// The line shown above the button.
    var message: String {
        switch self {
        case let .failed(text): return text
        case .nothingFound: return "On-device analysis couldn't find food or a drink in this photo."
        case .lowConfidence: return "Not sure about this one."
        }
    }

    static func buttonTitle(hasKey: Bool) -> String {
        hasKey ? "Try with Claude" : "Add a Claude key to try Claude"
    }
}

/// Why on-device analysis did not produce a result.
enum OnDeviceError: Error, Equatable, LocalizedError {
    case unavailable(OnDeviceAvailability)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .unavailable(availability):
            return availability.reason ?? "On-device analysis isn't available on this iPhone."
        case let .failed(detail):
            return detail.isEmpty ? "On-device analysis couldn't read this photo." : "On-device analysis couldn't read this photo. \(detail)"
        }
    }
}
