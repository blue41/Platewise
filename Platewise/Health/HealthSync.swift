import HealthKit
import Observation

/// Owns the Apple Health permission, writes logged meals to Health and keeps
/// them in step with later edits and deletions. Writes run one after another,
/// in the order requested. Reading is in `HealthReader`.
@MainActor
@Observable
final class HealthSync {
    static let shared = HealthSync()
    static let enabledKey = "healthSyncEnabled"
    static let addActiveKey = "addActiveEnergyToGoal"

    /// Goes up whenever permission may have changed, so screens read Health again.
    private(set) var accessVersion = 0

    /// The last failure, shown in Settings. Cleared by the next success.
    private(set) var lastError: String?
    private(set) var lastSuccess: Date?
    private(set) var pending = 0

    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private var tail: Task<Void, Never>?

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    /// True when the user allowed at least one nutrition category.
    var hasWriteAccess: Bool {
        isAvailable && HealthExport.nutrientTypes.contains { canWrite($0.quantityType) }
    }

    /// Shows the Health permission sheet when there is something new to ask for.
    func requestAccess() async -> Bool {
        guard isAvailable else {
            lastError = "Apple Health isn't available on this device."
            return false
        }
        do {
            try await store.requestAuthorization(toShare: HealthExport.shareTypes, read: HealthReader.readTypes)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        // Writing may have been declined while reading was allowed, and Health
        // never says which reads were allowed, so any answer counts as connected.
        lastError = nil
        accessVersion += 1
        return true
    }

    /// Call at launch. A version that adds categories has to ask for them; when
    /// nothing new is needed Health shows nothing.
    func refreshAccessIfEnabled() async {
        guard isEnabled, isAvailable else { return }
        _ = try? await store.requestAuthorization(toShare: HealthExport.shareTypes, read: HealthReader.readTypes)
        accessVersion += 1
    }

    /// Saves a meal to Health, replacing what was written for it before.
    func upsert(_ meal: Meal) {
        guard isEnabled, !meal.isSample else { return }
        let record = meal.healthRecord
        enqueue { try await $0.write(record) }
    }

    /// Removes a meal's entries from Health.
    func remove(mealID: UUID) {
        guard isEnabled else { return }
        enqueue { try await $0.delete(mealID: mealID) }
    }

    /// Writes every real meal again. Safe to repeat: each meal replaces itself.
    func syncAll(_ meals: [Meal]) {
        guard isEnabled else { return }
        let records = meals.filter { !$0.isSample }.map(\.healthRecord)
        enqueue { sync in
            for record in records { try await sync.write(record) }
        }
    }

    func report(_ error: Error) {
        lastError = error.localizedDescription
    }

    /// Waits for every queued write. Used by tests.
    func waitUntilIdle() async {
        while let task = tail {
            await task.value
            if task == tail { break }
        }
    }

    private func canWrite(_ type: HKQuantityType) -> Bool {
        store.authorizationStatus(for: type) == .sharingAuthorized
    }

    private func enqueue(_ work: @escaping @MainActor (HealthSync) async throws -> Void) {
        let previous = tail
        pending += 1
        tail = Task {
            await previous?.value
            do {
                try await work(self)
                lastError = nil
                if hasWriteAccess { lastSuccess = .now }
            } catch {
                lastError = error.localizedDescription
            }
            pending -= 1
        }
    }

    private func write(_ record: HealthMealRecord) async throws {
        // Reading without writing is a valid choice; Settings says when writing is off.
        guard hasWriteAccess else { return }
        try await delete(mealID: record.id)
        guard let correlation = HealthExport.correlation(for: record, allowed: canWrite) else { return }
        try await store.save(correlation)
    }

    private func delete(mealID: UUID) async throws {
        guard hasWriteAccess else { return }
        let writable = HealthExport.nutrientTypes.map(\.identifier).filter { canWrite(HKQuantityType($0)) }
        try await Self.deleteSamples(ofMeal: mealID, types: writable, from: store)
    }

    /// Runs off the main actor so the predicate never has to cross to it.
    private nonisolated static func deleteSamples(
        ofMeal mealID: UUID,
        types: [HKQuantityTypeIdentifier],
        from store: HKHealthStore
    ) async throws {
        let predicate = HealthExport.predicate(forMeal: mealID)
        // The food entry first: deleting only its samples would leave an empty entry behind.
        _ = try await store.deleteObjects(of: HKCorrelationType(.food), predicate: predicate)
        for identifier in types {
            _ = try await store.deleteObjects(of: HKQuantityType(identifier), predicate: predicate)
        }
    }
}
