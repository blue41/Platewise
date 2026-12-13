import Foundation

/// One test photo and what is known about it from the manifest.
struct ComparisonPhoto: Equatable {
    var file: String
    /// Nil when the manifest does not say.
    var isDrink: Bool?
    var referenceKind: DrinkKind?
    var referenceKcal: Double?
    var referenceVolumeMl: Double?

    init(file: String, isDrink: Bool? = nil, referenceKind: DrinkKind? = nil, referenceKcal: Double? = nil, referenceVolumeMl: Double? = nil) {
        self.file = file
        self.isDrink = isDrink
        self.referenceKind = referenceKind
        self.referenceKcal = referenceKcal
        self.referenceVolumeMl = referenceVolumeMl
    }
}

/// The manifest beside the photos: `manifest.json` or `manifest.csv`.
///
/// JSON is a list of objects; CSV has a header row. Both use the same names:
/// `file`, `type` ("meal" or "drink"), `drink_kind`, `calories`, `volume_ml`.
/// Everything but `file` is optional.
enum ComparisonManifest {
    static let names = ["manifest.json", "manifest.csv"]

    private struct Entry: Decodable {
        let file: String
        let type: String?
        let drinkKind: String?
        let calories: Double?
        let volumeMl: Double?

        enum CodingKeys: String, CodingKey {
            case file, type, calories
            case drinkKind = "drink_kind"
            case volumeMl = "volume_ml"
        }
    }

    private static func photo(file: String, type: String?, kind: String?, calories: Double?, volume: Double?) -> ComparisonPhoto {
        let cleanedType = type?.trimmingCharacters(in: .whitespaces).lowercased()
        let cleanedKind = (kind ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return ComparisonPhoto(
            file: file.trimmingCharacters(in: .whitespaces),
            isDrink: cleanedType == "drink" ? true : cleanedType == "meal" ? false : nil,
            referenceKind: DrinkKind(payloadName: cleanedKind) ?? DrinkKind(rawValue: cleanedKind),
            referenceKcal: calories.flatMap { $0 >= 0 ? $0 : nil },
            referenceVolumeMl: volume.flatMap { $0 > 0 ? $0 : nil }
        )
    }

    static func parse(json data: Data) throws -> [ComparisonPhoto] {
        try JSONDecoder().decode([Entry].self, from: data).map {
            photo(file: $0.file, type: $0.type, kind: $0.drinkKind, calories: $0.calories, volume: $0.volumeMl)
        }
    }

    /// Plain comma-separated values. Fields are not quoted; file names with commas are not supported.
    static func parse(csv text: String) -> [ComparisonPhoto] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let header = lines.first else { return [] }
        let columns = header.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let fileColumn = columns.firstIndex(of: "file") else { return [] }
        return lines.dropFirst().compactMap { line in
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            func field(_ name: String) -> String? {
                guard let index = columns.firstIndex(of: name), index < fields.count, !fields[index].isEmpty else { return nil }
                return fields[index]
            }
            guard fileColumn < fields.count, !fields[fileColumn].isEmpty else { return nil }
            return photo(file: fields[fileColumn], type: field("type"), kind: field("drink_kind"), calories: field("calories").flatMap(Double.init), volume: field("volume_ml").flatMap(Double.init))
        }
    }

