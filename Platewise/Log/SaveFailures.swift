import Observation
import OSLog

/// Failed saves are logged and shown to the user instead of being ignored.
/// `RootView` shows `message` in an alert; a sheet shows the returned text itself.
@MainActor
@Observable
final class SaveFailures {
    static let shared = SaveFailures()

    /// The failure waiting to be shown. Set back to nil when the alert is dismissed.
    var message: String?

    @ObservationIgnored private let log = Logger(subsystem: "dev.platewise.ios", category: "storage")

    /// Runs `save`. Returns nil when it worked, otherwise the text to show.
    /// - Parameter show: false when the caller presents the text itself.
    @discardableResult
    func attempt(_ action: String, show: Bool = true, _ save: () throws -> Void) -> String? {
        do {
            try save()
            return nil
        } catch {
            log.error("\(action, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            let text = "\(action) didn't work, so the change is not in your log.\n\n\(error.localizedDescription)"
            // One alert at a time: a save can fail on every keystroke.
            if show, message == nil { message = text }
            return text
        }
    }
}
