import Foundation

/// What a drink is served in. It decides which sizes are offered on the
/// confirm screen and how a volume is put into words.
enum DrinkContainer: String, CaseIterable, Codable {
    case glass, bottle, cup, mug, can, other

    /// Anything unrecognised is "other", so a newer answer never fails to decode.
    init(payloadName: String) {
        self = DrinkContainer(rawValue: payloadName) ?? .other
    }

    /// The word used in "About a glass".
    var noun: String { self == .other ? "drink" : rawValue }

    /// A usual full serving, used to call a volume small, about one, or large.
    var typicalMl: Double {
        switch self {
        case .glass, .other: return 250
        case .bottle: return 500
        case .cup: return 350
        case .mug: return 300
        case .can: return 330
        }
    }
}

/// Sizes and size wording for the drink confirm screen. Volumes are in
/// millilitres throughout; the unit only decides which sizes are offered and
/// how steps are rounded.
enum DrinkSizes {
    static let rangeMl = 15.0...3000.0

    /// Common sizes for a container, in millilitres, picked to be round numbers
    /// in the unit on screen. Beer, wine, cocktails and spirits come in their own
    /// sizes whatever they are served in.
    static func common(container: DrinkContainer, kind: DrinkKind, unit: VolumeUnit) -> [Double] {
        let metric = unit == .milliliters
        let sizes: [Double]
        switch kind {
        case .beer: sizes = metric ? [330, 440, 500] : [12, 16, 20]
        case .wine: sizes = metric ? [125, 150, 250] : [4, 5, 8]
        case .cocktail: sizes = metric ? [90, 120, 180] : [3, 4, 6]
        case .spirits: sizes = metric ? [30, 45, 60] : [1, 1.5, 2]
        default:
            switch container {
            case .glass: sizes = metric ? [200, 250, 350] : [6, 8, 12]
            case .bottle: sizes = metric ? [330, 500, 750] : [12, 16.9, 25.4]
            case .cup: sizes = metric ? [250, 350, 500] : [8, 12, 16]
            case .mug: sizes = metric ? [250, 350] : [8, 12]
            case .can: sizes = metric ? [250, 330, 500] : [8.4, 12, 16]
            case .other: sizes = metric ? [150, 250, 350, 500] : [5, 8, 12, 16]
            }
        }
        return sizes.map { unit.ml(from: $0) }
    }

    /// One step bigger or smaller: about 25%, landing on a round number in the
    /// unit on screen so the figure reads like a size and not a calculation.
    static func stepped(volumeMl: Double, up: Bool, unit: VolumeUnit) -> Double {
        let current = unit.value(fromMl: clamped(volumeMl))
        let target = up ? current * 1.25 : current / 1.25
        let grain: Double
        switch unit {
        case .milliliters: grain = target >= 200 ? 10 : 5
        case .fluidOunces: grain = target >= 4 ? 0.5 : 0.25
        }
        var stepped = (target / grain).rounded() * grain
        // Rounding must never swallow the step.
        if up, stepped <= current { stepped = current + grain }
        if !up, stepped >= current { stepped = current - grain }
        return clamped(unit.ml(from: stepped))
    }

    static func clamped(_ volumeMl: Double) -> Double {
        guard volumeMl.isFinite else { return rangeMl.lowerBound }
        return min(max(volumeMl, rangeMl.lowerBound), rangeMl.upperBound)
    }

    /// "About a glass", "A small bottle", "A large mug".
    static func phrase(volumeMl: Double, container: DrinkContainer) -> String {
        let share = volumeMl / container.typicalMl
        if share < 0.7 { return "A small \(container.noun)" }
        if share <= 1.3 { return "About a \(container.noun)" }
        return "A large \(container.noun)"
    }

    /// "About a glass · 250 mL".
    static func text(volumeMl: Double, container: DrinkContainer, unit: VolumeUnit) -> String {
        "\(phrase(volumeMl: volumeMl, container: container)) · \(unit.text(ml: volumeMl))"
    }
}

extension DrinkPreset {
    /// Typical figures for a drink that fits no preset: fluid and nothing else.
    static let other = DrinkPreset(id: "other", name: "Other drink", kind: .other, servingMl: 250, per100Ml: Nutrients(waterMl: 95))

