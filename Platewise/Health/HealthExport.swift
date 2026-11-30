import HealthKit

/// What Apple Health needs to know about one logged meal.
struct HealthMealRecord: Equatable {
    let id: UUID
    let date: Date
    let name: String
    let totals: Nutrients
}

extension Meal {
    var healthRecord: HealthMealRecord {
        HealthMealRecord(id: id, date: date, name: dishName, totals: totals)
    }
}

/// Turns a meal into HealthKit samples. Nothing here touches the Health store.
enum HealthExport {
    struct NutrientType {
        let identifier: HKQuantityTypeIdentifier
        let unit: HKUnit
        let value: KeyPath<Nutrients, Double>

        var quantityType: HKQuantityType { HKQuantityType(identifier) }
    }

    static let nutrientTypes: [NutrientType] = [
        NutrientType(identifier: .dietaryEnergyConsumed, unit: .kilocalorie(), value: \.kcal),
        NutrientType(identifier: .dietaryProtein, unit: .gram(), value: \.proteinG),
        NutrientType(identifier: .dietaryCarbohydrates, unit: .gram(), value: \.carbsG),
        NutrientType(identifier: .dietaryFatTotal, unit: .gram(), value: \.fatG),
        NutrientType(identifier: .dietaryFiber, unit: .gram(), value: \.fiberG),
        NutrientType(identifier: .dietarySugar, unit: .gram(), value: \.sugarG),
        NutrientType(identifier: .dietarySodium, unit: .gramUnit(with: .milli), value: \.sodiumMg),
        NutrientType(identifier: .dietaryFatSaturated, unit: .gram(), value: \.saturatedFatG),
        NutrientType(identifier: .dietaryFatMonounsaturated, unit: .gram(), value: \.monoFatG),
        NutrientType(identifier: .dietaryFatPolyunsaturated, unit: .gram(), value: \.polyFatG),
        NutrientType(identifier: .dietaryCholesterol, unit: .gramUnit(with: .milli), value: \.cholesterolMg),
        NutrientType(identifier: .dietaryPotassium, unit: .gramUnit(with: .milli), value: \.potassiumMg),
        NutrientType(identifier: .dietaryCalcium, unit: .gramUnit(with: .milli), value: \.calciumMg),
        NutrientType(identifier: .dietaryIron, unit: .gramUnit(with: .milli), value: \.ironMg),
        NutrientType(identifier: .dietaryMagnesium, unit: .gramUnit(with: .milli), value: \.magnesiumMg),
        NutrientType(identifier: .dietaryZinc, unit: .gramUnit(with: .milli), value: \.zincMg),
        NutrientType(identifier: .dietaryVitaminA, unit: .gramUnit(with: .micro), value: \.vitaminAMcg),
        NutrientType(identifier: .dietaryVitaminC, unit: .gramUnit(with: .milli), value: \.vitaminCMg),
        NutrientType(identifier: .dietaryVitaminD, unit: .gramUnit(with: .micro), value: \.vitaminDMcg),
        NutrientType(identifier: .dietaryVitaminB12, unit: .gramUnit(with: .micro), value: \.vitaminB12Mcg),
        NutrientType(identifier: .dietaryFolate, unit: .gramUnit(with: .micro), value: \.folateMcg),
        NutrientType(identifier: .dietaryCaffeine, unit: .gramUnit(with: .milli), value: \.caffeineMg),
        NutrientType(identifier: .dietaryWater, unit: .literUnit(with: .milli), value: \.waterMl),
    ]

    /// The types Platewise asks to write.
    static var shareTypes: Set<HKSampleType> {
        Set(nutrientTypes.map(\.quantityType))
    }

    /// Every sample carries the meal's id, so a meal's entries can be found
    /// again when it is edited or deleted.
    static func metadata(for record: HealthMealRecord) -> [String: Any] {
        [
            HKMetadataKeyExternalUUID: record.id.uuidString,
            HKMetadataKeyFoodType: record.name,
        ]
    }

    static func predicate(forMeal id: UUID) -> NSPredicate {
        HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID, allowedValues: [id.uuidString])
    }

    /// One sample per nutrient that has a value and that the user allowed.
    static func samples(
        for record: HealthMealRecord,
        allowed: (HKQuantityType) -> Bool = { _ in true }
    ) -> [HKQuantitySample] {
        let metadata = metadata(for: record)
        return nutrientTypes.compactMap { nutrient in
            let value = record.totals[keyPath: nutrient.value]
            let type = nutrient.quantityType
            guard value.isFinite, value > 0, allowed(type) else { return nil }
            return HKQuantitySample(
                type: type,
                quantity: HKQuantity(unit: nutrient.unit, doubleValue: value),
                start: record.date,
                end: record.date,
                metadata: metadata
            )
        }
    }

    /// The meal as a single food entry, or nil when there is nothing to write.
    static func correlation(
        for record: HealthMealRecord,
        allowed: (HKQuantityType) -> Bool = { _ in true }
    ) -> HKCorrelation? {
        let samples = samples(for: record, allowed: allowed)
        guard !samples.isEmpty else { return nil }
        return HKCorrelation(
            type: HKCorrelationType(.food),
            start: record.date,
            end: record.date,
            objects: Set(samples),
            metadata: metadata(for: record)
        )
    }
}
