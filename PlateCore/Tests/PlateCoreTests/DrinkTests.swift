import XCTest
@testable import PlateCore

final class DrinkTests: XCTestCase {
    // MARK: Hydration credit

    func testWaterCountsInFullAndOtherDrinksByTheirKind() {
        XCTAssertEqual(DrinkPreset.water.ingredient(volumeMl: 250).nutrients.hydrationMl, 250, accuracy: 1e-9)

        let coffee = Ingredient.drink(name: "Coffee", kind: .coffee, volumeMl: 240, per100Ml: Nutrients(caffeineMg: 40, waterMl: 99))
        XCTAssertEqual(coffee.nutrients.hydrationMl, 240 * 0.8, accuracy: 1e-9)

        let spirits = Ingredient.drink(name: "Whisky", kind: .spirits, volumeMl: 44, per100Ml: .zero)
        XCTAssertEqual(spirits.nutrients.hydrationMl, 0)
    }

    func testEveryKindHasAFactorBetweenNoneAndAll() {
        for kind in DrinkKind.allCases {
            XCTAssertTrue((0...1).contains(kind.hydrationFactor), kind.rawValue)
        }
        XCTAssertEqual(DrinkKind.water.hydrationFactor, 1)
        XCTAssertLessThan(DrinkKind.wine.hydrationFactor, DrinkKind.beer.hydrationFactor)
        XCTAssertLessThan(DrinkKind.beer.hydrationFactor, DrinkKind.coffee.hydrationFactor)
    }

    func testHydrationShareCanBeOverriddenAndIsKeptInRange() {
        let half = Ingredient.drink(name: "Tea", kind: .tea, volumeMl: 200, per100Ml: .zero, hydrationFactor: 0.5)
        XCTAssertEqual(half.nutrients.hydrationMl, 100, accuracy: 1e-9)
        let tooMuch = Ingredient.drink(name: "Tea", kind: .tea, volumeMl: 200, per100Ml: .zero, hydrationFactor: 3)
        XCTAssertEqual(tooMuch.nutrients.hydrationMl, 200, accuracy: 1e-9)
    }

    func testChangingADrinksVolumeRescalesEverything() {
        var cola = try! XCTUnwrap(DrinkPreset.all.first { $0.id == "cola" }).ingredient()
        XCTAssertEqual(cola.grams, 355)
        XCTAssertEqual(cola.amountUnit, "mL")
        cola.grams = 500
        XCTAssertEqual(cola.nutrients.sugarG, 53, accuracy: 1e-9)
        XCTAssertEqual(cola.nutrients.caffeineMg, 48, accuracy: 1e-9)
        XCTAssertEqual(cola.nutrients.hydrationMl, 425, accuracy: 1e-9)
    }

    // MARK: Totals

    func testDayTotalsAddCaffeineSugarAlcoholWaterAndCalories() throws {
        func preset(_ id: String) throws -> DrinkPreset { try XCTUnwrap(DrinkPreset.all.first { $0.id == id }) }
        let day = [
            DrinkPreset.water.ingredient(volumeMl: 500),
            try preset("coffee").ingredient(),            // 240 mL
            try preset("orangeJuice").ingredient(),       // 250 mL
            try preset("beer").ingredient(),              // 355 mL at 5%
            Ingredient(name: "Toast", grams: 40, per100g: Nutrients(kcal: 265, sugarG: 5)),
        ]
        let totals = day.reduce(Nutrients.zero) { $0 + $1.nutrients }

        XCTAssertEqual(totals.caffeineMg, 96, accuracy: 1e-9)
        XCTAssertEqual(totals.sugarG, 21 + 2, accuracy: 1e-9, "sugar in food counts too")
        XCTAssertEqual(totals.alcoholG, 355 * 0.05 * 0.789, accuracy: 1e-9)
        XCTAssertEqual(totals.hydrationMl, 500 + 240 * 0.8 + 250 * 0.85 + 355 * 0.5, accuracy: 1e-9)
        XCTAssertEqual(totals.waterMl, 500 + 240 * 0.99 + 250 * 0.88 + 355 * 0.92, accuracy: 1e-9)
        XCTAssertEqual(totals.kcal, 2.4 + 112.5 + 152.65 + 106, accuracy: 1e-9, "drinks feed the calorie total")
    }

    // MARK: Alcohol