    /// The preset that stands for a kind of drink when only the kind is known.
    /// Covers every kind, so a type can always be filled in from here.
    static func typical(for kind: DrinkKind) -> DrinkPreset {
        let id: String
        switch kind {
        case .water: id = "water"
        case .sparklingWater: id = "sparkling"
        case .tea: id = "blackTea"
        case .coffee: id = "coffee"
        case .milk: id = "milk"
        case .juice: id = "orangeJuice"
        case .smoothie: id = "smoothie"
        case .soda: id = "cola"
        case .sportsDrink: id = "sports"
        case .energyDrink: id = "energy"
        case .beer: id = "beer"
        case .wine: id = "wine"
        case .cocktail: id = "cocktail"
        case .spirits: id = "spirits"
        case .other: return .other
        }
        return all.first { $0.id == id } ?? .other
    }

    /// The value the model uses for this preset: its id in snake case.
    var payloadName: String {
        id.reduce(into: "") { result, character in
            if character.isUppercase { result += "_" + character.lowercased() } else { result.append(character) }
        }
    }

    /// The presets a drink photo can be read as, "other" included.
    static let readable: [DrinkPreset] = all + [other]

    static func named(payloadName: String) -> DrinkPreset {
        readable.first { $0.payloadName == payloadName } ?? .other
    }

    /// The same drink without its sugar, for a diet or zero version. Only
    /// drinks that are sugar and water change; milk in a latte stays.
    var sugarFree: DrinkPreset {
        guard [.soda, .energyDrink, .sportsDrink].contains(kind) else { return self }
        var values = per100Ml
        values.kcal = 0
        values.carbsG = 0
        values.sugarG = 0
        return DrinkPreset(id: id, name: name, kind: kind, servingMl: servingMl, per100Ml: values)
    }
}

/// What a drink photo was read as.
struct DrinkReading: Equatable {
    /// False when the photo shows no drink. Nothing is logged from it then.
    var isDrink: Bool
    /// The drink in the person's words: "Water", "Iced latte".
    var name: String
    /// Where the nutrition, caffeine and alcohol strength come from.
    var preset: DrinkPreset
    var container: DrinkContainer
    var volumeMl: Double
    var confidence: Confidence = .medium
    /// One sentence on how it was sized, or what the photo shows instead of a drink.
    var note: String = ""
    /// What read the photo. Nil for canned answers.
    var engine: AnalysisEngine?

    var kind: DrinkKind { preset.kind }
}

/// The drink on the confirm screen: what the photo was read as, plus the
/// changes made by tapping. No figure in it is ever typed.
struct DrinkDraft: Equatable {
    let reading: DrinkReading
    private(set) var kind: DrinkKind
    private(set) var volumeMl: Double

    init(reading: DrinkReading) {
        self.reading = reading
        kind = reading.kind
        volumeMl = DrinkSizes.clamped(reading.volumeMl)
    }

    /// The types offered as chips, in order. A drink read as something else
    /// (milk, beer, wine) is offered first so it shows as selected.
    static let mainKinds: [DrinkKind] = [.water, .coffee, .tea, .juice, .soda]

    var chipKinds: [DrinkKind] {
        Self.mainKinds.contains(reading.kind) ? Self.mainKinds : [reading.kind] + Self.mainKinds
    }

    /// Everything else, offered under "Other".
    var otherKinds: [DrinkKind] {
        DrinkKind.allCases.filter { !chipKinds.contains($0) }
    }

    /// Typical figures for the drink as it stands: the preset the photo was
    /// read as, or the typical preset of a type picked by hand.
    var preset: DrinkPreset {
        kind == reading.kind ? reading.preset : .typical(for: kind)
    }

    var name: String {
        let read = reading.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return kind == reading.kind && !read.isEmpty ? read : kind.label
    }

    /// "Looks like water".
    var headline: String { "Looks like \(DrinkWords.midSentence(name))" }

    /// The drink as it will be logged. Hydration comes from the kind.
    var item: Ingredient {
        Ingredient.drink(name: name, kind: kind, volumeMl: volumeMl, per100Ml: preset.per100Ml)
    }

    var totals: Nutrients { item.nutrients }

    mutating func setKind(_ kind: DrinkKind) {
        self.kind = kind
    }

    mutating func setVolume(ml: Double) {
        volumeMl = DrinkSizes.clamped(ml)
    }

    mutating func step(up: Bool, unit: VolumeUnit) {
        volumeMl = DrinkSizes.stepped(volumeMl: volumeMl, up: up, unit: unit)
    }

    var canGoSmaller: Bool { volumeMl > DrinkSizes.rangeMl.lowerBound }
    var canGoBigger: Bool { volumeMl < DrinkSizes.rangeMl.upperBound }

