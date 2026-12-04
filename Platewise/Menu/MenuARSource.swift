import ARKit
import SwiftUI
import Vision

/// The live camera for Menu Lens with real anchoring. ARKit tracks the phone's
/// position in the room; each dish is pinned to the spot on the menu where its
/// text was found, so its highlight stays on that spot as the phone moves, even
/// when the text is too blurred or too far off to read.
final class MenuARSource: NSObject, ObservableObject, ARSessionDelegate {
    enum Status { case starting, running, denied, unsupported }

    static var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    @Published private(set) var status = Status.starting
    /// Where each dish is on screen right now, in the view's coordinates.
    @Published private(set) var boxes: [String: CGRect] = [:]
    /// How many dishes are pinned in place, as opposed to merely followed by their text.
    @Published private(set) var pinnedCount = 0
    /// Which way up the text is being read.
    @Published private(set) var direction = HoldDirection.portrait
    private var hold = HoldTracker()

    /// The phone was turned on its side or back.
    func deviceTurned(to direction: HoldDirection) {
        hold.deviceTurned(to: direction)
        self.direction = direction
    }

    let session = ARSession()
    /// The size of the view showing the camera. Set by the view.
    var viewportSize = CGSize.zero
    /// Called on the main thread with the text in view and the upright frame size.
    var onLines: (([MenuLine], CGSize) -> Void)?
    var dishes: [MenuDish] = [] {
        didSet { if dishes != oldValue { clearPins() } }
    }

    /// A dish fixed to the menu: an ARKit anchor at the middle of its line, and
    /// the line's corners relative to that anchor.
    private struct Pin {
        let anchor: ARAnchor
        let corners: [simd_float4]
    }

    private var pins: [String: Pin] = [:]
    /// Screen boxes for dishes seen in the text but not pinned yet.
    private var textBoxes: [String: CGRect] = [:]
    private var reading = false
    private var lastRead = Date.distantPast
    private var lastPublish = Date.distantPast
    private let queue = DispatchQueue(label: "dev.platewise.menu-ar-text", qos: .userInitiated)

    func start() {
        guard Self.isSupported else {
            status = .unsupported
            return
        }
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
        session.pause()
    }

    private func run() {
        let configuration = ARWorldTrackingConfiguration()
        // Menus lie on tables and hang on walls; knowing the surface makes the pins land on it.
        configuration.planeDetection = [.horizontal, .vertical]
        session.delegate = self
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        status = .running
    }

    private func clearPins() {
        pins.values.forEach { session.remove(anchor: $0.anchor) }
        pins = [:]
        textBoxes = [:]
        pinnedCount = 0
        boxes = [:]
    }

    // MARK: Every frame

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        publishBoxes(for: frame)

        // Text is read often until every dish is pinned, then only now and then to catch a moved menu.
        let allPinned = !dishes.isEmpty && pins.count == dishes.count
        guard !reading, Date().timeIntervalSince(lastRead) >= (allPinned ? 1.2 : 0.45) else { return }
        reading = true
        lastRead = Date()
        let reading = hold.direction
        queue.async { [weak self] in
            let buffer = frame.capturedImage
            // The camera's frame lies on its side for a phone held in portrait, and is upright for one held on its side.
            let lines = MenuTextReader.lines(with: VNImageRequestHandler(cvPixelBuffer: buffer, orientation: reading.cameraFrame.imageOrientation))
            let wide = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
            let upright = reading == .portrait ? CGSize(width: wide.height, height: wide.width) : wide
            DispatchQueue.main.async {
                self?.finishReading(lines, size: upright, frame: frame, reading: reading)
            }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        status = (error as? ARError)?.code == .cameraUnauthorized ? .denied : .unsupported
    }

