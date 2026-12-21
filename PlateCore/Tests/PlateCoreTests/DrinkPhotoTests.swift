import XCTest
@testable import PlateCore

final class DrinkPhotoTests: XCTestCase {
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])

    private func answer(
        isDrink: Bool = true, name: String = "Water", drink: String = "water", sugarFree: Bool = false,
        container: String = "glass", volume: Double = 250
    ) -> String {
        """
        {"is_drink": \(isDrink), "name": "\(name)", "drink": "\(drink)", "sugar_free": \(sugarFree), "container": "\(container)",
         "volume_ml": \(volume), "confidence": "medium", "note": "Sized from the glass."}
        """
    }

    private func reading(_ presetID: String, name: String? = nil, container: DrinkContainer = .glass, volume: Double = 250) -> DrinkReading {
        let preset = DrinkPreset.all.first { $0.id == presetID } ?? .other
        return DrinkReading(isDrink: true, name: name ?? preset.name, preset: preset, container: container, volumeMl: volume)
    }

    // MARK: Reading the answer

    func testGlassOfWaterIsWaterWithAVolumeAndNoCaffeineOrSugar() throws {
        let read = try DrinkPhotoReading.decode(modelText: answer())
        XCTAssertTrue(read.isDrink)
        XCTAssertEqual(read.kind, .water)
        XCTAssertEqual(read.container, .glass)
        XCTAssertEqual(read.volumeMl, 250)

        let draft = DrinkDraft(reading: read)
        XCTAssertEqual(draft.item.drink, .water)
        XCTAssertEqual(draft.totals.caffeineMg, 0)
        XCTAssertEqual(draft.totals.sugarG, 0)
        XCTAssertEqual(draft.totals.kcal, 0)
        XCTAssertEqual(draft.totals.waterMl, 250, accuracy: 1e-9, "the fluid written to Health is the logged volume")
        XCTAssertEqual(draft.totals.hydrationMl, 250, accuracy: 1e-9)
        XCTAssertEqual(draft.headline, "Looks like water")
    }

    func testNutritionComesFromThePresetNotTheModel() throws {
        let read = try DrinkPhotoReading.decode(modelText: answer(name: "Iced latte", drink: "latte", container: "cup", volume: 350))
        let latte = try XCTUnwrap(DrinkPreset.all.first { $0.id == "latte" })
        XCTAssertEqual(read.preset, latte)
        XCTAssertEqual(read.name, "Iced latte")
        let totals = DrinkDraft(reading: read).totals
        XCTAssertEqual(totals.caffeineMg, 77, accuracy: 1e-9)
        XCTAssertEqual(totals.sugarG, 14.7, accuracy: 1e-9)
        XCTAssertEqual(totals.hydrationMl, 350 * DrinkKind.coffee.hydrationFactor, accuracy: 1e-9)
    }

    func testAlcoholStrengthIsTheTypicalOneForTheDrink() throws {
        let read = try DrinkPhotoReading.decode(modelText: answer(name: "Lager", drink: "beer", container: "bottle", volume: 330))
        XCTAssertEqual(read.kind, .beer)
        let totals = DrinkDraft(reading: read).totals
        XCTAssertEqual(totals.alcoholG, 330 * 0.05 * Alcohol.gramsPerMl, accuracy: 1e-9)
        XCTAssertEqual(totals.hydrationMl, 330 * DrinkKind.beer.hydrationFactor, accuracy: 1e-9)
    }

    func testEveryPresetHasItsOwnPayloadNameAndReadsBack() {
        let names = DrinkPreset.readable.map(\.payloadName)
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertTrue(names.contains("black_tea"))
        XCTAssertTrue(names.contains("orange_juice"))
        XCTAssertTrue(names.contains("other"))
        for preset in DrinkPreset.readable {
            XCTAssertEqual(DrinkPreset.named(payloadName: preset.payloadName), preset)
        }
        XCTAssertEqual(DrinkPreset.named(payloadName: "kombucha"), .other, "an unknown drink is still a drink")
    }

    func testDietSodaLosesItsSugarAndALatteDoesNot() throws {
        let diet = try DrinkPhotoReading.decode(modelText: answer(name: "Diet cola", drink: "cola", sugarFree: true, container: "can", volume: 355))
        let totals = DrinkDraft(reading: diet).totals
        XCTAssertEqual(totals.sugarG, 0)
        XCTAssertEqual(totals.kcal, 0)
        XCTAssertGreaterThan(totals.caffeineMg, 0)

        let latte = try DrinkPhotoReading.decode(modelText: answer(name: "Latte", drink: "latte", sugarFree: true, container: "mug", volume: 300))
        XCTAssertGreaterThan(DrinkDraft(reading: latte).totals.sugarG, 0, "the milk's sugar stays")
    }

    func testNoDrinkIsReportedAndOddValuesAreMadeSafe() throws {
        let none = try DrinkPhotoReading.decode(modelText: answer(isDrink: false, name: "", drink: "other", container: "other", volume: 0))
        XCTAssertFalse(none.isDrink)

        let odd = try DrinkPhotoReading.decode(modelText: "Here you go: " + answer(drink: "espresso", container: "thimble", volume: 0))
        XCTAssertEqual(odd.container, .other)
        XCTAssertEqual(odd.volumeMl, 30, "no usable volume falls back to the usual serving")

        let huge = try DrinkPhotoReading.decode(modelText: answer(volume: 99_999))
        XCTAssertEqual(huge.volumeMl, DrinkSizes.rangeMl.upperBound)

        XCTAssertThrowsError(try DrinkPhotoReading.decode(modelText: "no json here"))
        XCTAssertThrowsError(try DrinkPhotoReading.decode(modelText: "{\"is_drink\": \"yes\"}"))
    }

    // MARK: Request

    func testSchemaClosesEveryObjectAndRequiresEveryKey() {
        let schema = DrinkPhotoReading.jsonSchema
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
        XCTAssertEqual(Set(schema["required"] as? [String] ?? []), Set(properties.keys))
        for (key, node) in properties {
            for banned in ["minimum", "maximum", "multipleOf", "minLength", "maxLength"] {
                XCTAssertNil(node[banned], "\(key) uses \(banned), which structured outputs reject")
            }
        }
        XCTAssertEqual(properties["drink"]?["enum"] as? [String], DrinkPreset.readable.map(\.payloadName))
        XCTAssertEqual(properties["container"]?["enum"] as? [String], ["glass", "bottle", "cup", "mug", "can", "other"])
    }

    private func textBlock(of body: [String: Any]) throws -> String {
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "image")
        return try XCTUnwrap(content.last?["text"] as? String)
    }

    func testRequestCarriesThePhotoAndDepthOnlyWhenThereIsSome() throws {
        let without = DrinkPhotoReading.requestBody(model: .default, imageJPEG: jpeg, geometry: nil, useFallbacks: true)
        XCTAssertEqual(without["model"] as? String, ClaudeModel.default.id)
        XCTAssertEqual(without["system"] as? String, DrinkPhotoReading.system)
        XCTAssertEqual(without["fallbacks"] as? String, "default")
        XCTAssertNil(without["temperature"])
        let plain = try textBlock(of: without)
        XCTAssertTrue(plain.contains("No depth measurements"))
        XCTAssertFalse(plain.contains("LiDAR"))

        let geometry = PortionGeometry(
            cameraDistanceCm: 38, tiltDegrees: 20, sceneWidthCm: 40, sceneHeightCm: 30,
            raisedAreaCm2: 45, maxHeightCm: 14.5, raisedVolumeMl: 520, heightGridCm: [[0, 14.5], [0, 0]], depthCoverage: 0.9
        )
        let with = DrinkPhotoReading.requestBody(model: .default, imageJPEG: jpeg, geometry: geometry, useFallbacks: false)
        XCTAssertNil(with["fallbacks"])
        let measured = try textBlock(of: with)
        XCTAssertTrue(measured.contains("LiDAR measurements"))
        XCTAssertTrue(measured.contains("14.5 cm at its highest"))
    }

    func testMealRequestIsUntouchedByTheDrinkRequest() {
        let body = ClaudeAPI.requestBody(model: .default, imageJPEG: jpeg, geometry: nil, note: nil, useFallbacks: false)
        XCTAssertEqual(body["system"] as? String, Prompts.system)
        XCTAssertFalse(Prompts.system.contains("sugar_free"))
        let config = body["output_config"] as? [String: Any]
        let schema = (config?["format"] as? [String: Any])?["schema"] as? [String: Any]
        XCTAssertNotNil((schema?["properties"] as? [String: Any])?["items"])
        XCTAssertNil((schema?["properties"] as? [String: Any])?["volume_ml"])
    }

    private final class OneReply: HTTPTransport {
        let text: String
        var requests: [URLRequest] = []
        init(_ text: String) { self.text = text }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let data = try JSONSerialization.data(withJSONObject: [
                "id": "msg_1", "type": "message", "role": "assistant", "model": "claude-opus-5-5",
                "content": [["type": "text", "text": text]], "stop_reason": "end_turn",
                "usage": ["input_tokens": 10, "output_tokens": 10],
            ])
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        }
    }

    func testClientReadsADrinkAndNeedsAKey() async throws {
        let transport = OneReply(answer(name: "Black tea", drink: "black_tea", container: "mug", volume: 300))
        let read = try await ClaudeNutritionClient(apiKey: "test-key", model: .default, transport: transport)
            .readDrink(imageJPEG: jpeg, geometry: nil)
        XCTAssertEqual(read.kind, .tea)
        XCTAssertEqual(read.container, .mug)
        XCTAssertEqual(transport.requests.count, 1)

        do {
            _ = try await ClaudeNutritionClient(apiKey: " ", model: .default, transport: transport).readDrink(imageJPEG: jpeg, geometry: nil)
            XCTFail("expected a missing key")
        } catch {
            XCTAssertEqual(error as? ClaudeError, .missingAPIKey)
        }
        XCTAssertEqual(transport.requests.count, 1, "no key, no request")
    }

    // MARK: Sizes

    func testSizeChipsForEachContainerInBothUnits() {
        XCTAssertEqual(DrinkSizes.common(container: .glass, kind: .water, unit: .milliliters), [200, 250, 350])
        XCTAssertEqual(DrinkSizes.common(container: .bottle, kind: .water, unit: .milliliters), [330, 500, 750])
        XCTAssertEqual(DrinkSizes.common(container: .mug, kind: .coffee, unit: .milliliters), [250, 350])
        XCTAssertEqual(DrinkSizes.common(container: .glass, kind: .wine, unit: .milliliters), [125, 150, 250])
        XCTAssertEqual(DrinkSizes.common(container: .glass, kind: .beer, unit: .milliliters), [330, 440, 500])

        let ounces = DrinkSizes.common(container: .glass, kind: .water, unit: .fluidOunces)
        XCTAssertEqual(ounces.map { VolumeUnit.fluidOunces.text(ml: $0) }, ["6 fl oz", "8 fl oz", "12 fl oz"], "round numbers in the unit on screen")

        for container in DrinkContainer.allCases {
            for kind in DrinkKind.allCases {
                for unit in VolumeUnit.allCases {
                    let sizes = DrinkSizes.common(container: container, kind: kind, unit: unit)
                    XCTAssertGreaterThanOrEqual(sizes.count, 2)
                    XCTAssertEqual(sizes, sizes.sorted())
                    XCTAssertTrue(sizes.allSatisfy(DrinkSizes.rangeMl.contains))
                }
            }
        }
    }

    func testSizeIsPutInPlainWords() {
        XCTAssertEqual(DrinkSizes.text(volumeMl: 250, container: .glass, unit: .milliliters), "About a glass · 250 mL")
        XCTAssertEqual(DrinkSizes.phrase(volumeMl: 150, container: .glass), "A small glass")
        XCTAssertEqual(DrinkSizes.phrase(volumeMl: 350, container: .glass), "A large glass")
        XCTAssertEqual(DrinkSizes.phrase(volumeMl: 500, container: .bottle), "About a bottle")
        XCTAssertEqual(DrinkSizes.phrase(volumeMl: 250, container: .other), "About a drink")
        XCTAssertEqual(DrinkSizes.text(volumeMl: VolumeUnit.fluidOunces.ml(from: 8), container: .glass, unit: .fluidOunces), "About a glass · 8 fl oz")
    }

    func testSmallerAndBiggerMoveAboutAQuarterAndUpdateTheFigures() {
        var draft = DrinkDraft(reading: reading("latte", container: .cup, volume: 350))
        let before = draft.totals
        draft.step(up: true, unit: .milliliters)
        XCTAssertEqual(draft.volumeMl, 440)
        XCTAssertEqual(draft.totals.caffeineMg, before.caffeineMg * 440 / 350, accuracy: 1e-9)
        XCTAssertEqual(draft.totals.sugarG, before.sugarG * 440 / 350, accuracy: 1e-9)
        XCTAssertEqual(draft.sizeText(unit: .milliliters), "About a cup · 440 mL")
        draft.step(up: false, unit: .milliliters)
        XCTAssertEqual(draft.volumeMl, 350)
        draft.step(up: false, unit: .milliliters)
        XCTAssertEqual(draft.volumeMl, 280)
    }

    func testStepsStayNearAQuarterAndComeBackFromEveryChipSize() {
        for unit in VolumeUnit.allCases {
            for container in DrinkContainer.allCases {
                for kind in [DrinkKind.water, .beer, .wine, .cocktail, .spirits] {
                    for size in DrinkSizes.common(container: container, kind: kind, unit: unit) {
                        let up = DrinkSizes.stepped(volumeMl: size, up: true, unit: unit)
                        let down = DrinkSizes.stepped(volumeMl: size, up: false, unit: unit)
                        // A shot moves in 5 mL or quarter-ounce steps, so its step is a little coarser.
                        let slack = size < 90 ? 0.1 : 0.07
                        XCTAssertEqual(up / size, 1.25, accuracy: slack, "\(size) up in \(unit)")
                        XCTAssertEqual(size / down, 1.25, accuracy: slack, "\(size) down in \(unit)")
                        let back = DrinkSizes.stepped(volumeMl: up, up: false, unit: unit)
                        XCTAssertEqual(back, size, accuracy: unit.ml(from: unit == .milliliters ? 10 : 0.5), "\(size) there and back in \(unit)")
                    }
                }
            }
        }
    }

    func testStepsStopAtTheLimitsAndAlwaysMove() {
        XCTAssertEqual(DrinkSizes.stepped(volumeMl: 3000, up: true, unit: .milliliters), 3000)
        XCTAssertEqual(DrinkSizes.stepped(volumeMl: 15, up: false, unit: .milliliters), 15)
        XCTAssertGreaterThan(DrinkSizes.stepped(volumeMl: 16, up: true, unit: .milliliters), 16)
        XCTAssertLessThan(DrinkSizes.stepped(volumeMl: 20, up: false, unit: .milliliters), 20)
        XCTAssertEqual(DrinkSizes.clamped(.nan), 15)

        var draft = DrinkDraft(reading: reading("water", volume: 3000))
        XCTAssertFalse(draft.canGoBigger)
        draft.setVolume(ml: 1)
        XCTAssertEqual(draft.volumeMl, 15)
        XCTAssertFalse(draft.canGoSmaller)
    }

    // MARK: Changing the type

    func testChangingTheTypeRefillsFromThePresets() throws {
        var draft = DrinkDraft(reading: reading("water", volume: 250))
        draft.setKind(.coffee)
        let coffee = try XCTUnwrap(DrinkPreset.all.first { $0.id == "coffee" })
        XCTAssertEqual(draft.item.drink, .coffee)
        XCTAssertEqual(draft.name, "Coffee")
        XCTAssertEqual(draft.totals.caffeineMg, coffee.per100Ml.caffeineMg * 2.5, accuracy: 1e-9)
        XCTAssertEqual(draft.totals.hydrationMl, 250 * DrinkKind.coffee.hydrationFactor, accuracy: 1e-9)
        XCTAssertEqual(draft.volumeMl, 250, "the size stays")

        draft.setKind(.soda)
        XCTAssertEqual(draft.totals.sugarG, 26.5, accuracy: 1e-9)
        XCTAssertEqual(draft.totals.hydrationMl, 250 * DrinkKind.soda.hydrationFactor, accuracy: 1e-9)

        draft.setKind(.water)
        XCTAssertEqual(draft.name, "Water")
        XCTAssertEqual(draft.totals.caffeineMg, 0)
        XCTAssertEqual(draft.totals.sugarG, 0)
    }

    func testGoingBackToTheTypeThePhotoShowedRestoresWhatWasRead() {
        var draft = DrinkDraft(reading: reading("latte", name: "Iced latte", container: .cup, volume: 350))
        let read = draft.totals
        draft.setKind(.tea)
        XCTAssertNotEqual(draft.totals, read)
        draft.setKind(.coffee)
        XCTAssertEqual(draft.name, "Iced latte")
        XCTAssertEqual(draft.totals, read)
    }

    func testEveryKindCanBeFilledInFromAPreset() {
        for kind in DrinkKind.allCases {
            let preset = DrinkPreset.typical(for: kind)
            XCTAssertEqual(preset.kind, kind)
            XCTAssertGreaterThan(preset.servingMl, 0)
        }
        XCTAssertGreaterThan(DrinkPreset.typical(for: .wine).per100Ml.alcoholG, 0)
    }

    func testTypeChipsShowWhatWasReadFirstWhenItIsNotOneOfTheUsualFive() {
        let water = DrinkDraft(reading: reading("water"))
        XCTAssertEqual(water.chipKinds, [.water, .coffee, .tea, .juice, .soda])
        XCTAssertEqual(water.otherKinds.count, DrinkKind.allCases.count - 5)

        let beer = DrinkDraft(reading: reading("beer", container: .bottle, volume: 330))
        XCTAssertEqual(beer.chipKinds, [.beer, .water, .coffee, .tea, .juice, .soda])
        XCTAssertFalse(beer.otherKinds.contains(.beer))
        XCTAssertEqual(Set(beer.chipKinds + beer.otherKinds), Set(DrinkKind.allCases))
    }

    func testHeadlineLeavesNamesWithCapitalsAlone() {
        XCTAssertEqual(DrinkDraft(reading: reading("latte", name: "Iced latte")).headline, "Looks like iced latte")
        XCTAssertEqual(DrinkDraft(reading: reading("beer", name: "IPA")).headline, "Looks like IPA")
        XCTAssertEqual(DrinkDraft(reading: reading("cola", name: "Coca-Cola")).headline, "Looks like Coca-Cola")
        XCTAssertEqual(DrinkDraft(reading: reading("water", name: "  ")).headline, "Looks like water")
    }

    // MARK: Recent drinks

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func logged(_ presetID: String, ml: Double, daysAgo: Double) -> LoggedDrink {
        let preset = DrinkPreset.all.first { $0.id == presetID } ?? .other
        return LoggedDrink(item: preset.ingredient(volumeMl: ml), date: now.addingTimeInterval(-daysAgo * 86_400))
    }

    func testRecentDrinksAreDistinctNewestFirstAndAtMostFive() {
        let drinks = [
            logged("latte", ml: 350, daysAgo: 3),
            logged("water", ml: 250, daysAgo: 0.1),
            logged("latte", ml: 350, daysAgo: 1),
            logged("cola", ml: 355, daysAgo: 2),
            logged("latte", ml: 240, daysAgo: 4),
            logged("blackTea", ml: 240, daysAgo: 5),
            logged("beer", ml: 355, daysAgo: 6),
            logged("orangeJuice", ml: 250, daysAgo: 7),
        ]
        let recent = RecentDrinks.recent(from: drinks, now: now)
        XCTAssertEqual(recent.map(\.name), ["Water", "Latte", "Cola", "Latte", "Black tea"])
        XCTAssertEqual(recent.map(\.grams), [250, 350, 355, 240, 240], "the same drink in another size is its own chip")
    }

    func testRecentDrinksLeaveOutOldFutureAndExcludedEntries() {
        let drinks = [
            logged("latte", ml: 350, daysAgo: 15),
            logged("cola", ml: 355, daysAgo: 13.9),
            logged("milk", ml: 250, daysAgo: -1),
            logged("water", ml: 250, daysAgo: 1),
            LoggedDrink(item: Ingredient(name: "Rice", grams: 150, per100g: Nutrients(kcal: 130)), date: now),
        ]
        let recent = RecentDrinks.recent(from: drinks, now: now) { $0.drink == .water }
        XCTAssertEqual(recent.map(\.name), ["Cola"])
        XCTAssertTrue(RecentDrinks.recent(from: [], now: now).isEmpty)
    }

    func testDrinkingItAgainIsANewEntryWithTheSameTypeAndVolume() {
        let latte = logged("latte", ml: 350, daysAgo: 1).item
        let again = RecentDrinks.again(latte)
        XCTAssertNotEqual(again.id, latte.id)
        XCTAssertEqual(again.name, latte.name)
        XCTAssertEqual(again.drink, latte.drink)
        XCTAssertEqual(again.grams, latte.grams)
        XCTAssertEqual(again.nutrients, latte.nutrients)
    }
}

