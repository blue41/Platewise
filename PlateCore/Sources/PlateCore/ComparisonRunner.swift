#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The comparison harness: runs the on-device engine and, only when asked,
/// Claude over a folder of photos and writes the spec's quality table.
/// Run it with `swift run plate-compare` from the PlateCore folder.
public enum PlateCompare {
    static let help = """
    plate-compare: on-device vs Claude on the same photos

      swift run plate-compare [--photos DIR] [--out DIR] [--claude] [--no-on-device] [--model ID]

      --photos DIR     Folder of photos (default: ../TestPhotos, or ./TestPhotos).
                       An optional manifest.json or manifest.csv beside them gives, per photo:
                       file, type (meal or drink), drink_kind, calories, volume_ml.
      --out DIR        Where comparison.md and comparison.csv go (default: DIR/results).
      --claude         Also call Claude. Needs \(ComparisonOptions.keyVariable) in the environment.
                       Without this flag Claude is never called.
      --no-on-device   Skip the on-device engine.
      --model ID       Claude model (default: \(ClaudeModel.default.id)).
    """

    static let photoExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif"]

    public static func run(arguments: [String], environment: [String: String]) async -> Int32 {
        let options = ComparisonOptions(arguments: arguments)
        if options.showHelp {
            print(help)
            return 0
        }
        guard options.unknown.isEmpty else {
            print("Unknown argument: \(options.unknown.joined(separator: " "))\n\n\(help)")
            return 2
        }

        let manager = FileManager.default
        let folder = URL(fileURLWithPath: options.photosPath ?? defaultPhotosPath(), isDirectory: true).standardizedFileURL
        let files = ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { photoExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        guard !files.isEmpty else {
            print("""
            No photos found in \(folder.path).
            Nothing was run and nothing was sent anywhere.

            To run the comparison, put the test photos there: \(ComparisonReport.requiredPhotos) photos, at least \(ComparisonReport.requiredDrinks) of them drinks,
            with a manifest.json or manifest.csv beside them giving each photo's type, drink kind, calories and volume.
            The folder is ignored by git, so photos never go into the repository.
            """)
            return 0
        }

        var manifest: [ComparisonPhoto] = []
        if let data = manager.contents(atPath: folder.appendingPathComponent("manifest.json").path) {
            do { manifest = try ComparisonManifest.parse(json: data) } catch {
                print("manifest.json could not be read: \(error.localizedDescription)")
                return 2
            }
        } else if let data = manager.contents(atPath: folder.appendingPathComponent("manifest.csv").path) {
            manifest = ComparisonManifest.parse(csv: String(decoding: data, as: UTF8.self))
        } else {
            print("No manifest.json or manifest.csv in the folder: results will be listed, but nothing can be judged without references.")
        }
        let photos = ComparisonManifest.photos(files: files, manifest: manifest)

        // Claude: only with the flag and a key. The key is never printed.
        var client: ClaudeNutritionClient?
        switch options.claudeKey(environment: environment) {
        case let .success(key): client = ClaudeNutritionClient(apiKey: key, model: .named(options.model))
        case let .failure(refusal):
            print(refusal.message)
            if refusal == .noKey { return 2 }
        }

        var runOnDevice = options.useOnDevice
        if runOnDevice {
            let availability = OnDeviceModelBridge.availability
            if !availability.canRun {
                print("The on-device engine cannot run on this Mac (\(availability.rawValue)), so its columns will be empty.")
                runOnDevice = false
            }
        }
        guard runOnDevice || client != nil else {
            print("Neither engine will run, so there is nothing to compare.")
            return 2
        }

        var rows: [ComparisonRow] = []
        for (index, photo) in photos.enumerated() {
            print("[\(index + 1)/\(photos.count)] \(photo.file)")
            var row = ComparisonRow(photo: photo)
            guard let image = loadImage(folder.appendingPathComponent(photo.file)) else {
                let unread = EngineOutcome(error: "the file could not be read as an image")
                row.onDevice = runOnDevice ? unread : nil
                row.claude = client != nil ? unread : nil
                rows.append(row)
                continue
            }
            let asDrink = photo.isDrink == true
            if runOnDevice {
                row.onDevice = await timed {
                    let answer = try await OnDeviceModelBridge.answer(
                        image: image,
                        instructions: OnDeviceAnalysis.instructions(for: .log),
                        // A drink photo carries the same note the app's drink flow sends.
                        prompt: OnDeviceAnalysis.prompt(geometry: nil, note: asDrink ? OnDeviceAnalysis.drinkNote : nil, purpose: .log),
                        wantsVerdict: false
                    )
                    let analysis = answer.toAnalysis()
                    // A drink photo is judged as the drink confirm screen would log it.
                    return asDrink ? .reading(DrinkReading(from: analysis)) : .analysis(analysis)
                }
            }
            if let client, let jpeg = jpegData(image) {
                row.claude = await timed {
                    asDrink
                        ? .reading(try await client.readDrink(imageJPEG: jpeg, geometry: nil))
                        : .analysis(try await client.analyze(imageJPEG: jpeg, geometry: nil, note: nil))
                }
            }
            rows.append(row)
        }

        let report = ComparisonReport(rows: rows)
        let output = URL(fileURLWithPath: options.outputPath ?? folder.appendingPathComponent("results").path, isDirectory: true)
        do {
            try manager.createDirectory(at: output, withIntermediateDirectories: true)
            try report.markdown.write(to: output.appendingPathComponent("comparison.md"), atomically: true, encoding: .utf8)
            try report.csv.write(to: output.appendingPathComponent("comparison.csv"), atomically: true, encoding: .utf8)
        } catch {
            print("Could not write the results: \(error.localizedDescription)")
            return 1
        }
        print("\n" + report.markdown)
        print("Written to \(output.path)/comparison.md and comparison.csv")
        return 0
    }

    private enum Result {
        case analysis(MealAnalysis)
        case reading(DrinkReading)
    }

    private static func timed(_ work: () async throws -> Result) async -> EngineOutcome {
        let start = Date()
        do {
            switch try await work() {
            case let .analysis(analysis): return EngineOutcome(analysis: analysis, seconds: Date().timeIntervalSince(start))
            case let .reading(reading): return EngineOutcome(reading: reading, seconds: Date().timeIntervalSince(start))
            }
        } catch {
            return EngineOutcome(seconds: Date().timeIntervalSince(start), error: error.localizedDescription)
        }
    }

    /// `../TestPhotos` when run from the package folder, otherwise `./TestPhotos`.
    static func defaultPhotosPath(currentDirectory: String = FileManager.default.currentDirectoryPath) -> String {
        let here = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        let base = here.lastPathComponent == "PlateCore" ? here.deletingLastPathComponent() : here
        return base.appendingPathComponent("TestPhotos").path
    }

    /// Upright and no larger than the size the app uploads.
    private static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: ClaudeAPI.maxImageLongEdge,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func jpegData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
#endif