    /// Projects every pin into the view. Cheap, so it runs up to 30 times a second.
    private func publishBoxes(for frame: ARFrame) {
        guard viewportSize != .zero, Date().timeIntervalSince(lastPublish) >= 1.0 / 30 else { return }
        lastPublish = Date()
        var current = textBoxes
        if !pins.isEmpty {
            // ARKit refines anchors as it learns the room; use where it puts them now.
            let transforms = Dictionary(frame.anchors.map { ($0.identifier, $0.transform) }, uniquingKeysWith: { first, _ in first })
            let toCamera = frame.camera.transform.inverse
            for (id, pin) in pins {
                let transform = transforms[pin.anchor.identifier] ?? pin.anchor.transform
                var points: [CGPoint] = []
                for corner in pin.corners {
                    let world = transform * corner
                    // Behind the phone: not on screen at all.
                    guard (toCamera * world).z < 0 else { break }
                    points.append(frame.camera.projectPoint(simd_float3(world.x, world.y, world.z), orientation: .portrait, viewportSize: viewportSize))
                }
                if points.count == pin.corners.count, let rect = MenuAnchoring.boundingRect(of: points) {
                    current[id] = rect
                } else {
                    current[id] = nil
                }
            }
        }
        if current != boxes { boxes = current }
    }

    // MARK: After each reading of the text

    private func finishReading(_ lines: [MenuLine], size: CGSize, frame: ARFrame, reading orientation: HoldDirection) {
        reading = false
        onLines?(lines, size)
        hold.noteReading(lineCount: lines.count)
        if direction != hold.direction { direction = hold.direction }
        guard !dishes.isEmpty else { return }
        let frameOrientation = orientation.cameraFrame

        textBoxes = [:]
        for (id, box) in MenuMatcher.locate(dishes, in: lines) {
            let corners = MenuAnchoring.corners(of: box)
            let centre = CGPoint(x: box.midX, y: box.midY)
            if let middle = worldTransform(at: centre, in: frame, orientation: frameOrientation) {
                let worldCorners = corners.compactMap { worldTransform(at: $0, in: frame, orientation: frameOrientation)?.columns.3 }
                if worldCorners.count == corners.count {
                    pin(id, at: middle, corners: worldCorners, frame: frame)
                    continue
                }
            }
            // No surface found under the text yet: follow the text itself until there is one.
            if pins[id] == nil, let rect = viewRect(for: corners, in: frame, orientation: frameOrientation) {
                textBoxes[id] = rect
            }
        }
        pinnedCount = pins.count
    }

    /// Where a point in the upright picture meets a real surface.
    private func worldTransform(at upright: CGPoint, in frame: ARFrame, orientation: FrameOrientation) -> simd_float4x4? {
        let query = frame.raycastQuery(from: MenuAnchoring.capturedPoint(fromUpright: upright, orientation: orientation), allowing: .estimatedPlane, alignment: .any)
        return session.raycast(query).first?.worldTransform
    }

    private func pin(_ id: String, at middle: simd_float4x4, corners worldCorners: [simd_float4], frame: ARFrame) {
        if let existing = pins[id] {
            let transforms = Dictionary(frame.anchors.map { ($0.identifier, $0.transform) }, uniquingKeysWith: { first, _ in first })
            let current = (transforms[existing.anchor.identifier] ?? existing.anchor.transform).columns.3
            let moved = Double(simd_distance(simd_float3(current.x, current.y, current.z), simd_float3(middle.columns.3.x, middle.columns.3.y, middle.columns.3.z)))
            // Still where it was pinned: leave it alone so it does not jitter.
            guard MenuAnchoring.hasDrifted(distanceMetres: moved) else { return }
            session.remove(anchor: existing.anchor)
        }
        let anchor = ARAnchor(name: "dish", transform: middle)
        session.add(anchor: anchor)
        let toAnchor = middle.inverse
        pins[id] = Pin(anchor: anchor, corners: worldCorners.map { toAnchor * $0 })
    }

    /// The on-screen box for text that has no pin, from where it was in the picture.
    private func viewRect(for uprightCorners: [CGPoint], in frame: ARFrame, orientation: FrameOrientation) -> CGRect? {
        guard viewportSize != .zero else { return nil }
        let toView = frame.displayTransform(for: .portrait, viewportSize: viewportSize)
        let points = uprightCorners.map { corner -> CGPoint in
            let normalized = MenuAnchoring.capturedPoint(fromUpright: corner, orientation: orientation).applying(toView)
            return CGPoint(x: normalized.x * viewportSize.width, y: normalized.y * viewportSize.height)
        }
        return MenuAnchoring.boundingRect(of: points)
    }
}

/// Shows the AR session's camera picture.
struct ARCameraView: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        view.scene = SCNScene()
        view.automaticallyUpdatesLighting = false
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
