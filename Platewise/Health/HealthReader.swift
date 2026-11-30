import HealthKit

struct WorkoutSummary: Identifiable, Equatable {
    let id: UUID
    let name: String
    let start: Date
    let minutes: Double
    let kcal: Double?
}

/// What Apple Health knows about one day. A nil means Health had nothing, or
/// the user did not allow that category: the two cannot be told apart.
struct DayActivity: Equatable {
    var activeKcal: Double?
    var restingKcal: Double?
    var steps: Double?
    var sleepHours: Double?
    var weight: Measured?
    var bodyFatPercent: Double?
    var workouts: [WorkoutSummary] = []

    var isEmpty: Bool { self == DayActivity() }
}

/// A value in the unit the user has chosen in Health.
struct Measured: Equatable {
    let value: Double
    let unit: String
}

struct DatedValue: Identifiable, Equatable {
    let date: Date
    let value: Double
    var id: Date { date }
}

/// Energy burned in one day.
struct DayBurn: Equatable {
    let activeKcal: Double?
    let totalKcal: Double
}

struct HealthSeries: Equatable {
    let unit: String
    let points: [DatedValue]
}

/// Reads from Apple Health. Everything read stays on the phone: none of it is
/// sent to Claude or anywhere else. Failures and refusals come back as "no data".
enum HealthReader {
    private static let store = HKHealthStore()