    func testAlcoholGramsFollowStrength() {
        XCTAssertEqual(Alcohol.gramsPer100Ml(abvPercent: 5), 3.945, accuracy: 1e-9)
        XCTAssertEqual(Alcohol.abvPercent(gramsPer100Ml: Alcohol.gramsPer100Ml(abvPercent: 12.5)), 12.5, accuracy: 1e-9)
        XCTAssertEqual(Alcohol.gramsPer100Ml(abvPercent: -4), 0)
        XCTAssertEqual(Alcohol.gramsPer100Ml(abvPercent: 250), 78.9, accuracy: 1e-9)
    }

    func testStandardDrinksUseTheRegionsDefinition() {
        XCTAssertEqual(Alcohol.gramsPerStandardDrink(regionCode: "US"), 14)
        XCTAssertEqual(Alcohol.gramsPerStandardDrink(regionCode: "ca"), 13.45)
        XCTAssertEqual(Alcohol.gramsPerStandardDrink(regionCode: "GB"), 8)
        XCTAssertEqual(Alcohol.gramsPerStandardDrink(regionCode: nil), 10)

        // A 355 mL beer at 5% is one US standard drink.
        let beer = 355 * Alcohol.gramsPer100Ml(abvPercent: 5) / 100
        XCTAssertEqual(Alcohol.standardDrinks(grams: beer, regionCode: "US"), 1.0, accuracy: 0.01)
        XCTAssertEqual(Alcohol.standardDrinks(grams: beer, regionCode: "GB"), 1.75, accuracy: 0.01)
        XCTAssertEqual(Alcohol.standardDrinks(grams: -3, regionCode: "US"), 0)
    }

    // MARK: Units

    func testVolumeConversion() {
        XCTAssertEqual(VolumeUnit.fluidOunces.ml(from: 8), 236.588, accuracy: 0.001)
        XCTAssertEqual(VolumeUnit.fluidOunces.value(fromMl: 500), 16.907, accuracy: 0.001)
        XCTAssertEqual(VolumeUnit.milliliters.ml(from: 250), 250)
        XCTAssertEqual(VolumeUnit.fluidOunces.value(fromMl: VolumeUnit.fluidOunces.ml(from: 12)), 12, accuracy: 1e-9)
    }

    func testUnitFollowsTheSettingThenTheRegion() {
        XCTAssertEqual(VolumeUnit.resolve(setting: "auto", usesUSMeasures: true), .fluidOunces)
        XCTAssertEqual(VolumeUnit.resolve(setting: "auto", usesUSMeasures: false), .milliliters)
        XCTAssertEqual(VolumeUnit.resolve(setting: "ml", usesUSMeasures: true), .milliliters)
        XCTAssertEqual(VolumeUnit.resolve(setting: "floz", usesUSMeasures: false), .fluidOunces)
    }

    func testQuickAddsAndText() {
        XCTAssertEqual(VolumeUnit.milliliters.quickAdds, [250, 500])
        XCTAssertEqual(VolumeUnit.fluidOunces.quickAdds, [8, 16])
        XCTAssertEqual(VolumeUnit.milliliters.text(ml: 250), "250 mL")
        XCTAssertEqual(VolumeUnit.fluidOunces.text(ml: VolumeUnit.fluidOunces.ml(from: 8)), "8 fl oz")
        XCTAssertEqual(VolumeUnit.fluidOunces.text(ml: 250), "8.5 fl oz")
    }

    func testGoalStepsLandOnWholeStepsAndStayInRange() {
        XCTAssertEqual(VolumeUnit.milliliters.steppedGoal(fromMl: 2000, up: true), 2250)
        XCTAssertEqual(VolumeUnit.milliliters.steppedGoal(fromMl: 2000, up: false), 1750)
        XCTAssertEqual(VolumeUnit.milliliters.steppedGoal(fromMl: 500, up: false), 500)
        XCTAssertEqual(VolumeUnit.milliliters.steppedGoal(fromMl: 6000, up: true), 6000)
        // 2,000 mL is 67.6 fl oz: one step up lands on 72 fl oz, not 75.6.
        let up = VolumeUnit.fluidOunces.steppedGoal(fromMl: 2000, up: true)
        XCTAssertEqual(VolumeUnit.fluidOunces.value(fromMl: up), 72, accuracy: 1e-9)
    }

    // MARK: Goal

    func testGoalProgress() {
        XCTAssertEqual(WaterGoal.progress(hydrationMl: 500, goalMl: 2000), 0.25)
        XCTAssertEqual(WaterGoal.progress(hydrationMl: 2600, goalMl: 2000), 1)
        XCTAssertEqual(WaterGoal.progress(hydrationMl: 0, goalMl: 2000), 0)
        XCTAssertEqual(WaterGoal.progress(hydrationMl: 500, goalMl: 0), 0)
        XCTAssertEqual(WaterGoal.progress(hydrationMl: .nan, goalMl: 2000), 0)
        XCTAssertEqual(WaterGoal.remainingMl(hydrationMl: 500, goalMl: 2000), 1500)
        XCTAssertEqual(WaterGoal.remainingMl(hydrationMl: 2600, goalMl: 2000), 0)
        XCTAssertTrue(WaterGoal.rangeMl.contains(WaterGoal.defaultMl))
    }