final class DrinkPhotoReviewTests: XCTestCase {
    // MARK: Offline

    private struct Offline: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw URLError(.notConnectedToInternet)
        }
    }

    func testReadingADrinkOfflineFailsWithTheExistingNetworkError() async {
        let client = ClaudeNutritionClient(apiKey: "test-key", model: .default, transport: Offline())
        do {
            _ = try await client.readDrink(imageJPEG: Data([0xFF, 0xD8]), geometry: nil)
            XCTFail("expected a network error")
        } catch let error as ClaudeError {
            guard case .network = error else { return XCTFail("\(error)") }
            XCTAssertTrue(error.errorDescription?.hasPrefix("Could not reach Claude.") == true)
        } catch {
            XCTFail("\(error)")
        }
    }

    func testTheTypeChipsHaveNoLatteAndCoffeeCoversIt() {
        let latte = DrinkPreset.all.first { $0.id == "latte" }!
        let draft = DrinkDraft(reading: DrinkReading(isDrink: true, name: "Latte", preset: latte, container: .mug, volumeMl: 300))
        XCTAssertEqual(draft.chipKinds, [.water, .coffee, .tea, .juice, .soda])
        XCTAssertEqual(draft.kind, .coffee)
        XCTAssertFalse((draft.chipKinds + draft.otherKinds).map(\.label).contains { $0.lowercased().contains("latte") })
    }
}