    func sizeText(unit: VolumeUnit) -> String {
        DrinkSizes.text(volumeMl: volumeMl, container: reading.container, unit: unit)
    }

    func sizes(unit: VolumeUnit) -> [Double] {
        DrinkSizes.common(container: reading.container, kind: kind, unit: unit)
    }

    /// Whether a size chip is the current volume, allowing for unit rounding.
    func isSelected(sizeMl: Double) -> Bool {
        abs(sizeMl - volumeMl) < 0.5
    }
}

enum DrinkWords {
    /// A drink name as it reads in the middle of a sentence: "Water" becomes
    /// "water"; "IPA" and "Coca-Cola" are left alone.
    static func midSentence(_ name: String) -> String {
        guard let first = name.first, !name.dropFirst().contains(where: \.isUppercase) else { return name }
        return first.lowercased() + name.dropFirst()
    }

    /// "Logged 250 mL of water".
    static func logged(_ item: Ingredient, unit: VolumeUnit) -> String {
        "Logged \(unit.text(ml: item.grams)) of \(midSentence(item.name))"
    }
}

/// A drink in the log, as far as "recent drinks" needs to know it.
struct LoggedDrink {
    let item: Ingredient
    let date: Date

    init(item: Ingredient, date: Date) {
        self.item = item
        self.date = date
    }
}

enum RecentDrinks {
    static let days = 14
    static let limit = 5

    /// The most recent distinct drinks, newest first. Two entries are the same
    /// drink when their name, kind and volume match.
    static func recent(
        from drinks: [LoggedDrink],
        now: Date = Date(),
        calendar: Calendar = .current,
        excluding isLeftOut: (Ingredient) -> Bool = { _ in false }
    ) -> [Ingredient] {
        guard let cutoff = calendar.date(byAdding: .day, value: -days, to: now) else { return [] }
        var seen = Set<String>()
        var result: [Ingredient] = []
        for drink in drinks.sorted(by: { $0.date > $1.date }) {
            guard drink.date > cutoff, drink.date <= now else { continue }
            let item = drink.item
            guard let kind = item.drink, item.grams > 0, !isLeftOut(item) else { continue }
            let key = "\(item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(kind.rawValue)|\(Int(item.grams.rounded()))"
            guard seen.insert(key).inserted else { continue }
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }

    /// The same drink as a new entry: same name, kind, volume and figures.
    static func again(_ item: Ingredient) -> Ingredient {
        var copy = item
        copy.id = UUID()
        return copy
    }
}

/// The one request behind "drink by photo": a photo in, one drink out. It is
/// separate from the meal analysis, which is left exactly as it was.
enum DrinkPhotoReading {
    static let maxTokens = 8_000

    static let system = """
    You read drink photos for a food and drink tracking app. The person photographed what they are about to drink so it can be logged without typing anything. Your answer is all the app has to go on: it shows your estimate on a confirm screen, where the person can nudge the size or change the type with a tap.

    Find the one drink the photo is about: the container nearest the centre, or the one in the person's hand. Say what the drink is, what it is served in, and how much liquid there is.

    - drink: the listed drink it is closest to. The app takes typical nutrition, caffeine and alcohol strength from this choice, so choose by what is in the container, not by the container. Plain still water in any container is "water". Coffee with a lot of milk is "latte"; black or nearly black coffee is "coffee". Use "other" only when nothing listed is close.
    - name: two or three plain words for the drink as the person would say it, such as "Water", "Iced latte", "Orange juice" or "Red wine".
    - sugar_free: true only when a label or the look of the drink shows a diet, zero or unsweetened version of a drink that normally has sugar.
    - container: glass, bottle, cup (a paper or takeaway cup), mug, can, or other.
    - volume_ml: the liquid in it now, in millilitres. Start from the container's real size: a volume printed on a bottle or can when it is readable, otherwise the usual capacity of that kind of container, judged against whatever gives scale in the photo (a hand, a place setting, a keyboard). Then allow for how full it is, and leave out ice and foam. For reference, a full ordinary tumbler holds about 250 mL, a mug 250 to 350 mL, a can 330 or 355 mL, and a small water bottle 500 mL.

    When LiDAR measurements are supplied they come from the phone's depth sensor and are real distances. Treat the container's measured height and width as the main size reference, accurate to roughly 10 to 20 percent.

    In note, say in one sentence how you sized it. Give calibrated confidence: "high" only when both what the drink is and how much there is are clear.

    If the photo shows no drink, or a container with no liquid you can make out, set is_drink to false and say in note what you see instead. The other fields are ignored then: use "other" for drink and container, an empty name, 0 for volume_ml and false for sugar_free.
    """

