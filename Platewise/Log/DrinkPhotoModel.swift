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

    /// Why a "Try with Claude" attempt failed. What was on screen before it stays.
    private(set) var claudeFailure: String?

    @ObservationIgnored private let analyzer: DrinkPhotoAnalyzer
    /// What "Try with Claude" uses. Only ever called from `tryWithClaude()`.
    @ObservationIgnored private let claudeAnalyzer: () -> DrinkPhotoAnalyzer

    /// True when the answer is canned, so what is saved is marked as sample data.
    let isSample: Bool
    /// The engine the photo was first read with. Nil for canned answers.
    let engine: AnalysisEngine?
    /// The engine behind what is on screen now.
    private(set) var resultEngine: AnalysisEngine?

    init(
        draft: DrinkPhotoDraft,
        analyzer: DrinkPhotoAnalyzer? = nil,
        isSample: Bool? = nil,
        engine: AnalysisEngine? = nil,
        claudeAnalyzer: (() -> DrinkPhotoAnalyzer)? = nil
    ) {
        self.draft = draft
        self.analyzer = analyzer ?? DrinkPhotoAnalyzerFactory.make(for: draft)
        let sample = isSample ?? DrinkPhotoAnalyzerFactory.isSample(draft)
        self.isSample = sample
        self.engine = engine ?? (analyzer == nil && !sample ? AnalysisRouter().engineInUse() : nil)
        self.claudeAnalyzer = claudeAnalyzer ?? { DrinkPhotoAnalyzerFactory.make(for: draft, forcing: .claude) }
        resultEngine = self.engine
    }

    /// Reads the photo with the chosen engine. Safe to call again after a failure.
    func read() async {
        claudeFailure = nil
        await read(with: analyzer, as: engine)
    }

    /// Whether to offer Claude for what is on screen: only when the on-device
    /// engine failed, found no drink, or was not confident.
    var fallback: ClaudeFallback? {
        switch phase {
        case .reading: return nil
        case .ready: return ClaudeFallback.offer(engine: resultEngine, found: true, confidence: drink?.reading.confidence)
        case .noDrink: return ClaudeFallback.offer(engine: resultEngine, found: false)
        case let .failed(message): return ClaudeFallback.offer(engine: resultEngine, failure: message)
        }
    }

    /// Sends the photo to Claude because the person asked. If Claude fails,
    /// what the on-device engine gave is put back, with the reason.
    func tryWithClaude() async {
        let before = (phase, drink, resultEngine)
        claudeFailure = nil
        phase = .reading
        do {
            let reading = try await claudeAnalyzer().read(image: draft.image, geometry: draft.geometry)
            show(reading, engine: .claude)
        } catch is CancellationError {
            (phase, drink, resultEngine) = before
        } catch {
            claudeFailure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            (phase, drink, resultEngine) = before
        }
    }

    private func read(with analyzer: DrinkPhotoAnalyzer, as engine: AnalysisEngine?) async {
        phase = .reading
        drink = nil
        resultEngine = engine
        do {
            show(try await analyzer.read(image: draft.image, geometry: draft.geometry), engine: engine)
        } catch is CancellationError {
            return
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func show(_ reading: DrinkReading, engine: AnalysisEngine?) {
        resultEngine = reading.engine ?? engine
        if reading.isDrink {
            drink = DrinkDraft(reading: reading)
            phase = .ready
        } else {
            drink = nil
            phase = .noDrink(reading.note)
        }
    }

    /// Saves the drink on screen to `day`. Returns nil, with `saveError` set, when the save fails.
    func log(on day: Date, in context: ModelContext, now: Date = .now) -> Meal? {
        guard phase == .ready, let drink else { return nil }
        let failures = SaveFailures()
        let photo = draft.image.jpegData(maxLongEdge: 1280, quality: 0.75)
        let meal = DrinkLog.log(drink.item, on: day, in: context, photo: photo, isSample: isSample, engine: resultEngine, failures: failures, now: now)
        saveError = failures.message
        return meal
    }
}
