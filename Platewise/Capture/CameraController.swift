import AVFoundation
import UIKit

struct CapturedPhoto {
    let image: UIImage
    /// Nil when the device has no LiDAR or no flat surface was found.
    let geometry: PortionGeometry?
}

enum CameraError: LocalizedError {
    case notReady
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .notReady: return "The camera is not ready yet."
        case let .captureFailed(detail): return "Could not take the photo. \(detail)"
        }
    }
}

/// Runs the back camera and takes one photo at a time. On iPhones with LiDAR it
/// captures a depth map with each photo and turns it into table-relative
/// measurements; on other devices it takes a plain photo.
final class CameraController: NSObject, ObservableObject {
    enum Status: Equatable { case starting, running, denied, unavailable }

    @Published private(set) var status: Status = .starting
    @Published private(set) var depthAvailable = false

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.platewise.camera")
    private let output = AVCapturePhotoOutput()
    private var isConfigured = false
    private var pending: CheckedContinuation<CapturedPhoto, Error>?
    /// Says how the phone is held, so a photo taken on its side comes out level.
    private var rotation: AVCaptureDevice.RotationCoordinator?

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted { self?.configureAndRun() } else { self?.publish(.denied) }
            }
        default:
            publish(.denied)
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func capture() async throws -> CapturedPhoto {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.session.isRunning, self.pending == nil else {
                    continuation.resume(throwing: CameraError.notReady)
                    return
                }
                self.pending = continuation
                let settings = AVCapturePhotoSettings()
                settings.photoQualityPrioritization = .balanced
                if self.output.isDepthDataDeliveryEnabled {
                    settings.isDepthDataDeliveryEnabled = true
                    settings.embedsDepthDataInPhoto = false
                }
                // Portrait or either landscape: tag the photo the way the phone is held right now.
                if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
                   let connection = self.output.connection(with: .video),
                   connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
                self.output.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    private func publish(_ status: Status) {
        DispatchQueue.main.async { self.status = status }
    }

    private func configureAndRun() {
        queue.async {
            if !self.isConfigured {
                guard self.configure() else {
                    self.publish(.unavailable)
                    return
                }
                self.isConfigured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
            self.publish(.running)
        }
    }

    private func configure() -> Bool {
        let lidar = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)
        guard let device = lidar ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.addInput(input)
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .balanced

        var depth = false
        if lidar != nil {
            if !output.isDepthDataDeliverySupported {
                // The photo preset did not pick a depth-capable format, so choose one by hand.
                selectDepthFormat(on: device)
            }
            if output.isDepthDataDeliverySupported {
                output.isDepthDataDeliveryEnabled = true
                depth = true
            }
        }
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        // Portrait until the first photo says otherwise; the screen itself stays in portrait.
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        DispatchQueue.main.async { self.depthAvailable = depth }
        return true
    }

    private func selectDepthFormat(on device: AVCaptureDevice) {
        let candidates = device.formats.filter { !$0.supportedDepthDataFormats.isEmpty && !$0.isVideoBinned }
        guard let format = candidates.max(by: {
            $0.formatDescription.dimensions.width < $1.formatDescription.dimensions.width
        }) else { return }
        let depthFormats = format.supportedDepthDataFormats
        let depthFormat = depthFormats.last {
            $0.formatDescription.mediaSubType.rawValue == kCVPixelFormatType_DepthFloat32
        } ?? depthFormats.last
        do {
            try device.lockForConfiguration()
            session.sessionPreset = .inputPriority
            device.activeFormat = format
            device.activeDepthDataFormat = depthFormat
            device.unlockForConfiguration()
        } catch {
            // Leave the photo preset in place; the capture simply has no depth.
        }
    }

    private func finish(_ result: Result<CapturedPhoto, Error>) {
        queue.async {
            self.pending?.resume(with: result)
            self.pending = nil
        }
    }
}

extension CameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            finish(.failure(CameraError.captureFailed(error.localizedDescription)))
            return
        }
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else {
            finish(.failure(CameraError.captureFailed("No image data.")))
            return
        }
        var geometry: PortionGeometry?
        if let depth = photo.depthData, let frame = DepthExtractor.frame(from: depth) {
            let exif = (photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
            // The depth map normally stays in sensor (landscape) orientation while
            // the photo is tagged upright. If the map is already taller than wide
            // it has been rotated for us.
            let rotation: ImageRotation = frame.height > frame.width ? .none : ImageRotation(exifOrientation: exif)
            geometry = PortionEstimator.estimate(frame: frame, rotation: rotation)
        }
        finish(.success(CapturedPhoto(image: image, geometry: geometry)))
    }
}

enum DepthExtractor {
    /// Copies an `AVDepthData` map into a plain buffer of metres with intrinsics
    /// scaled to the map's resolution.
    static func frame(from depthData: AVDepthData) -> DepthFrame? {
        let depth = depthData.depthDataType == kCVPixelFormatType_DepthFloat32
            ? depthData
            : depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        guard let calibration = depth.cameraCalibrationData else { return nil }

        let map = depth.depthDataMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let rowBytes = CVPixelBufferGetBytesPerRow(map)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(map) else { return nil }

        var depths = [Float](repeating: 0, count: width * height)
        depths.withUnsafeMutableBytes { destination in
            for row in 0..<height {
                let source = base.advanced(by: row * rowBytes)
                destination.baseAddress!.advanced(by: row * width * MemoryLayout<Float>.size)
                    .copyMemory(from: source, byteCount: width * MemoryLayout<Float>.size)
            }
        }

        let reference = calibration.intrinsicMatrixReferenceDimensions
        guard reference.width > 0, reference.height > 0 else { return nil }
        let scaleX = Float(width) / Float(reference.width)
        let scaleY = Float(height) / Float(reference.height)
        let k = calibration.intrinsicMatrix
        return DepthFrame(
            width: width,
            height: height,
            depths: depths,
            fx: k.columns.0.x * scaleX,
            fy: k.columns.1.y * scaleY,
            cx: k.columns.2.x * scaleX,
            cy: k.columns.2.y * scaleY
        )
    }
}