    // MARK: Presets

    func testPresetsAreSane() {
        XCTAssertEqual(Set(DrinkPreset.all.map(\.id)).count, DrinkPreset.all.count)
        for preset in DrinkPreset.all {
            XCTAssertGreaterThan(preset.servingMl, 0, preset.id)
            XCTAssertTrue((0...100).contains(preset.per100Ml.waterMl), preset.id)
            XCTAssertLessThanOrEqual(preset.per100Ml.sugarG, preset.per100Ml.carbsG + 0.001, preset.id)
            let alcoholic = [.beer, .wine, .cocktail, .spirits].contains(preset.kind)
            XCTAssertEqual(preset.per100Ml.alcoholG > 0, alcoholic, preset.id)
        }
    }

    // MARK: Analysis payload

    func testPayloadParsesADrink() throws {
        let text = """
        {"is_food": true, "dish_name": "Pint of lager", "summary": "A pint glass of lager.", "confidence": "medium",
         "portion_notes": "A UK pint glass, full.",
         "items": [
           {"name": "lager", "grams": 568, "drink_kind": "beer", "visibility": "visible", "confidence": "medium", "note": "",
            "per_100g": {"kcal": 41, "protein_g": 0.4, "carbs_g": 3.1, "fat_g": 0, "fiber_g": 0, "sugar_g": 0.2, "sodium_mg": 4,
                         "saturated_fat_g": 0, "caffeine_mg": 0, "water_ml": 93, "alcohol_g": 3.6}}
         ]}
        """
        let drink = try AnalysisPayload.decode(modelText: text)
        let lager = try XCTUnwrap(drink.items.first)
        XCTAssertTrue(drink.isDrinkOnly)
        XCTAssertEqual(lager.drink, .beer)
        XCTAssertEqual(lager.grams, 568, "a drink's amount is its volume in mL")
        XCTAssertEqual(drink.totals.alcoholG, 568 * 0.036, accuracy: 1e-9)
        XCTAssertEqual(drink.totals.waterMl, 568 * 0.93, accuracy: 1e-9)
        XCTAssertEqual(drink.totals.hydrationMl, 568 * DrinkKind.beer.hydrationFactor, accuracy: 1e-9)
        XCTAssertEqual(drink.totals.kcal, 568 * 0.41, accuracy: 1e-9)
    }

    func testPayloadWithADrinkBesideFoodIsStillAMeal() throws {
        let text = """
        {"is_food": true, "dish_name": "Soup and a cola", "summary": "", "confidence": "high", "portion_notes": "",
         "items": [
           {"name": "tomato soup", "grams": 300, "drink_kind": "none", "visibility": "visible", "confidence": "high", "note": "",
            "per_100g": {"kcal": 35, "protein_g": 1, "carbs_g": 6, "fat_g": 1, "fiber_g": 1, "sugar_g": 4, "sodium_mg": 300, "water_ml": 90, "alcohol_g": 0}},
           {"name": "cola", "grams": 330, "drink_kind": "soda", "visibility": "visible", "confidence": "high", "note": "",
            "per_100g": {"kcal": 42, "protein_g": 0, "carbs_g": 10.6, "fat_g": 0, "fiber_g": 0, "sugar_g": 10.6, "sodium_mg": 4, "caffeine_mg": 9.6, "water_ml": 89, "alcohol_g": 0}},
           {"name": "energy shot", "grams": 60, "drink_kind": "energy_drink", "visibility": "visible", "confidence": "low", "note": "",
            "per_100g": {"kcal": 10, "protein_g": 0, "carbs_g": 2, "fat_g": 0, "fiber_g": 0, "sugar_g": 0, "sodium_mg": 0, "caffeine_mg": 300, "water_ml": 95, "alcohol_g": 900}},
           {"name": "mystery drink", "grams": 100, "drink_kind": "kombucha", "visibility": "visible", "confidence": "low", "note": "",
            "per_100g": {"kcal": 20, "protein_g": 0, "carbs_g": 5, "fat_g": 0, "fiber_g": 0, "sugar_g": 4, "sodium_mg": 0, "water_ml": 95, "alcohol_g": 0}}
         ]}
        """
        let meal = try AnalysisPayload.decode(modelText: text)
        XCTAssertFalse(meal.isDrinkOnly)
        XCTAssertEqual(meal.items.map(\.drink), [nil, .soda, .energyDrink, nil], "an unknown kind is treated as food, not as a failure")
        XCTAssertEqual(meal.items[0].nutrients.hydrationMl, 270, accuracy: 1e-9, "a soup's fluid counts in full")
        XCTAssertEqual(meal.items[1].nutrients.hydrationMl, 330 * 0.85, accuracy: 1e-9)
        XCTAssertEqual(meal.items[2].per100g.alcoholG, 78.9, accuracy: 1e-9, "impossible strength is clamped to pure alcohol")
    }