    /// The text block that follows the image in the user turn.
    static func userText(geometry: PortionGeometry?) -> String {
        var parts = ["Read this photo of a drink."]
        if let geometry {
            parts.append(Prompts.depthText(geometry))
        } else {
            parts.append("No depth measurements are available for this photo, so size the container from visual cues alone.")
        }
        return parts.joined(separator: "\n\n")
    }

    static var jsonSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "is_drink": ["type": "boolean", "description": "False when the photo shows no drink."],
                "name": ["type": "string", "description": "Two or three plain words for the drink, e.g. \"Water\" or \"Iced latte\"."],
                "drink": [
                    "type": "string",
                    "enum": DrinkPreset.readable.map(\.payloadName),
                    "description": "The listed drink it is closest to; \"other\" when none is close.",
                ],
                "sugar_free": ["type": "boolean", "description": "True for a diet, zero or unsweetened version of a drink that normally has sugar."],
                "container": [
                    "type": "string",
                    "enum": DrinkContainer.allCases.map(\.rawValue),
                    "description": "What the drink is served in. \"cup\" is a paper or takeaway cup.",
                ],
                "volume_ml": ["type": "number", "description": "The liquid in the container now, in millilitres, without ice or foam."],
                "confidence": ["type": "string", "enum": ["low", "medium", "high"]],
                "note": ["type": "string", "description": "One sentence on how the volume was sized, or what the photo shows instead of a drink."],
            ],
            "required": ["is_drink", "name", "drink", "sugar_free", "container", "volume_ml", "confidence", "note"],
            "additionalProperties": false,
        ]
    }

    static func requestBody(model: ClaudeModel, imageJPEG: Data, geometry: PortionGeometry?, useFallbacks: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": model.id,
            "max_tokens": maxTokens,
            "system": system,
            "output_config": [
                "effort": "medium",
                "format": ["type": "json_schema", "schema": jsonSchema],
            ],
            "messages": [
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": "image/jpeg",
                                "data": imageJPEG.base64EncodedString(),
                            ],
                        ],
                        ["type": "text", "text": userText(geometry: geometry)],
                    ],
                ],
            ],
        ]
        if useFallbacks, model.supportsServerFallback {
            body["fallbacks"] = "default"
        }
        return body
    }

    private struct Payload: Decodable {
        let isDrink: Bool
        let name: String
        let drink: String
        let sugarFree: Bool?
        let container: String
        let volumeMl: Double
        let confidence: String?
        let note: String?

        enum CodingKeys: String, CodingKey {
            case isDrink = "is_drink"
            case name, drink
            case sugarFree = "sugar_free"
            case container
            case volumeMl = "volume_ml"
            case confidence, note
        }
    }

    /// Reads the model's answer. A drink with no usable volume gets the
    /// preset's usual serving, so the confirm screen always has a size to show.
    static func decode(modelText text: String) throws -> DrinkReading {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let payload = try? JSONDecoder().decode(Payload.self, from: Data(text[start...end].utf8)) else {
            throw ClaudeError.malformedResponse("The reply did not match the expected format.")
        }
        var preset = DrinkPreset.named(payloadName: payload.drink)
        if payload.sugarFree == true { preset = preset.sugarFree }
        let volume = payload.volumeMl.isFinite && payload.volumeMl > 0 ? payload.volumeMl : preset.servingMl
        return DrinkReading(
            isDrink: payload.isDrink,
            name: payload.name.trimmingCharacters(in: .whitespacesAndNewlines),
            preset: preset,
            container: DrinkContainer(payloadName: payload.container),
            volumeMl: DrinkSizes.clamped(volume),
            confidence: Confidence(rawValue: payload.confidence ?? "") ?? .medium,
            note: (payload.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            engine: .claude
        )
    }
}

extension ClaudeNutritionClient {
    /// Reads one drink from a photo, with the phone's depth measurements when it has them.
    func readDrink(imageJPEG: Data, geometry: PortionGeometry?) async throws -> DrinkReading {
        let text = try await send(allowFallbacks: true) { useFallbacks in
            DrinkPhotoReading.requestBody(model: model, imageJPEG: imageJPEG, geometry: geometry, useFallbacks: useFallbacks)
        }
        return try DrinkPhotoReading.decode(modelText: text)
    }
}
