import UIKit
import Vision

/// Finds the lines of text in a picture, on the phone. Nothing is sent anywhere.
enum MenuTextReader {
    /// Runs text recognition. Call off the main thread: it can take a few tenths of a second.
    static func lines(with handler: VNImageRequestHandler) -> [MenuLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let found: [(text: String, box: CGRect)] = (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces), text.count >= 2 else { return nil }
            // Vision measures from the bottom left; everything else here measures from the top left.
            let box = observation.boundingBox
            return (text, CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
        return found
            .sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
            .enumerated()
            .map { MenuLine(index: $0.offset, text: $0.element.text, box: $0.element.box) }
    }

    /// The lines in a still picture, with its size in pixels.
    static func lines(in image: UIImage) async -> (lines: [MenuLine], size: CGSize) {
        await Task.detached(priority: .userInitiated) {
            guard let upright = image.uprightCGImage(maxLongEdge: 2400) else { return ([], .zero) }
            let lines = lines(with: VNImageRequestHandler(cgImage: upright, orientation: .up))
            return (lines, CGSize(width: upright.width, height: upright.height))
        }.value
    }
}

extension FrameOrientation {
    /// The same orientation in the form text recognition takes.
    var imageOrientation: CGImagePropertyOrientation {
        switch self {
        case .up: return .up
        case .right: return .right
        case .down: return .down
        case .left: return .left
        }
    }
}

extension HoldDirection {
    /// From the phone's own report; nil when it is flat or cannot say.
    init?(device: UIDeviceOrientation) {
        switch device {
        case .portrait: self = .portrait
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        default: return nil
        }
    }
}

extension UIImage {
    /// The picture the right way up, no larger than `maxLongEdge` pixels on its long side.
    func uprightCGImage(maxLongEdge: CGFloat) -> CGImage? {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let ratio = min(1, maxLongEdge / max(pixels.width, pixels.height))
        let target = CGSize(width: (pixels.width * ratio).rounded(), height: (pixels.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }.cgImage
    }
}
