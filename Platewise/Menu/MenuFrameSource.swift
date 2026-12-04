import AVFoundation
import Vision

/// The live camera for Menu Lens: shows a preview and reads the text in view a
/// couple of times a second. Separate from the meal camera, which takes photos
/// and depth.
final class MenuFrameSource: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Status { case starting, running, denied, unavailable }

    @Published private(set) var status = Status.starting
    /// Which way up the text is being read.
    @Published private(set) var direction = HoldDirection.portrait
    let session = AVCaptureSession()
    /// Called on the main thread with the lines in view and the frame's size in pixels.
    var onLines: (([MenuLine], CGSize) -> Void)?

    private let queue = DispatchQueue(label: "dev.platewise.menu-frames")
    private var configured = false
    private var lastRead = Date.distantPast
    /// Only touched on `queue`.
    private var hold = HoldTracker()

    /// The phone was turned on its side or back.
    func deviceTurned(to direction: HoldDirection) {
        queue.async { [weak self] in
            self?.hold.deviceTurned(to: direction)
            DispatchQueue.main.async { self?.direction = direction }
        }
    }
    /// Seconds between text readings. Recognition is the expensive part.
    private let interval: TimeInterval = 0.45

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.run() } else { self?.status = .denied }
                }
            }
        default:
            status = .denied
        }
    }

    func stop() {
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func run() {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.configured { self.configured = self.configure() }
            guard self.configured else {
                DispatchQueue.main.async { self.status = .unavailable }
                return
            }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.status = .running }
        }
    }

    private func configure() -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .hd1920x1080
        guard session.canAddInput(input) else { return false }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        // Frames arrive sideways by default; ask for them upright so text boxes
        // line up with the portrait preview.
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        return true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard Date().timeIntervalSince(lastRead) >= interval, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastRead = Date()
        // The frame is upright for portrait; read it turned when the phone is held on its side.
        let reading = hold.direction
        let found = MenuTextReader.lines(with: VNImageRequestHandler(cvPixelBuffer: buffer, orientation: reading.portraitFrame.imageOrientation))
        // Boxes come back for the turned picture; put them back onto the frame, which is what is on screen.
        let lines = found.map {
            MenuLine(index: $0.index, text: $0.text, box: MenuAnchoring.capturedBox(fromUpright: $0.box, orientation: reading.portraitFrame))
        }
        hold.noteReading(lineCount: lines.count)
        let next = hold.direction
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        DispatchQueue.main.async { [weak self] in
            self?.onLines?(lines, size)
            if self?.direction != next { self?.direction = next }
        }
    }
}