    func testOlderAnswerWithoutDrinkFieldsStillDecodes() throws {
        let text = """
        {"is_food": true, "dish_name": "Tea", "summary": "", "confidence": "high", "portion_notes": "",
         "items": [{"name": "black tea", "grams": 240, "visibility": "visible", "confidence": "high", "note": "",
                    "per_100g": {"kcal": 1, "protein_g": 0, "carbs_g": 0, "fat_g": 0, "fiber_g": 0, "sugar_g": 0, "sodium_mg": 0, "water_ml": 99}}]}
        """
        let tea = try AnalysisPayload.decode(modelText: text)
        XCTAssertNil(tea.items[0].drink)
        XCTAssertEqual(tea.totals.alcoholG, 0)
        XCTAssertEqual(tea.totals.hydrationMl, 240 * 0.99, accuracy: 1e-9)
    }

    func testSchemaAndPromptAskForDrinks() throws {
        let schema = AnalysisPayload.jsonSchema
        let item = try XCTUnwrap(((schema["properties"] as? [String: Any])?["items"] as? [String: Any])?["items"] as? [String: Any])
        let properties = try XCTUnwrap(item["properties"] as? [String: Any])
        let kinds = try XCTUnwrap((properties["drink_kind"] as? [String: Any])?["enum"] as? [String])
        XCTAssertEqual(Set(kinds), Set(["none"] + DrinkKind.allCases.map(\.payloadName)))
        XCTAssertTrue((item["required"] as? [String] ?? []).contains("drink_kind"))
        let per100 = try XCTUnwrap(properties["per_100g"] as? [String: Any])
        XCTAssertTrue((per100["required"] as? [String] ?? []).contains("alcohol_g"))

        XCTAssertTrue(Prompts.system.contains("drink_kind"))
        XCTAssertTrue(Prompts.system.contains("millilitres"))
        XCTAssertTrue(Prompts.userText(geometry: nil, note: nil).contains("a meal or a drink"))
        for kind in DrinkKind.allCases {
            XCTAssertEqual(DrinkKind(payloadName: kind.payloadName), kind)
        }
        XCTAssertNil(DrinkKind(payloadName: "none"))
    }

    // MARK: Stored data

    func testEntriesSavedBeforeDrinksStillDecode() throws {
        // Exactly what the previous version stored: no "drink", no "alcoholG", no "hydrationMl".
        let stored = """
        [{"id": "5C7A7C00-0000-4000-8000-000000000002", "name": "Sparkling water", "grams": 330, "visibility": "visible",
          "confidence": "high", "note": "",
          "per100g": {"kcal": 0, "proteinG": 0, "carbsG": 0, "fatG": 0, "fiberG": 0, "sugarG": 0, "sodiumMg": 2,
                      "caffeineMg": 0, "waterMl": 100, "hasDetail": true}}]
        """
        let items = try JSONDecoder().decode([Ingredient].self, from: Data(stored.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertNil(items[0].drink)
        XCTAssertEqual(items[0].nutrients.alcoholG, 0)
        XCTAssertEqual(items[0].nutrients.hydrationMl, 330, accuracy: 1e-9, "fluid logged before hydration was tracked counts in full")
    }

    func testDrinkSurvivesStorageAndAnUnknownKindDoesNotBreakIt() throws {
        let latte = try XCTUnwrap(DrinkPreset.all.first { $0.id == "latte" }).ingredient()
        let data = try JSONEncoder().encode([latte])
        XCTAssertEqual(try JSONDecoder().decode([Ingredient].self, from: data), [latte])

        let future = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"coffee\"", with: "\"oat_milk_flat_white\"")
        let items = try JSONDecoder().decode([Ingredient].self, from: Data(future.utf8))
        XCTAssertEqual(items.first?.drink, .other)
        XCTAssertEqual(items.first?.grams, 350)
    }
}