    static var readTypes: Set<HKObjectType> {
        [
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.basalEnergyBurned),
            HKQuantityType(.stepCount),
            HKQuantityType(.bodyMass),
            HKQuantityType(.bodyFatPercentage),
            HKQuantityType(.bloodGlucose),
            HKCategoryType(.sleepAnalysis),
            HKObjectType.workoutType(),
        ]
    }

    // MARK: Pure helpers

    /// The day's calorie budget. Only active energy is added: resting energy is
    /// already part of any daily goal.
    static func budget(goal: Double, activeKcal: Double?, addActive: Bool) -> Double {
        guard addActive, let activeKcal, activeKcal.isFinite, activeKcal > 0 else { return goal }
        return goal + activeKcal
    }

    /// Total time covered by the intervals, counting overlaps once. A phone and
    /// a watch often both record the same sleep.
    static func coveredDuration(_ intervals: [DateInterval]) -> TimeInterval {
        var total: TimeInterval = 0
        var current: DateInterval?
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let open = current, interval.start <= open.end {
                current = DateInterval(start: open.start, end: max(open.end, interval.end))
            } else {
                total += current?.duration ?? 0
                current = interval
            }
        }
        return total + (current?.duration ?? 0)
    }

    /// The night that ends on `day`: from noon the day before to noon that day.
    static func sleepWindow(endingOn day: Date, calendar: Calendar = .current) -> DateInterval {
        let start = calendar.startOfDay(for: day)
        return DateInterval(start: start.addingTimeInterval(-12 * 3600), end: start.addingTimeInterval(12 * 3600))
    }

    static func name(of type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "Run"
        case .walking: return "Walk"
        case .hiking: return "Hike"
        case .cycling: return "Cycling"
        case .swimming: return "Swim"
        case .yoga: return "Yoga"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength training"
        case .highIntensityIntervalTraining: return "HIIT"
        case .downhillSkiing: return "Skiing"
        case .snowboarding: return "Snowboarding"
        case .crossCountrySkiing: return "Cross-country skiing"
        case .rowing: return "Rowing"
        case .elliptical: return "Elliptical"
        case .pilates: return "Pilates"
        case .tennis: return "Tennis"
        case .soccer: return "Football"
        case .basketball: return "Basketball"
        case .golf: return "Golf"
        case .dance, .cardioDance, .socialDance: return "Dance"
        case .climbing: return "Climbing"
        default: return "Workout"
        }
    }

    // MARK: Queries

    static func activity(on day: Date) async -> DayActivity {
        guard HKHealthStore.isHealthDataAvailable() else { return DayActivity() }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)

        async let active = sum(.activeEnergyBurned, unit: .kilocalorie(), from: start, to: end)
        async let resting = sum(.basalEnergyBurned, unit: .kilocalorie(), from: start, to: end)
        async let steps = sum(.stepCount, unit: .count(), from: start, to: end)
        async let sleep = sleepHours(endingOn: day)
        async let weight = latest(.bodyMass, before: end)
        async let bodyFat = latest(.bodyFatPercentage, before: end)
        async let workouts = workouts(from: start, to: end)

        return await DayActivity(
            activeKcal: active,
            restingKcal: resting,
            steps: steps,
            sleepHours: sleep,
            weight: weight,
            bodyFatPercent: bodyFat.map { $0.value },
            workouts: workouts
        )
    }

    /// Active plus resting energy for each of the last `days` days that has any.
    static func energyBurned(lastDays days: Int) async -> [Date: DayBurn] {
        guard HKHealthStore.isHealthDataAvailable() else { return [:] }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        var result: [Date: DayBurn] = [:]
        for offset in 0..<days {
            guard let start = calendar.date(byAdding: .day, value: -offset, to: today),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
            async let active = sum(.activeEnergyBurned, unit: .kilocalorie(), from: start, to: end)
            async let resting = sum(.basalEnergyBurned, unit: .kilocalorie(), from: start, to: end)
            let (a, r) = await (active, resting)
            if a != nil || r != nil { result[start] = DayBurn(activeKcal: a, totalKcal: (a ?? 0) + (r ?? 0)) }
        }
        return result
    }

    /// One weight per day (the last of the day) over the last `days` days.
    static func weightTrend(days: Int) async -> HealthSeries? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let type = HKQuantityType(.bodyMass)
        let end = Date.now
        let start = end.addingTimeInterval(-Double(days) * 86_400)
        guard let unit = await preferredUnit(for: type),
              let samples = await samples(of: type, from: start, to: end, newestFirst: false, limit: nil),
              !samples.isEmpty else { return nil }
        var lastOfDay: [Date: Double] = [:]
        for sample in samples {
            lastOfDay[Calendar.current.startOfDay(for: sample.endDate)] = sample.quantity.doubleValue(for: unit)
        }
        let points = lastOfDay.map { DatedValue(date: $0.key, value: $0.value) }.sorted { $0.date < $1.date }
        return HealthSeries(unit: label(for: unit), points: points)
    }

    /// Blood glucose from half an hour before a meal to three hours after it.
    static func glucose(around mealTime: Date) async -> HealthSeries? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let type = HKQuantityType(.bloodGlucose)
        let start = mealTime.addingTimeInterval(-30 * 60)
        let end = mealTime.addingTimeInterval(3 * 3600)
        guard let unit = await preferredUnit(for: type),
              let samples = await samples(of: type, from: start, to: end, newestFirst: false, limit: nil),
              samples.count >= 2 else { return nil }
        let points = samples.map { DatedValue(date: $0.startDate, value: $0.quantity.doubleValue(for: unit)) }
        return HealthSeries(unit: label(for: unit), points: points)
    }

    // MARK: Building blocks

    /// A statistics sum, so the same steps or calories recorded by both a
    /// phone and a watch are counted once.
    private static func sum(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit, from start: Date, to end: Date) async -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(identifier), predicate: predicate),
            options: .cumulativeSum
        )
        guard let statistics = try? await descriptor.result(for: store) else { return nil }
        return statistics.sumQuantity()?.doubleValue(for: unit)
    }

    private static func samples(of type: HKQuantityType, from start: Date?, to end: Date, newestFirst: Bool, limit: Int?) async -> [HKQuantitySample]? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.endDate, order: newestFirst ? .reverse : .forward)],
            limit: limit
        )
        return try? await descriptor.result(for: store)
    }

    private static func latest(_ identifier: HKQuantityTypeIdentifier, before end: Date) async -> Measured? {
        let type = HKQuantityType(identifier)
        guard let sample = await samples(of: type, from: nil, to: end, newestFirst: true, limit: 1)?.first else { return nil }
        if identifier == .bodyFatPercentage {
            return Measured(value: sample.quantity.doubleValue(for: .percent()) * 100, unit: "%")
        }
        guard let unit = await preferredUnit(for: type) else { return nil }
        return Measured(value: sample.quantity.doubleValue(for: unit), unit: label(for: unit))
    }

    private static func workouts(from start: Date, to end: Date) async -> [WorkoutSummary] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        guard let workouts = try? await descriptor.result(for: store) else { return [] }
        return workouts.map { workout in
            WorkoutSummary(
                id: workout.uuid,
                name: name(of: workout.workoutActivityType),
                start: workout.startDate,
                minutes: workout.duration / 60,
                kcal: workout.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
            )
        }
    }

    private static func sleepHours(endingOn day: Date) async -> Double? {
        let window = sleepWindow(endingOn: day)
        let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        guard let samples = try? await descriptor.result(for: store) else { return nil }
        // "In bed" and "awake" are not sleep.
        let asleep = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue))
        let intervals: [DateInterval] = samples.compactMap { sample in
            guard asleep.contains(sample.value) else { return nil }
            let start = max(sample.startDate, window.start), end = min(sample.endDate, window.end)
            return end > start ? DateInterval(start: start, end: end) : nil
        }
        let seconds = coveredDuration(intervals)
        return seconds > 0 ? seconds / 3600 : nil
    }

    private static func preferredUnit(for type: HKQuantityType) async -> HKUnit? {
        try? await store.preferredUnits(for: [type])[type]
    }

    private static func label(for unit: HKUnit) -> String {
        // HealthKit spells millimoles as "mmol<180.15…>/L".
        let text = unit.unitString
        return text.hasPrefix("mmol") ? "mmol/L" : text
    }
}
