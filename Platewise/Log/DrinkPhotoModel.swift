import Observation
import SwiftData
import UIKit

/// Reads one drink photo and holds what the confirm screen shows. The screen
/// only ever changes the drink by tapping; nothing here takes typed input.
@MainActor
@Observable
final class DrinkPhotoModel {
    enum Phase: Equatable {
        case reading
        case ready
        /// The photo shows no drink. Carries what it shows instead, when known.
        case noDrink(String)
        /// The analysis failed. Carries the error's own text.
        case failed(String)
    }

    let draft: DrinkPhotoDraft
    private(set) var phase = Phase.reading
    /// Set once the photo has been read as a drink.
    var drink: DrinkDraft?
    /// Why a save did not work, for the screen to show.
    var saveError: String?

    @ObservationIgnored private let analyzer: DrinkPhotoAnalyzer

    /// True when the answer is canned, so what is saved is marked as sample data.
    let isSample: Bool

    init(draft: DrinkPhotoDraft, analyzer: DrinkPhotoAnalyzer? = nil, isSample: Bool? = nil) {
        self.draft = draft
        self.analyzer = analyzer ?? DrinkPhotoAnalyzerFactory.make(for: draft)
        self.isSample = isSample ?? DrinkPhotoAnalyzerFactory.isSample(draft)
    }

    /// Reads the photo. Safe to call again after a failure.
    func read() async {
        phase = .reading
        drink = nil
        do {
            let reading = try await analyzer.read(image: draft.image, geometry: draft.geometry)
            if reading.isDrink {
                drink = DrinkDraft(reading: reading)
                phase = .ready
            } else {
                phase = .noDrink(reading.note)
            }
        } catch is CancellationError {
            return
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Saves the drink on screen to `day`. Returns nil, with `saveError` set, when the save fails.
    func log(on day: Date, in context: ModelContext, now: Date = .now) -> Meal? {
        guard phase == .ready, let drink else { return nil }
        let failures = SaveFailures()
        let photo = draft.image.jpegData(maxLongEdge: 1280, quality: 0.75)
        let meal = DrinkLog.log(drink.item, on: day, in: context, photo: photo, isSample: isSample, failures: failures, now: now)
        saveError = failures.message
        return meal
    }
}