    /// Every photo in the folder, with the manifest's facts where it has some.
    static func photos(files: [String], manifest: [ComparisonPhoto]) -> [ComparisonPhoto] {
        let known = Dictionary(manifest.map { ($0.file.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        return files.sorted().map { known[$0.lowercased()] ?? ComparisonPhoto(file: $0) }
    }
}

/// What one engine made of one photo.
struct EngineOutcome: Equatable {
    var kcal: Double?
    var drinkKind: DrinkKind?
    var volumeMl: Double?
    var seconds: Double?
    /// Set when the engine failed or found nothing.
    var error: String?

    init(kcal: Double? = nil, drinkKind: DrinkKind? = nil, volumeMl: Double? = nil, seconds: Double? = nil, error: String? = nil) {
        self.kcal = kcal
        self.drinkKind = drinkKind
        self.volumeMl = volumeMl
        self.seconds = seconds
        self.error = error
    }

    /// A meal photo: total calories, plus the first drink in it if there is one.
    init(analysis: MealAnalysis, seconds: Double?) {
        guard analysis.isFood, !analysis.items.isEmpty else {
            self.init(seconds: seconds, error: "found no food or drink")
            return
        }
        let drink = analysis.items.first { $0.drink != nil }
        self.init(kcal: analysis.totals.kcal, drinkKind: drink?.drink, volumeMl: drink?.grams, seconds: seconds)
    }

    /// A drink photo, as the drink confirm screen would log it.
    init(reading: DrinkReading, seconds: Double?) {
        guard reading.isDrink else {
            self.init(seconds: seconds, error: "found no drink")
            return
        }
        let item = DrinkDraft(reading: reading).item
        self.init(kcal: item.nutrients.kcal, drinkKind: item.drink, volumeMl: item.grams, seconds: seconds)
    }
}

struct ComparisonRow: Equatable {
    var photo: ComparisonPhoto
    /// Nil when the engine was not run.
    var onDevice: EngineOutcome?
    var claude: EngineOutcome?
}

/// The spec's quality check, worked out from the rows.
struct ComparisonReport {
    enum Verdict: String { case pass = "PASS", fail = "FAIL", notEvaluable = "NOT EVALUABLE" }

    struct Check: Equatable {
        var name: String
        var detail: String
        var verdict: Verdict
    }

    /// A count out of a total.
    struct Rate: Equatable {
        var hits: Int
        var of: Int
        var percent: Double { of == 0 ? 0 : 100 * Double(hits) / Double(of) }
        var text: String { of == 0 ? "–" : "\(hits)/\(of) (\(Int(percent.rounded()))%)" }
    }

    static let requiredPhotos = 20
    static let requiredDrinks = 8
    static let kcalTolerance = 0.20
    static let volumeTolerance = 0.25
    static let drinkTypeTarget = 85.0
    static let kcalTarget = 70.0
    static let kcalGapAllowed = 10.0
    static let volumeShortfallAllowed = 1

    var rows: [ComparisonRow]

    var drinkRows: [ComparisonRow] { rows.filter { $0.photo.isDrink == true } }
    var ranOnDevice: Bool { rows.contains { $0.onDevice != nil } }
    var ranClaude: Bool { rows.contains { $0.claude != nil } }

    static func within(_ value: Double?, of reference: Double?, tolerance: Double) -> Bool {
        guard let value, let reference else { return false }
        if reference == 0 { return abs(value) <= 5 }
        return abs(value - reference) <= tolerance * reference + 1e-9
    }

    /// Why the set cannot be judged yet, or nil when it can.
    var setProblem: String? {
        if rows.count < Self.requiredPhotos { return "needs \(Self.requiredPhotos) photos, has \(rows.count)" }
        if drinkRows.count < Self.requiredDrinks { return "needs at least \(Self.requiredDrinks) drink photos marked in the manifest, has \(drinkRows.count)" }
        return nil
    }

    /// On-device named the same drink kind as Claude, over the drink photos.
    var drinkTypeMatch: Rate {
        Rate(hits: drinkRows.filter { $0.onDevice?.drinkKind != nil && $0.onDevice?.drinkKind == $0.claude?.drinkKind }.count, of: drinkRows.count)
    }

    func drinkTypeRight(_ engine: KeyPath<ComparisonRow, EngineOutcome?>) -> Rate {
        let judged = drinkRows.filter { $0.photo.referenceKind != nil }
        return Rate(hits: judged.filter { $0[keyPath: engine]?.drinkKind == $0.photo.referenceKind }.count, of: judged.count)
    }

    /// Calories within 20% of the reference, over every photo. A photo with no reference, or no result, is a miss.
    func kcalWithin(_ engine: KeyPath<ComparisonRow, EngineOutcome?>) -> Rate {
        Rate(hits: rows.filter { Self.within($0[keyPath: engine]?.kcal, of: $0.photo.referenceKcal, tolerance: Self.kcalTolerance) }.count, of: rows.count)
    }

    /// Drink volume within ±25% of the reference, over the drink photos.
    func volumeWithin(_ engine: KeyPath<ComparisonRow, EngineOutcome?>) -> Rate {
        Rate(hits: drinkRows.filter { Self.within($0[keyPath: engine]?.volumeMl, of: $0.photo.referenceVolumeMl, tolerance: Self.volumeTolerance) }.count, of: drinkRows.count)
    }

    var missingKcalReferences: Int { rows.filter { $0.photo.referenceKcal == nil }.count }
    var missingVolumeReferences: Int { drinkRows.filter { $0.photo.referenceVolumeMl == nil }.count }

    var checks: [Check] {
        func verdict(_ passed: Bool, needsClaude: Bool, missing: Int = 0) -> Verdict {
            if setProblem != nil || !ranOnDevice || (needsClaude && !ranClaude) || missing > 0 { return .notEvaluable }
            return passed ? .pass : .fail
        }
        let type = drinkTypeMatch
        let deviceKcal = kcalWithin(\.onDevice), claudeKcal = kcalWithin(\.claude)
        let deviceVolume = volumeWithin(\.onDevice), claudeVolume = volumeWithin(\.claude)
        return [
            Check(
                name: "Drink type matches Claude on at least \(Int(Self.drinkTypeTarget))% of drink photos",
                detail: type.text,
                verdict: verdict(type.percent >= Self.drinkTypeTarget, needsClaude: true)
            ),
            Check(
                name: "On-device calories within 20% of the reference on at least \(Int(Self.kcalTarget))% of all photos",
                detail: deviceKcal.text,
                verdict: verdict(deviceKcal.percent >= Self.kcalTarget, needsClaude: false, missing: missingKcalReferences)
            ),
            Check(
                name: "On-device calorie rate no more than \(Int(Self.kcalGapAllowed)) points below Claude's",
                detail: "on-device \(deviceKcal.text), Claude \(claudeKcal.text)",
                verdict: verdict(deviceKcal.percent >= claudeKcal.percent - Self.kcalGapAllowed, needsClaude: true, missing: missingKcalReferences)
            ),
            Check(
                name: "On-device drink volume within ±25% on at least as many photos as Claude minus \(Self.volumeShortfallAllowed)",
                detail: "on-device \(deviceVolume.text), Claude \(claudeVolume.text)",
                verdict: verdict(deviceVolume.hits >= claudeVolume.hits - Self.volumeShortfallAllowed, needsClaude: true, missing: missingVolumeReferences)
            ),
        ]
    }

    /// Passes only when every check passes; one failure fails it; otherwise it cannot be judged yet.
    var overall: Verdict {
        let verdicts = checks.map(\.verdict)
        if verdicts.contains(.fail) { return .fail }
        return verdicts.allSatisfy { $0 == .pass } ? .pass : .notEvaluable
    }

    /// Everything that stops the checks being judged, in plain words.
    var caveats: [String] {
        var notes: [String] = []
        if let setProblem { notes.append("The photo set is not the one the spec asks for: \(setProblem).") }
        if !ranOnDevice { notes.append("The on-device engine was not run.") }
        if !ranClaude { notes.append("Claude was not run (it needs --claude and a key), so nothing that compares against Claude can be judged.") }
        if missingKcalReferences > 0 { notes.append("\(missingKcalReferences) photo(s) have no reference calories in the manifest.") }
        if missingVolumeReferences > 0 { notes.append("\(missingVolumeReferences) drink photo(s) have no reference volume in the manifest.") }
        return notes
    }

    private static func number(_ value: Double?) -> String {
        value.map { String(Int($0.rounded())) } ?? ""
    }

    private static func mark(_ ok: Bool, shown: Bool) -> String {
        shown ? (ok ? " ✓" : " ✗") : ""
    }

    var markdown: String {
        var lines = ["# On-device vs Claude: photo comparison", ""]
        lines.append("Photos: \(rows.count) (\(drinkRows.count) marked as drinks). Overall: **\(overall.rawValue)**")
        lines.append("")
        for note in caveats { lines.append("- \(note)") }
        if !caveats.isEmpty { lines.append("") }
        lines.append("| Check | Result | Verdict |")
        lines.append("|---|---|---|")
        for check in checks { lines.append("| \(check.name) | \(check.detail) | \(check.verdict.rawValue) |") }
        lines.append("")
        lines.append("Against the manifest's drink kind: on-device \(drinkTypeRight(\.onDevice).text), Claude \(drinkTypeRight(\.claude).text).")
        lines.append("")
        lines.append("| Photo | Type | Ref kind | Ref kcal | Ref mL | On-device kind | On-device kcal | On-device mL | Claude kind | Claude kcal | Claude mL | Notes |")
        lines.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
        for row in rows {
            let photo = row.photo
            func cells(_ outcome: EngineOutcome?) -> [String] {
                guard let outcome else { return ["", "", ""] }
                return [
                    outcome.drinkKind?.payloadName ?? "",
                    Self.number(outcome.kcal) + Self.mark(Self.within(outcome.kcal, of: photo.referenceKcal, tolerance: Self.kcalTolerance), shown: outcome.kcal != nil && photo.referenceKcal != nil),
                    Self.number(outcome.volumeMl) + Self.mark(Self.within(outcome.volumeMl, of: photo.referenceVolumeMl, tolerance: Self.volumeTolerance), shown: outcome.volumeMl != nil && photo.referenceVolumeMl != nil),
                ]
            }
            let notes = [row.onDevice?.error.map { "on-device: \($0)" }, row.claude?.error.map { "Claude: \($0)" }].compactMap { $0 }.joined(separator: "; ")
            let type = photo.isDrink.map { $0 ? "drink" : "meal" } ?? "?"
            let fields = [photo.file, type, photo.referenceKind?.payloadName ?? "", Self.number(photo.referenceKcal), Self.number(photo.referenceVolumeMl)] + cells(row.onDevice) + cells(row.claude) + [notes]
            lines.append("| " + fields.map { $0.replacingOccurrences(of: "|", with: "/") }.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    var csv: String {
        var lines = ["file,type,ref_drink_kind,ref_calories,ref_volume_ml,ondevice_drink_kind,ondevice_calories,ondevice_volume_ml,ondevice_seconds,ondevice_error,claude_drink_kind,claude_calories,claude_volume_ml,claude_seconds,claude_error"]
        func clean(_ text: String?) -> String { (text ?? "").replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: "\n", with: " ") }
        func cells(_ outcome: EngineOutcome?) -> [String] {
            [outcome?.drinkKind?.payloadName ?? "", Self.number(outcome?.kcal), Self.number(outcome?.volumeMl), outcome?.seconds.map { String(format: "%.1f", $0) } ?? "", clean(outcome?.error)]
        }
        for row in rows {
            let photo = row.photo
            let fields = [clean(photo.file), photo.isDrink.map { $0 ? "drink" : "meal" } ?? "", photo.referenceKind?.payloadName ?? "", Self.number(photo.referenceKcal), Self.number(photo.referenceVolumeMl)] + cells(row.onDevice) + cells(row.claude)
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// What the harness was asked to do, and whether it may call Claude.
struct ComparisonOptions: Equatable {
    var photosPath: String?
    var outputPath: String?
    var useClaude = false
    var useOnDevice = true
    var model = ClaudeModel.default.id
    var showHelp = false
    var unknown: [String] = []

    static let keyVariable = "ANTHROPIC_API_KEY"

    init(arguments: [String]) {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            func value() -> String? {
                index += 1
                return index < arguments.count ? arguments[index] : nil
            }
            switch argument {
            case "--photos": photosPath = value()
            case "--out": outputPath = value()
            case "--model": model = value() ?? model
            case "--claude": useClaude = true
            case "--no-on-device": useOnDevice = false
            case "--help", "-h": showHelp = true
            default: unknown.append(argument)
            }
            index += 1
        }
    }

    /// Claude is called only when it was asked for and a key is in the environment.
    /// Returns the key to use, or why Claude will not be called.
    func claudeKey(environment: [String: String]) -> Result<String, ClaudeRefusal> {
        guard useClaude else { return .failure(.notAsked) }
        let key = (environment[Self.keyVariable] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? .failure(.noKey) : .success(key)
    }

    enum ClaudeRefusal: Error, Equatable {
        case notAsked
        case noKey

        var message: String {
            switch self {
            case .notAsked: return "Claude will not be called: pass --claude to include it (each photo is billed to your key)."
            case .noKey: return "--claude was given but \(ComparisonOptions.keyVariable) is not set, so Claude will not be called."
            }
        }
    }
}
